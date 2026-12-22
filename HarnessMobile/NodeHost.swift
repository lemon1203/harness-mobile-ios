import Foundation
import NodeMobile

/// Runs the embedded Node.js runtime (NodeMobile.xcframework) on a dedicated
/// thread and publishes what it reports through `node-host.json`.
///
/// References: digidem/nodejs-mobile v24.24.0-0 release; official iOS sample
/// `ios/native-xcode-node-folder` (NodeRunner.mm calls node_start with one
/// contiguous argv buffer); Fish Pocket `NodeEngine.swift` (dedicated thread,
/// 16 MB stack, status-file polling).
@MainActor
final class NodeHost: ObservableObject {
    struct Status: Codable, Equatable {
        let state: String
        let url: String
        let node: String
        let v8: String
        let platform: String
        let arch: String
        let pid: Int
    }

    struct Health: Codable, Equatable {
        let ok: Bool
        let node: String
        let v8: String
        let platform: String
        let arch: String
        let pid: Int
        let uptime: Double
    }

    enum Phase: Equatable {
        case idle
        case starting
        case running(Status, Health?)
        case failed(String)
    }

    static let shared = NodeHost()

    @Published private(set) var phase: Phase = .idle

    private var started = false
    private init() {}

    func start() {
        guard !started else { return }
        started = true
        phase = .starting

        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("harness-mobile", isDirectory: true)
        do {
            try fm.createDirectory(at: support, withIntermediateDirectories: true)
        } catch {
            phase = .failed("无法创建数据目录：\(error.localizedDescription)")
            return
        }
        let statusFile = support.appendingPathComponent("node-host.json")
        try? fm.removeItem(at: statusFile)

        guard let script = Bundle.main.path(forResource: "nodejs-project/main", ofType: "mjs") else {
            phase = .failed("App 包内找不到 nodejs-project/main.mjs")
            return
        }

        setenv("HARNESS_MOBILE_DATA", support.path, 1)
        let arguments = ["node", "--expose-internals", script]

        let thread = Thread { [weak self] in
            let code = NodeHost.runNode(arguments)
            Task { @MainActor in
                self?.phase = .failed("Node 已退出（code \(code)）")
            }
        }
        thread.name = "node"
        // V8 derives its stack limit from the thread; the engine's module graph is deep.
        thread.stackSize = 16 * 1024 * 1024
        thread.start()

        Task { await waitForStatus(statusFile) }
    }

    private func waitForStatus(_ file: URL) async {
        for _ in 0..<120 {
            if case .failed = phase { return }
            if let data = try? Data(contentsOf: file),
               let status = try? JSONDecoder().decode(Status.self, from: data) {
                phase = .running(status, nil)
                let health = await fetchHealth(base: status.url)
                phase = .running(status, health)
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        if case .starting = phase {
            phase = .failed("等待 Node 就绪超时（30 秒）")
        }
    }

    private func fetchHealth(base: String) async -> Health? {
        guard let url = URL(string: base + "/health") else { return nil }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return try JSONDecoder().decode(Health.self, from: data)
        } catch {
            return nil
        }
    }

    /// node_start needs argv in one contiguous buffer (libuv rewrites it for the process title).
    nonisolated private static func runNode(_ arguments: [String]) -> Int32 {
        let total = arguments.reduce(0) { $0 + $1.utf8.count + 1 }
        let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: total)
        var argv: [UnsafeMutablePointer<CChar>?] = []
        var cursor = buffer
        for argument in arguments {
            argument.withCString { source in
                let length = strlen(source) + 1
                cursor.update(from: source, count: length)
                argv.append(cursor)
                cursor += length
            }
        }
        return argv.withUnsafeMutableBufferPointer { pointer in
            node_start(Int32(arguments.count), pointer.baseAddress)
        }
    }
}
