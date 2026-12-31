import Foundation

typealias JSONObject = [String: Any]

/// 一次性跨隔离域转移盒：把非 Sendable 的 JSON 值（`JSONObject` 或解码出的 `Any`）交给
/// 后台 detached 任务，或把后台解析结果带回 MainActor。
/// 并发假设：盒在任一时刻只属于一个隔离域——MainActor 构造并交出后不再读取盒内值；
/// 后台闭包只在该闭包内使用盒内值，不把它另行逃逸给其他线程；结果盒整体作为 Sendable
/// 返回值交回。因此 `@unchecked Sendable` 成立，不需要跨线程共享可变引用。
private final class WebEngineJSONTransferBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// `Sendable`：只含 String/Int? 不可变语义的字段，可安全跨越 detached 任务边界抛出。
struct WebEngineError: LocalizedError, Sendable {
    let message: String
    /// 可选的结构化诊断信息（普通 HTTP 路由 / 插件回执的 HTTP 状态码与错误码）；既有 `WebEngineError(message:)` 调用不受影响。
    var statusCode: Int? = nil
    var code: String? = nil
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

/// Minimal transport contract shared by the local in-app DSH engine and future
/// remote DSH web hosts. `ConversationStore` depends on this protocol instead of the
/// concrete `WebEngineClient`, so local and remote sessions can reuse the same
/// JSON-RPC / `/api/remote.mux` event layer with zero protocol changes.
@MainActor
protocol ChatTransport: AnyObject {
    /// Host-side default workspace path; `nil` means the transport has no local
    /// sandbox path to create (e.g. a remote DSH host with its own workspaces).
    var defaultWorkspacePath: String? { get }
    var supportsSessionDelete: Bool { get }
    var supportsLocalFileUpload: Bool { get }

    func call(_ method: String, args: JSONObject, timeout: TimeInterval?) async throws -> Any
    func rawRouteJSON(path: String, method: String, body: JSONObject?, timeout: TimeInterval?) async throws -> Any
    /// 读取普通 HTTP 路由的裸 JSON 响应（无 `{ok, value}` 外壳），供内置插件自有响应格式使用。
    func rawRouteJSONObjectBare(path: String, method: String, body: JSONObject?, timeout: TimeInterval?) async throws -> Any
    func makeMux() -> WebEngineStreamMux?
}

extension ChatTransport {
    var defaultWorkspacePath: String? { nil }
    var supportsSessionDelete: Bool { false }
    var supportsLocalFileUpload: Bool { false }

    // Swift forbids default argument values in protocol requirements, so
    // ConversationStore's shorter call forms are provided here as distinct overloads
    // that forward to the full witness. Concrete WebEngineClient keeps its
    // original defaults for direct callers.
    func call(_ method: String) async throws -> Any {
        try await call(method, args: [:], timeout: nil)
    }

    func call(_ method: String, args: JSONObject) async throws -> Any {
        try await call(method, args: args, timeout: nil)
    }

    func rawRouteJSON(path: String, method: String, timeout: TimeInterval?) async throws -> Any {
        try await rawRouteJSON(path: path, method: method, body: nil, timeout: timeout)
    }

    func rawRouteJSONObjectBare(path: String, method: String, body: JSONObject?, timeout: TimeInterval?) async throws -> Any {
        throw WebEngineError(message: "此连接不支持读取裸 JSON 路由")
    }
}

/// Official DSH Web API client: launch-token cookie handshake and
/// `POST /api/<method>` with the `client-request` envelope.
@MainActor
final class WebEngineClient: ChatTransport {
    let origin: URL
    let launchURL: URL
    private(set) var cookieHeader: String?

    /// Local in-app engine owns the App sandbox workspace and the bundled
    /// `session-delete` plugin; remote transports declare their own capabilities.
    var defaultWorkspacePath: String? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("harness-mobile/workspace", isDirectory: true).path
    }
    var supportsSessionDelete: Bool { true }
    var supportsLocalFileUpload: Bool { true }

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
        request.httpBody = try await Self.encodeCallEnvelope(method: method, argsBox: WebEngineJSONTransferBox(args))
        let (data, _) = try await session.data(for: request)
        return try await Self.parseCallReply(data, method: method).value
    }

    /// `call` 请求体：envelope 组装 + JSON 序列化放后台。`args` 在 MainActor 侧装箱后
    /// 交给 detached 闭包，此后主线程不再访问；闭包内只使用局部 `envelope` 做序列化。
    private nonisolated static func encodeCallEnvelope(method: String,
                                                       argsBox: WebEngineJSONTransferBox<JSONObject>) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let envelope: JSONObject = [
                "type": "client-request",
                "rpcId": UUID().uuidString.lowercased(),
                "method": method,
                "payload": ["args": argsBox.value],
            ]
            return try JSONSerialization.data(withJSONObject: envelope)
        }.value
    }

    /// `call` 回复解析放后台：JSON 解码 + `{ok, value | error}` 映射在 detached 任务完成，
    /// 成功值经一次性转移盒回 MainActor；抛出的 `WebEngineError` 与原先主线程版本的文案一致。
    private nonisolated static func parseCallReply(_ data: Data,
                                                   method: String) async throws -> WebEngineJSONTransferBox<Any> {
        try await Task.detached(priority: .userInitiated) {
            guard let reply = try? JSONSerialization.jsonObject(with: data) as? JSONObject else {
                throw WebEngineError(message: "\(method) 返回了无法解析的响应")
            }
            let result = reply["result"] as? JSONObject
            if (result?["ok"] as? Bool) == true {
                return WebEngineJSONTransferBox<Any>(result?["value"] ?? NSNull())
            }
            let error = (result?["error"] as? JSONObject) ?? (reply["error"] as? JSONObject)
            let message = error?["message"] as? String ?? "\(method) 调用失败"
            throw WebEngineError(message: message)
        }.value
    }

    /// 普通 HTTP 路由（不是 `/api/<method>` 的 client-request envelope）：
    /// 直接带登录 Cookie、可选 JSON body 请求 `origin + path`，解析 `{ok, value | error}` 并返回 `value`。
    /// - 404：抛 `WebEngineError(statusCode: 404, code: "not-found")`（用于探测可选插件是否加载）；
    /// - 顶层 `ok:false`：读取 `error.code / error.message` 抛错；
    /// - 响应不可解析或缺少 `ok`：抛错（不把未知响应当成功）。
    func rawRouteJSON(path: String, method: String = "GET", body: JSONObject? = nil, timeout: TimeInterval? = nil) async throws -> Any {
        guard let cookieHeader else {
            throw WebEngineError(message: "尚未连接引擎")
        }
        let (data, response, normalized) = try await sendRawRouteRequest(path: path, method: method, body: body, timeout: timeout)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 {
            throw WebEngineError(message: "接口不存在或插件未启用（HTTP 404）", statusCode: 404, code: "not-found")
        }
        return try await Self.parseRawRouteReply(data, status: status, normalized: normalized).value
    }

    /// `rawRouteJSON` 回复解析放后台；404 已在 MainActor 侧短路，错误映射与原先逐字一致。
    private nonisolated static func parseRawRouteReply(_ data: Data,
                                                       status: Int,
                                                       normalized: String) async throws -> WebEngineJSONTransferBox<Any> {
        try await Task.detached(priority: .userInitiated) {
            guard let reply = (try? JSONSerialization.jsonObject(with: data)) as? JSONObject else {
                throw WebEngineError(message: "\(normalized) 返回了无法解析的响应（HTTP \(status)）", statusCode: status)
            }
            if (reply["ok"] as? Bool) == true {
                return WebEngineJSONTransferBox<Any>(reply["value"] ?? NSNull())
            }
            if let error = reply["error"] as? JSONObject {
                let code = (error["code"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let message = (error["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let text: String
                if let message, !message.isEmpty { text = message }
                else if let code, !code.isEmpty { text = code }
                else { text = "\(normalized) 调用失败（HTTP \(status)）" }
                throw WebEngineError(message: text, statusCode: status, code: code)
            }
            if let message = reply["error"] as? String, !message.isEmpty {
                throw WebEngineError(message: message, statusCode: status)
            }
            throw WebEngineError(message: "\(normalized) 调用失败（HTTP \(status)）", statusCode: status)
        }.value
    }

    /// 裸 JSON HTTP 路由：与 `rawRouteJSON` 使用相同的登录 Cookie、Content-Type/accept、404 与错误处理；
    /// 但 HTTP 200 直接返回整个 JSON 对象（如 `{ok:true, value}` 则拆出 `value`），兼容不带外壳的插件响应。
    func rawRouteJSONObjectBare(path: String,
                                method: String = "GET",
                                body: JSONObject? = nil,
                                timeout: TimeInterval? = nil) async throws -> Any {
        let (data, response, normalized) = try await sendRawRouteRequest(path: path, method: method, body: body, timeout: timeout)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 {
            throw WebEngineError(message: "接口不存在或插件未启用（HTTP 404）", statusCode: 404, code: "not-found")
        }
        return try await Self.parseBareRouteReply(data, status: status, normalized: normalized).value
    }

    /// 裸 JSON 路由回复解析放后台；成功时把整个 `reply` 对象装盒回传，分支顺序与原实现一致。
    private nonisolated static func parseBareRouteReply(_ data: Data,
                                                        status: Int,
                                                        normalized: String) async throws -> WebEngineJSONTransferBox<Any> {
        try await Task.detached(priority: .userInitiated) {
            guard let reply = (try? JSONSerialization.jsonObject(with: data)) as? JSONObject else {
                throw WebEngineError(message: "\(normalized) 返回了无法解析的响应（HTTP \(status)）", statusCode: status)
            }
            if (reply["ok"] as? Bool) == true {
                return WebEngineJSONTransferBox<Any>(reply["value"] ?? NSNull())
            }
            let error = reply["error"] as? JSONObject
            let code = (error?["code"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = (error?["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? (reply["error"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? (reply["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if (reply["ok"] as? Bool) == false {
                let text = message.map { !$0.isEmpty ? $0 : "\(normalized) 调用失败（HTTP \(status)）" }
                    ?? "\(normalized) 调用失败（HTTP \(status)）"
                throw WebEngineError(message: text, statusCode: status, code: code)
            }
            guard (200...299).contains(status) else {
                let text = message.map { !$0.isEmpty ? $0 : "\(normalized) 调用失败（HTTP \(status)）" }
                    ?? "\(normalized) 调用失败（HTTP \(status)）"
                throw WebEngineError(message: text, statusCode: status, code: code)
            }
            if let message, !message.isEmpty, reply["error"] != nil {
                throw WebEngineError(message: message, statusCode: status, code: code)
            }
            return WebEngineJSONTransferBox<Any>(reply)
        }.value
    }

    private func sendRawRouteRequest(path: String,
                                     method: String,
                                     body: JSONObject?,
                                     timeout: TimeInterval?) async throws -> (Data, URLResponse, String) {
        guard let cookieHeader else {
            throw WebEngineError(message: "尚未连接引擎")
        }
        let normalized = path.hasPrefix("/") ? path : "/" + path
        guard let url = URL(string: origin.absoluteString + normalized) else {
            throw WebEngineError(message: "接口地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method.uppercased()
        if let timeout { request.timeoutInterval = timeout }
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("application/json", forHTTPHeaderField: "accept")
        if let body {
            request.httpBody = try await Self.encodeRouteBody(WebEngineJSONTransferBox(body))
        }
        let (data, response) = try await session.data(for: request)
        return (data, response, normalized)
    }

    /// 普通 HTTP 路由的可选 JSON body 序列化放后台；默认 serializer 行为与原先一致。
    private nonisolated static func encodeRouteBody(_ bodyBox: WebEngineJSONTransferBox<JSONObject>) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            try JSONSerialization.data(withJSONObject: bodyBox.value)
        }.value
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
        let payload = try await Self.encodeOpenFrame(endpoint: endpoint,
                                                     streamId: streamId,
                                                     argsBox: WebEngineJSONTransferBox(args))
        try await task.send(.string(payload))
        return stream
    }

    /// `open` 帧组装 + JSON 序列化 + UTF-8 字符串化放后台；`args` 由一次性转移盒交给 detached 任务。
    private nonisolated static func encodeOpenFrame(endpoint: String,
                                                    streamId: String,
                                                    argsBox: WebEngineJSONTransferBox<JSONObject>) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let frame: JSONObject = [
                "type": "open",
                "streamId": streamId,
                "endpoint": endpoint,
                "payload": ["args": argsBox.value],
            ]
            let data = try JSONSerialization.data(withJSONObject: frame)
            return String(data: data, encoding: .utf8)!
        }.value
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
                guard let frame = try await Self.decodeSocketFrame(data) else { continue }
                handle(frame.value)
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

    /// 收帧 JSON 解码放后台；保持原语义：解码抛错走上层 catch 结束全部逻辑流，非对象 JSON 直接跳过。
    private nonisolated static func decodeSocketFrame(_ data: Data) async throws -> WebEngineJSONTransferBox<JSONObject>? {
        try await Task.detached(priority: .userInitiated) {
            guard let frame = try JSONSerialization.jsonObject(with: data) as? JSONObject else { return nil }
            return WebEngineJSONTransferBox<JSONObject>(frame)
        }.value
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
