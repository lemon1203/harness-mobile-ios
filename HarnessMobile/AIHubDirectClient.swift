import Foundation

/// AI Hub 直连客户端（协议 v2）：一次性票据加密配对、E2EE 请求/响应信封与只读会话接口。
/// 不记录请求头、凭据、ticket、密钥或密文；v2 正常响应只接受密文信封，不提供明文回退。
final class AIHubDirectClient {
    let baseURL: URL
    let paired: AIHubPairedCredentials
    internal let session: URLSession
    internal var clockOffsetMs: Double

    internal static let apiBasePath = "/api/mobile/v1/"
    internal static let defaultTimeout: TimeInterval = 20
    internal static let upperHex = Array("0123456789ABCDEF".utf8)
    /// 匿名 health 探测独立短超时会话，不复用 E2EE 请求会话，也不持久化 cookie/凭据。
    internal static let probeSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3.5
        config.timeoutIntervalForResource = 5
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config)
    }()

    init(baseURL: URL, credentials: AIHubPairedCredentials, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.paired = credentials
        self.session = session
        let initialOffset = credentials.clockOffsetMs ?? 0
        self.clockOffsetMs = initialOffset.isFinite ? initialOffset : 0
    }

}
