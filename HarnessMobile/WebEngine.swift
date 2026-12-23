import Foundation

typealias JSONObject = [String: Any]

struct WebEngineError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Official DSH Web API client: launch-token cookie handshake and
/// `POST /api/<method>` with the `client-request` envelope.
@MainActor
final class WebEngineClient {
    let origin: URL
    let launchURL: URL
    private(set) var cookieHeader: String?

    private let session: URLSession
    private let redirectDelegate = NoRedirectDelegate()

    init(launchURL: URL) {
        self.launchURL = launchURL
        var components = URLComponents(url: launchURL, resolvingAgainstBaseURL: false)!
        components.path = ""
        components.query = nil
        self.origin = components.url!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.timeoutIntervalForRequest = 600
        self.session = URLSession(configuration: configuration, delegate: redirectDelegate, delegateQueue: nil)
    }

    func authenticate() async throws {
        let (_, response) = try await session.data(for: URLRequest(url: launchURL))
        guard let http = response as? HTTPURLResponse,
              let setCookie = http.value(forHTTPHeaderField: "Set-Cookie"),
              let pair = setCookie.split(separator: ";").first else {
            throw WebEngineError(message: "引擎拒绝了登录令牌")
        }
        cookieHeader = String(pair).trimmingCharacters(in: .whitespaces)
    }

    func call(_ method: String, args: JSONObject = [:], timeout: TimeInterval? = nil) async throws -> Any {
        guard let cookieHeader else {
            throw WebEngineError(message: "尚未连接引擎")
        }
        guard let url = URL(string: origin.absoluteString + "/api/" + method) else {
            throw WebEngineError(message: "接口地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        if let timeout { request.timeoutInterval = timeout }
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        let envelope: JSONObject = [
            "type": "client-request",
            "rpcId": UUID().uuidString.lowercased(),
            "method": method,
            "payload": ["args": args],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: envelope)
        let (data, _) = try await session.data(for: request)
        guard let reply = try? JSONSerialization.jsonObject(with: data) as? JSONObject else {
            throw WebEngineError(message: "\(method) 返回了无法解析的响应")
        }
        let result = reply["result"] as? JSONObject
        if (result?["ok"] as? Bool) == true {
            return result?["value"] ?? NSNull()
        }
        let error = (result?["error"] as? JSONObject) ?? (reply["error"] as? JSONObject)
        let message = error?["message"] as? String ?? "\(method) 调用失败"
        throw WebEngineError(message: message)
    }

    func makeMux() -> WebEngineStreamMux? {
        guard let cookieHeader else { return nil }
        return WebEngineStreamMux(origin: origin, cookieHeader: cookieHeader)
    }
}

/// Official `/api/remote.mux` WebSocket: `open` / `item` / `ready` / `end` / `error` / `cancel`.
@MainActor
final class WebEngineStreamMux {
    private let origin: URL
    private let cookieHeader: String
    private let session: URLSession
    private var socket: URLSessionWebSocketTask?
    private var continuations: [String: AsyncThrowingStream<JSONObject, Error>.Continuation] = [:]

    init(origin: URL, cookieHeader: String) {
        self.origin = origin
        self.cookieHeader = cookieHeader
        self.session = URLSession(configuration: .ephemeral)
    }

    func open(_ endpoint: String, _ args: JSONObject = [:]) async throws -> AsyncThrowingStream<JSONObject, Error> {
        let task = try ensureSocket()
        let streamId = UUID().uuidString.lowercased()
        let (stream, continuation) = AsyncThrowingStream<JSONObject, Error>.makeStream()
        continuations[streamId] = continuation
        let frame: JSONObject = [
            "type": "open",
            "streamId": streamId,
            "endpoint": endpoint,
            "payload": ["args": args],
        ]
        let data = try JSONSerialization.data(withJSONObject: frame)
        try await task.send(.string(String(data: data, encoding: .utf8)!))
        return stream
    }

    private func ensureSocket() throws -> URLSessionWebSocketTask {
        if let socket { return socket }
        guard var components = URLComponents(url: origin, resolvingAgainstBaseURL: false) else {
            throw WebEngineError(message: "本机地址无效")
        }
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        components.path = "/api/remote.mux"
        guard let url = components.url else { throw WebEngineError(message: "本机地址无效") }
        var request = URLRequest(url: url)
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        let task = session.webSocketTask(with: request)
        task.resume()
        socket = task
        Task { [weak self] in
            await self?.receiveLoop(task)
        }
        return task
    }

    private func receiveLoop(_ task: URLSessionWebSocketTask) async {
        while socket === task {
            do {
                let message = try await task.receive()
                let data: Data
                switch message {
                case .string(let text): data = Data(text.utf8)
                case .data(let payload): data = payload
                @unknown default: continue
                }
                guard let frame = try JSONSerialization.jsonObject(with: data) as? JSONObject else { continue }
                handle(frame)
            } catch {
                if socket === task {
                    socket = nil
                    let all = continuations
                    continuations.removeAll()
                    for continuation in all.values { continuation.finish(throwing: error) }
                }
                return
            }
        }
    }

    /// 取消当前 WebSocket 并结束所有逻辑流；重连前替换为新实例。
    func close() {
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        let all = continuations
        continuations.removeAll()
        for continuation in all.values { continuation.finish() }
    }

    private func handle(_ frame: JSONObject) {
        guard let streamId = frame["streamId"] as? String, let continuation = continuations[streamId] else { return }
        let type = frame["type"] as? String ?? ""
        switch type {
        case "item":
            if let value = frame["value"] as? JSONObject { continuation.yield(value) }
        case "ready":
            continuation.yield(frame)
        case "end":
            continuations.removeValue(forKey: streamId)
            continuation.finish()
        case "error":
            continuations.removeValue(forKey: streamId)
            let error = frame["error"] as? JSONObject
            continuation.finish(throwing: WebEngineError(message: error?["message"] as? String ?? "流式请求失败"))
        default:
            break
        }
    }
}
