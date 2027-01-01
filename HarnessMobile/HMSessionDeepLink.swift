import Foundation

// HMSessionDeepLink.swift — Bark 通知点击深链（harnessmobile://session?id=<sessionID>）的纯逻辑解析/构造。

/// 会话深链（Bark 通知点击直达会话）：`harnessmobile://session?id=<sessionID>`。
/// 仅 Foundation，不依赖 SwiftUI/UIKit：App 的 `.onOpenURL` 与 unhosted XCTest 共用同一份解析。
/// 约定：scheme/host 按 RFC 3986 大小写不敏感；query 名固定小写 `id`（query 名大小写敏感）；
/// id 大小写敏感，仅去首尾空白；空/缺 id、其它 scheme/host、`session` 之外的子路径一律返回 nil
/// （调用方安全降级为只打开 App，不弹错误）。
enum HMSessionDeepLink {
    static let scheme = "harnessmobile"
    static let host = "session"
    static let idQueryName = "id"

    /// 从深链 URL 解析会话 id；不匹配返回 nil。
    static func sessionID(from url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        guard components.scheme?.lowercased() == scheme else { return nil }
        guard components.host?.lowercased() == host else { return nil }
        // 只认 `session` 路由本身（`harnessmobile://session` 与 `harnessmobile://session/` 等价）。
        guard components.path.isEmpty || components.path == "/" else { return nil }
        // URLComponents 已对 query 值做 percent-decoding；不做 `+`→空格 的表单解码（桥端用 %20 编码空格）。
        guard let raw = components.queryItems?.first(where: { $0.name == idQueryName })?.value else { return nil }
        let sessionID = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sessionID.isEmpty else { return nil }
        return sessionID
    }

    /// 构造深链（与 Bark 桥端约定）：id 按 RFC 3986 unreserved 字符集 percent-encode
    /// （空格 %20、& %26、= %3D、+ %2B、非 ASCII 按 UTF-8）；空/纯空白 id 返回 nil。
    /// 保证 `sessionID(from: makeURL(sessionID: id)) == id`（id 无首尾空白时）。
    static func makeURL(sessionID: String) -> URL? {
        let trimmed = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) else { return nil }
        return URL(string: "\(scheme)://\(host)?\(idQueryName)=\(encoded)")
    }

    /// 只保留 RFC 3986 unreserved（ALPHA / DIGIT / "-" / "." / "_" / "~"），其余一律 percent-encode。
    private static let queryValueAllowed: CharacterSet = {
        var set = CharacterSet()
        set.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return set
    }()
}
