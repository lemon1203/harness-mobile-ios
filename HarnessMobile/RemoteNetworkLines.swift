import Foundation
import SwiftUI

/// 线路选择模式：自动（优先可达最快直连）/ 手动（固定某条候选）；旧档案缺省自动。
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

/// 同一台远程电脑的非敏感直连候选线路（只保存 URL 与可读标签，不含 ticket/密钥）。
struct RemoteNetworkLine: Codable, Identifiable, Equatable {
    let urlString: String
    let label: String

    var id: String { urlString }
    var url: URL? { AIHubDirectAddress.normalizedBaseURL(from: urlString) }
    var displayAddress: String {
        guard let url else { return "地址无效" }
        return AIHubDirectAddress.hostPortDisplay(for: url)
    }

    static func lines(from candidates: [AIHubPairingCandidate]) -> [RemoteNetworkLine] {
        var seen = Set<String>()
        return candidates.compactMap { candidate in
            guard let url = AIHubDirectAddress.normalizedBaseURL(from: candidate.urlString),
                  seen.insert(url.absoluteString).inserted else { return nil }
            return RemoteNetworkLine(urlString: url.absoluteString, label: candidate.label)
        }
    }
}

/// 单条直连线路的延迟探测状态。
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
