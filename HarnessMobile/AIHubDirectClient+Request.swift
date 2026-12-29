import Foundation

extension AIHubDirectClient {

    // MARK: - 普通 E2EE 请求

    /// 通用 v2 E2EE 请求。path 可为 `sessions` 或含 `/api/mobile/v1/` 的路径；query 须已编码且保留实际顺序。
    /// `requestId`（可选）写入 `X-Dsh-Request-Id`；时钟偏差自动重发沿用同一值，供写端点幂等/重放使用。
    func send(method: String,
              path: String,
              query: String = "",
              jsonBody: JSONObject? = nil,
              requestId: String? = nil) async throws -> JSONObject {
        let normalizedBase = try Self.normalizedBaseURL(baseURL)
        let httpMethod = method.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !httpMethod.isEmpty else { throw AIHubDirectError.invalidRequest("HTTP 方法不能为空。") }
        let signedPath = try Self.signedPath(for: path)
        let actualQuery = try Self.normalizedQuery(query)
        let normalizedRequestID = try Self.normalizedRequestID(requestId)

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

        var plaintext: Data?
        if let jsonBody {
            guard httpMethod != "GET" else {
                throw AIHubDirectError.invalidRequest("GET 请求不能携带请求体。")
            }
            do {
                plaintext = try JSONSerialization.data(withJSONObject: jsonBody, options: [.sortedKeys])
            } catch {
                throw AIHubDirectError.invalidRequest("请求体不是合法的 JSON 对象。")
            }
        }

        var retriedClockSkew = false
        while true {
            do {
                return try await sendOnce(method: httpMethod,
                                          signedPath: signedPath,
                                          query: actualQuery,
                                          plaintext: plaintext,
                                          normalizedBase: normalizedBase,
                                          keys: keys,
                                          requestId: normalizedRequestID)
            } catch let failure as AIHubServerFailure {
                if failure.code == "e2ee-clock-skew", !retriedClockSkew,
                   let serverTime = failure.serverTime, serverTime.isFinite {
                    clockOffsetMs = serverTime - Self.nowMillis()
                    retriedClockSkew = true
                    continue
                }
                throw Self.mapFailure(failure)
            }
        }
    }

    private func sendOnce(method: String,
                          signedPath: String,
                          query: String,
                          plaintext: Data?,
                          normalizedBase: URL,
                          keys: AIHubE2EE.SessionKeys,
                          requestId: String?) async throws -> JSONObject {
        let ts = currentTimestampMillis()
        let nonceHeader = AIHubE2EE.base64URLEncode(AIHubE2EE.randomNonce())
        var bodyBytes: Data?
        if let plaintext {
            let nonceEncryption = AIHubE2EE.randomNonce()
            let upSealed: Data
            do {
                upSealed = try AIHubE2EE.seal(key: keys.up,
                                              nonce: nonceEncryption,
                                              plaintext: plaintext,
                                              aad: Data(AIHubE2EE.upAAD(method: method, path: signedPath).utf8))
            } catch {
                throw AIHubDirectError.invalidRequest("无法加密请求。")
            }
            bodyBytes = AIHubE2EE.upBody(sealedBase64: AIHubE2EE.base64Encode(upSealed))
        }
        let canonical = AIHubE2EE.canonicalString(method: method,
                                                  path: signedPath,
                                                  query: query,
                                                  ts: ts,
                                                  nonce: nonceHeader,
                                                  body: bodyBytes ?? Data())
        let signature = AIHubE2EE.sign(sigKey: keys.sig, canonical: canonical)
        guard let url = URL(string: normalizedBase.absoluteString + signedPath + query) else {
            throw AIHubDirectError.invalidBaseURL
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.defaultTimeout)
        request.httpMethod = method
        request.httpBody = bodyBytes
        if bodyBytes != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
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
        if let requestId {
            request.setValue(requestId, forHTTPHeaderField: "X-Dsh-Request-Id")
        }

        let (data, response) = try await Self.perform(request, session: session)
        let retryAfter = Self.retryAfterSeconds(response.value(forHTTPHeaderField: "Retry-After"))
        guard response.statusCode == 200 else {
            // 仅 401/403/503 的失败体是明文；400（send/stop 业务错误、delivery 404/502 等）是 v2 加密信封。
            // 先尝试用本次请求的 ts/nonce + keys.down 解密内层错误，失败再按明文解析。
            if let rawOuter = Self.jsonObject(data) {
                let candidate = (rawOuter["env"] as? JSONObject) ?? rawOuter
                if let inner = try? decryptEnvelope(candidate,
                                                    keys: keys,
                                                    method: method,
                                                    signedPath: signedPath,
                                                    ts: ts,
                                                    requestNonce: nonceHeader),
                   Self.isFailurePayload(inner) {
                    // 抛回 AIHubServerFailure 给 send() 统一处理：e2ee-clock-skew 可触发重新校准重试，其余经 mapFailure 映射。
                    throw Self.parseServerFailure(raw: inner,
                                                  statusCode: response.statusCode,
                                                  retryAfter: retryAfter)
                }
            }
            throw Self.parseServerFailure(data: data, statusCode: response.statusCode, retryAfter: retryAfter)
        }
        guard let outer = Self.jsonObject(data) else { throw AIHubDirectError.invalidResponse }
        if outer["z"] != nil { throw AIHubDirectError.unsupportedCompression }
        if Self.isFailurePayload(outer) {
            throw Self.parseServerFailure(raw: outer, statusCode: 200, retryAfter: retryAfter)
        }

        let envelope: JSONObject
        let outerMetadata: JSONObject?
        if let env = outer["env"] as? JSONObject {
            envelope = env
            outerMetadata = outer
        } else {
            envelope = outer
            outerMetadata = nil
        }
        let inner = try decryptEnvelope(envelope,
                                        keys: keys,
                                        method: method,
                                        signedPath: signedPath,
                                        ts: ts,
                                        requestNonce: nonceHeader)
        if Self.isFailurePayload(inner) {
            throw Self.parseServerFailure(raw: inner, statusCode: 200, retryAfter: retryAfter)
        }
        guard let outerMetadata else { return inner }
        // 列表类响应：内层密文字段优先；外层明文的 ok/revision/generatedAt（以及中转 stale）只补内层缺少的键。
        var merged = inner
        for (key, value) in outerMetadata where key != "env" {
            if merged[key] == nil { merged[key] = value }
        }
        return merged
    }

    internal func decryptEnvelope(_ envelope: JSONObject,
                                 keys: AIHubE2EE.SessionKeys,
                                 method: String,
                                 signedPath: String,
                                 ts: Int,
                                 requestNonce: String) throws -> JSONObject {
        if envelope["z"] != nil { throw AIHubDirectError.unsupportedCompression }
        guard let version = envelope["v"] as? NSNumber, version.intValue == AIHubE2EE.envelopeVersion,
              let nonceText = envelope["n"] as? String,
              let cipherText = envelope["c"] as? String else {
            throw AIHubDirectError.invalidResponse
        }
        let rawNonce: Data
        do {
            rawNonce = try AIHubE2EE.base64URLDecode(nonceText)
        } catch {
            throw AIHubDirectError.decryptionFailed
        }
        guard rawNonce.count == AIHubE2EE.nonceByteCount else { throw AIHubDirectError.decryptionFailed }
        let cipher: Data
        do {
            cipher = try AIHubE2EE.base64Decode(cipherText)
        } catch {
            throw AIHubDirectError.decryptionFailed
        }
        var combined = Data()
        combined.reserveCapacity(rawNonce.count + cipher.count)
        combined.append(rawNonce)
        combined.append(cipher)

        let aad = Data(AIHubE2EE.downAAD(method: method,
                                         path: signedPath,
                                         ts: ts,
                                         nonce: requestNonce).utf8)
        let plaintext: Data
        do {
            plaintext = try AIHubE2EE.open(key: keys.down, sealed: combined, aad: aad)
        } catch {
            throw AIHubDirectError.decryptionFailed
        }
        guard let payload = Self.jsonObject(plaintext) else { throw AIHubDirectError.invalidResponse }
        return payload
    }


}
