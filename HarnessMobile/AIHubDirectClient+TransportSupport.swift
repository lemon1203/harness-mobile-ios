import Foundation

/// 单次 HTTP 失败的服务端信息（不进入任何日志）；时钟偏差校准与错误映射在这里统一处理。
internal struct AIHubServerFailure: Error {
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

extension AIHubDirectClient {

    // MARK: - URL / 编码 / 校验

    internal static func normalizedBaseURL(_ url: URL) throws -> URL {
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

    internal static func signedPath(for rawPath: String) throws -> String {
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

    internal static func normalizedQuery(_ rawQuery: String) throws -> String {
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

    internal static func queryString(_ pairs: [(name: String, value: String)]) -> String {
        guard !pairs.isEmpty else { return "" }
        return "?" + pairs.map { pair in
            "\(percentEncodeQueryValue(pair.name))=\(percentEncodeQueryValue(pair.value))"
        }.joined(separator: "&")
    }

    internal static func isValidTicket(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 43 else { return false }
        return bytes.allSatisfy { isBase64URLByte($0) }
    }

    internal static func isValidDeviceKey(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 43 else { return false }
        return bytes.allSatisfy { isBase64URLByte($0) }
    }

    private static func isBase64URLByte(_ byte: UInt8) -> Bool {
        (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
            || byte == 45 || byte == 95
    }

    internal static func isValidKeyId(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 16 else { return false }
        return bytes.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    // MARK: - 时间 / HTTP / JSON

    internal static func nowMillis() -> Double {
        Date().timeIntervalSince1970 * 1000.0
    }

    internal func currentTimestampMillis() -> Int {
        let adjusted = Self.nowMillis() + clockOffsetMs
        if adjusted.isFinite, adjusted >= 0, adjusted <= Double(Int.max / 2) {
            return Int(adjusted.rounded())
        }
        return Int(Self.nowMillis().rounded())
    }

    internal static func perform(_ request: URLRequest, session: URLSession) async throws -> (Data, HTTPURLResponse) {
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
    internal static func friendlyNetworkMessage(for error: URLError) -> String {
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

    internal static func jsonObject(_ data: Data) -> JSONObject? {
        (try? JSONSerialization.jsonObject(with: data, options: [])) as? JSONObject
    }

    internal static func numberValue(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }

    internal static func isFailurePayload(_ raw: JSONObject) -> Bool {
        (raw["ok"] as? Bool) == false
    }

    internal static func normalizedRequestID(_ raw: String?) throws -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.count <= 128 else {
            throw AIHubDirectError.invalidRequest("requestId 过长（最多 128 个字符）。")
        }
        return trimmed
    }

    internal static func retryAfterSeconds(_ header: String?) -> Int? {
        guard let header else { return nil }
        return Int(header.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    internal static func parseServerFailure(data: Data, statusCode: Int, retryAfter: Int?) -> AIHubServerFailure {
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

    internal static func parseServerFailure(raw: JSONObject?, statusCode: Int, retryAfter: Int?) -> AIHubServerFailure {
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

    internal static func mapFailure(_ failure: AIHubServerFailure) -> AIHubDirectError {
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


}
