import Foundation
import SwiftUI

/// 线路选择模式：自动（直连优先、兜底回落）/ 手动（固定某条候选）；旧档案缺省自动。
enum RemoteNetworkSelectionMode: String, Codable, Equatable {
    case automatic
    case manual

    var title: String {
        switch self {
        case .automatic: return "自动"
        case .manual: return "手动"
        }
    }
}

/// 线路类型：直连类（lan/direct/ipv6）优先，relay/cloudflare/provider 作自建中转或兜底。
enum RemoteNetworkLineKind: String, Codable, Equatable {
    case lan, direct, ipv6, cloudflare, relay, provider, unknown

    var isDirectish: Bool {
        switch self {
        case .lan, .direct, .ipv6: return true
        case .cloudflare, .relay, .provider, .unknown: return false
        }
    }

    var helperText: String? {
        switch self {
        case .lan: return "局域网直连"
        case .direct: return "手填直连"
        case .ipv6: return "IPv6 直连"
        case .cloudflare: return "Cloudflare 兜底"
        case .relay: return "自建中转"
        case .provider: return "HTTP 线路"
        case .unknown: return nil
        }
    }
}

/// 同一台远程电脑的非敏感候选线路（只保存 URL 与可读标签，不含 ticket/密钥）。
/// `kind` 可选，保证旧 UserDefaults 档案解码兼容。
struct RemoteNetworkLine: Codable, Identifiable, Equatable {
    let urlString: String
    let label: String
    var kind: RemoteNetworkLineKind? = nil

    var id: String { urlString }
    var url: URL? { AIHubDirectAddress.normalizedBaseURL(from: urlString) }
    var displayAddress: String {
        guard let url else { return "地址无效" }
        return AIHubDirectAddress.hostPortDisplay(for: url)
    }

    init(urlString: String, label: String, kind: RemoteNetworkLineKind? = nil) {
        self.urlString = urlString
        self.label = label
        self.kind = kind
    }

    static func lines(from candidates: [AIHubPairingCandidate]) -> [RemoteNetworkLine] {
        var seen = Set<String>()
        return candidates.compactMap { candidate in
            guard let url = AIHubDirectAddress.normalizedBaseURL(from: candidate.urlString),
                  seen.insert(url.absoluteString).inserted else { return nil }
            return RemoteNetworkLine(urlString: url.absoluteString,
                                     label: candidate.label,
                                     kind: candidate.kind)
        }
    }
}

/// 单条线路的延迟探测状态。
enum RemoteLineProbeState: Equatable {
    case idle
    case measuring
    case ok(Int)
    case failed(String)

    var displayText: String {
        switch self {
        case .idle: return "未测速"
        case .measuring: return "测速中…"
        case .ok(let ms): return "\(ms) ms"
        case .failed(let reason): return reason
        }
    }

    var isReachable: Bool {
        if case .ok = self { return true }
        return false
    }

    var tint: Color {
        switch self {
        case .ok: return HMColor.success
        case .failed: return HMColor.danger
        case .measuring, .idle: return HMColor.textTertiary
        }
    }
}

/// GET /api/mobile/v1/connection-info 解密后的只读地址快照（BASE 权限，proto2 整包信封）。
struct RemoteConnectionInfo: Equatable {
    let instanceId: String?
    let name: String?
    let lanUrls: [String]
    let directUrl: String?
    let ipv6Candidates: [String]
    let cloudflareUrl: String?
    let relayUrl: String?
    let relayUrls: [String]
    let relayConfigUrls: [String]
    let remoteEnabled: Bool
    let updatedAt: Double?

    static func parse(_ reply: JSONObject) -> RemoteConnectionInfo {
        func strings(_ key: String) -> [String] {
            (reply[key] as? [Any]).map { raw in
                raw.compactMap { $0 as? String }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            } ?? []
        }
        func text(_ key: String) -> String? {
            guard let value = reply[key] as? String else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let lan = strings("lanUrls")
        let lanCandidates = strings("lanCandidates")
        let mergedLan = lan.isEmpty ? lanCandidates : lan
        let updatedAt = (reply["updatedAt"] as? NSNumber)?.doubleValue
        return RemoteConnectionInfo(
            instanceId: text("instanceId"),
            name: text("name"),
            lanUrls: mergedLan,
            directUrl: text("directUrl"),
            ipv6Candidates: strings("ipv6Candidates"),
            cloudflareUrl: text("cloudflareUrl"),
            relayUrl: text("relayUrl"),
            relayUrls: strings("relayUrls"),
            relayConfigUrls: strings("relayConfigUrls"),
            remoteEnabled: (reply["remoteEnabled"] as? Bool) ?? false,
            updatedAt: updatedAt
        )
    }

    /// 从快照构造候选线路：直连类只取直连地址，relay/cloudflare/provider 作为兜底。
    func candidateLines() -> [RemoteNetworkLine] {
        var lines: [RemoteNetworkLine] = []
        var seen = Set<String>()
        func append(_ raw: String?, label: String, kind: RemoteNetworkLineKind) {
            guard let raw, let url = AIHubDirectAddress.normalizedBaseURL(from: raw),
                  seen.insert(url.absoluteString).inserted else { return }
            lines.append(RemoteNetworkLine(urlString: url.absoluteString, label: label, kind: kind))
        }
        for raw in lanUrls { append(raw, label: "局域网直连", kind: .lan) }
        append(directUrl, label: "直连", kind: .direct)
        for raw in ipv6Candidates { append(raw, label: "IPv6 直连", kind: .ipv6) }
        // 活跃 relay 优先；仅当活跃 relayUrls 为空且配置了中转组时才加入配置地址。
        var relays = relayUrls
        if let relayUrl { relays.insert(relayUrl, at: 0) }
        if relays.isEmpty {
            relays = remoteEnabled ? relayConfigUrls : []
        }
        for raw in relays { append(raw, label: "自建中转", kind: .relay) }
        append(cloudflareUrl, label: "Cloudflare 兜底隧道", kind: .cloudflare)
        return lines
    }
}
