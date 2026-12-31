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
        if let data = tailData(of: logURL, maxBytes: 64 * 1024),
           let log = String(data: data, encoding: .utf8) {
            parts.append("--- engine.log（最近 64KB）---\n" + sanitize(log))
        } else {
            parts.append("--- engine.log 不存在 ---")
        }
        return parts.joined(separator: "\n\n")
    }

    /// 只读文件尾部至多 `maxBytes` 字节（旧实现 `Data(contentsOf:)` 先把整个 engine.log 读进内存再截尾）。
    /// 调用点只有两处按钮点按（按需、非 eager）；单次读取 ≤64KB，留在主线程也不会卡。
    private static func tailData(of url: URL, maxBytes: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        let offset = end > UInt64(maxBytes) ? end - UInt64(maxBytes) : 0
        do {
            try handle.seek(toOffset: offset)
            var data = try handle.readToEnd() ?? Data()
            if offset > 0 {
                // 从多字节 UTF-8 字符中间截断时跳过续字节，避免首字符解码失败。
                while let first = data.first, first & 0xC0 == 0x80 { data.removeFirst() }
            }
            return data
        } catch {
            return nil
        }
    }

    static func copyToPasteboard() {
        UIPasteboard.general.string = currentLog()
    }
}
