import Foundation
import UIKit

/// 本机诊断日志读取与脱敏（不联网、不自动上传）。
enum Diagnostics {
    private static var dataRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("harness-mobile", isDirectory: true)
    }

    static func sanitize(_ text: String) -> String {
        var value = text
        value = value.replacingOccurrences(of: "token=[^&\\s\"']+", with: "token=<redacted>", options: .regularExpression)
        value = value.replacingOccurrences(of: "Bearer\\s+[A-Za-z0-9._-]+", with: "Bearer <redacted>", options: .regularExpression)
        return value
    }

    static func currentLog() -> String {
        var parts: [String] = []
        parts.append("===== Harness Mobile 诊断日志 =====")
        let statusURL = dataRoot.appendingPathComponent("node-host.json")
        if let data = try? Data(contentsOf: statusURL),
           let status = String(data: data, encoding: .utf8) {
            parts.append("--- node-host.json ---\n" + sanitize(status))
        } else {
            parts.append("--- node-host.json 不存在 ---")
        }
        let logURL = dataRoot.appendingPathComponent("engine.log")
        if let data = try? Data(contentsOf: logURL), let log = String(data: data, encoding: .utf8) {
            let limited = String(log.suffix(64 * 1024))
            parts.append("--- engine.log（最近 64KB）---\n" + sanitize(limited))
        } else {
            parts.append("--- engine.log 不存在 ---")
        }
        return parts.joined(separator: "\n\n")
    }

    static func copyToPasteboard() {
        UIPasteboard.general.string = currentLog()
    }
}
