import Foundation

/// AI Hub 直连协议 v2 的设备凭据。`deviceKeyBase64URL` 是设备主密钥，只能保存在 Keychain。
struct AIHubPairedCredentials: Codable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    let instanceId: String
    let deviceId: String
    let deviceCredential: String
    let deviceKeyBase64URL: String
    let keyId: String
    let credentialExpiresAt: Double?
    let hostPlatform: String?
    let serverTime: Double?
    /// 配对时按 serverTime 校准出的时钟偏移（毫秒）；仅本机使用，随凭据加密存 Keychain。
    let clockOffsetMs: Double?
    let lanUrls: [String]?
    let ipv6Candidates: [String]?
    /// 配对响应解封后的权限列表（如 view/files.read/input/files.write/approve）；旧凭据解码为 nil。
    let permissions: [String]?

    init(instanceId: String,
         deviceId: String,
         deviceCredential: String,
         deviceKeyBase64URL: String,
         keyId: String,
         credentialExpiresAt: Double? = nil,
         hostPlatform: String? = nil,
         serverTime: Double? = nil,
         clockOffsetMs: Double? = nil,
         lanUrls: [String]? = nil,
         ipv6Candidates: [String]? = nil,
         permissions: [String]? = nil) {
        self.instanceId = instanceId
        self.deviceId = deviceId
        self.deviceCredential = deviceCredential
        self.deviceKeyBase64URL = deviceKeyBase64URL
        self.keyId = keyId
        self.credentialExpiresAt = credentialExpiresAt
        self.hostPlatform = hostPlatform
        self.serverTime = serverTime
        self.clockOffsetMs = clockOffsetMs
        self.lanUrls = lanUrls
        self.ipv6Candidates = ipv6Candidates
        self.permissions = permissions
    }

    /// 绝不把设备密钥或设备凭据带入日志、错误消息或调试输出。
    var description: String {
        "AIHubPairedCredentials(instanceId: \(instanceId), keyId: \(keyId))"
    }

    var debugDescription: String { description }

    func save(profileID: String) throws {
        let encoded = try JSONEncoder().encode(self)
        try KeychainStore.saveAIHubCredential(encoded.base64EncodedString(), profileID: profileID)
    }

    static func load(profileID: String) -> AIHubPairedCredentials? {
        guard let raw = KeychainStore.readAIHubCredential(profileID: profileID),
              let data = Data(base64Encoded: raw) else { return nil }
        return try? JSONDecoder().decode(AIHubPairedCredentials.self, from: data)
    }

    static func delete(profileID: String) {
        KeychainStore.deleteAIHubCredential(profileID: profileID)
    }
}

enum AIHubDirectError: Error, LocalizedError, Equatable {
    case invalidBaseURL
    case invalidTicket
    case invalidRequest(String)
    case invalidCredentials
    case network(String)
    case http(statusCode: Int, code: String?, message: String?, retryAfter: Int?)
    case unauthorized(reason: String)
    case rateLimited(retryAfter: Int?)
    case invalidResponse
    case decryptionFailed
    case unsupportedCompression

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            return "AI Hub 地址无效：需要 http/https 且包含主机名。"
        case .invalidTicket:
            return "配对票据无效：需要 32 字节 base64url（43 个字符）。"
        case .invalidRequest(let message):
            return message
        case .invalidCredentials:
            return "本机保存的 AI Hub 凭据无效，请重新扫码配对。"
        case .network(let message):
            return "无法连接 AI Hub：\(message)"
        case .http(let statusCode, let code, let message, _):
            if let code {
                switch code {
                case "e2ee-clock-skew":
                    return "本机与电脑的时钟偏差过大，请校准系统时间后重试。"
                case "e2ee-replay":
                    return "请求被拒绝（疑似重复请求），请重试。"
                case "e2ee-required":
                    return "电脑要求使用加密请求（e2ee-required）。"
                case "e2ee-bad-envelope":
                    return "请求信封无效（e2ee-bad-envelope）。"
                case "e2ee-bad-signature":
                    return "请求签名无效（e2ee-bad-signature）。"
                case "e2ee-unknown-device":
                    return "电脑无法识别这台设备的密钥，请重新扫码配对。"
                case "e2ee-decrypt-failed":
                    return "电脑无法解密请求（e2ee-decrypt-failed）。"
                case "legacy-pairing-retired":
                    return "这张二维码已过期，请重新扫描电脑面板上当前的二维码。"
                case "pairing-code-retired":
                    return "六位配对码已停用，请重新扫描电脑面板上当前的二维码。"
                default:
                    break
                }
            }
            if let message {
                let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
            if let code, !code.isEmpty { return "AI Hub 请求失败（\(code)）" }
            return "AI Hub 请求失败（HTTP \(statusCode)）"
        case .unauthorized(let reason):
            switch reason {
            case "device-revoked":
                return "这台设备已被解除绑定，请重新扫码配对。"
            case "device-expired":
                return "设备授权已过期，请重新扫码配对。"
            case "unauthorized":
                return "设备凭据无效或缺失，请重新扫码配对。"
            case "credential-unknown":
                return "电脑上找不到这台设备的凭据，请重新扫码配对。"
            case "配对码错误":
                return "配对码错误，请重新扫描电脑面板上当前的二维码。"
            default:
                let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? "设备未授权，请重新扫码配对。" : "设备未授权：\(trimmed)"
            }
        case .rateLimited(let retryAfter):
            if let retryAfter, retryAfter >= 0 {
                return "尝试过于频繁，请稍后在 \(retryAfter) 秒后重试。"
            }
            return "尝试过于频繁，请稍后再试。"
        case .invalidResponse:
            return "AI Hub 返回了无法识别的响应。"
        case .decryptionFailed:
            return "AI Hub 响应解密或认证失败。"
        case .unsupportedCompression:
            return "AI Hub 返回了当前版本不支持的压缩响应。"
        }
    }
}

/// 单次 HTTP 失败的服务端信息（不进入任何日志）；时钟偏差校准与错误映射在这里统一处理。
private struct AIHubServerFailure: Error {
    let statusCode: Int
    let code: String?
    let message: String?
    let retryAfter: Int?
    let serverTime: Double?
    let required: String?
}

/// AI Hub 直连客户端（协议 v2）：一次性票据加密配对、E2EE 请求/响应信封与只读会话接口。
/// 不记录请求头、凭据、ticket、密钥或密文；v2 正常响应只接受密文信封，不提供明文回退。
final class AIHubDirectClient {
    let baseURL: URL
    let paired: AIHubPairedCredentials
    private let session: URLSession
    private var clockOffsetMs: Double

    private static let apiBasePath = "/api/mobile/v1/"
    private static let defaultTimeout: TimeInterval = 20
    private static let upperHex = Array("0123456789ABCDEF".utf8)
    /// 匿名 health 探测独立短超时会话，不复用 E2EE 请求会话，也不持久化 cookie/凭据。
    private static let probeSession: URLSession = {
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

    // MARK: - 普通 E2EE 请求

    /// 通用 v2 E2EE 请求。path 可为 `sessions` 或含 `/api/mobile/v1/` 的路径；query 须已编码且保留实际顺序。
    func send(method: String, path: String, query: String = "", jsonBody: JSONObject? = nil) async throws -> JSONObject {
        let normalizedBase = try Self.normalizedBaseURL(baseURL)
        let httpMethod = method.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !httpMethod.isEmpty else { throw AIHubDirectError.invalidRequest("HTTP 方法不能为空。") }
        let signedPath = try Self.signedPath(for: path)
        let actualQuery = try Self.normalizedQuery(query)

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
                                          keys: keys)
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
                          keys: AIHubE2EE.SessionKeys) async throws -> JSONObject {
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

    private func decryptEnvelope(_ envelope: JSONObject,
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

    // MARK: - 只读接口

    /// GET `/api/mobile/v1/sessions`：archived 只看归档；fresh 跳过缓存/投影。返回解密后的原始 JSON。
    func listSessions(archived: Bool = false, fresh: Bool = false) async throws -> JSONObject {
        var pairs: [(name: String, value: String)] = []
        if archived { pairs.append(("archived", "1")) }
        if fresh { pairs.append(("fresh", "1")) }
        return try await send(method: "GET", path: "sessions", query: Self.queryString(pairs))
    }

    /// GET `/api/mobile/v1/workspaces`：只读工作区清单（v2 E2EE）；fresh 按需跳电脑端仓库识别缓存。
    func listWorkspaces(fresh: Bool = false) async throws -> JSONObject {
        var pairs: [(name: String, value: String)] = []
        if fresh { pairs.append(("fresh", "1")) }
        return try await send(method: "GET", path: "workspaces", query: Self.queryString(pairs))
    }

    /// GET `/api/mobile/v1/connection-info`：BASE 权限 proto2 整包信封，解密后扁平字段含最新地址。
    func getConnectionInfo() async throws -> JSONObject {
        return try await send(method: "GET", path: "connection-info")
    }

    /// GET `/api/mobile/v1/session`：读取单个远程会话的只读元数据（标题/cwd/blank/lastSeq）。
    func getSession(sessionId: String) async throws -> JSONObject {
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        return try await send(method: "GET",
                              path: "session",
                              query: Self.queryString([("sessionId", trimmed)]))
    }

    /// POST `/api/mobile/v1/workspace/unarchive-session`：把归档会话恢复到活跃列表（需 files.write 权限）。
    func unarchiveSession(sessionId: String, requestId: String = UUID().uuidString) async throws -> JSONObject {
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        var body: JSONObject = ["sessionId": trimmed]
        let trimmedRequestID = requestId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRequestID.isEmpty { body["requestId"] = trimmedRequestID }
        return try await send(method: "POST", path: "workspace/unarchive-session", jsonBody: body)
    }

    /// GET `/api/mobile/v1/session/messages`：普通会话按 sessionId 读取；子代理必须同时提供 parentSessionId 与有效 mode。
    func sessionMessages(sessionId: String,
                         limit: Int = 50,
                         beforeSeq: Int? = nil,
                         afterSeq: Int? = nil,
                         thin: Bool = false,
                         parentSessionId: String? = nil,
                         mode: String? = nil) async throws -> JSONObject {
        let trimmedSessionId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionId.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        if beforeSeq != nil && afterSeq != nil {
            throw AIHubDirectError.invalidRequest("beforeSeq 与 afterSeq 不能同时使用。")
        }
        if let beforeSeq, beforeSeq < 0 {
            throw AIHubDirectError.invalidRequest("beforeSeq 不能为负数。")
        }
        if let afterSeq, afterSeq < 0 {
            throw AIHubDirectError.invalidRequest("afterSeq 不能为负数。")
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
        let effectiveLimit = min(max(limit, 1), 200)
        var pairs: [(name: String, value: String)] = [
            ("sessionId", trimmedSessionId),
            ("limit", String(effectiveLimit)),
        ]
        if let beforeSeq { pairs.append(("beforeSeq", String(beforeSeq))) }
        if let afterSeq { pairs.append(("afterSeq", String(afterSeq))) }
        // 契约规定 thin=1 只在无前后游标时生效；有游标时忽略 thin，避免把增量页裁成薄窗口。
        if thin && beforeSeq == nil && afterSeq == nil { pairs.append(("thin", "1")) }
        if let validatedParent { pairs.append(("parentSessionId", validatedParent)) }
        if let validatedMode { pairs.append(("mode", validatedMode)) }
        return try await send(method: "GET", path: "session/messages", query: Self.queryString(pairs))
    }

    // MARK: - M2a 写入（发送/停止需要 input 权限；仅完整配对档具备，readonly/approve 会得到 403）

    /// POST `/api/mobile/v1/session/send`：发送单文本消息或 `/` 命令；clientMessageId 幂等。
    func sendMessage(sessionId: String,
                     text: String,
                     mode: String? = nil,
                     clientMessageId: String = UUID().uuidString.lowercased()) async throws -> JSONObject {
        let trimmedSessionId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionId.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        let trimmedClientID = clientMessageId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientID.isEmpty, trimmedClientID.count <= 200 else {
            throw AIHubDirectError.invalidRequest("clientMessageId 无效：需要 1–200 个字符。")
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIHubDirectError.invalidRequest("消息内容不能为空。")
        }
        if let mode, mode != "queue" && mode != "steer" {
            throw AIHubDirectError.invalidRequest("mode 仅支持 queue 或 steer。")
        }
        var body: JSONObject = [
            "sessionId": trimmedSessionId,
            "content": [["type": "text", "text": text]],
            "clientMessageId": trimmedClientID,
        ]
        if let mode { body["mode"] = mode }
        return try await send(method: "POST", path: "session/send", jsonBody: body)
    }

    /// POST `/api/mobile/v1/session/stop`：停止当前会话生成。
    func stopSession(sessionId: String) async throws -> JSONObject {
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        return try await send(method: "POST", path: "session/stop", jsonBody: ["sessionId": trimmed])
    }

    /// GET `/api/mobile/v1/session/delivery`：核对宿主是否接受某条 clientMessageId。
    func getDelivery(sessionId: String, clientMessageId: String) async throws -> JSONObject {
        let trimmedSessionID = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedClientID = clientMessageId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionID.isEmpty, !trimmedClientID.isEmpty else {
            throw AIHubDirectError.invalidRequest("缺少 sessionId 或 clientMessageId。")
        }
        return try await send(method: "GET",
                              path: "session/delivery",
                              query: Self.queryString([("sessionId", trimmedSessionID),
                                                       ("clientMessageId", trimmedClientID)]))
    }

    /// 公开探活 `GET /api/mobile/v1/health`（无鉴权、无 E2EE）。
    func health() async throws -> JSONObject {
        let normalizedBase = try Self.normalizedBaseURL(baseURL)
        let path = Self.apiBasePath + "health"
        guard let url = URL(string: normalizedBase.absoluteString + path) else {
            throw AIHubDirectError.invalidBaseURL
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.defaultTimeout)
        request.httpMethod = "GET"
        let (data, response) = try await Self.perform(request, session: session)
        let retryAfter = Self.retryAfterSeconds(response.value(forHTTPHeaderField: "Retry-After"))
        guard response.statusCode == 200 else {
            throw Self.mapFailure(Self.parseServerFailure(data: data, statusCode: response.statusCode, retryAfter: retryAfter))
        }
        guard let raw = Self.jsonObject(data) else { throw AIHubDirectError.invalidResponse }
        if Self.isFailurePayload(raw) {
            throw Self.mapFailure(Self.parseServerFailure(raw: raw, statusCode: 200, retryAfter: retryAfter))
        }
        return raw
    }

    /// 对任意候选地址做公开 `/health` 延迟探测；带 instanceId 时附 X-Dsh-Instance 供自建中转路由。
    static func probeHealth(baseURL: URL,
                            instanceId: String? = nil,
                            timeout: TimeInterval = 3.5) async -> Result<Int, AIHubDirectError> {
        guard let normalized = try? normalizedBaseURL(baseURL),
              let url = URL(string: normalized.absoluteString + apiBasePath + "health") else {
            return .failure(.invalidBaseURL)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        if let instanceId = instanceId?.trimmingCharacters(in: .whitespacesAndNewlines), !instanceId.isEmpty {
            request.setValue(instanceId, forHTTPHeaderField: "X-Dsh-Instance")
        }
        let started = Date()
        do {
            let (data, response) = try await probeSession.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failure(.invalidResponse) }
            guard http.statusCode == 200 else {
                return .failure(mapFailure(parseServerFailure(data: data, statusCode: http.statusCode, retryAfter: nil)))
            }
            guard let raw = jsonObject(data), !isFailurePayload(raw) else { return .failure(.invalidResponse) }
            let elapsedMs = Int(Date().timeIntervalSince(started) * 1000.0)
            return .success(max(elapsedMs, 0))
        } catch let error as URLError {
            return .failure(.network(friendlyNetworkMessage(for: error)))
        } catch is CancellationError {
            return .failure(.network("请求已取消。"))
        } catch {
            return .failure(.network("网络请求失败：\(error.localizedDescription)"))
        }
    }

    // MARK: - URL / 编码 / 校验

    private static func normalizedBaseURL(_ url: URL) throws -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw AIHubDirectError.invalidBaseURL
        }
        components.scheme = scheme
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        components.path = path
        guard let normalized = components.url else { throw AIHubDirectError.invalidBaseURL }
        return normalized
    }

    private static func signedPath(for rawPath: String) throws -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("?"), !trimmed.contains("#") else {
            throw AIHubDirectError.invalidRequest("接口路径无效。")
        }
        let normalized: String
        if let range = trimmed.range(of: apiBasePath) {
            normalized = String(trimmed[range.lowerBound...])
        } else if trimmed.hasPrefix("api/mobile/v1/") {
            normalized = "/" + trimmed
        } else {
            var endpoint = trimmed
            while endpoint.hasPrefix("/") { endpoint.removeFirst() }
            guard !endpoint.isEmpty else { throw AIHubDirectError.invalidRequest("接口路径不能为空。") }
            normalized = apiBasePath + endpoint
        }
        guard normalized.hasPrefix(apiBasePath), normalized.count > apiBasePath.count else {
            throw AIHubDirectError.invalidRequest("接口路径无效。")
        }
        return normalized
    }

    private static func normalizedQuery(_ rawQuery: String) throws -> String {
        guard !rawQuery.isEmpty else { return "" }
        let query = rawQuery.hasPrefix("?") ? rawQuery : "?" + rawQuery
        let bytes = Array(query.utf8)
        guard !bytes.isEmpty else { return "" }
        for (index, byte) in bytes.enumerated() {
            let allowed = (byte >= 48 && byte <= 57)
                || (byte >= 65 && byte <= 90)
                || (byte >= 97 && byte <= 122)
                || byte == 45 || byte == 46 || byte == 95 || byte == 126 // - . _ ~
                || byte == 37 // %
                || byte == 33 || byte == 36 || byte == 38 || byte == 39 || byte == 40 || byte == 41 // ! $ & ' ( )
                || byte == 42 || byte == 43 || byte == 44 || byte == 59 || byte == 61 // * + , ; =
                || byte == 58 || byte == 64 || byte == 47 || byte == 63 // : @ / ?
            guard allowed else {
                throw AIHubDirectError.invalidRequest("查询串必须已按 URL 规则编码，且不能包含片段。")
            }
            if byte == 37 { // '%' 后必须紧跟两位十六进制
                guard index + 2 < bytes.count,
                      isHexDigit(bytes[index + 1]), isHexDigit(bytes[index + 2]) else {
                    throw AIHubDirectError.invalidRequest("查询串包含无效的百分号编码。")
                }
            }
        }
        return query
    }

    private static func isHexDigit(_ byte: UInt8) -> Bool {
        (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 70) || (byte >= 97 && byte <= 102)
    }

    private static func percentEncodeQueryValue(_ value: String) -> String {
        var encoded: [UInt8] = []
        let bytes = Array(value.utf8)
        encoded.reserveCapacity(bytes.count)
        for byte in bytes {
            let unreserved = (byte >= 48 && byte <= 57)
                || (byte >= 65 && byte <= 90)
                || (byte >= 97 && byte <= 122)
                || byte == 45 || byte == 46 || byte == 95 || byte == 126
            if unreserved {
                encoded.append(byte)
            } else {
                encoded.append(37)
                encoded.append(upperHex[Int(byte >> 4)])
                encoded.append(upperHex[Int(byte & 0x0f)])
            }
        }
        return String(decoding: encoded, as: UTF8.self)
    }

    private static func queryString(_ pairs: [(name: String, value: String)]) -> String {
        guard !pairs.isEmpty else { return "" }
        return "?" + pairs.map { pair in
            "\(percentEncodeQueryValue(pair.name))=\(percentEncodeQueryValue(pair.value))"
        }.joined(separator: "&")
    }

    private static func isValidTicket(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 43 else { return false }
        return bytes.allSatisfy { isBase64URLByte($0) }
    }

    private static func isValidDeviceKey(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 43 else { return false }
        return bytes.allSatisfy { isBase64URLByte($0) }
    }

    private static func isBase64URLByte(_ byte: UInt8) -> Bool {
        (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
            || byte == 45 || byte == 95
    }

    private static func isValidKeyId(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 16 else { return false }
        return bytes.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    // MARK: - 时间 / HTTP / JSON

    private static func nowMillis() -> Double {
        Date().timeIntervalSince1970 * 1000.0
    }

    private func currentTimestampMillis() -> Int {
        let adjusted = Self.nowMillis() + clockOffsetMs
        if adjusted.isFinite, adjusted >= 0, adjusted <= Double(Int.max / 2) {
            return Int(adjusted.rounded())
        }
        return Int(Self.nowMillis().rounded())
    }

    private static func perform(_ request: URLRequest, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw AIHubDirectError.invalidResponse }
            return (data, http)
        } catch let error as AIHubDirectError {
            throw error
        } catch let error as URLError {
            throw AIHubDirectError.network(friendlyNetworkMessage(for: error))
        } catch is CancellationError {
            throw AIHubDirectError.network("请求已取消。")
        } catch {
            throw AIHubDirectError.network("网络请求失败：\(error.localizedDescription)")
        }
    }

    /// 将常见 URLError 转成面向直连场景的中文可操作提示；不把系统「无互联网」笼统文案直接当结论。
    private static func friendlyNetworkMessage(for error: URLError) -> String {
        switch error.code {
        case .notConnectedToInternet:
            return "手机无法访问本地网络。请确认 iPhone「设置 → 隐私与安全性 → 本地网络」中 LiveContainer（若用 LiveContainer 安装，不是 Harness Mobile）或 Harness Mobile 的权限已开启；同时确认手机与电脑在同一 Wi‑Fi、未设置 HTTP 代理后重试。"
        case .timedOut, .cannotConnectToHost:
            return "连接电脑超时或被拒绝。请确认电脑上的 AI Hub 正在运行、地址与端口正确、防火墙已放行，且手机与电脑在同一局域网或 VPN 后重试。"
        case .cannotFindHost, .dnsLookupFailed:
            return "找不到电脑主机名。请检查直连地址或域名是否正确、手机与电脑是否在同一局域网或 VPN，以及 DNS 是否可用后重试。"
        case .appTransportSecurityRequiresSecureConnection:
            return "系统传输安全（ATS）要求 HTTPS，当前 HTTP 直连被拦截。请改用受支持的 HTTPS 直连地址，或检查应用网络配置后重试。"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot,
             .clientCertificateRejected, .clientCertificateRequired:
            return "HTTPS 握手或证书校验失败。请确认电脑证书有效、手机系统时间正确，并使用该证书覆盖的直连地址后重试。"
        case .networkConnectionLost:
            return "与电脑的连接中断。请确认电脑仍在线、AI Hub 未重启，且 Wi‑Fi 或 VPN 稳定后重试。"
        case .badURL, .unsupportedURL:
            return "AI Hub 直连地址无法使用，请检查地址格式、主机与端口。"
        case .dataNotAllowed, .internationalRoamingOff:
            return "系统当前不允许此网络访问。请检查蜂窝数据、本地网络权限与 HTTP 代理设置后重试。"
        case .callIsActive:
            return "当前通话占用网络，请稍后重试。"
        case .cancelled:
            return "请求已取消。"
        default:
            return "网络请求失败：\(error.localizedDescription)"
        }
    }

    private static func jsonObject(_ data: Data) -> JSONObject? {
        (try? JSONSerialization.jsonObject(with: data, options: [])) as? JSONObject
    }

    private static func numberValue(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }

    private static func isFailurePayload(_ raw: JSONObject) -> Bool {
        (raw["ok"] as? Bool) == false
    }

    private static func retryAfterSeconds(_ header: String?) -> Int? {
        guard let header else { return nil }
        return Int(header.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func parseServerFailure(data: Data, statusCode: Int, retryAfter: Int?) -> AIHubServerFailure {
        parseServerFailure(raw: jsonObject(data), statusCode: statusCode, retryAfter: retryAfter)
    }

    private static func parseServerFailure(raw: JSONObject?, statusCode: Int, retryAfter: Int?) -> AIHubServerFailure {
        var code: String?
        var message: String?
        var serverTime: Double?
        var required: String?
        if let raw {
            if let nested = raw["error"] as? JSONObject {
                code = nested["code"] as? String
                message = nested["message"] as? String
                serverTime = numberValue(nested["serverTime"])
                required = nested["required"] as? String
            } else if let text = raw["error"] as? String {
                message = text
            }
            if code == nil { code = raw["code"] as? String }
            if message == nil { message = raw["message"] as? String }
            if serverTime == nil { serverTime = numberValue(raw["serverTime"]) }
        }
        return AIHubServerFailure(statusCode: statusCode,
                                  code: code,
                                  message: message,
                                  retryAfter: retryAfter,
                                  serverTime: serverTime,
                                  required: required)
    }

    private static func mapFailure(_ failure: AIHubServerFailure) -> AIHubDirectError {
        if failure.statusCode == 429 {
            return .rateLimited(retryAfter: failure.retryAfter)
        }
        if failure.statusCode == 401 {
            let reason = failure.code ?? failure.message ?? "unauthorized"
            return .unauthorized(reason: reason)
        }
        if failure.statusCode == 403 {
            let code = failure.code ?? "forbidden"
            let base = (failure.message?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? failure.message!
                : "电脑端拒绝了该操作（403）。请检查这台手机的配对权限。"
            let suffix = failure.required.map { "（本设备缺少权限：\($0)，请在电脑端插件把本设备调到「完整」档或重新配对）" } ?? ""
            return .http(statusCode: 403, code: code, message: base + suffix, retryAfter: failure.retryAfter)
        }
        return .http(statusCode: failure.statusCode,
                     code: failure.code,
                     message: failure.message,
                     retryAfter: failure.retryAfter)
    }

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
