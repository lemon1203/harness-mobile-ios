import Foundation
import NodeMobile

@MainActor
final class NodeHost: ObservableObject {
    struct EngineStatus: Codable, Equatable, Sendable {
        let state: String
        let profile: String?
        let provider: String?
        let model: String?
        let error: String?
    }

    struct HostRecord: Codable, Equatable, Sendable {
        let state: String
        let url: String?
        let launchUrl: String?
        let node: String?
        let v8: String?
        let platform: String?
        let arch: String?
        let pid: Int?
        let uptime: Double?
        let engine: EngineStatus?
        let error: String?
    }

    enum Phase: Equatable {
        case idle
        case starting
        case running(HostRecord)
        case failed(String)
    }

    static let shared = NodeHost()

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var launchURL: String?

    private var launchRequested = false
    private init() {}

    func start() {
        guard !launchRequested else { return }
        launchRequested = true
        phase = .starting

        let manager = FileManager.default
        let dataRoot = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("harness-mobile", isDirectory: true)
        do {
            try manager.createDirectory(at: dataRoot, withIntermediateDirectories: true)
        } catch {
            phase = .failed("无法创建数据目录：\(error.localizedDescription)")
            return
        }

        let recordURL = dataRoot.appendingPathComponent("node-host.json")
        try? manager.removeItem(at: recordURL)

        guard let entryScript = Bundle.main.path(forResource: "nodejs-project/main", ofType: "mjs") else {
            phase = .failed("App 包内找不到 nodejs-project/main.mjs")
            return
        }

        setenv("HARNESS_MOBILE_DATA", dataRoot.path, 1)

        let argv = ["node", "--expose-internals", entryScript]
        let worker = Thread { [weak self] in
            let exitCode = NodeHost.enterNodeMain(arguments: argv)
            Task { @MainActor in
                self?.phase = .failed("Node 已退出（code \(exitCode)）")
            }
        }
        worker.name = "harness-mobile.node"
        worker.stackSize = 16 * 1024 * 1024
        worker.start()

        Task { await awaitLaunchURL(at: recordURL) }
    }

    /// iOS 可能保留 Node 的 HTTP Server 对象但收回监听 socket；写 marker 让官方 web
    /// 插件（listener-recovery.mjs）探测并在同端口重新 listen。
    func requestListenerCheck() {
        guard launchRequested else { return }
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("harness-mobile", isDirectory: true)
        let marker = root.appendingPathComponent("listener-recovery.request")
        try? Data("check".utf8).write(to: marker, options: .atomic)
    }

    private func awaitLaunchURL(at url: URL) async {
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline {
            if case .failed = phase { return }
            if let record = await Self.readLaunchRecord(at: url) {
                // 读盘在 detached 任务期间，Node 线程可能已把 phase 置为 .failed；
                // 原实现主线程同步读没有这个空档，这里补复查保持「失败态优先」语义。
                if case .failed = phase { return }
                if record.state == "running", let launch = record.launchUrl, !launch.isEmpty {
                    launchURL = launch
                    phase = .running(record)
                    return
                }
                if record.state == "failed" {
                    phase = .failed(record.error ?? record.engine?.error ?? "官方 Web 引擎启动失败")
                    return
                }
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        if case .starting = phase {
            phase = .failed("等待官方 Web 引擎就绪超时（90 秒），详见 engine.log")
        }
    }

    /// 后台读取并解码 node-host.json（读盘 + JSONDecoder 不占主线程）；只把 Sendable 的值类型
    /// `HostRecord` 交回 MainActor，主线程继续按原 300ms 节奏轮询并维护 phase/launchURL。
    private nonisolated static func readLaunchRecord(at url: URL) async -> HostRecord? {
        await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url),
                  let record = try? JSONDecoder().decode(HostRecord.self, from: data) else { return nil }
            return record
        }.value
    }

    /// node_start needs argv in one contiguous writable buffer.
    nonisolated private static func enterNodeMain(arguments: [String]) -> Int32 {
        let encoded = arguments.map { Array($0.utf8) }
        let capacity = encoded.reduce(0) { $0 + $1.count + 1 }
        let storage = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: MemoryLayout<CChar>.alignment)
        defer { storage.deallocate() }
        var starts: [UnsafeMutablePointer<CChar>?] = []
        starts.reserveCapacity(arguments.count)
        var offset = 0
        for bytes in encoded {
            let start = storage.advanced(by: offset).assumingMemoryBound(to: CChar.self)
            for (index, byte) in bytes.enumerated() {
                start[index] = CChar(bitPattern: byte)
            }
            start[bytes.count] = 0
            starts.append(start)
            offset += bytes.count + 1
        }
        return starts.withUnsafeMutableBufferPointer { argv in
            node_start(Int32(argv.count), argv.baseAddress)
        }
    }
}
