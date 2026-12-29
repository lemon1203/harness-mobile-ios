import SwiftUI
import UIKit

/// 一台远程电脑的本地连接档案。旧档案只有 id/name/host/port；配对后追加 baseURL/instanceId/pairedAt。
/// 这里只保存非敏感连接信息；设备密钥、设备凭据与 ticket 绝不写入 UserDefaults。
struct ConnectionProfile: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var host: String
    var port: Int
    var baseURLString: String?
    var instanceId: String?
    var pairedAt: Double?
    /// 同一台电脑的直连候选线路；旧档案缺少该键时由 init(from:) 兜底为 []。
    var candidateLines: [RemoteNetworkLine] = []
    /// 自动/手动选线模式；旧档案缺省自动。
    var lineMode: RemoteNetworkSelectionMode = .automatic

    private enum CodingKeys: String, CodingKey {
        case id, name, host, port, baseURLString, instanceId, pairedAt, candidateLines, lineMode
    }

    /// 旧 build45 档案没有 candidateLines 键；合成 Decodable 会对非可选属性直接 decode 而抛 keyNotFound，
    /// 因此显式用 decodeIfPresent 兜底为空数组，避免升级后整份档案解码失败。Encodable 仍由编译器合成。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        host = try container.decode(String.self, forKey: .host)
        port = try container.decode(Int.self, forKey: .port)
        baseURLString = try container.decodeIfPresent(String.self, forKey: .baseURLString)
        instanceId = try container.decodeIfPresent(String.self, forKey: .instanceId)
        pairedAt = try container.decodeIfPresent(Double.self, forKey: .pairedAt)
        candidateLines = try container.decodeIfPresent([RemoteNetworkLine].self, forKey: .candidateLines) ?? []
        lineMode = try container.decodeIfPresent(RemoteNetworkSelectionMode.self, forKey: .lineMode) ?? .automatic
    }

    init(id: UUID = UUID(),
         name: String,
         host: String,
         port: Int,
         baseURLString: String? = nil,
         instanceId: String? = nil,
         pairedAt: Double? = nil,
         candidateLines: [RemoteNetworkLine] = [],
         lineMode: RemoteNetworkSelectionMode = .automatic) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.baseURLString = baseURLString
        self.instanceId = instanceId
        self.pairedAt = pairedAt
        self.candidateLines = candidateLines
        self.lineMode = lineMode
    }

    /// 配对档案优先使用保存的完整基址（可含部署前缀）；旧档案回退 http://host:port。
    var resolvedBaseURL: URL? {
        if let baseURLString, let url = AIHubDirectAddress.normalizedBaseURL(from: baseURLString) {
            return url
        }
        let rawHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawHost.isEmpty else { return nil }
        let shownHost = rawHost.contains(":") && !rawHost.hasPrefix("[") ? "[\(rawHost)]" : rawHost
        return AIHubDirectAddress.normalizedBaseURL(from: "http://\(shownHost):\(port)")
    }

    var displayAddress: String {
        if let url = resolvedBaseURL { return AIHubDirectAddress.hostPortDisplay(for: url) }
        return host.isEmpty ? "地址无效" : "\(host):\(port)"
    }

    /// 持久化候选 + Keychain 凭据中的 lanUrls/ipv6Candidates + 当前线路；去重且当前线路排首位。
    /// 旧档案缺 kind 时按标签推断直连/中转/Cloudflare，确保自动选线仍能直连优先。
    func resolvedCandidateLines() -> [RemoteNetworkLine] {
        var lines: [RemoteNetworkLine] = []
        var seen = Set<String>()
        func append(_ raw: String, label: String, kind: RemoteNetworkLineKind? = nil) {
            guard let url = AIHubDirectAddress.normalizedBaseURL(from: raw),
                  seen.insert(url.absoluteString).inserted else { return }
            lines.append(RemoteNetworkLine(urlString: url.absoluteString, label: label, kind: kind))
        }
        for line in candidateLines {
            append(line.urlString, label: line.label, kind: line.kind ?? Self.inferKind(from: line.label))
        }
        if let credentials = AIHubPairedCredentials.load(profileID: id.uuidString) {
            for raw in credentials.lanUrls ?? [] { append(raw, label: "局域网直连", kind: .lan) }
            for raw in credentials.ipv6Candidates ?? [] { append(raw, label: "IPv6 直连", kind: .ipv6) }
        }
        if let current = resolvedBaseURL {
            let currentURL = current.absoluteString
            let existing = lines.first(where: { $0.urlString == currentURL })
            let currentKind = existing?.kind
            let currentLabel = existing?.label ?? "当前线路"
            if let index = lines.firstIndex(where: { $0.urlString == currentURL }) {
                lines.remove(at: index)
            }
            lines.insert(RemoteNetworkLine(urlString: currentURL, label: currentLabel, kind: currentKind), at: 0)
        }
        return lines
    }

    static func inferKind(from label: String) -> RemoteNetworkLineKind {
        if label.localizedCaseInsensitiveContains("cloudflare") { return .cloudflare }
        if label.localizedCaseInsensitiveContains("中转") || label.localizedCaseInsensitiveContains("relay") { return .relay }
        if label.localizedCaseInsensitiveContains("ipv6") { return .ipv6 }
        if label.localizedCaseInsensitiveContains("局域网") || label.localizedCaseInsensitiveContains("lan") { return .lan }
        return .unknown
    }
}

enum RemoteConnectionStatus: Equatable {
    case unpaired
    case disconnected
    case connecting
    case online
    case offline

    var title: String {
        switch self {
        case .unpaired: return "未配对"
        case .disconnected: return "未连接"
        case .connecting: return "连接中"
        case .online: return "在线"
        case .offline: return "离线"
        }
    }

    var tint: Color {
        switch self {
        case .unpaired, .disconnected: return HMColor.textSecondary
        case .connecting: return HMColor.warning
        case .online: return HMColor.success
        case .offline: return HMColor.danger
        }
    }
}

/// 远程会话列表行（只读）。子代理/带 parentSessionId 的行在解析时已过滤。
struct RemoteSessionRow: Identifiable, Equatable {
    let id: String
    let title: String
    let running: Bool
    let updatedAt: Double?
    let preview: String?
    /// 插件 0.5.226 下发：来自 workspace pinnedSessionIds；旧宿主/缺字段默认 false。
    let pinned: Bool
    /// 插件 0.5.226 下发：pendingInteractionOf 返回 'approval' | 'plan-review' | 'question' 字符串；缺字段默认 nil。
    let pendingInteraction: String?

    static func rows(from response: JSONObject) throws -> [RemoteSessionRow] {
        guard let items = response["items"] as? [JSONObject] else {
            throw AIHubDirectError.invalidResponse
        }
        var rows: [RemoteSessionRow] = []
        for item in items {
            guard let sessionId = item["sessionId"] as? String, !sessionId.isEmpty else { continue }
            if let origin = item["origin"] as? String, origin == "subagent" { continue }
            if item["parentSessionId"] is String { continue }

            let rawTitle = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isBlank = (item["blank"] as? Bool) ?? false
            // 只读历史入口不展示电脑端建了但未发消息的空会话；仅前端展示过滤，不改服务端数据。
            if isBlank { continue }
            let title: String
            if !rawTitle.isEmpty {
                title = rawTitle
            } else {
                title = "未命名会话"
            }
            let running = (item["running"] as? Bool) ?? false
            let updatedAt: Double?
            if let value = (item["updatedAt"] as? NSNumber)?.doubleValue, value > 0 {
                updatedAt = value
            } else {
                updatedAt = nil
            }
            var preview: String?
            if let lastMessage = item["lastMessage"] as? JSONObject,
               let rawText = lastMessage["text"] as? String {
                let collapsed = rawText.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                preview = collapsed.isEmpty ? nil : collapsed
            }
            rows.append(RemoteSessionRow(id: sessionId,
                                         title: title,
                                         running: running,
                                         updatedAt: updatedAt,
                                         preview: preview,
                                         pinned: (item["pinned"] as? Bool) ?? false,
                                         pendingInteraction: item["pendingInteraction"] as? String))
        }
        return rows
    }

    /// 写成功后本地乐观更新用（随后仍会 `fresh=1` 重读权威列表）。
    func with(title: String? = nil, pinned: Bool? = nil) -> RemoteSessionRow {
        RemoteSessionRow(id: id,
                         title: title ?? self.title,
                         running: running,
                         updatedAt: updatedAt,
                         preview: preview,
                         pinned: pinned ?? self.pinned,
                         pendingInteraction: pendingInteraction)
    }
}

/// 远程侧栏的工作区分组；仅含至少一条可见会话的工作区，未归属会话归入末尾 `__ungrouped__`。
struct RemoteWorkspaceGroup: Identifiable, Equatable {
    static let ungroupedID = "__ungrouped__"

    let id: String
    let title: String
    let path: String
    let sessions: [RemoteSessionRow]

    var isUngrouped: Bool { id == Self.ungroupedID }

    func replacingSessions(_ sessions: [RemoteSessionRow]) -> RemoteWorkspaceGroup {
        RemoteWorkspaceGroup(id: id, title: title, path: path, sessions: sessions)
    }

    func replacingTitle(_ title: String) -> RemoteWorkspaceGroup {
        RemoteWorkspaceGroup(id: id, title: title, path: path, sessions: sessions)
    }

    /// 按工作区返回顺序分组，保持 sessions 原始顺序；同一会话只归属第一个命中的工作区。
    /// workspaces 响应缺失/形状无效时降级为末尾单个「未分组」，不影响已成功取得的 sessions。
    static func groups(sessions: [RemoteSessionRow],
                       workspaceReply: JSONObject?) -> (groups: [RemoteWorkspaceGroup], degraded: Bool) {
        var uniqueSessions: [RemoteSessionRow] = []
        var seenSessionIDs = Set<String>()
        for row in sessions where seenSessionIDs.insert(row.id).inserted {
            uniqueSessions.append(row)
        }
        guard !uniqueSessions.isEmpty else { return ([], false) }

        guard let workspaceReply,
              let workspaceItems = workspaceReply["items"] as? [JSONObject] else {
            return ([ungrouped(uniqueSessions)], true)
        }

        var groups: [RemoteWorkspaceGroup] = []
        var assigned = Set<String>()
        var seenWorkspaceIDs = Set<String>()
        var degraded = false
        for item in workspaceItems {
            guard let workspaceID = item["workspaceId"] as? String, !workspaceID.isEmpty else {
                degraded = true
                continue
            }
            guard seenWorkspaceIDs.insert(workspaceID).inserted else { continue }
            let path = (item["path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawTitle = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = rawTitle.isEmpty ? fallbackWorkspaceTitle(path) : rawTitle
            let memberIDs = Set((item["sessionIds"] as? [String]) ?? [])
            var members: [RemoteSessionRow] = []
            for row in uniqueSessions where !assigned.contains(row.id) && memberIDs.contains(row.id) {
                assigned.insert(row.id)
                members.append(row)
            }
            if !members.isEmpty {
                groups.append(RemoteWorkspaceGroup(id: workspaceID,
                                                   title: title,
                                                   path: path,
                                                   sessions: members))
            }
        }

        let unassigned = uniqueSessions.filter { !assigned.contains($0.id) }
        if !unassigned.isEmpty {
            groups.append(ungrouped(unassigned))
        }
        return (groups, degraded)
    }

    private static func ungrouped(_ sessions: [RemoteSessionRow]) -> RemoteWorkspaceGroup {
        RemoteWorkspaceGroup(id: ungroupedID, title: "未分组", path: "", sessions: sessions)
    }

    static func fallbackWorkspaceTitle(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        if let last = parts.last, !last.isEmpty { return String(last) }
        return "未命名工作区"
    }
}

/// `/api/mobile/v1/workspaces` 的权威工作区项（不要求含会话）；供工作区重命名/添加目录/删除与空工作区菜单使用。
struct RemoteWorkspaceItem: Identifiable, Equatable {
    let id: String
    let title: String
    let path: String
    let sessionIds: [String]
    let directories: [String]

    func with(title: String? = nil, directories: [String]? = nil) -> RemoteWorkspaceItem {
        RemoteWorkspaceItem(id: id,
                            title: title ?? self.title,
                            path: path,
                            sessionIds: sessionIds,
                            directories: directories ?? self.directories)
    }

    /// 解析单条工作区对象（`/workspaces` item 或 `workspace/create` 的 `workspace`）；缺 workspaceId 返回 nil。
    static func item(from raw: JSONObject, fallbackPath: String? = nil) -> RemoteWorkspaceItem? {
        guard let workspaceID = (raw["workspaceId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !workspaceID.isEmpty else { return nil }
        let rawPath = (raw["path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fallback = fallbackPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let path = rawPath.isEmpty ? fallback : rawPath
        let rawTitle = (raw["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = rawTitle.isEmpty ? RemoteWorkspaceGroup.fallbackWorkspaceTitle(path) : rawTitle
        let sessionIds: [String]
        if let typed = raw["sessionIds"] as? [String] {
            sessionIds = typed
        } else if let list = raw["sessionIds"] as? [Any] {
            sessionIds = list.compactMap { $0 as? String }
        } else {
            sessionIds = []
        }
        let rawDirectories: [String]
        if let typed = raw["directories"] as? [String] {
            rawDirectories = typed.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        } else if let list = raw["directories"] as? [Any] {
            rawDirectories = list.compactMap { $0 as? String }
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        } else {
            rawDirectories = []
        }
        let directories = rawDirectories.isEmpty ? (path.isEmpty ? [] : [path]) : rawDirectories
        return RemoteWorkspaceItem(id: workspaceID,
                                   title: title,
                                   path: path,
                                   sessionIds: sessionIds,
                                   directories: directories)
    }

    /// 解析失败（没有 items 数组）返回 nil，由调用方保留降级提示；空数组表示电脑端确实没有工作区。
    static func items(from reply: JSONObject) -> [RemoteWorkspaceItem]? {
        guard let rawItems = reply["items"] as? [JSONObject] else { return nil }
        var result: [RemoteWorkspaceItem] = []
        var seen = Set<String>()
        for rawItem in rawItems {
            guard let parsed = item(from: rawItem), seen.insert(parsed.id).inserted else { continue }
            result.append(parsed)
        }
        return result
    }
}

/// 远程目录根（`GET /directory/roots` 的 `roots[]`：name/path；hidden 恒 false，仅用于跨盘跳转）。
struct RemoteDirectoryRoot: Identifiable, Equatable {
    let id: String
    let name: String
    let path: String
}

/// 远程目录项（`listing.entries[]` 实际只返回可进入目录 `{name,path,hidden}`；保留 isDirectory 供前端过滤）。
struct RemoteDirectoryEntry: Identifiable, Equatable {
    let id: String
    let name: String
    let path: String
    let isDirectory: Bool
    let isHidden: Bool

    init(id: String,
         name: String,
         path: String,
         isDirectory: Bool = true,
         isHidden: Bool = false) {
        self.id = id
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.isHidden = isHidden
    }
}

/// 一层远程目录（`GET /directory/list` 的 `listing`：path/home/crumbs/entries/truncated）。
struct RemoteDirectoryListing: Equatable {
    let path: String
    let home: String?
    let entries: [RemoteDirectoryEntry]
    let crumbs: [RemoteDirectoryEntry]
    let truncated: Bool

    init(path: String,
         home: String? = nil,
         entries: [RemoteDirectoryEntry],
         crumbs: [RemoteDirectoryEntry] = [],
         truncated: Bool = false) {
        self.path = path
        self.home = home
        self.entries = entries
        self.crumbs = crumbs
        self.truncated = truncated
    }
}

/// 统一远程写动作的进行中键：按会话/工作区查询，或全局新建工作区。
enum RemoteWriteKey: Hashable {
    case session(String)
    case workspace(String)
    case newWorkspace
}

/// 归档被 `workspace/session-active` 拒绝时的确认提示数据（供 UI 弹一次「停止并归档」确认后带 stopActivity:true 重试）。
struct RemoteSessionActivePrompt: Identifiable, Equatable {
    let id: String          // sessionID
    let title: String
    let message: String?    // 服务端 message 可空
    let activity: [AIHubSessionActivity]
}

/// 每个远程档案独立的前端状态：连接状态、只读会话列表与最近一次错误。不含任何密钥/token。
