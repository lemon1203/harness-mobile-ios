import Foundation

/// 本机 Web 引擎握手 / 初始化失败的手工诊断记录：脱敏后追加到 engine.log（Diagnostics 复制运行日志会包含最近 64KB），
/// 同时在 UserDefaults 保留最近几条作为兜底。不记录启动 URL、Cookie、token 或凭据。
enum LocalConnectionDiagnostics {
    private static let defaultsKey = "harness-mobile.local-connection.diagnostics.v1"
    private static let maxStoredEntries = 20
    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static var dataRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("harness-mobile", isDirectory: true)
    }

    private static var engineLogURL: URL {
        dataRoot.appendingPathComponent("engine.log")
    }

    static func recordHandshakeFailure(stage: String, error: Error) {
        record("\(stage) failed: \(error.localizedDescription)")
    }

    static func record(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let sanitized = Diagnostics.sanitize(trimmed)
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        let line = "[HM local-connection \(formatter.string(from: Date()))] \(sanitized)"

        // 1) 追加到 engine.log，让现有「复制运行日志」无需改 Diagnostics 就能带回真实握手失败原因。
        do {
            let manager = FileManager.default
            try manager.createDirectory(at: dataRoot, withIntermediateDirectories: true)
            if !manager.fileExists(atPath: engineLogURL.path) {
                try Data().write(to: engineLogURL, options: .atomic)
            }
            let handle = try FileHandle(forWritingTo: engineLogURL)
            defer { try? handle.close() }
            _ = try handle.seekToEnd()
            if let data = "\(line)\n".data(using: .utf8) {
                try handle.write(contentsOf: data)
            }
        } catch {
            // 文件日志失败不阻断重试；下面仍写入 UserDefaults 兜底。
        }

        // 2) UserDefaults 最近 20 条兜底（同样已脱敏，不含凭据/URL）。
        var stored = UserDefaults.standard.stringArray(forKey: defaultsKey) ?? []
        stored.append(line)
        if stored.count > maxStoredEntries {
            stored.removeFirst(stored.count - maxStoredEntries)
        }
        UserDefaults.standard.set(stored, forKey: defaultsKey)
    }
}
