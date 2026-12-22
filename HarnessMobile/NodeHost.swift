import Foundation
import NodeMobile

/// 本机 Node 宿主的 Swift 侧控制器，独立实现。
///
/// 接口依据：
/// - NodeMobile 官方 iOS 样例（JaneaSystems/nodejs-mobile-samples）说明 `node_start`
///   接收一整块连续、可写的 argv 内存；
/// - NodeMobile 的 release 说明 Node 运行在独立线程上，V8 在 iOS 上关闭 JIT。
///
/// 思路层面也参考过 Fish Pocket 架构文档里「Node 在专用线程、经数据目录文件发布
/// 运行状态」的经验；下面的类型划分、状态机、轮询和参数铺平代码均为本项目自己编写。
@MainActor
final class NodeHost: ObservableObject {
    /// `node-host.json` 的内容：Node 侧 HTTP 服务就绪后写入。
    struct HostRecord: Codable, Equatable {
        let state: String
        let url: String
        let node: String
        let v8: String
        let platform: String
        let arch: String
        let pid: Int
    }

    /// `/health` 里的 `engine` 字段：DSH 引擎的初始化进度。
    struct EngineInfo: Codable, Equatable {
        struct ServerInfo: Codable, Equatable {
            let name: String
            let version: String
        }

        let state: String
        let profile: String?
        let provider: String?
        let model: String?
        let serverInfo: ServerInfo?
        let error: String?
        let startedAt: String?
    }

    /// `/health` 的完整响应。
    struct Probe: Codable, Equatable {
        let ok: Bool
        let node: String
        let v8: String
        let platform: String
        let arch: String
        let pid: Int
        let uptime: Double
        let engine: EngineInfo?
    }

    enum Phase: Equatable {
        case idle
        case starting
        case running(HostRecord, Probe?)
        case failed(String)
    }

    static let shared = NodeHost()

    @Published private(set) var phase: Phase = .idle
    /// 本机 Node 宿主的 HTTP 地址（仅 127.0.0.1），就绪后才有值。
    @Published private(set) var baseURL: String?

    private var launchRequested = false
    private var sharedDataRoot: URL?
    private static let hostReadyTimeout: TimeInterval = 30
    private static let engineReadyTimeout: TimeInterval = 120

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
        sharedDataRoot = dataRoot

        let recordURL = dataRoot.appendingPathComponent("node-host.json")
        try? manager.removeItem(at: recordURL)

        guard let entryScript = Bundle.main.path(forResource: "nodejs-project/main", ofType: "mjs") else {
            phase = .failed("App 包内找不到 nodejs-project/main.mjs")
            return
        }

        // main.mjs 通过这个变量拿到可写的数据目录；其余路径由脚本自己派生。
        setenv("HARNESS_MOBILE_DATA", dataRoot.path, 1)
        // API Key 从 Keychain 读出后只放进本进程环境，供 DSH 的 agent2api 路由使用；
        // Node 引擎必须在本进程内首次启动前拿到它，因此 Key 为空时不会走到这里（界面先引导配置）。
        if let apiKey = KeychainStore.readAPIKey(), !apiKey.isEmpty {
            setenv("AGENT2API_API_KEY", apiKey, 1)
        } else {
            unsetenv("AGENT2API_API_KEY")
        }

        let argv = ["node", "--expose-internals", entryScript]
        let worker = Thread { [weak self] in
            let exitCode = NodeHost.enterNodeMain(arguments: argv)
            Task { @MainActor in
                self?.nodeDidExit(code: exitCode)
            }
        }
        worker.name = "harness-mobile.node"
        // V8 按线程栈大小决定递归上限；DSH 的模块依赖较深，给足 16 MB。
        worker.stackSize = 16 * 1024 * 1024
        worker.start()

        Task { await awaitHostRecord(at: recordURL) }
    }

    private func nodeDidExit(code: Int32) {
        phase = .failed("Node 已退出（code \(code)）")
    }

    /// 等 main.mjs 写出第一个监听地址。
    private func awaitHostRecord(at url: URL) async {
        let deadline = Date().addingTimeInterval(Self.hostReadyTimeout)
        while Date() < deadline {
            if case .failed = phase { return }
            if let data = try? Data(contentsOf: url),
               let record = try? JSONDecoder().decode(HostRecord.self, from: data) {
                baseURL = record.url
                phase = .running(record, nil)
                await watchEngine(for: record)
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        if case .starting = phase {
            phase = .failed("等待 Node 就绪超时（\(Int(Self.hostReadyTimeout)) 秒）")
        }
    }

    /// Node 一就绪 `/health` 就可以访问；引擎会在之后才变成 ready/failed。
    private func watchEngine(for record: HostRecord) async {
        let deadline = Date().addingTimeInterval(Self.engineReadyTimeout)
        while Date() < deadline {
            if Task.isCancelled { return }
            if let probe = await loadProbe(base: record.url) {
                phase = .running(record, probe)
                if let engine = probe.engine, engine.state == "ready" || engine.state == "failed" {
                    return
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        if case .running = phase {
            phase = .failed("等待 DSH 引擎就绪超时（\(Int(Self.engineReadyTimeout)) 秒），详见 engine.log")
        }
    }

    private func loadProbe(base: String) async -> Probe? {
        guard let url = URL(string: base + "/health") else { return nil }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return try JSONDecoder().decode(Probe.self, from: data)
        } catch {
            return nil
        }
    }

    /// iOS 可能在挂起期间回收 App 的本地监听 socket，而进程里的 Node 并不知道。
    /// 本机请求失败后，通过数据目录里的恢复标记请 Node 自检；必要时 Node 会在原端口重新监听。
    func recoverLocalListener(waitingUpTo seconds: TimeInterval = 4) async -> Bool {
        guard launchRequested, let dataRoot = sharedDataRoot, let base = baseURL else { return false }
        let marker = dataRoot.appendingPathComponent("listener-recovery.request")
        do {
            try Data("1".utf8).write(to: marker, options: .atomic)
        } catch {
            return false
        }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(250))
            if await loadProbe(base: base) != nil {
                return true
            }
        }
        return false
    }

    /// 回到前台时主动探一次本地监听；仅在真正不可达时才触发恢复。
    func checkLocalListenerOnForeground() async {
        guard launchRequested, let base = baseURL else { return }
        if await loadProbe(base: base) != nil { return }
        _ = await recoverLocalListener()
    }

    /// 调用 NodeMobile 的 `node_start`。
    ///
    /// C 接口要求 argv 指向一整块连续、可写、以 NUL 分隔的字节内存（libuv 可能改写
    /// 这块内存）。这里按 UTF-8 逐字节铺平，并单独保存每个参数的首地址。
    nonisolated private static func enterNodeMain(arguments: [String]) -> Int32 {
        let encoded = arguments.map { Array($0.utf8) }
        let capacity = encoded.reduce(0) { $0 + $1.count + 1 }
        let alignment = MemoryLayout<CChar>.alignment
        let storage = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: alignment)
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
