import Foundation

extension AIHubDirectClient {

    // MARK: - M2a 会话实时流（SSE + 每帧 v2 E2EE）

    /// 供 SSE delegate（另一文件）复用的错误映射入口；不暴露凭据或明文。
    static func sseHTTPFailure(data: Data, statusCode: Int, retryAfter: Int?) -> AIHubDirectError {
        mapFailure(parseServerFailure(data: data, statusCode: statusCode, retryAfter: retryAfter))
    }

    static func sseNetworkFailure(_ error: URLError) -> AIHubDirectError {
        .network(friendlyNetworkMessage(for: error))
    }

    /// 建立 `/api/mobile/v1/session/stream` 的 GET 请求（与 sendOnce 相同的 E2EE 签名头与时间戳）。
    private func prepareSessionStream(sessionId: String,
                                      lastSeq: Int?,
                                      parentSessionId: String?,
                                      mode: String?) throws -> (request: URLRequest, signedPath: String, ts: Int, nonce: String, downKey: Data) {
        let trimmedSessionId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionId.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        if let lastSeq, lastSeq < 0 {
            throw AIHubDirectError.invalidRequest("lastSeq 不能为负数。")
        }
        var validatedParent: String?
        var validatedMode: String?
        if parentSessionId != nil || mode != nil {
            guard let parent = parentSessionId?.trimmingCharacters(in: .whitespacesAndNewlines), !parent.isEmpty,
                  let mode, mode == "one-shot" || mode == "continuable" else {
                throw AIHubDirectError.invalidRequest("子代理历史需要同时提供 parentSessionId 与有效 mode（one-shot 或 continuable）。")
            }
            validatedParent = parent
            validatedMode = mode
        }
        var pairs: [(name: String, value: String)] = [("sessionId", trimmedSessionId)]
        if let lastSeq { pairs.append(("lastSeq", String(lastSeq))) }
        if let validatedParent { pairs.append(("parentSessionId", validatedParent)) }
        if let validatedMode { pairs.append(("mode", validatedMode)) }

        let normalizedBase = try Self.normalizedBaseURL(baseURL)
        let signedPath = try Self.signedPath(for: "session/stream")
        let actualQuery = try Self.normalizedQuery(Self.queryString(pairs))
        guard !paired.instanceId.isEmpty, !paired.deviceId.isEmpty, !paired.deviceCredential.isEmpty,
              Self.isValidDeviceKey(paired.deviceKeyBase64URL),
              Self.isValidKeyId(paired.keyId) else {
            throw AIHubDirectError.invalidCredentials
        }
        let deviceKey: Data
        do {
            deviceKey = try AIHubE2EE.base64URLDecode(paired.deviceKeyBase64URL)
        } catch {
            throw AIHubDirectError.invalidCredentials
        }
        guard deviceKey.count == AIHubE2EE.keyByteCount else { throw AIHubDirectError.invalidCredentials }
        let keys: AIHubE2EE.SessionKeys
        do {
            keys = try AIHubE2EE.deriveSessionKeys(deviceKey: deviceKey)
        } catch {
            throw AIHubDirectError.invalidCredentials
        }
        let ts = currentTimestampMillis()
        let nonceHeader = AIHubE2EE.base64URLEncode(AIHubE2EE.randomNonce())
        let canonical = AIHubE2EE.canonicalString(method: "GET",
                                                  path: signedPath,
                                                  query: actualQuery,
                                                  ts: ts,
                                                  nonce: nonceHeader,
                                                  body: Data())
        let signature = AIHubE2EE.sign(sigKey: keys.sig, canonical: canonical)
        guard let url = URL(string: normalizedBase.absoluteString + signedPath + actualQuery) else {
            throw AIHubDirectError.invalidBaseURL
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 35)
        request.httpMethod = "GET"
        request.setValue(String(AIHubE2EE.protoVersion), forHTTPHeaderField: "X-Dsh-Proto")
        request.setValue(paired.keyId, forHTTPHeaderField: "X-Dsh-Key-Id")
        request.setValue(String(ts), forHTTPHeaderField: "X-Dsh-Ts")
        request.setValue(nonceHeader, forHTTPHeaderField: "X-Dsh-Nonce")
        request.setValue(signature, forHTTPHeaderField: "X-Dsh-Sig")
        request.setValue(paired.deviceCredential, forHTTPHeaderField: "X-Dsh-Device-Credential")
        request.setValue(paired.deviceId, forHTTPHeaderField: "X-Dsh-Device")
        request.setValue(paired.instanceId, forHTTPHeaderField: "X-Dsh-Instance")
        request.setValue("Harness Mobile", forHTTPHeaderField: "X-Dsh-Device-Name")
        request.setValue("ios", forHTTPHeaderField: "X-Dsh-Platform")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let lastSeq {
            request.setValue("\(trimmedSessionId):\(lastSeq)", forHTTPHeaderField: "Last-Event-ID")
        }
        return (request, signedPath, ts, nonceHeader, keys.down)
    }

    /// 订阅 `/api/mobile/v1/session/stream`：逐帧读取、忽略注释/padding、每条 data 帧用请求 ts/nonce + frameSeq 解密，
    /// z=="g" 时 gunzip；yield `AIHubSSEEvent` 供上层 reducer 消费。取消/终止会取消任务并 invalidate 会话。
    func sessionStream(sessionId: String,
                       lastSeq: Int? = nil,
                       parentSessionId: String? = nil,
                       mode: String? = nil) -> AsyncThrowingStream<AIHubSSEEvent, Error> {
        return AsyncThrowingStream<AIHubSSEEvent, Error> { continuation in
            do {
                let prepared = try self.prepareSessionStream(sessionId: sessionId,
                                                             lastSeq: lastSeq,
                                                             parentSessionId: parentSessionId,
                                                             mode: mode)
                let delegate = AIHubSSEStreamDelegate(continuation: continuation,
                                                      signedPath: prepared.signedPath,
                                                      requestTS: prepared.ts,
                                                      requestNonce: prepared.nonce,
                                                      downKey: prepared.downKey)
                let configuration = URLSessionConfiguration.ephemeral
                configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
                configuration.urlCache = nil
                configuration.httpShouldSetCookies = false
                configuration.httpCookieStorage = nil
                configuration.timeoutIntervalForRequest = 35
                let queue = OperationQueue()
                queue.maxConcurrentOperationCount = 1
                queue.name = "aihub.session.stream"
                let streamSession = URLSession(configuration: configuration, delegate: delegate, delegateQueue: queue)
                delegate.attach(session: streamSession)
                let task = streamSession.dataTask(with: prepared.request)
                delegate.attach(task: task)
                continuation.onTermination = { [weak delegate] _ in
                    delegate?.cancel()
                }
                task.resume()
            } catch let error as AIHubDirectError {
                continuation.finish(throwing: error)
            } catch {
                continuation.finish(throwing: AIHubDirectError.network("无法建立远程会话流：\(error.localizedDescription)"))
            }
        }
    }

}
