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

/// 服务端 `workspace/session-active` 的活动明细（`details.activity[]`）；只保留可展示的 kind/items。
struct AIHubSessionActivityItem: Equatable {
    let id: String
    let label: String?
}

struct AIHubSessionActivity: Equatable {
    let kind: String
    let items: [AIHubSessionActivityItem]

    /// 给 UI/错误文案用的简短中文摘要（不推断未知 family，原样显示 protocol kind）。
    var summaryText: String {
        let count = items.isEmpty ? 1 : items.count
        switch kind {
        case "turn": return "\(count) 个运行中的回合"
        case "subagent": return "\(count) 个子代理"
        case "job": return "\(count) 个后台任务"
        case "schedule": return "\(count) 个定时任务"
        default: return "\(count) 个 \(kind) 活动"
        }
    }
}

/// 远端消息里的图片块：内联字节（`data`）或分片上传完成后的 `uploadId`（由插件在 session/send 时换回内联）。
struct AIHubOutboundImage: Equatable {
    enum Source: Equatable {
        case inline(Data)
        case uploaded(uploadId: String)
    }

    let mediaType: String
    let name: String?
    let source: Source
}

/// 插件 `POST /api/mobile/v1/session/attachment` 返回的真实历史图片字节。
struct AIHubSessionAttachment: Equatable {
    let mediaType: String
    let name: String?
    let data: Data
}

/// 上传到电脑端本会话收件箱的文件（非图片附件）：路径由宿主落盘返回，供消息正文写成 @提及。
struct AIHubUploadedFile: Equatable {
    let uploadId: String
    let path: String
    let name: String
    let bytes: Int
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
    /// 403 明文 `permission-denied`：设备已登录但缺少该操作所需权限（不等于凭据失效）。
    case permissionDenied(required: String?, granted: [String]?, message: String?)
    /// 403 明文 `outside-allowed`：路径不在电脑允许区内。
    case outsideAllowed(message: String?)
    /// 400 `workspace/session-active`：会话仍有运行中活动；`activity`/`sessionId` 来自 `error.details`。
    case sessionActive(message: String?, sessionId: String?, activity: [AIHubSessionActivity])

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
                case "directory-picker/unreadable":
                    return "无法读取该目录，可能不存在或没有访问权限。"
                case "directory-picker/exists":
                    return "同名文件夹已存在，请换一个名称。"
                case "directory-picker/create-failed":
                    return "无法创建文件夹，请检查名称或目录权限后重试。"
                case "directory-picker/unavailable":
                    return "当前电脑端宿主不支持目录浏览。"
                case "workspace/invalid-path":
                    return "目录路径无效或不在允许范围内，请重新选择远程目录。"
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
        case .permissionDenied(let required, _, _):
            let need = required?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let need, !need.isEmpty {
                return "当前配对权限不足（需要 \(need) 权限）。请在电脑端插件把本设备调到「完整」档或重新配对。"
            }
            return "当前配对权限不足，无法执行该操作。请在电脑端插件把本设备调到「完整」档或重新配对。"
        case .outsideAllowed(let message):
            if let message {
                let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return "路径受限：\(trimmed)" }
            }
            return "该路径不在电脑允许访问的目录范围内。"
        case .sessionActive(let message, _, let activity):
            let summary = activity.map(\.summaryText).joined(separator: "、")
            if !summary.isEmpty {
                return "这个会话仍有任务在运行（\(summary)），请先停止运行中的任务后再归档。"
            }
            if let message {
                let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return "这个会话仍有任务在运行：\(trimmed)" }
            }
            return "这个会话仍有任务在运行，请先停止运行中的任务后再归档。"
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

    // MARK: - 只读分类访问（供 RemoteConnectionState/UI 判定，不依赖字符串猜测）

    var httpStatusCode: Int? {
        switch self {
        case .http(let statusCode, _, _, _): return statusCode
        case .permissionDenied, .outsideAllowed: return 403
        case .sessionActive: return 400
        default: return nil
        }
    }

    var failureCode: String? {
        switch self {
        case .http(_, let code, _, _): return code
        case .permissionDenied: return "permission-denied"
        case .outsideAllowed: return "outside-allowed"
        case .sessionActive: return "workspace/session-active"
        case .unauthorized(let reason): return reason
        default: return nil
        }
    }

    var requiredPermission: String? {
        if case .permissionDenied(let required, _, _) = self { return required }
        return nil
    }

    var grantedPermissions: [String]? {
        if case .permissionDenied(_, let granted, _) = self { return granted }
        return nil
    }

    var sessionActivity: [AIHubSessionActivity] {
        if case .sessionActive(_, _, let activity) = self { return activity }
        return []
    }

    var activitySessionID: String? {
        if case .sessionActive(_, let sessionId, _) = self { return sessionId }
        return nil
    }

    var isPermissionDenied: Bool {
        if case .permissionDenied = self { return true }
        return false
    }

    var isOutsideAllowed: Bool {
        if case .outsideAllowed = self { return true }
        return false
    }

    var isSessionActive: Bool {
        if case .sessionActive = self { return true }
        return false
    }

    /// 401 类 / 本机凭据不可用：远程状态应转为 needsRepair、请用户重新配对。
    var requiresRepair: Bool {
        switch self {
        case .unauthorized, .invalidCredentials, .invalidBaseURL:
            return true
        default:
            return false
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
    let granted: [String]?
    let activity: [AIHubSessionActivity]
    let activitySessionId: String?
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

    /// GET `/api/mobile/v1/session/stats`：只读会话统计投影（sessionStats / tokenUsage / contextPressure / contextBreakdown / agentTeam）。
    /// `projections.agentTeam.enabled` 是当前会话「智能体团队协作」开关值（读走投影，写走 `setTeamMode`）。
    /// 响应 `{ok:true, projections:{...}}`，仅返回 projections；失败抛错，由调用方保留旧值/空态。
    func sessionStats(sessionId: String) async throws -> JSONObject {
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        let reply = try await send(method: "GET",
                                   path: "session/stats",
                                   query: Self.queryString([("sessionId", trimmed)]))
        guard (reply["ok"] as? Bool) == true,
              let projections = reply["projections"] as? JSONObject else {
            throw AIHubDirectError.invalidResponse
        }
        return projections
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

    // MARK: - 远程写接口（均走现有 v2 E2EE `send`；成功返回原始 JSONObject）

    /// POST `/api/mobile/v1/session/rename`（input）`{sessionId,title}`；支持 requestId 幂等。
    func renameSession(sessionId: String, title: String, requestId: String = UUID().uuidString) async throws -> JSONObject {
        let trimmedSessionID = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionID.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { throw AIHubDirectError.invalidRequest("会话标题不能为空。") }
        return try await send(method: "POST",
                              path: "session/rename",
                              jsonBody: ["sessionId": trimmedSessionID, "title": trimmedTitle],
                              requestId: requestId)
    }

    /// POST `/api/mobile/v1/session/fork`（dispatch）`{sessionId}`；非幂等写，重试必须复用同一 requestId（插件按 requestId 幂等）。
    /// 不传 increaseTitle/atSeq；子会话 id 在成功响应的 `sessionId` 字段。
    func forkSession(sessionId: String, requestId: String = UUID().uuidString) async throws -> JSONObject {
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        return try await send(method: "POST",
                              path: "session/fork",
                              jsonBody: ["sessionId": trimmed],
                              requestId: requestId)
    }

    /// POST `/api/mobile/v1/session/new`（dispatch）`{workspaceId}`；只传 workspaceId（不传 isolate/cwd/agentPreset）。
    /// 非幂等写，支持 `X-Dsh-Request-Id` 幂等（成功缓存 5 分钟）；成功响应 `{ok,sessionId,cwd?,...}`。
    func newSession(workspaceId: String, requestId: String = UUID().uuidString) async throws -> JSONObject {
        let trimmedWorkspaceID = workspaceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWorkspaceID.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 workspaceId。") }
        return try await send(method: "POST",
                              path: "session/new",
                              jsonBody: ["workspaceId": trimmedWorkspaceID],
                              requestId: requestId)
    }

    /// GET `/api/mobile/v1/session/models?sessionId=…[&fresh=1]`（view）。
    /// 返回 `{ok,current,defaultModel?,routable?,routableProviders?,groups,options?,failures?,revision?,meta}` 原始 JSON。
    func sessionModels(sessionId: String, fresh: Bool = false) async throws -> JSONObject {
        let trimmedSessionID = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionID.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        var pairs: [(name: String, value: String)] = [("sessionId", trimmedSessionID)]
        if fresh { pairs.append(("fresh", "1")) }
        return try await send(method: "GET",
                              path: "session/models",
                              query: Self.queryString(pairs))
    }

    /// POST `/api/mobile/v1/session/select-model`（input）`{sessionId,provider,model,reasoningEffort?}`。
    /// `reasoningEffort` 仅在去空白后非空时携带；只改当前会话模型，不改电脑默认。
    func selectModel(sessionId: String,
                     provider: String,
                     model: String,
                     reasoningEffort: String? = nil) async throws -> JSONObject {
        let trimmedSessionID = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionID.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        let trimmedProvider = provider.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedProvider.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 provider。") }
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 model。") }
        var body: JSONObject = [
            "sessionId": trimmedSessionID,
            "provider": trimmedProvider,
            "model": trimmedModel,
        ]
        if let reasoningEffort {
            let trimmedEffort = reasoningEffort.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedEffort.isEmpty { body["reasoningEffort"] = trimmedEffort }
        }
        return try await send(method: "POST",
                              path: "session/select-model",
                              jsonBody: body)
    }

    /// POST `/api/mobile/v1/session/team-mode`（input）`{sessionId,enabled}`：写当前会话「智能体团队协作」开关。
    /// 成功响应 `{ok:true,enabled,...}`；只有根会话能改（子会话 400 `TEAM_LEAD_REQUIRED`），
    /// 宿主未装团队插件时 400 `host-unavailable`。错误沿用现有 AIHubDirectError 映射；无幂等头。
    func setTeamMode(sessionId: String, enabled: Bool) async throws -> JSONObject {
        let trimmedSessionID = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionID.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        return try await send(method: "POST",
                              path: "session/team-mode",
                              jsonBody: ["sessionId": trimmedSessionID, "enabled": enabled])
    }

    /// POST `/api/mobile/v1/workspace/pin-session`（files.write）`{sessionId}`；响应含完整 `pinnedSessionIds`。
    func pinSession(sessionId: String, requestId: String = UUID().uuidString) async throws -> JSONObject {
        try await sessionFlagWrite(path: "workspace/pin-session", sessionId: sessionId, requestId: requestId)
    }

    /// POST `/api/mobile/v1/workspace/unpin-session`（files.write）`{sessionId}`；响应含完整 `pinnedSessionIds`。
    func unpinSession(sessionId: String, requestId: String = UUID().uuidString) async throws -> JSONObject {
        try await sessionFlagWrite(path: "workspace/unpin-session", sessionId: sessionId, requestId: requestId)
    }

    private func sessionFlagWrite(path: String, sessionId: String, requestId: String) async throws -> JSONObject {
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        return try await send(method: "POST",
                              path: path,
                              jsonBody: ["sessionId": trimmed],
                              requestId: requestId)
    }

    /// POST `/api/mobile/v1/workspace/archive-session`（files.write）`{sessionId,stopActivity?}`。
    /// 仅 `stopActivity == true` 时携带该字段；运行中未带会以 `workspace/session-active` 拒绝。
    func archiveSession(sessionId: String, stopActivity: Bool = false, requestId: String = UUID().uuidString) async throws -> JSONObject {
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        var body: JSONObject = ["sessionId": trimmed]
        if stopActivity { body["stopActivity"] = true }
        return try await send(method: "POST",
                              path: "workspace/archive-session",
                              jsonBody: body,
                              requestId: requestId)
    }

    /// POST `/api/mobile/v1/workspace/rename`（files.write）`{workspaceId,title}`；插件无幂等，返回 `workspace`。
    func renameWorkspace(workspaceId: String, title: String) async throws -> JSONObject {
        let trimmedWorkspaceID = workspaceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWorkspaceID.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 workspaceId。") }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { throw AIHubDirectError.invalidRequest("工作区名称不能为空。") }
        return try await send(method: "POST",
                              path: "workspace/rename",
                              jsonBody: ["workspaceId": trimmedWorkspaceID, "title": trimmedTitle])
    }

    /// POST `/api/mobile/v1/workspace/delete`（files.write）`{workspaceId}`；删除登记，保留目录与会话/归档集合。
    func deleteWorkspace(workspaceId: String) async throws -> JSONObject {
        let trimmedWorkspaceID = workspaceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWorkspaceID.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 workspaceId。") }
        return try await send(method: "POST",
                              path: "workspace/delete",
                              jsonBody: ["workspaceId": trimmedWorkspaceID])
    }

    /// POST `/api/mobile/v1/workspace/add-directory`（files.write）`{workspaceId,path}`；path 必须为绝对路径。
    /// 有效结果以响应的 `directories` 为准（`workspace` 字段可能为空），写后应 `fresh=1` 重读。
    func addWorkspaceDirectory(workspaceId: String, path: String) async throws -> JSONObject {
        let trimmedWorkspaceID = workspaceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWorkspaceID.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 workspaceId。") }
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIHubDirectError.invalidRequest("缺少目录 path。")
        }
        guard Self.isAbsoluteRemotePath(path) else {
            throw AIHubDirectError.invalidRequest("目录 path 必须是绝对路径。")
        }
        return try await send(method: "POST",
                              path: "workspace/add-directory",
                              jsonBody: ["workspaceId": trimmedWorkspaceID, "path": path])
    }

    /// 远端绝对路径：POSIX `/...`、UNC/Windows `\\...` 或盘符 `C:\...` / `C:/...`。
    private static func isAbsoluteRemotePath(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        if path.hasPrefix("/") || path.hasPrefix("\\") { return true }
        let scalars = Array(path.unicodeScalars)
        guard scalars.count >= 3 else { return false }
        let first = scalars[0].value
        let isDriveLetter = (first >= 65 && first <= 90) || (first >= 97 && first <= 122)
        return isDriveLetter && scalars[1].value == 58 && (scalars[2].value == 47 || scalars[2].value == 92)
    }

    // MARK: - 目录浏览与新建工作区（复用现有 send；响应保留原始 JSONObject）

    /// GET `/api/mobile/v1/directory/roots`（files.read）→ `{ok:true, roots:[{name,path,hidden}]}`。
    func directoryRoots() async throws -> JSONObject {
        return try await send(method: "GET", path: "directory/roots")
    }

    /// GET `/api/mobile/v1/directory/list?path=…`（files.read）→ `{ok:true, listing:{path,home,crumbs,entries,truncated}}`。
    /// `path` 为 nil 或仅空白时不传 query（电脑端默认列主目录）；非空时原样编码，保留目录名里的空格。
    func listDirectory(path: String? = nil) async throws -> JSONObject {
        var query = ""
        if let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            query = Self.queryString([("path", path)])
        }
        return try await send(method: "GET", path: "directory/list", query: query)
    }

    /// POST `/api/mobile/v1/directory/create`（files.write）`{path,name}` → `{ok:true,path}`。
    /// `name` 必须是单个非空路径段（不含 `/` 或 `\`）；`path` 非空。
    func createDirectory(path: String, name: String) async throws -> JSONObject {
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIHubDirectError.invalidRequest("缺少目录 path。")
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIHubDirectError.invalidRequest("文件夹名称不能为空。")
        }
        guard !name.contains("/"), !name.contains("\\") else {
            throw AIHubDirectError.invalidRequest("文件夹名称不能包含路径分隔符。")
        }
        return try await send(method: "POST",
                              path: "directory/create",
                              jsonBody: ["path": path, "name": name])
    }

    /// POST `/api/mobile/v1/workspace/create`（files.write）`{path}` → `{ok:true,workspace:{workspaceId,title,path,...},created}`。
    /// 把远程已存在目录采纳为工作区（重复路径返回现有项，`created` 可能为 false）；path 必须为绝对路径。
    func createWorkspace(path: String) async throws -> JSONObject {
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              Self.isAbsoluteRemotePath(path) else {
            throw AIHubDirectError.invalidRequest("目录 path 必须是绝对路径。")
        }
        return try await send(method: "POST",
                              path: "workspace/create",
                              jsonBody: ["path": path])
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

    /// GET `/api/mobile/v1/session/turn-outline`：只读轮次大纲（旧宿主无投影时返回 available:false 属正常）。
    /// cursor 是 turn 号（不是 seq）；q 由服务端对 prompt/response 预览做不区分大小写子串匹配，纯数字精确匹配 wire turn。
    func sessionTurnOutline(sessionId: String,
                            limit: Int = 200,
                            cursor: Int? = nil,
                            q: String? = nil) async throws -> JSONObject {
        let trimmedSessionId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionId.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        if let cursor, cursor < 0 {
            throw AIHubDirectError.invalidRequest("cursor 不能为负数。")
        }
        let effectiveLimit = min(max(limit, 1), 200)
        var pairs: [(name: String, value: String)] = [
            ("sessionId", trimmedSessionId),
            ("limit", String(effectiveLimit)),
        ]
        if let cursor { pairs.append(("cursor", String(cursor))) }
        if let q {
            let trimmedQuery = q.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedQuery.isEmpty { pairs.append(("q", trimmedQuery)) }
        }
        return try await send(method: "GET", path: "session/turn-outline", query: Self.queryString(pairs))
    }

    /// GET `/api/mobile/v1/session/turn-steps`：一轮步骤清单向前翻页（不透明 cursor 由页面从当前最老一步身份构造）。
    /// 插件要求正整数 turn（0 号轮直接 400）；limit 1...200，默认 24。
    func sessionTurnSteps(sessionId: String,
                          turn: Int,
                          cursor: String? = nil,
                          limit: Int = 24) async throws -> JSONObject {
        let trimmedSessionId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionId.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        guard turn >= 1 else { throw AIHubDirectError.invalidRequest("turn 必须是正整数（从 1 开始）。") }
        guard limit >= 1, limit <= 200 else { throw AIHubDirectError.invalidRequest("limit 必须是 1...200 的整数。") }
        var pairs: [(name: String, value: String)] = [
            ("sessionId", trimmedSessionId),
            ("turn", String(turn)),
            ("limit", String(limit)),
        ]
        if let cursor, !cursor.isEmpty { pairs.append(("cursor", cursor)) }
        return try await send(method: "GET", path: "session/turn-steps", query: Self.queryString(pairs))
    }

    /// GET `/api/mobile/v1/session/step`：一步详情（think 需要 index，已落盘还带 seq；tool 需要 callId + seq/resultSeq 之一）。
    func sessionStep(sessionId: String,
                     kind: String,
                     callId: String? = nil,
                     index: Int? = nil,
                     seq: Int? = nil,
                     resultSeq: Int? = nil) async throws -> JSONObject {
        let trimmedSessionId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionId.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        let normalizedKind = kind == "think" ? "think" : "tool"
        var pairs: [(name: String, value: String)] = [
            ("sessionId", trimmedSessionId),
            ("kind", normalizedKind),
        ]
        if normalizedKind == "think" {
            guard let index else { throw AIHubDirectError.invalidRequest("思考步骤缺少 index，无法加载详情。") }
            pairs.append(("index", String(index)))
            if let seq { pairs.append(("seq", String(seq))) }
        } else {
            guard let callId, !callId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AIHubDirectError.invalidRequest("工具步骤缺少 callId，无法加载详情。")
            }
            pairs.append(("callId", callId))
            if let seq { pairs.append(("seq", String(seq))) }
            if let resultSeq { pairs.append(("resultSeq", String(resultSeq))) }
        }
        return try await send(method: "GET", path: "session/step", query: Self.queryString(pairs))
    }

    /// POST `/api/mobile/v1/session/attachment`：按 attachmentId 读取远程历史图片真实字节（v2 E2EE JSON）。
    /// 只传 sessionId + attachmentId；不记录/打印图片字节或 base64。
    func fetchSessionAttachment(sessionId: String, attachmentId: String) async throws -> AIHubSessionAttachment {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        let aid = attachmentId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !aid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 attachmentId。") }
        let reply = try await send(method: "POST",
                                   path: "session/attachment",
                                   jsonBody: ["sessionId": sid, "attachmentId": aid])
        guard (reply["ok"] as? Bool) != false,
              let encoded = reply["data"] as? String,
              let data = Data(base64Encoded: encoded, options: [.ignoreUnknownCharacters]),
              !data.isEmpty else {
            throw AIHubDirectError.invalidResponse
        }
        let rawType = (reply["mediaType"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return AIHubSessionAttachment(mediaType: rawType.isEmpty ? "image/jpeg" : rawType,
                                      name: reply["name"] as? String,
                                      data: data)
    }

    // MARK: - M2a 写入（发送/停止需要 input 权限；仅完整配对档具备，readonly/approve 会得到 403）

    // MARK: - 远程图片上传（仅 v2 JSON 分片，不协商 caps.wire=bin；权限与请求上限由插件处理）

    /// POST `/api/mobile/v1/upload/begin` → `upload/chunk` → `upload/finish`（v2 JSON 分支，不传 caps/destPath）。
    /// 成功后返回 uploadId，可交给 `AIHubOutboundImage.Source.uploaded(uploadId:)` 随 `session/send` 发送。
    /// 任一步失败/取消都会尽力 `upload/abort`（取消时先发 abort 再抛 CancellationError），再抛原错误。
    /// 不记录/打印图片字节、base64 或上传内容；错误沿用现有 AIHubDirectError 映射。
    func uploadImage(sessionId: String, data: Data, mediaType: String, name: String) async throws -> String {
        let trimmedSessionId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionId.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        guard !data.isEmpty else { throw AIHubDirectError.invalidRequest("图片数据不能为空。") }
        let safeName = Self.safeUploadName(name)
        let result = try await performUpload(sessionId: trimmedSessionId, data: data, name: safeName)
        return result.uploadId
    }

    /// 上传任意文件到电脑端本会话收件箱（v2 JSON 分片，不传 caps/destPath）；finish 返回宿主绝对路径，
    /// 调用方按插件约定在消息正文中写成 `@路径`（含空格用 `@"路径"`）供宿主解析。
    /// 失败/取消同样尽力 abort，不记录文件字节或内容。
    func uploadInboxFile(sessionId: String, data: Data, name: String) async throws -> AIHubUploadedFile {
        let trimmedSessionId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionId.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        guard !data.isEmpty else { throw AIHubDirectError.invalidRequest("附件数据不能为空。") }
        let safeName = Self.safeUploadName(name, fallback: "file")
        let result = try await performUpload(sessionId: trimmedSessionId, data: data, name: safeName)
        guard let rawPath = result.finish["path"] as? String else {
            throw AIHubDirectError.invalidResponse
        }
        let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { throw AIHubDirectError.invalidResponse }
        let rawName = (result.finish["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let bytes = (result.finish["bytes"] as? NSNumber)?.intValue ?? data.count
        return AIHubUploadedFile(uploadId: result.uploadId,
                                 path: path,
                                 name: rawName.isEmpty ? safeName : rawName,
                                 bytes: bytes)
    }

    /// 共享 v2 JSON 分片上传：begin → chunk → finish；失败/取消尽力 abort。
    private func performUpload(sessionId: String, data: Data, name: String) async throws -> (uploadId: String, finish: JSONObject) {
        try Task.checkCancellation()
        let beginReply = try await send(method: "POST",
                                        path: "upload/begin",
                                        jsonBody: ["name": name, "sessionId": sessionId])
        guard (beginReply["ok"] as? Bool) == true,
              let rawUploadID = beginReply["uploadId"] as? String else {
            throw AIHubDirectError.invalidResponse
        }
        let uploadId = rawUploadID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !uploadId.isEmpty else { throw AIHubDirectError.invalidResponse }
        let chunkSize = Self.uploadChunkSize(from: beginReply["chunkSize"])

        do {
            var offset = 0
            var index = 0
            while offset < data.count {
                try Task.checkCancellation()
                let end = min(offset + chunkSize, data.count)
                let slice = data.subdata(in: offset..<end)
                let reply = try await send(method: "POST",
                                           path: "upload/chunk",
                                           jsonBody: [
                                               "uploadId": uploadId,
                                               "index": index,
                                               "data": slice.base64EncodedString(),
                                           ])
                try Task.checkCancellation()
                // 插件 v2 成功回 `{ok:true, received, receivedBytes}`；只要没有明确 ok:false 即视为该片已收。
                if (reply["ok"] as? Bool) == false { throw AIHubDirectError.invalidResponse }
                offset = end
                index += 1
            }

            try Task.checkCancellation()
            let finishReply = try await send(method: "POST",
                                             path: "upload/finish",
                                             jsonBody: ["uploadId": uploadId])
            guard (finishReply["ok"] as? Bool) == true else { throw AIHubDirectError.invalidResponse }
            return (uploadId, finishReply)
        } catch {
            await abortUpload(uploadId: uploadId)
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    /// 尽力回收未完成的上传；abort 自身的任何失败都忽略。
    /// 用非结构化 Task 脱离调用方的取消状态：已取消的 Task 里直接 await URLSession 会被立即取消，abort 就发不出去。
    private func abortUpload(uploadId: String) async {
        let client = self
        let task = Task {
            _ = try? await client.send(method: "POST",
                                       path: "upload/abort",
                                       jsonBody: ["uploadId": uploadId])
        }
        await task.value
    }

    /// 上传文件名清洗（与插件 sanitizeName 同口径）：只取最后一段、替换文件系统保留/控制字符、压缩空白、
    /// 去前导点、限长 120 字符并尽量保留扩展名；清洗后为空则用 fallback。
    private static func safeUploadName(_ raw: String, fallback: String = "image.jpg") -> String {
        let slashed = raw.replacingOccurrences(of: "\\", with: "/")
        let base = slashed.split(separator: "/", omittingEmptySubsequences: false).last.map { String($0) } ?? ""
        var replaced = ""
        replaced.reserveCapacity(base.count)
        for ch in base {
            let hasControlScalar = ch.unicodeScalars.contains { scalar in
                scalar.value < 0x20 || scalar.value == 0x7f
            }
            let isReserved = ch == "/" || ch == "\\" || ch == ":" || ch == "*"
                || ch == "?" || ch == "\"" || ch == "<" || ch == ">" || ch == "|"
            replaced.append((hasControlScalar || isReserved) ? "_" : ch)
        }
        var cleaned = replaced
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return fallback }
        guard cleaned.count > 120 else { return cleaned }

        var ext = ""
        if let dot = cleaned.lastIndex(of: "."), dot > cleaned.startIndex {
            ext = String(cleaned[dot...].prefix(16))
        }
        let stem = cleaned.prefix(max(0, 120 - ext.count))
        return String(stem) + ext
    }

    /// 读取 upload/begin 的 chunkSize（NSNumber/Int/Double 均可，取整）；非有限、非正或缺失回退 256 KiB，上限夹到 2 MiB。
    private static func uploadChunkSize(from raw: Any?) -> Int {
        let fallback = 256 * 1024
        let maximum = 2 * 1024 * 1024
        let numeric: Double?
        if let number = raw as? NSNumber {
            numeric = number.doubleValue
        } else if let value = raw as? Int {
            numeric = Double(value)
        } else if let value = raw as? Double {
            numeric = value
        } else {
            numeric = nil
        }
        guard let numeric, numeric.isFinite, numeric >= 1 else { return fallback }
        let integral = numeric.rounded(.down)
        guard integral >= 1 else { return fallback }
        return Int(min(integral, Double(maximum)))
    }

    /// POST `/api/mobile/v1/session/send`：发送文本、图片（内联 data 或分片上传后的 uploadId）或纯图片消息；
    /// clientMessageId 幂等。`images` 放在参数末尾并带默认值，旧的 `sendMessage(sessionId:text:mode:clientMessageId:)` 调用保持兼容。
    func sendMessage(sessionId: String,
                     text: String,
                     mode: String? = nil,
                     clientMessageId: String = UUID().uuidString.lowercased(),
                     images: [AIHubOutboundImage] = []) async throws -> JSONObject {
        let trimmedSessionId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionId.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        let trimmedClientID = clientMessageId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientID.isEmpty, trimmedClientID.count <= 200 else {
            throw AIHubDirectError.invalidRequest("clientMessageId 无效：需要 1–200 个字符。")
        }
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 允许纯图片：text 去空白为空但 images 非空；两者都空才拒绝。
        guard !trimmedText.isEmpty || !images.isEmpty else {
            throw AIHubDirectError.invalidRequest("消息内容不能为空。")
        }
        if let mode, mode != "queue" && mode != "steer" {
            throw AIHubDirectError.invalidRequest("mode 仅支持 queue 或 steer。")
        }
        var content: [JSONObject] = []
        if !trimmedText.isEmpty {
            content.append(["type": "text", "text": text])
        }
        for image in images {
            var block: JSONObject = ["type": "image", "mediaType": image.mediaType]
            if let name = image.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                block["name"] = name
            }
            switch image.source {
            case .inline(let data):
                guard !data.isEmpty else { throw AIHubDirectError.invalidRequest("图片数据不能为空。") }
                block["data"] = data.base64EncodedString()
            case .uploaded(let uploadId):
                let trimmedUploadID = uploadId.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedUploadID.isEmpty else {
                    throw AIHubDirectError.invalidRequest("图片 uploadId 不能为空。")
                }
                block["uploadId"] = trimmedUploadID
            }
            content.append(block)
        }
        var body: JSONObject = [
            "sessionId": trimmedSessionId,
            "content": content,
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

    /// POST `/api/mobile/v1/approval/respond`：把手机侧的审批结论交回电脑端。
    /// body `{rpcId, sessionId, approvalId, outcome, reason?}`；`outcome` 仅 `allowed-once` / `rejected`（本地 guard）。
    /// `reason` 去空白后非空才携带。409 `not-pending` / 403 等错误由调用方保留卡片并显示真实错误。
    func respondApproval(sessionId: String,
                         rpcId: String,
                         approvalId: String,
                         outcome: String,
                         reason: String? = nil) async throws -> JSONObject {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        let rid = rpcId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 rpcId。") }
        let aid = approvalId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !aid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 approvalId。") }
        guard outcome == "allowed-once" || outcome == "rejected" else {
            throw AIHubDirectError.invalidRequest("outcome 仅支持 allowed-once 或 rejected。")
        }
        var body: JSONObject = [
            "rpcId": rid,
            "sessionId": sid,
            "approvalId": aid,
            "outcome": outcome,
        ]
        if let reason {
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { body["reason"] = trimmed }
        }
        return try await send(method: "POST", path: "approval/respond", jsonBody: body)
    }

    /// POST `/api/mobile/v1/question/respond`：交回手机侧的提问答案。
    /// body `{rpcId, sessionId, answer:{answers:[{id, selected, custom?}]}}`。
    /// 409 `not-pending` / 400 `bad-request` 由调用方保留卡片并显示真实错误。
    func respondQuestion(sessionId: String, rpcId: String, answers: [[String: Any]]) async throws -> JSONObject {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        let rid = rpcId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 rpcId。") }
        return try await send(method: "POST",
                              path: "question/respond",
                              jsonBody: ["rpcId": rid,
                                         "sessionId": sid,
                                         "answer": ["answers": answers]])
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

    private static func normalizedRequestID(_ raw: String?) throws -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.count <= 128 else {
            throw AIHubDirectError.invalidRequest("requestId 过长（最多 128 个字符）。")
        }
        return trimmed
    }

    private static func retryAfterSeconds(_ header: String?) -> Int? {
        guard let header else { return nil }
        return Int(header.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func parseServerFailure(data: Data, statusCode: Int, retryAfter: Int?) -> AIHubServerFailure {
        parseServerFailure(raw: jsonObject(data), statusCode: statusCode, retryAfter: retryAfter)
    }

    private static func stringArray(_ value: Any?) -> [String]? {
        guard let raw = value as? [Any] else { return nil }
        return raw.compactMap { $0 as? String }
    }

    private static func parseActivity(_ details: JSONObject?, activity value: Any?) -> ([AIHubSessionActivity], String?) {
        var activityList: [AIHubSessionActivity] = []
        if let rawActivity = value as? [JSONObject] {
            for entry in rawActivity {
                guard let kind = (entry["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !kind.isEmpty else { continue }
                var items: [AIHubSessionActivityItem] = []
                if let rawItems = entry["items"] as? [JSONObject] {
                    for rawItem in rawItems {
                        guard let id = rawItem["id"] as? String, !id.isEmpty else { continue }
                        let rawLabel = (rawItem["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let label = (rawLabel?.isEmpty == false) ? rawLabel : nil
                        items.append(AIHubSessionActivityItem(id: id, label: label))
                    }
                }
                activityList.append(AIHubSessionActivity(kind: kind, items: items))
            }
        } else if let single = value as? JSONObject {
            // 兼容单条活动对象（仍要求有 protocol kind）。
            if let kind = (single["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !kind.isEmpty {
                activityList.append(AIHubSessionActivity(kind: kind, items: []))
            }
        }
        let sessionId = (details?["sessionId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (activityList, (sessionId?.isEmpty == false) ? sessionId : nil)
    }

    private static func parseServerFailure(raw: JSONObject?, statusCode: Int, retryAfter: Int?) -> AIHubServerFailure {
        var code: String?
        var message: String?
        var serverTime: Double?
        var required: String?
        var granted: [String]?
        var activity: [AIHubSessionActivity] = []
        var activitySessionId: String?
        if let raw {
            let nested = raw["error"] as? JSONObject
            if let nested {
                code = nested["code"] as? String
                message = nested["message"] as? String
                serverTime = numberValue(nested["serverTime"])
                required = nested["required"] as? String
                granted = stringArray(nested["granted"])
            } else if let text = raw["error"] as? String {
                message = text
            }
            if code == nil { code = raw["code"] as? String }
            if message == nil { message = raw["message"] as? String }
            if serverTime == nil { serverTime = numberValue(raw["serverTime"]) }
            if required == nil { required = raw["required"] as? String }
            if granted == nil { granted = stringArray(raw["granted"]) }
            // details 通常在 error.details；同时兼容顶层 details。activity 在 details.activity。
            let nestedDetails = nested?["details"] as? JSONObject
            let topDetails = raw["details"] as? JSONObject
            let details = nestedDetails ?? topDetails
            let rawActivity = details?["activity"] ?? raw["activity"]
            let parsed = parseActivity(details, activity: rawActivity)
            activity = parsed.0
            activitySessionId = parsed.1
        }
        return AIHubServerFailure(statusCode: statusCode,
                                  code: code,
                                  message: message,
                                  retryAfter: retryAfter,
                                  serverTime: serverTime,
                                  required: required,
                                  granted: granted,
                                  activity: activity,
                                  activitySessionId: activitySessionId)
    }

    private static func mapFailure(_ failure: AIHubServerFailure) -> AIHubDirectError {
        if failure.statusCode == 429 {
            return .rateLimited(retryAfter: failure.retryAfter)
        }
        if failure.statusCode == 401 {
            let reason = failure.code ?? failure.message ?? "unauthorized"
            return .unauthorized(reason: reason)
        }
        // 协议业务码优先于状态码归类：403 permission-denied 不够权限，不等于凭据失效。
        if failure.code == "permission-denied" {
            return .permissionDenied(required: failure.required,
                                     granted: failure.granted,
                                     message: failure.message)
        }
        if failure.code == "outside-allowed" {
            return .outsideAllowed(message: failure.message)
        }
        if failure.code == "workspace/session-active" {
            return .sessionActive(message: failure.message,
                                  sessionId: failure.activitySessionId,
                                  activity: failure.activity)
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

// MARK: - 远程产物元数据与文件下载

/// `/session/artifacts` 的单条只读元数据；状态为 `ok` 时才有 `size` / `mtime`（毫秒时间戳）。
struct AIHubRemoteArtifactInfo: Equatable, Sendable {
    let path: String
    let status: String
    let size: Int?
    let mtime: Int?

    var isAvailable: Bool { status == "ok" }
}

/// 文件下载在进入网络或提交本地临时文件前失败时使用；不携带路径正文、密钥或响应密文。
enum AIHubFileTransferError: Error, LocalizedError, Equatable, Sendable {
    case invalidDestination
    case localFile(String)
    case invalidResponse(String)
    case decryptionFailed
    case integrityCheckFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidDestination:
            return "本地下载目标无效：需要一个有空父目录的文件 URL。"
        case .localFile(let message):
            return "写入本地临时文件失败：\(message)"
        case .invalidResponse(let message):
            return "远程文件响应不符合约定：\(message)"
        case .decryptionFailed:
            return "远程文件解密失败：密文、分块序号或认证标签未通过校验，请重新下载。"
        case .integrityCheckFailed(let message):
            return "远程文件完整性校验失败：\(message)"
        }
    }
}

/// 与插件 `shared/e2ee-chunks.js` / `mobile/session-file.js` 对齐的固定线上参数。
private enum AIHubFileWire {
    static let chunkBytes = 64 * 1024
    static let rangeBytes = 2 * 1024 * 1024
    static let chunksContentType = "application/x-dsh-e2ee-chunks"
    static let blockOverhead = 4 + AIHubE2EE.nonceByteCount + AIHubE2EE.tagByteCount
}

private struct AIHubPreparedFileRequest {
    let request: URLRequest
    let signedPath: String
    let ts: Int
    let requestNonce: String
    let keys: AIHubE2EE.SessionKeys
}

private struct AIHubRawFileSlice {
    let data: Data
    let response: HTTPURLResponse
    let signedPath: String
    let requestNonce: String
    let downKey: Data
}

private struct AIHubFileRangeHeader {
    let isEncrypted: Bool
    let offset: Int
    let length: Int
    let fileSize: Int
}

extension AIHubDirectClient {

    /// POST `/api/mobile/v1/session/artifacts`：一次最多查 200 条路径，返回与请求顺序一致的可用性、大小和 mtime。
    /// 仅做元数据读取；单条 denied/missing 不会使整次请求失败。
    func remoteArtifactInfos(sessionId: String, paths: [String]) async throws -> [AIHubRemoteArtifactInfo] {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        guard paths.count <= 200 else {
            throw AIHubDirectError.invalidRequest("一次最多查询 200 个远程产物路径。")
        }
        var seen = Set<String>()
        var unique: [String] = []
        unique.reserveCapacity(paths.count)
        for path in paths {
            guard !path.isEmpty else {
                throw AIHubDirectError.invalidRequest("远程产物路径不能为空。")
            }
            if seen.insert(path).inserted { unique.append(path) }
        }
        if unique.isEmpty { return [] }

        let reply = try await send(method: "POST",
                                   path: "session/artifacts",
                                   jsonBody: ["sessionId": sid, "paths": unique])
        guard (reply["ok"] as? Bool) == true,
              let rawItems = reply["items"] as? [Any] else {
            throw AIHubDirectError.invalidResponse
        }
        var result: [AIHubRemoteArtifactInfo] = []
        result.reserveCapacity(rawItems.count)
        for rawItem in rawItems {
            guard let item = rawItem as? JSONObject,
                  let path = item["path"] as? String, !path.isEmpty,
                  let status = item["status"] as? String, !status.isEmpty else {
                throw AIHubDirectError.invalidResponse
            }
            result.append(AIHubRemoteArtifactInfo(path: path,
                                                   status: status,
                                                   size: status == "ok" ? Self.nonnegativeJSONInt(item["size"]) : nil,
                                                   mtime: status == "ok" ? Self.nonnegativeJSONInt(item["mtime"]) : nil))
        }
        return result
    }

    /// 下载 `/api/mobile/v1/session/file` 到调用方指定的 App 本地临时文件 URL。
    ///
    /// 文件按 2MiB 对齐分片请求、逐片校验并写入同目录隐藏临时文件，全部成功后才原子替换目标；
    /// 网络/认证/解密失败或 Task 取消都会清理半成品。`remotePath` 只进入 E2EE 请求体，绝不用于拼接本地文件名。
    /// proto2 响应按 `application/x-dsh-e2ee-chunks` 解密；也接受 proto1 的明文文件字节响应。
    /// - Returns: 校验完成的文件总字节数。
    @discardableResult
    func downloadRemoteFile(sessionId: String, path remotePath: String, to destinationURL: URL) async throws -> Int {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        guard !remotePath.isEmpty else { throw AIHubDirectError.invalidRequest("缺少远程文件路径。") }

        let destination = destinationURL.standardizedFileURL
        guard destination.isFileURL, !destination.path.isEmpty, !destination.lastPathComponent.isEmpty else {
            throw AIHubFileTransferError.invalidDestination
        }
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        var parentIsDirectory: ObjCBool = false
        guard fm.fileExists(atPath: parent.path, isDirectory: &parentIsDirectory),
              parentIsDirectory.boolValue else {
            throw AIHubFileTransferError.invalidDestination
        }
        var destinationIsDirectory: ObjCBool = false
        if fm.fileExists(atPath: destination.path, isDirectory: &destinationIsDirectory),
           destinationIsDirectory.boolValue {
            throw AIHubFileTransferError.invalidDestination
        }

        // 不把远端文件名拼进本地路径；临时文件固定落在调用方给出的目标父目录中，保证同卷原子移动。
        let staging = parent.appendingPathComponent(".aihub-download-\(UUID().uuidString).part", isDirectory: false)
        guard fm.createFile(atPath: staging.path, contents: nil, attributes: nil) else {
            throw AIHubFileTransferError.localFile("无法创建临时下载文件。")
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: staging)
        } catch {
            try? fm.removeItem(at: staging)
            throw AIHubFileTransferError.localFile(error.localizedDescription)
        }

        var committed = false
        do {
            var offset = 0
            var confirmedFileSize: Int?

            while true {
                try Task.checkCancellation()
                let slice = try await fetchFileSlice(sessionId: sid,
                                                     path: remotePath,
                                                     offset: offset,
                                                     requestedLength: AIHubFileWire.rangeBytes)
                let header = try Self.validateFileHeaders(slice.response,
                                                          body: slice.data,
                                                          requestedOffset: offset,
                                                          requestedLength: AIHubFileWire.rangeBytes,
                                                          expectedFileSize: confirmedFileSize)
                if let confirmedFileSize, confirmedFileSize != header.fileSize {
                    throw AIHubFileTransferError.integrityCheckFailed("远程文件大小在下载期间发生变化，请重试。")
                }
                confirmedFileSize = header.fileSize

                let plain: Data
                if header.isEncrypted {
                    plain = try Self.decryptFileRange(data: slice.data,
                                                      plaintextLength: header.length,
                                                      offset: header.offset,
                                                      signedPath: slice.signedPath,
                                                      requestNonce: slice.requestNonce,
                                                      downKey: slice.downKey)
                } else {
                    plain = slice.data
                }
                guard plain.count == header.length else {
                    throw AIHubFileTransferError.integrityCheckFailed("解密后的分片长度与响应头不一致。")
                }
                if !plain.isEmpty {
                    try handle.write(contentsOf: plain)
                }

                let (nextOffset, overflow) = offset.addingReportingOverflow(header.length)
                guard !overflow, nextOffset <= header.fileSize else {
                    throw AIHubFileTransferError.integrityCheckFailed("分片偏移超出文件大小。")
                }
                offset = nextOffset
                guard let total = confirmedFileSize else {
                    throw AIHubFileTransferError.invalidResponse("缺少文件大小。")
                }
                if offset == total { break }
                guard header.length > 0 else {
                    throw AIHubFileTransferError.integrityCheckFailed("远程文件在到达声明大小前提前结束。")
                }
            }

            try Task.checkCancellation()
            try handle.close()
            if fm.fileExists(atPath: destination.path) {
                try fm.replaceItemAt(destination, withItemAt: staging, backupItemName: nil, options: [])
            } else {
                try fm.moveItem(at: staging, to: destination)
            }
            committed = true
            return confirmedFileSize ?? 0
        } catch {
            try? handle.close()
            if !committed { try? fm.removeItem(at: staging) }
            if error is CancellationError { throw error }
            if let typed = error as? AIHubDirectError { throw typed }
            if let typed = error as? AIHubFileTransferError { throw typed }
            throw AIHubFileTransferError.localFile(error.localizedDescription)
        }
    }

    // MARK: 文件下载：签名请求与按片执行

    private func makeSignedFileRequest(jsonBody: JSONObject) throws -> AIHubPreparedFileRequest {
        let normalizedBase = try Self.normalizedBaseURL(baseURL)
        let signedPath = try Self.signedPath(for: "session/file")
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

        let plaintext: Data
        do {
            plaintext = try JSONSerialization.data(withJSONObject: jsonBody, options: [.sortedKeys])
        } catch {
            throw AIHubDirectError.invalidRequest("文件请求参数无效。")
        }
        let sealed: Data
        do {
            sealed = try AIHubE2EE.seal(key: keys.up,
                                        nonce: AIHubE2EE.randomNonce(),
                                        plaintext: plaintext,
                                        aad: Data(AIHubE2EE.upAAD(method: "POST", path: signedPath).utf8))
        } catch {
            throw AIHubDirectError.invalidRequest("无法加密文件请求。")
        }
        let body = AIHubE2EE.upBody(sealedBase64: AIHubE2EE.base64Encode(sealed))
        let ts = currentTimestampMillis()
        let requestNonce = AIHubE2EE.base64URLEncode(AIHubE2EE.randomNonce())
        let canonical = AIHubE2EE.canonicalString(method: "POST",
                                                  path: signedPath,
                                                  query: "",
                                                  ts: ts,
                                                  nonce: requestNonce,
                                                  body: body)
        let signature = AIHubE2EE.sign(sigKey: keys.sig, canonical: canonical)
        guard let url = URL(string: normalizedBase.absoluteString + signedPath) else {
            throw AIHubDirectError.invalidBaseURL
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/x-dsh-e2ee-chunks, application/octet-stream;q=0.9, */*;q=0.1",
                         forHTTPHeaderField: "Accept")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue(String(AIHubE2EE.protoVersion), forHTTPHeaderField: "X-Dsh-Proto")
        request.setValue(paired.keyId, forHTTPHeaderField: "X-Dsh-Key-Id")
        request.setValue(String(ts), forHTTPHeaderField: "X-Dsh-Ts")
        request.setValue(requestNonce, forHTTPHeaderField: "X-Dsh-Nonce")
        request.setValue(signature, forHTTPHeaderField: "X-Dsh-Sig")
        request.setValue(paired.deviceCredential, forHTTPHeaderField: "X-Dsh-Device-Credential")
        request.setValue(paired.deviceId, forHTTPHeaderField: "X-Dsh-Device")
        request.setValue(paired.instanceId, forHTTPHeaderField: "X-Dsh-Instance")
        request.setValue("Harness Mobile", forHTTPHeaderField: "X-Dsh-Device-Name")
        request.setValue("ios", forHTTPHeaderField: "X-Dsh-Platform")
        return AIHubPreparedFileRequest(request: request,
                                        signedPath: signedPath,
                                        ts: ts,
                                        requestNonce: requestNonce,
                                        keys: keys)
    }

    /// 一次只取一个对齐分片；时钟偏差重新校准后最多重试一次，每次都用新的 ts/nonce/请求密文。
    private func fetchFileSlice(sessionId: String,
                                path: String,
                                offset: Int,
                                requestedLength: Int) async throws -> AIHubRawFileSlice {
        var retriedClockSkew = false
        while true {
            try Task.checkCancellation()
            let prepared = try makeSignedFileRequest(jsonBody: [
                "sessionId": sessionId,
                "path": path,
                "offset": offset,
                "length": requestedLength,
            ])
            let data: Data
            let response: HTTPURLResponse
            do {
                let result = try await session.data(for: prepared.request)
                guard let http = result.1 as? HTTPURLResponse else { throw AIHubDirectError.invalidResponse }
                data = result.0
                response = http
            } catch let error as AIHubDirectError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError {
                if Task.isCancelled || error.code == .cancelled { throw CancellationError() }
                throw AIHubDirectError.network(Self.friendlyNetworkMessage(for: error))
            } catch {
                if Task.isCancelled { throw CancellationError() }
                throw AIHubDirectError.network("网络请求失败：\(error.localizedDescription)")
            }

            if response.statusCode != 200 && response.statusCode != 206 {
                let retryAfter = Self.retryAfterSeconds(response.value(forHTTPHeaderField: "Retry-After"))
                let failure = fileServerFailure(data: data,
                                                statusCode: response.statusCode,
                                                retryAfter: retryAfter,
                                                prepared: prepared)
                if failure.code == "e2ee-clock-skew", !retriedClockSkew,
                   let serverTime = failure.serverTime, serverTime.isFinite {
                    clockOffsetMs = serverTime - Self.nowMillis()
                    retriedClockSkew = true
                    continue
                }
                throw Self.mapFailure(failure)
            }

            return AIHubRawFileSlice(data: data,
                                     response: response,
                                     signedPath: prepared.signedPath,
                                     requestNonce: prepared.requestNonce,
                                     downKey: prepared.keys.down)
        }
    }

    private func fileServerFailure(data: Data,
                                   statusCode: Int,
                                   retryAfter: Int?,
                                   prepared: AIHubPreparedFileRequest) -> AIHubServerFailure {
        if let outer = Self.jsonObject(data) {
            let candidate = (outer["env"] as? JSONObject) ?? outer
            if let inner = try? decryptEnvelope(candidate,
                                                keys: prepared.keys,
                                                method: "POST",
                                                signedPath: prepared.signedPath,
                                                ts: prepared.ts,
                                                requestNonce: prepared.requestNonce),
               Self.isFailurePayload(inner) {
                return Self.parseServerFailure(raw: inner, statusCode: statusCode, retryAfter: retryAfter)
            }
        }
        return Self.parseServerFailure(data: data, statusCode: statusCode, retryAfter: retryAfter)
    }

    // MARK: 文件下载：响应头、密文块与完整性

    private static func nonnegativeJSONInt(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber else { return nil }
        let value = number.doubleValue
        guard value.isFinite, value >= 0, value < 9_223_372_036_854_775_808.0,
              value.rounded() == value else { return nil }
        return Int(value)
    }

    private static func responseHeaderInt(_ response: HTTPURLResponse, _ name: String) -> Int? {
        guard let raw = response.value(forHTTPHeaderField: name)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, raw.allSatisfy({ $0.isNumber }),
              let value = Int(raw), value >= 0 else { return nil }
        return value
    }

    private static func mediaType(_ response: HTTPURLResponse) -> String {
        let raw = response.value(forHTTPHeaderField: "Content-Type") ?? ""
        let primary = raw.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: true)
            .first.map { String($0) } ?? ""
        return primary.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func validateFileHeaders(_ response: HTTPURLResponse,
                                            body: Data,
                                            requestedOffset: Int,
                                            requestedLength: Int,
                                            expectedFileSize: Int?) throws -> AIHubFileRangeHeader {
        let mime = mediaType(response)
        let isEncrypted = mime == AIHubFileWire.chunksContentType
        if isEncrypted {
            guard response.statusCode == 200 else {
                throw AIHubFileTransferError.invalidResponse("加密文件分片应返回 HTTP 200。")
            }
            guard (response.value(forHTTPHeaderField: "X-Dsh-Proto") ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == "2" else {
                throw AIHubFileTransferError.invalidResponse("加密文件响应缺少协议 v2 标记。")
            }
            guard let innerType = response.value(forHTTPHeaderField: "X-Dsh-Content-Type"),
                  !innerType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AIHubFileTransferError.invalidResponse("加密文件响应缺少真实内容类型。")
            }
        } else {
            guard response.statusCode == 200 || response.statusCode == 206 else {
                throw AIHubFileTransferError.invalidResponse("明文文件响应状态码异常。")
            }
            if let proto = response.value(forHTTPHeaderField: "X-Dsh-Proto")?
                .trimmingCharacters(in: .whitespacesAndNewlines), proto == "2" {
                throw AIHubFileTransferError.invalidResponse("协议 v2 文件响应不是加密分块。")
            }
        }
        if let contentEncoding = response.value(forHTTPHeaderField: "Content-Encoding")?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !contentEncoding.isEmpty, contentEncoding != "identity" {
            throw AIHubFileTransferError.invalidResponse("文件流不支持传输压缩（\(contentEncoding)）。")
        }
        guard let contentLength = responseHeaderInt(response, "Content-Length"),
              contentLength == body.count else {
            throw AIHubFileTransferError.invalidResponse("Content-Length 与实际收到的字节数不一致。")
        }
        guard let rangeStart = responseHeaderInt(response, "X-Dsh-Range-Start"),
              let rangeLength = responseHeaderInt(response, "X-Dsh-Range-Length"),
              let fileSize = responseHeaderInt(response, "X-Dsh-File-Size") else {
            throw AIHubFileTransferError.invalidResponse("缺少文件范围响应头。")
        }
        guard rangeStart == requestedOffset else {
            throw AIHubFileTransferError.integrityCheckFailed("响应分片起点与请求偏移不一致。")
        }
        if let expectedFileSize, expectedFileSize != fileSize {
            throw AIHubFileTransferError.integrityCheckFailed("远程文件大小在下载期间发生变化，请重试。")
        }
        guard fileSize >= requestedOffset else {
            throw AIHubFileTransferError.integrityCheckFailed("声明文件大小小于当前读取偏移。")
        }
        let expectedRangeLength = min(requestedLength, fileSize - requestedOffset)
        guard rangeLength == expectedRangeLength else {
            throw AIHubFileTransferError.integrityCheckFailed("响应分片长度与请求范围不一致。")
        }
        guard rangeLength <= AIHubFileWire.rangeBytes else {
            throw AIHubFileTransferError.invalidResponse("响应分片超过 2MiB 上限。")
        }

        if isEncrypted {
            let fullBlocks = rangeLength / AIHubFileWire.chunkBytes
            let blockCount = fullBlocks + 1
            let expectedWireLength = rangeLength + blockCount * AIHubFileWire.blockOverhead
            guard body.count == expectedWireLength else {
                throw AIHubFileTransferError.integrityCheckFailed("加密分片总长度与声明范围不一致。")
            }
        } else {
            guard body.count == rangeLength else {
                throw AIHubFileTransferError.integrityCheckFailed("明文分片长度与声明范围不一致。")
            }
        }
        return AIHubFileRangeHeader(isEncrypted: isEncrypted,
                                    offset: rangeStart,
                                    length: rangeLength,
                                    fileSize: fileSize)
    }

    /// 解密一个从 `offset` 起的范围响应。插件每 64KiB 一块，并且无论范围是否整块对齐都再发一个尾块
    /// （尾块明文可为 0 字节）。块序号从 `offset / 64KiB + 1` 起；AAD 的 nonce 是本次 HTTP 请求头 nonce。
    private static func decryptFileRange(data: Data,
                                         plaintextLength: Int,
                                         offset: Int,
                                         signedPath: String,
                                         requestNonce: String,
                                         downKey: Data) throws -> Data {
        guard plaintextLength >= 0, plaintextLength <= AIHubFileWire.rangeBytes else {
            throw AIHubFileTransferError.invalidResponse("范围长度无效。")
        }
        let fullBlocks = plaintextLength / AIHubFileWire.chunkBytes
        let remainder = plaintextLength % AIHubFileWire.chunkBytes
        let blockCount = fullBlocks + 1
        let expectedWireLength = plaintextLength + blockCount * AIHubFileWire.blockOverhead
        guard data.count == expectedWireLength else {
            throw AIHubFileTransferError.integrityCheckFailed("加密分片总长度无效。")
        }

        var plaintext = Data()
        plaintext.reserveCapacity(plaintextLength)
        var cursor = 0
        let baseSeq = offset / AIHubFileWire.chunkBytes + 1
        for blockIndex in 0..<blockCount {
            try Task.checkCancellation()
            let expectedPlainLength = blockIndex < fullBlocks ? AIHubFileWire.chunkBytes : remainder
            let expectedDeclaredLength = expectedPlainLength + AIHubE2EE.tagByteCount
            guard data.count - cursor >= 4 else {
                throw AIHubFileTransferError.integrityCheckFailed("加密分块头不完整。")
            }
            let start = data.startIndex + cursor
            let declaredLength = (Int(data[start]) << 24)
                | (Int(data[start + 1]) << 16)
                | (Int(data[start + 2]) << 8)
                | Int(data[start + 3])
            guard declaredLength == expectedDeclaredLength else {
                throw AIHubFileTransferError.integrityCheckFailed("加密分块长度与预期不符。")
            }
            let sealedLength = AIHubE2EE.nonceByteCount + declaredLength
            let totalLength = 4 + sealedLength
            guard data.count - cursor >= totalLength else {
                throw AIHubFileTransferError.integrityCheckFailed("加密分块内容不完整。")
            }
            let sealedStart = start + 4
            let sealed = data.subdata(in: sealedStart..<(sealedStart + sealedLength))
            let aad = Data(AIHubE2EE.fileAAD(path: signedPath,
                                             nonce: requestNonce,
                                             seq: baseSeq + blockIndex).utf8)
            let clear: Data
            do {
                clear = try AIHubE2EE.open(key: downKey, sealed: sealed, aad: aad)
            } catch {
                throw AIHubFileTransferError.decryptionFailed
            }
            guard clear.count == expectedPlainLength else {
                throw AIHubFileTransferError.integrityCheckFailed("解密后的分块长度与预期不符。")
            }
            plaintext.append(clear)
            cursor += totalLength
        }
        guard cursor == data.count, plaintext.count == plaintextLength else {
            throw AIHubFileTransferError.integrityCheckFailed("加密分片块数与总长度不一致。")
        }
        return plaintext
    }
}
