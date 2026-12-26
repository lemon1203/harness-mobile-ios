import Foundation

/// AI Hub 直连地址规范化：仅接受 http/https、host 非空、无账号/查询/片段的基址；去掉路径尾部斜杠，保留部署前缀。
enum AIHubDirectAddress {
    static func normalizedBaseURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { return nil }
        components.scheme = scheme
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        components.path = path
        return components.url
    }

    static func hostPortDisplay(for url: URL) -> String {
        let host = url.host ?? ""
        let shownHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        if let port = url.port { return "\(shownHost):\(port)" }
        return shownHost
    }
}

struct AIHubPairingRoute: Equatable {
    let url: String
    let transport: String
    let name: String?
}

struct AIHubPairingCandidate: Identifiable, Equatable {
    let url: URL
    let urlString: String
    let label: String
    var kind: RemoteNetworkLineKind = .unknown

    var id: String { urlString }
    var displayAddress: String { AIHubDirectAddress.hostPortDisplay(for: url) }
}

enum AIHubPairingInviteError: Error, LocalizedError, Equatable {
    case emptyInput
    case invalidFormat
    case invalidJSON
    case unsupportedType
    case unsupportedProtocol
    case missingInstanceId
    case invalidTicket
    case noDirectCandidates

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "请粘贴 AI Hub 配对链接或配对二维码中的 JSON。"
        case .invalidFormat:
            return "无法识别这段内容：请粘贴电脑面板生成的 dshpair://v1 配对链接或原始 JSON。"
        case .invalidJSON:
            return "配对数据不是合法的 JSON。"
        case .unsupportedType:
            return "这不是 AI Hub 电脑配对二维码（type 不是 dsh-pair）。"
        case .unsupportedProtocol:
            return "配对二维码协议版本不受支持，请升级电脑插件后重新出码。"
        case .missingInstanceId:
            return "配对二维码缺少实例号，请重新出码。"
        case .invalidTicket:
            return "配对二维码票据无效，请重新出码。"
        case .noDirectCandidates:
            return "这张二维码没有可用的直连或自建中转地址；当前版本只支持局域网/VPN/手填直连、自建中转与 Cloudflare 兜底，请在电脑面板开启直连或自建中转后重新出码。"
        }
    }
}

/// 解析后的直连配对邀请。ticket 只保留在内存供本次配对使用，不写日志、不持久化。
struct AIHubPairingInvite: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    let name: String
    let instanceId: String
    let ticket: String
    let proto: Int
    let lanUrls: [String]
    let directUrl: String?
    let ipv6Candidates: [String]
    let routes: [AIHubPairingRoute]
    let candidates: [AIHubPairingCandidate]

    var maskedInstanceId: String {
        guard instanceId.count > 6 else { return "••••" }
        return "\(instanceId.prefix(4))…\(instanceId.suffix(2))"
    }

    var description: String {
        "AIHubPairingInvite(name: \(name), instanceId: \(maskedInstanceId), candidates: \(candidates.count))"
    }

    var debugDescription: String { description }

    static func parse(_ raw: String) throws -> AIHubPairingInvite {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIHubPairingInviteError.emptyInput }

        let jsonText: String
        if trimmed.lowercased().hasPrefix("dshpair://") {
            guard let components = URLComponents(string: trimmed),
                  let scheme = components.scheme?.lowercased(), scheme == "dshpair",
                  let host = components.host?.lowercased(), host == "v1",
                  components.path.isEmpty || components.path == "/",
                  let dataText = components.queryItems?.first(where: { $0.name == "data" })?.value,
                  !dataText.isEmpty else {
                throw AIHubPairingInviteError.invalidFormat
            }
            jsonText = dataText
        } else if trimmed.hasPrefix("{") {
            jsonText = trimmed
        } else {
            throw AIHubPairingInviteError.invalidFormat
        }

        guard let data = jsonText.data(using: .utf8),
              let payload = (try? JSONSerialization.jsonObject(with: data, options: [])) as? JSONObject else {
            throw AIHubPairingInviteError.invalidJSON
        }
        guard let type = payload["type"] as? String, type == "dsh-pair" else {
            throw AIHubPairingInviteError.unsupportedType
        }
        if let version = payload["version"] as? NSNumber, version.intValue != 1 {
            throw AIHubPairingInviteError.unsupportedProtocol
        }
        guard let proto = payload["proto"] as? NSNumber, proto.intValue == AIHubE2EE.protoVersion else {
            throw AIHubPairingInviteError.unsupportedProtocol
        }
        guard let rawInstance = payload["instanceId"] as? String else {
            throw AIHubPairingInviteError.missingInstanceId
        }
        let instanceId = rawInstance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instanceId.isEmpty else { throw AIHubPairingInviteError.missingInstanceId }

        guard let ticket = payload["ticket"] as? String,
              isValidTicket(ticket),
              let ticketData = try? AIHubE2EE.base64URLDecode(ticket),
              ticketData.count == AIHubE2EE.keyByteCount else {
            throw AIHubPairingInviteError.invalidTicket
        }

        let rawName = (payload["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = rawName.isEmpty ? "远程电脑" : rawName
        let lanUrls = (payload["lanUrls"] as? [String]) ?? []
        let directRaw = (payload["directUrl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let directUrl = directRaw.isEmpty ? nil : directRaw
        let ipv6Candidates = (payload["ipv6Candidates"] as? [String]) ?? []
        let rawRoutes = (payload["routes"] as? [JSONObject]) ?? []
        let routes: [AIHubPairingRoute] = rawRoutes.compactMap { row in
            guard let url = (row["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else {
                return nil
            }
            let transport = (row["transport"] as? String)?.lowercased() ?? ""
            let routeName = (row["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return AIHubPairingRoute(url: url, transport: transport, name: routeName.isEmpty ? nil : routeName)
        }

        var candidates: [AIHubPairingCandidate] = []
        var seen = Set<String>()
        func appendCandidate(_ rawURL: String, label: String, kind: RemoteNetworkLineKind = .unknown) {
            guard let url = AIHubDirectAddress.normalizedBaseURL(from: rawURL) else { return }
            let normalized = url.absoluteString
            guard seen.insert(normalized).inserted else { return }
            candidates.append(AIHubPairingCandidate(url: url, urlString: normalized, label: label, kind: kind))
        }

        // 优先级：局域网/手填直连 → directUrl → IPv6 直连 → 自建中转 → Cloudflare routes。
        // 第三方服务商 HTTP、厂家 public 路由与 tcp 路由均不作为本版本候选。
        for rawURL in lanUrls {
            guard let url = AIHubDirectAddress.normalizedBaseURL(from: rawURL) else { continue }
            appendCandidate(rawURL, label: lanCandidateLabel(for: url), kind: .lan)
        }
        if let directUrl {
            appendCandidate(directUrl, label: "手填直连地址", kind: .direct)
        }
        for url in ipv6Candidates {
            appendCandidate(url, label: "IPv6 直连候选", kind: .ipv6)
        }
        let relayUrls = ((payload["relayUrls"] as? [Any]) ?? []).compactMap { $0 as? String }
        var relays = relayUrls
        if let relayURL = payload["relayUrl"] as? String, !relayURL.isEmpty {
            relays.insert(relayURL, at: 0)
        }
        for rawURL in relays {
            appendCandidate(rawURL, label: "自建中转", kind: .relay)
        }
        // 第三方/服务商 HTTP 线路（ZeroNews、节点小宝、FRP、自定义 http 等）不在本版本支持范围；
        // 仅保留 Cloudflare 兜底隧道条目。
        for route in routes where route.transport == "http" {
            guard let routeName = route.name, routeName.localizedCaseInsensitiveContains("cloudflare") else { continue }
            appendCandidate(route.url, label: "Cloudflare 兜底隧道", kind: .cloudflare)
        }
        guard !candidates.isEmpty else { throw AIHubPairingInviteError.noDirectCandidates }

        return AIHubPairingInvite(name: name,
                                  instanceId: instanceId,
                                  ticket: ticket,
                                  proto: proto.intValue,
                                  lanUrls: lanUrls,
                                  directUrl: directUrl,
                                  ipv6Candidates: ipv6Candidates,
                                  routes: routes,
                                  candidates: candidates)
    }

    private static func isValidTicket(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 43 else { return false }
        return bytes.allSatisfy { byte in
            (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
                || byte == 45 || byte == 95
        }
    }

    /// 仅按 host 分类 lanUrls 标签；不改变候选顺序、去重与 http/https 直连筛选。
    private static func lanCandidateLabel(for url: URL) -> String {
        var host = (url.host ?? "").lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("[") && host.hasSuffix("]") && host.count > 2 {
            host.removeFirst()
            host.removeLast()
        }
        guard !host.isEmpty else { return "手填直连 / 公网地址" }

        if host.hasSuffix(".local") { return "局域网直连（mDNS）" }
        if host == "trycloudflare.com" || host.hasSuffix(".trycloudflare.com") {
            return "Cloudflare 临时隧道（公网）"
        }
        if isPrivateIPv4(host) { return "局域网直连" }
        if host.contains(":"), isLocalIPv6(host) { return "局域网直连" }
        return "手填直连 / 公网地址"
    }

    private static func isPrivateIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var octets: [Int] = []
        for part in parts {
            guard let value = Int(part), value >= 0, value <= 255 else { return false }
            octets.append(value)
        }
        let first = octets[0]
        let second = octets[1]
        if first == 10 { return true }
        if first == 172, second >= 16, second <= 31 { return true }
        if first == 192, second == 168 { return true }
        if first == 169, second == 254 { return true }
        return false
    }

    private static func isLocalIPv6(_ host: String) -> Bool {
        let address = host.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? host
        let firstGroup = address.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        guard let prefix = UInt16(firstGroup, radix: 16) else { return false }
        if (prefix & 0xFFC0) == 0xFE80 { return true } // fe80::/10 link-local
        if (prefix & 0xFE00) == 0xFC00 { return true } // fc00::/7 ULA
        return false
    }
}
