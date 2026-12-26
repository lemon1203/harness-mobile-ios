import Foundation

/// 解密后的单条 SSE 事件。`payload` 是明文 JSON 对象：带 seq 的裸会话事件（`user/message`、
/// `assistant/message`、`assistant/chunk`、`tool/result`、`turn/start`、`turn/end` 等）或无 seq 控制帧
/// （`session/heartbeat`、`session/resync-required`、`session/live-steps`、审批/提问帧等），
/// 上层 reducer 直接按 `payload["type"]` 分发。若收到旧式 `session/event` 外壳会先解包内层 `event`。
/// `id` / `retryMs` 来自明文的 `id:` / `retry:` 字段，只作展示/重连提示；只有 `payload.seq` 可作游标。
struct AIHubSSEEvent: @unchecked Sendable {
    let id: String?
    let retryMs: Int?
    let payload: JSONObject

    var type: String? { payload["type"] as? String }

    /// 带有限数字 seq 的裸会话事件才有值；心跳/控制帧/草稿（无 seq）为 nil。
    var seq: Int? {
        guard let number = payload["seq"] as? NSNumber, number.doubleValue.isFinite else { return nil }
        return number.intValue
    }
}

/// `/api/mobile/v1/session/stream` 的 URLSessionDataDelegate：
/// - 逐块接收 bytes，按换行切 SSE 行、空行派发事件，不等待响应结束；
/// - 忽略 `:` 注释/padding，记录 `id:` / `retry:`，拼接多行 `data:`；
/// - 每条 data 帧（仅 data 帧）使 frameSeq 从 1 递增，用本次 GET 的 ts/nonce + frameSeq 作为 AAD，
///   以 `keys.down` 解 v2 信封；`z == "g"` 时先 gzip 解压；
/// - 非 200 / 401 / 403 / 解密失败 / 网络错误终止流并清理 URLSession。
///   已知限制：非 200 错误体目前按明文 JSON 解析（服务端对 401/403/503 明文回错）；若后续实测到
///   SSE 握手的 400/404 等加密错误体，再在此补充用本次请求 ts/nonce + downAAD 解密错误体的逻辑。
/// 所有可变解析状态只在串行 delegateQueue 上访问；生命周期标志由 lock 保护。
final class AIHubSSEStreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let continuation: AsyncThrowingStream<AIHubSSEEvent, Error>.Continuation
    private let signedPath: String
    private let requestTS: Int
    private let requestNonce: String
    private let downKey: Data

    private let lock = NSLock()
    private var finished = false
    private var session: URLSession?
    private var task: URLSessionDataTask?

    // 仅串行 delegateQueue 访问
    private var buffer = Data()
    private var dataLines: [String] = []
    private var currentEventID: String?
    private var currentRetryMs: Int?
    private var frameSeq = 0
    private var httpStatus: Int?
    private var errorBody = Data()
    private var retryAfter: Int?

    init(continuation: AsyncThrowingStream<AIHubSSEEvent, Error>.Continuation,
         signedPath: String,
         requestTS: Int,
         requestNonce: String,
         downKey: Data) {
        self.continuation = continuation
        self.signedPath = signedPath
        self.requestTS = requestTS
        self.requestNonce = requestNonce
        self.downKey = downKey
        super.init()
    }

    // MARK: - 生命周期

    func attach(session: URLSession) {
        lock.lock()
        self.session = session
        lock.unlock()
    }

    func attach(task: URLSessionDataTask) {
        lock.lock()
        self.task = task
        lock.unlock()
    }

    private var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    @discardableResult
    private func markFinished() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if finished { return false }
        finished = true
        return true
    }

    private func cleanupSession() {
        lock.lock()
        let activeTask = task
        let activeSession = session
        task = nil
        session = nil
        lock.unlock()
        activeTask?.cancel()
        activeSession?.invalidateAndCancel()
    }

    /// 流被消费者取消/释放：只清理连接，不再调用 continuation.finish（流已终止）。
    func cancel() {
        guard markFinished() else { return }
        cleanupSession()
    }

    private func finish(throwing error: Error?) {
        guard markFinished() else { return }
        cleanupSession()
        if let error {
            continuation.finish(throwing: error)
        } else {
            continuation.finish()
        }
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(_ session: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse {
            httpStatus = http.statusCode
            if let raw = http.value(forHTTPHeaderField: "Retry-After") {
                retryAfter = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        } else {
            httpStatus = -1
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !isFinished else { return }
        if let status = httpStatus, status != 200 {
            // 非 200 错误体目前按明文 JSON 收集（已知 401/403/503 明文）；400/404 等若实测为加密信封，后续再补解密。
            errorBody.append(data)
            if errorBody.count > 1_048_576 { errorBody = Data(errorBody.prefix(1_048_576)) }
            return
        }
        buffer.append(data)
        processBuffer()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !isFinished else { return }
        if let status = httpStatus, status != 200 {
            if status < 0 {
                finish(throwing: AIHubDirectError.invalidResponse)
            } else {
                finish(throwing: AIHubDirectClient.sseHTTPFailure(data: errorBody,
                                                                  statusCode: status,
                                                                  retryAfter: retryAfter))
            }
            return
        }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled {
                finish(throwing: nil)
            } else {
                finish(throwing: AIHubDirectClient.sseNetworkFailure(urlError))
            }
            return
        }
        if let error {
            finish(throwing: AIHubDirectError.network("会话流中断：\(error.localizedDescription)"))
            return
        }
        guard httpStatus == 200 else {
            finish(throwing: AIHubDirectError.invalidResponse)
            return
        }
        // 服务端正常收尾（如硬水位/关闭）：透传为流正常结束，由上层决定重连或重同步。
        finish(throwing: nil)
    }

    // MARK: - SSE 解析

    private func processBuffer() {
        while !isFinished {
            guard let newlineIndex = buffer.firstIndex(of: 0x0A) else { return }
            var lineData = buffer.subdata(in: buffer.startIndex..<newlineIndex)
            buffer.removeSubrange(buffer.startIndex...newlineIndex)
            if lineData.last == 0x0D { lineData.removeLast() }
            guard let line = String(data: lineData, encoding: .utf8) else {
                finish(throwing: AIHubDirectError.invalidResponse)
                return
            }
            do {
                try consume(line: line)
            } catch {
                finish(throwing: error)
                return
            }
        }
    }

    private func consume(line: String) throws {
        if line.isEmpty {
            try dispatchEvent()
            return
        }
        if line.hasPrefix(":") { return } // connected / keepalive / padding 注释
        let field: String
        var value: String
        if let colon = line.firstIndex(of: ":") {
            field = String(line[..<colon])
            value = String(line[line.index(after: colon)...])
            if value.hasPrefix(" ") { value.removeFirst() }
        } else {
            field = line
            value = ""
        }
        switch field {
        case "data":
            dataLines.append(value)
        case "id":
            if !value.contains("\0") { currentEventID = value }
        case "retry":
            let isDigits = !value.isEmpty && value.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
            if isDigits, let ms = Int(value) { currentRetryMs = ms }
        default:
            break
        }
    }

    private func dispatchEvent() throws {
        guard !dataLines.isEmpty else { return }
        let text = dataLines.joined(separator: "\n")
        dataLines.removeAll(keepingCapacity: true)
        guard !text.isEmpty else { throw AIHubDirectError.invalidResponse }
        let payload = try decodeFrame(text)
        // 实时/回放实际下发裸事件；旧式 `session/event` 外壳兼容解包，避免上层重复分支。
        let normalized: JSONObject
        if (payload["type"] as? String) == "session/event", let inner = payload["event"] as? JSONObject {
            normalized = inner
        } else {
            normalized = payload
        }
        guard !isFinished else { return }
        let event = AIHubSSEEvent(id: currentEventID, retryMs: currentRetryMs, payload: normalized)
        continuation.yield(event)
    }

    // MARK: - 每帧解密

    private func decodeFrame(_ text: String) throws -> JSONObject {
        guard let raw = text.data(using: .utf8),
              let envelope = (try? JSONSerialization.jsonObject(with: raw)) as? JSONObject,
              let version = envelope["v"] as? NSNumber, version.intValue == AIHubE2EE.envelopeVersion,
              let nonceText = envelope["n"] as? String,
              let cipherText = envelope["c"] as? String else {
            throw AIHubDirectError.invalidResponse
        }
        var compressed = false
        if let zRaw = envelope["z"] {
            guard let z = zRaw as? String, z == "g" else { throw AIHubDirectError.unsupportedCompression }
            compressed = true
        }
        // frameSeq 只对 data 帧计数；注释、padding、id/retry 行均不计入，重连的新 delegate 从 1 重新开始。
        frameSeq += 1
        let nonceData: Data
        do {
            nonceData = try AIHubE2EE.base64URLDecode(nonceText)
        } catch {
            throw AIHubDirectError.decryptionFailed
        }
        guard nonceData.count == AIHubE2EE.nonceByteCount else { throw AIHubDirectError.decryptionFailed }
        let cipherData: Data
        do {
            cipherData = try AIHubE2EE.base64Decode(cipherText)
        } catch {
            throw AIHubDirectError.decryptionFailed
        }
        var combined = Data()
        combined.reserveCapacity(nonceData.count + cipherData.count)
        combined.append(nonceData)
        combined.append(cipherData)

        let aad = Data(AIHubE2EE.sseAAD(path: signedPath,
                                        ts: requestTS,
                                        nonce: requestNonce,
                                        seq: frameSeq).utf8)
        let plain: Data
        do {
            plain = try AIHubE2EE.open(key: downKey, sealed: combined, aad: aad)
        } catch {
            throw AIHubDirectError.decryptionFailed
        }
        let finalPlain: Data
        if compressed {
            do {
                finalPlain = try AIHubGzip.inflate(plain)
            } catch {
                throw AIHubDirectError.unsupportedCompression
            }
        } else {
            finalPlain = plain
        }
        guard let payload = (try? JSONSerialization.jsonObject(with: finalPlain)) as? JSONObject else {
            throw AIHubDirectError.invalidResponse
        }
        return payload
    }
}
