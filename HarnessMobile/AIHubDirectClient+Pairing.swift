import Foundation

extension AIHubDirectClient {

    // MARK: - 配对

    /// 用二维码中的一次性票据完成协议 v2 加密配对。ticket/pairKey 只存在于本次调用栈，不落盘、不打印。
    static func pair(baseURL: URL,
                     ticketBase64URL: String,
                     instanceId: String,
                     deviceName: String = "Harness Mobile",
                     session: URLSession = .shared) async throws -> AIHubPairedCredentials {
        let normalizedBase = try normalizedBaseURL(baseURL)
        let ticketText = ticketBase64URL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidTicket(ticketText) else { throw AIHubDirectError.invalidTicket }
        let instance = instanceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instance.isEmpty else { throw AIHubDirectError.invalidRequest("缺少配对实例号 instanceId。") }

        let ticket: Data
        do {
            ticket = try AIHubE2EE.base64URLDecode(ticketText)
        } catch {
            throw AIHubDirectError.invalidTicket
        }
        guard ticket.count == AIHubE2EE.keyByteCount else { throw AIHubDirectError.invalidTicket }

        let deviceKeyBytes = AIHubE2EE.randomBytes(count: AIHubE2EE.keyByteCount)
        let deviceKey = AIHubE2EE.base64URLEncode(deviceKeyBytes)
        let keyId = AIHubE2EE.hex(AIHubE2EE.randomBytes(count: 8))
        guard isValidDeviceKey(deviceKey), isValidKeyId(keyId) else { throw AIHubDirectError.invalidResponse }

        let requestPlain: JSONObject = [
            "deviceKey": deviceKey,
            "keyId": keyId,
            "device": ["name": deviceName, "platform": "ios"],
        ]
        let plainData: Data
        do {
            plainData = try JSONSerialization.data(withJSONObject: requestPlain, options: [])
        } catch {
            throw AIHubDirectError.invalidRequest("无法编码配对请求。")
        }

        let pairKey: Data
        do {
            pairKey = try AIHubE2EE.derivePairKey(ticket: ticket, instanceId: instance)
        } catch {
            throw AIHubDirectError.invalidTicket
        }
        let aad = Data(AIHubE2EE.pairAAD(instanceId: instance).utf8)
        let sealedData: Data
        do {
            sealedData = try AIHubE2EE.seal(key: pairKey,
                                            nonce: AIHubE2EE.randomNonce(),
                                            plaintext: plainData,
                                            aad: aad)
        } catch {
            throw AIHubDirectError.invalidRequest("无法加密配对请求。")
        }
        let wireBody: JSONObject = [
            "instanceId": instance,
            "sealed": AIHubE2EE.base64Encode(sealedData),
        ]
        let bodyData: Data
        do {
            bodyData = try JSONSerialization.data(withJSONObject: wireBody, options: [])
        } catch {
            throw AIHubDirectError.invalidRequest("无法编码配对请求。")
        }
        guard let url = URL(string: normalizedBase.absoluteString + apiBasePath + "pair") else {
            throw AIHubDirectError.invalidBaseURL
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: defaultTimeout)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // 经自建中转配对时按 instanceId 路由到指定电脑；直连时该头无害。
        request.setValue(instance, forHTTPHeaderField: "X-Dsh-Instance")

        let (data, response) = try await perform(request, session: session)
        let retryAfter = retryAfterSeconds(response.value(forHTTPHeaderField: "Retry-After"))
        guard response.statusCode == 200 else {
            throw mapFailure(parseServerFailure(data: data, statusCode: response.statusCode, retryAfter: retryAfter))
        }
        guard let outer = jsonObject(data) else { throw AIHubDirectError.invalidResponse }
        if isFailurePayload(outer) {
            throw mapFailure(parseServerFailure(raw: outer, statusCode: 200, retryAfter: retryAfter))
        }
        guard (outer["ok"] as? Bool) == true,
              let proto = outer["proto"] as? NSNumber, proto.intValue == AIHubE2EE.protoVersion,
              let sealedText = outer["sealed"] as? String, !sealedText.isEmpty else {
            throw AIHubDirectError.invalidResponse
        }

        let responseSealed: Data
        do {
            responseSealed = try AIHubE2EE.base64Decode(sealedText)
        } catch {
            throw AIHubDirectError.decryptionFailed
        }
        let opened: Data
        do {
            opened = try AIHubE2EE.open(key: pairKey, sealed: responseSealed, aad: aad)
        } catch {
            throw AIHubDirectError.decryptionFailed
        }
        guard let payload = jsonObject(opened) else { throw AIHubDirectError.invalidResponse }
        guard (payload["ok"] as? Bool) == true,
              let payloadProto = payload["proto"] as? NSNumber, payloadProto.intValue == AIHubE2EE.protoVersion,
              let returnedInstance = payload["instanceId"] as? String, returnedInstance == instance,
              let token = payload["token"] as? String, !token.isEmpty,
              let deviceCredential = payload["deviceCredential"] as? String, !deviceCredential.isEmpty,
              let deviceId = payload["deviceId"] as? String, !deviceId.isEmpty else {
            throw AIHubDirectError.invalidResponse
        }

        let receivedAt = nowMillis()
        let serverTime = numberValue(payload["serverTime"])
        let offset = serverTime.flatMap { value -> Double? in
            guard value.isFinite else { return nil }
            return value - receivedAt
        }
        return AIHubPairedCredentials(
            instanceId: returnedInstance,
            deviceId: deviceId,
            deviceCredential: deviceCredential,
            deviceKeyBase64URL: deviceKey,
            keyId: keyId,
            credentialExpiresAt: numberValue(payload["credentialExpiresAt"]),
            hostPlatform: payload["hostPlatform"] as? String,
            serverTime: serverTime,
            clockOffsetMs: offset,
            lanUrls: payload["lanUrls"] as? [String],
            ipv6Candidates: payload["ipv6Candidates"] as? [String],
            permissions: payload["permissions"] as? [String]
        )
    }


}
