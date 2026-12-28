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
@MainActor
final class RemoteConnectionState: ObservableObject {
    @Published private(set) var status: RemoteConnectionStatus
    @Published private(set) var sessions: [RemoteSessionRow] = []
    @Published private(set) var workspaceGroups: [RemoteWorkspaceGroup] = []
    /// workspaces 拉取/解析失败时，会话仍照常展示为「未分组」；此处保留可读的降级说明。
    @Published private(set) var workspaceGroupingNotice: String?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var needsRepair = false
    /// 已归档会话（只读列表 + 恢复入口）；归档请求失败只降级提示，不阻塞活跃列表。
    @Published private(set) var archivedSessions: [RemoteSessionRow] = []
    /// 活跃 + 已归档合并后按 `/workspaces` 的 sessionIds 分组：归档行留在原工作区原位，未归属才进「未分组」。
    @Published private(set) var combinedWorkspaceGroups: [RemoteWorkspaceGroup] = []
    @Published private(set) var archivedGroupingNotice: String?
    /// `/workspaces` 的权威工作区项（含无会话工作区、sessionIds 与可用目录）；由每次 listWorkspaces 结果更新。
    @Published private(set) var workspaceItems: [RemoteWorkspaceItem] = []
    /// 已保存凭据的权限位；nil 表示未知（旧宿主/旧凭据无 permissions 字段），不得据此画假能力；不写日志。
    @Published private(set) var grantedPermissions: Set<String>?
    /// 统一远程写动作进行中状态；可用 `isWritePending(sessionID:)` / `isWritePending(workspaceID:)` 查询。
    @Published private(set) var pendingWriteKeys: Set<RemoteWriteKey> = []
    /// 最近一次归档因 `workspace/session-active` 被拒绝时的结构化确认信息；nil 表示无需确认。
    @Published private(set) var sessionActivePrompt: RemoteSessionActivePrompt?
    @Published private(set) var isRestoringSessionID: String?
    /// 统一远程动作提示（保留 archivedAction* 名称兼容根页 `remoteArchivedNotices`；现在覆盖全部写动作与恢复）。
    @Published private(set) var archivedActionError: String?
    @Published private(set) var archivedActionSuccess: String?
    /// 当前线路最近一次公开 /health 延迟探测结果。
    @Published private(set) var currentLineProbe: RemoteLineProbeState = .idle
    /// 最近 3 次真实应答延迟的滚动平均（OpenCode ConnectionCard 口径）；不推断业务在线。
    @Published private(set) var recentLatencies: [Int] = []
    /// 自动选线状态与最佳可达延迟。
    @Published private(set) var isAutoSelecting = false
    @Published private(set) var bestAutoProbe: RemoteLineProbeState = .idle
    @Published private(set) var autoSelectionNotice: String?

    private static let latencyWindow = 3

    var rollingLatencyMS: Int? {
        guard !recentLatencies.isEmpty else { return nil }
        return Int(recentLatencies.reduce(0, +) / recentLatencies.count)
    }

    /// 统一提示别名（与 archivedAction* 同源，便于新调用方使用；不破坏现有根页读取旧名）。
    var actionError: String? { archivedActionError }
    var actionSuccess: String? { archivedActionSuccess }
    var isPerformingWrite: Bool { !pendingWriteKeys.isEmpty }
    /// 远程新建工作区进行中（覆盖 POST workspace/create + 可选 rename + fresh 刷新）。
    var isCreatingWorkspace: Bool { pendingWriteKeys.contains(.newWorkspace) }

    /// 清除统一成功提示（供 frontend 自动隐藏其他非新建会话成功提示）；失败提示保留。
    func clearActionSuccess() {
        archivedActionSuccess = nil
    }

    /// 查询某会话是否有远程写动作在途。
    func isWritePending(sessionID: String) -> Bool {
        pendingWriteKeys.contains(.session(sessionID))
    }

    /// 查询某工作区是否有远程写动作在途。
    func isWritePending(workspaceID: String) -> Bool {
        pendingWriteKeys.contains(.workspace(workspaceID))
    }

    /// 某项权限是否已知具备；nil 表示未知（旧凭据/未载入），调用方应保守处理。
    func permissionGranted(_ permission: String) -> Bool? {
        guard let grantedPermissions else { return nil }
        return grantedPermissions.contains(permission)
    }

    /// 清除「会话运行中，停止并归档确认」提示（弹窗关闭/取消/重试或切换状态后调用）。
    func clearSessionActivePrompt() {
        sessionActivePrompt = nil
    }

    func recordLatency(_ ms: Int) {
        recentLatencies = Array((recentLatencies + [ms]).suffix(Self.latencyWindow))
    }

    private var client: AIHubDirectClient?
    private var loadToken = UUID()
    /// 仅在重新配对/移除/断开时轮换；写后刷新不因普通 loadToken 变化被误判为过期。
    private var sessionGeneration = UUID()
    private var autoSelectGeneration = UUID()

    private enum RemoteRefreshMode {
        case load(priorWasOnline: Bool)
        case writeRefresh
    }

    private enum RemoteRefreshOutcome {
        case success
        case partial(String)
        case needsRepair
        case permissionDenied(String)
        case failed(String)
        case stale
    }

    private enum RefreshValidity {
        case load(UUID)
        case write(UUID)
    }

    private struct ForkRetryToken {
        let requestID: String
        let createdAt: Date
    }

    /// 写后/显式刷新的串行队列尾：每次请求都排在当前尾之后，保证并发刷新不互相吞且写后刷新一定在写成功之后开始。
    private var refreshTail: (id: UUID, task: Task<RemoteRefreshOutcome, Never>)?
    private var forkRetryTokens: [String: ForkRetryToken] = [:]
    /// 插件幂等缓存 5 分钟；这里保守 4 分钟内重试 fork 复用同一 requestId。
    private static let forkRetryTTL: TimeInterval = 240

    init(hasCredential: Bool, grantedPermissions: Set<String>? = nil) {
        self.status = hasCredential ? .disconnected : .unpaired
        self.grantedPermissions = grantedPermissions
    }

    static func permissionSet(from permissions: [String]?) -> Set<String>? {
        guard let permissions else { return nil }
        return Set(permissions)
    }

    private static func permissions(in credentials: AIHubPairedCredentials?) -> Set<String>? {
        guard let credentials else { return nil }
        return permissionSet(from: credentials.permissions)
    }

    func markPaired(profileID: UUID? = nil) {
        loadToken = UUID()
        sessionGeneration = UUID()
        refreshTail = nil
        client = nil
        isLoading = false
        pendingWriteKeys = []
        sessionActivePrompt = nil
        forkRetryTokens = [:]
        sessions = []
        workspaceItems = []
        workspaceGroups = []
        combinedWorkspaceGroups = []
        workspaceGroupingNotice = nil
        archivedSessions = []
        archivedGroupingNotice = nil
        isRestoringSessionID = nil
        archivedActionError = nil
        archivedActionSuccess = nil
        if let profileID {
            grantedPermissions = Self.permissions(in: AIHubPairedCredentials.load(profileID: profileID.uuidString))
        } else {
            grantedPermissions = nil
        }
        currentLineProbe = .idle
        isAutoSelecting = false
        bestAutoProbe = .idle
        recentLatencies = []
        autoSelectionNotice = nil
        autoSelectGeneration = UUID()
        errorMessage = nil
        needsRepair = false
        status = .disconnected
    }

    /// 离开详情页时释放客户端引用；无持久连接，但保留上次 `.online` 与列表作为“上次在线”展示，下次进入重新读取。
    func disconnect() {
        loadToken = UUID()
        sessionGeneration = UUID()
        refreshTail = nil
        client = nil
        isLoading = false
        pendingWriteKeys = []
        sessionActivePrompt = nil
        isRestoringSessionID = nil
        archivedActionError = nil
        archivedActionSuccess = nil
        currentLineProbe = .idle
        isAutoSelecting = false
        autoSelectionNotice = nil
        autoSelectGeneration = UUID()
        if status == .connecting { status = .disconnected }
    }

    /// 当前线路延迟展示（只读探测，不影响 E2EE 状态）；失败仅更新探测状态，不覆盖会话错误。
    func probeCurrentLine(profile: ConnectionProfile) async {
        guard let url = profile.resolvedBaseURL else {
            currentLineProbe = .failed("地址无效")
            return
        }
        currentLineProbe = .measuring
        let instanceId = profile.instanceId ?? AIHubPairedCredentials.load(profileID: profile.id.uuidString)?.instanceId
        switch await AIHubDirectClient.probeHealth(baseURL: url, instanceId: instanceId) {
        case .success(let ms):
            currentLineProbe = .ok(ms)
            recordLatency(ms)
        case .failure(let error):
            currentLineProbe = .failed(Self.shortProbeFailure(error))
        }
    }

    func setCurrentLineProbe(_ probe: RemoteLineProbeState) {
        currentLineProbe = probe
    }

    /// 并发探测全部候选，失败隔离；结果按候选 urlString 索引。中转探测需带 instanceId 路由。
    static func probeLines(_ lines: [RemoteNetworkLine], instanceId: String?) async -> [String: RemoteLineProbeState] {
        return await withTaskGroup(of: (String, RemoteLineProbeState).self) { group in
            for line in lines {
                group.addTask {
                    guard let url = line.url else {
                        return (line.id, RemoteLineProbeState.failed("地址无效"))
                    }
                    switch await AIHubDirectClient.probeHealth(baseURL: url, instanceId: instanceId) {
                    case .success(let ms): return (line.id, RemoteLineProbeState.ok(ms))
                    case .failure(let error):
                        return (line.id, RemoteLineProbeState.failed(shortProbeFailure(error)))
                    }
                }
            }
            var result: [String: RemoteLineProbeState] = [:]
            for await (id, state) in group { result[id] = state }
            return result
        }
    }

    /// 自动模式：直连类（lan/direct/ipv6/nil）优先，直连全不可达才回落到中转/Cloudflare/provider；
    /// 直连恢复时即便当前在中转/Cloudflare 且更快，也会切回直连；25ms 防抖避免同类线路来回切。
    func autoSelectBestLine(profile: ConnectionProfile, registry: ConnectionRegistry) async {
        guard !isAutoSelecting, !isLoading, profile.lineMode == .automatic else { return }
        let token = UUID()
        autoSelectGeneration = token
        isAutoSelecting = true
        autoSelectionNotice = nil
        defer { if autoSelectGeneration == token { isAutoSelecting = false } }

        let lines = profile.resolvedCandidateLines()
        guard !lines.isEmpty else {
            bestAutoProbe = .failed("无可用线路")
            currentLineProbe = .failed("无可用线路")
            return
        }
        bestAutoProbe = .measuring
        let instanceId = profile.instanceId ?? AIHubPairedCredentials.load(profileID: profile.id.uuidString)?.instanceId
        let probes = await Self.probeLines(lines, instanceId: instanceId)
        guard autoSelectGeneration == token, !Task.isCancelled else { return }

        func reachable(_ pool: [RemoteNetworkLine]) -> [(line: RemoteNetworkLine, ms: Int)] {
            return pool.compactMap { line -> (line: RemoteNetworkLine, ms: Int)? in
            guard case .ok(let ms) = probes[line.id] else { return nil }
            return (line, ms)
            }.sorted { $0.ms < $1.ms }
        }

        let directLines = lines.filter { $0.kind == nil || $0.kind == .unknown || $0.kind?.isDirectish == true }
        let fallbackLines = lines.filter {
            guard let kind = $0.kind else { return false }
            return kind == .relay || kind == .cloudflare
        }
        let directReachable = reachable(directLines)
        let fallbackReachable = directReachable.isEmpty ? reachable(fallbackLines) : []
        let candidates = directReachable.isEmpty ? fallbackReachable : directReachable

        guard let best = candidates.first else {
            bestAutoProbe = .failed("无可达线路")
            currentLineProbe = .failed("当前线路不可用")
            return
        }
        bestAutoProbe = .ok(best.ms)
        recordLatency(best.ms)

        let currentURL = profile.resolvedBaseURL?.absoluteString
        var currentMS: Int?
        if let currentURL, case .ok(let ms) = probes[currentURL] { currentMS = ms }
        // 25ms 防抖只在同类最优池内生效；当前若在中转/Cloudflare 而直连已恢复，必须切回直连。
        let hysteresis = 25
        let currentIsInBestPool = candidates.contains { $0.line.urlString == currentURL }
        if currentURL == best.line.urlString
            || (currentIsInBestPool && currentMS.map { $0 - best.ms <= hysteresis } == true) {
            if let currentMS { currentLineProbe = .ok(currentMS) }
            return
        }

        guard registry.setLineMode(profileID: profile.id, mode: .automatic) != nil,
              let updated = registry.selectLine(profileID: profile.id, urlString: best.line.urlString) else { return }
        await load(profile: updated)
        guard !Task.isCancelled else { return }
        currentLineProbe = .ok(best.ms)
        autoSelectionNotice = "已自动切换到 \(best.line.label) · \(best.ms) ms"
    }

    nonisolated fileprivate static func shortProbeFailure(_ error: AIHubDirectError) -> String {
        switch error {
        case .invalidBaseURL:
            return "地址无效"
        case .network(let message):
            if message.contains("超时") || message.contains("拒绝") { return "连接超时" }
            if message.contains("本地网络") { return "本地网络受限" }
            return "离线"
        case .http(let status, _, _, _):
            return "HTTP \(status)"
        default:
            return "探测失败"
        }
    }

    /// 连接成功后拉取电脑最新地址快照并替换候选；失败静默保留旧候选，不阻塞会话加载。
    func refreshConnectionInfo(profile: ConnectionProfile, registry: ConnectionRegistry) async -> ConnectionProfile {
        guard status == .online, let client else { return profile }
        do {
            let reply = try await client.getConnectionInfo()
            guard !Task.isCancelled else { return profile }
            let info = RemoteConnectionInfo.parse(reply)
            return registry.replaceCandidateLines(profileID: profile.id, lines: info.candidateLines()) ?? profile
        } catch {
            return profile
        }
    }

    func load(profile: ConnectionProfile) async {
        guard !isLoading else { return }
        let token = UUID()
        let priorWasOnline = status == .online
        loadToken = token
        isLoading = true
        sessionActivePrompt = nil
        errorMessage = nil
        needsRepair = false
        archivedActionError = nil
        archivedActionSuccess = nil
        autoSelectionNotice = nil
        isAutoSelecting = false
        autoSelectGeneration = UUID()
        defer {
            if loadToken == token { isLoading = false }
        }

        guard let baseURL = profile.resolvedBaseURL else {
            applyLocalCredentialFailure(message: "远程电脑地址无效，请重新配对。")
            return
        }
        guard let credentials = AIHubPairedCredentials.load(profileID: profile.id.uuidString) else {
            applyLocalCredentialFailure(message: nil)
            return
        }

        let client = AIHubDirectClient(baseURL: baseURL, credentials: credentials)
        self.client = client
        grantedPermissions = Self.permissionSet(from: credentials.permissions)
        status = .connecting
        _ = await enqueueRefresh(profile: profile,
                                 validity: .load(token),
                                 fresh: false,
                                 mode: .load(priorWasOnline: priorWasOnline))
    }

    private func applyLocalCredentialFailure(message: String?) {
        client = nil
        sessions = []
        workspaceItems = []
        workspaceGroups = []
        combinedWorkspaceGroups = []
        workspaceGroupingNotice = nil
        archivedSessions = []
        archivedGroupingNotice = nil
        isRestoringSessionID = nil
        grantedPermissions = nil
        status = .unpaired
        needsRepair = true
        errorMessage = message
    }

    private func applyUnrepairableCredentialFailure(_ error: AIHubDirectError) {
        client = nil
        sessions = []
        workspaceItems = []
        workspaceGroups = []
        combinedWorkspaceGroups = []
        workspaceGroupingNotice = nil
        archivedSessions = []
        archivedGroupingNotice = nil
        isRestoringSessionID = nil
        grantedPermissions = nil
        sessionActivePrompt = nil
        status = .unpaired
        needsRepair = true
        errorMessage = error.localizedDescription
    }

    private func isRefreshValid(_ validity: RefreshValidity) -> Bool {
        switch validity {
        case .load(let token):
            return loadToken == token
        case .write(let generation):
            return sessionGeneration == generation
        }
    }

    /// 串行 single-flight 队列：后到的刷新排在已有刷新之后执行，既不丢请求也不互相吞；
    /// 写后刷新在调用时（即写成功后）入队，保证其数据一定在写成功之后才读取。
    private func enqueueRefresh(profile: ConnectionProfile,
                                validity: RefreshValidity,
                                fresh: Bool,
                                mode: RemoteRefreshMode) async -> RemoteRefreshOutcome {
        let previous = refreshTail
        let id = UUID()
        let task = Task<RemoteRefreshOutcome, Never> { @MainActor [weak self] in
            if let previous {
                _ = await previous.task.value
            }
            guard let self else { return .stale }
            guard self.isRefreshValid(validity), !Task.isCancelled else { return .stale }
            return await self.runRefreshPass(profile: profile, fresh: fresh, mode: mode, validity: validity)
        }
        refreshTail = (id: id, task: task)
        let outcome = await task.value
        if let tail = refreshTail, tail.id == id { refreshTail = nil }
        return outcome
    }

    /// 一次权威重读：活跃会话、工作区清单、归档会话（fresh 时三者都带 fresh=1）。
    /// 不设置 `.connecting`，写后刷新不会闪回连接中；失败时按类别保留/更新状态。
    private func runRefreshPass(profile: ConnectionProfile,
                                fresh: Bool,
                                mode: RemoteRefreshMode,
                                validity: RefreshValidity) async -> RemoteRefreshOutcome {
        guard isRefreshValid(validity), !Task.isCancelled else { return .stale }
        guard let client = self.client else {
            let message = "尚未连接电脑。"
            switch mode {
            case .writeRefresh:
                break
            case .load(_):
                status = .offline
                errorMessage = "读取远程会话失败：\(message)"
            }
            return .failed(message)
        }

        do {
            let sessionsReply = try await client.listSessions(fresh: fresh)
            guard isRefreshValid(validity), !Task.isCancelled else { return .stale }
            let rows = try RemoteSessionRow.rows(from: sessionsReply)
            guard isRefreshValid(validity), !Task.isCancelled else { return .stale }

            var workspacesReply: JSONObject?
            var workspaceFailure: String?
            do {
                workspacesReply = try await client.listWorkspaces(fresh: fresh)
            } catch let error as AIHubDirectError {
                if error.requiresRepair { throw error }
                guard isRefreshValid(validity), !Task.isCancelled else { return .stale }
                if case .permissionDenied(let required, let granted, let message) = error {
                    if let granted { grantedPermissions = Set(granted) }
                    workspaceFailure = Self.permissionDeniedText(required: required, message: message)
                } else {
                    workspaceFailure = "工作区列表暂不可用，已按「未分组」显示会话。"
                }
            } catch {
                guard isRefreshValid(validity), !Task.isCancelled else { return .stale }
                workspaceFailure = "工作区列表暂不可用，已按「未分组」显示会话。"
            }
            guard isRefreshValid(validity), !Task.isCancelled else { return .stale }

            var archivedRows: [RemoteSessionRow] = []
            var archivedFailure: String?
            do {
                let archivedReply = try await client.listSessions(archived: true, fresh: fresh)
                guard isRefreshValid(validity), !Task.isCancelled else { return .stale }
                let parsed = try RemoteSessionRow.rows(from: archivedReply)
                let activeIDs = Set(rows.map(\.id))
                archivedRows = parsed.filter { !activeIDs.contains($0.id) }
            } catch let error as AIHubDirectError {
                if error.requiresRepair { throw error }
                guard isRefreshValid(validity), !Task.isCancelled else { return .stale }
                if case .permissionDenied(let required, _, let message) = error {
                    archivedFailure = "归档列表暂不可用：\(Self.permissionDeniedText(required: required, message: message))"
                } else {
                    archivedFailure = "归档列表暂不可用，请稍后重试。"
                }
            } catch {
                guard isRefreshValid(validity), !Task.isCancelled else { return .stale }
                archivedFailure = "归档列表暂不可用，请稍后重试。"
            }
            guard isRefreshValid(validity), !Task.isCancelled else { return .stale }

            let grouping = RemoteWorkspaceGroup.groups(sessions: rows, workspaceReply: workspacesReply)
            let parsedItems = workspacesReply.flatMap { RemoteWorkspaceItem.items(from: $0) } ?? []
            let combined = RemoteWorkspaceGroup.groups(sessions: rows + archivedRows, workspaceReply: workspacesReply)
            guard isRefreshValid(validity), !Task.isCancelled else { return .stale }

            sessions = rows
            workspaceItems = parsedItems
            workspaceGroups = grouping.groups
            if let workspaceFailure {
                workspaceGroupingNotice = workspaceFailure
            } else if grouping.degraded {
                workspaceGroupingNotice = "工作区列表暂不可用，已按「未分组」显示会话。"
            } else {
                workspaceGroupingNotice = nil
            }
            archivedSessions = archivedRows
            archivedGroupingNotice = archivedFailure
            combinedWorkspaceGroups = combined.groups
            status = .online
            errorMessage = nil
            needsRepair = false

            if let workspaceFailure {
                return .partial(workspaceFailure)
            }
            if grouping.degraded {
                return .partial("工作区列表暂不可用，已按「未分组」显示会话。")
            }
            if let archivedFailure {
                return .partial(archivedFailure)
            }
            return .success
        } catch let hub as AIHubDirectError {
            guard isRefreshValid(validity), !Task.isCancelled else { return .stale }
            if hub.requiresRepair {
                applyUnrepairableCredentialFailure(hub)
                return .needsRepair
            }
            if case .permissionDenied(let required, let granted, let message) = hub {
                if let granted { grantedPermissions = Set(granted) }
                let friendly = Self.permissionDeniedText(required: required, message: message)
                needsRepair = false
                switch mode {
                case .writeRefresh:
                    // 保留 online 与现有列表/错误文案，只把权限不足作为刷新失败提示返回。
                    break
                case .load(let priorWasOnline):
                    status = priorWasOnline ? .online : .offline
                    errorMessage = friendly
                    archivedActionSuccess = nil
                    archivedActionError = friendly
                }
                return .permissionDenied(friendly)
            }
            let friendly = Self.refreshFailureText(hub)
            switch mode {
            case .writeRefresh:
                break
            case .load(_):
                status = .offline
                errorMessage = hub.localizedDescription
            }
            return .failed(friendly)
        } catch {
            guard isRefreshValid(validity), !Task.isCancelled else { return .stale }
            let friendly = "刷新远程会话失败：\(error.localizedDescription)"
            switch mode {
            case .writeRefresh:
                break
            case .load(_):
                status = .offline
                errorMessage = friendly
            }
            return .failed(friendly)
        }
    }

    // MARK: - 统一远程写动作

    @discardableResult
    private func prepareWrite(key: RemoteWriteKey) -> Bool {
        guard !pendingWriteKeys.contains(key) else { return false }
        pendingWriteKeys.insert(key)
        sessionActivePrompt = nil
        archivedActionError = nil
        archivedActionSuccess = nil
        return true
    }

    private func endWrite(_ key: RemoteWriteKey) {
        pendingWriteKeys.remove(key)
    }

    private func writeClientOrReportUnavailable() -> AIHubDirectClient? {
        if isLoading || status == .connecting {
            archivedActionSuccess = nil
            archivedActionError = "正在读取远程会话，请稍后再试。"
            return nil
        }
        guard status == .online, !needsRepair, let client else {
            archivedActionSuccess = nil
            archivedActionError = (needsRepair || status == .unpaired)
                ? "设备凭据已失效，请重新配对后再操作。"
                : "当前未连接电脑，无法执行该操作。请先刷新或重试连接。"
            return nil
        }
        return client
    }

    /// 写成功后的统一收尾：保留成功提示（传 nil 则不保留持久成功提示）；再以 fresh=1 串行重读。
    /// 刷新失败不反写为操作失败/回滚。
    private func finishSuccessfulWrite(profile: ConnectionProfile,
                                       generation: UUID,
                                       successText: String?) async {
        guard sessionGeneration == generation, !Task.isCancelled else { return }
        sessionActivePrompt = nil
        archivedActionSuccess = successText
        archivedActionError = nil
        let outcome = await enqueueRefresh(profile: profile,
                                           validity: .write(generation),
                                           fresh: true,
                                           mode: .writeRefresh)
        guard sessionGeneration == generation, !Task.isCancelled else { return }
        switch outcome {
        case .success, .stale:
            break
        case .partial(let message):
            archivedActionError = "操作已在电脑端完成，但刷新远程列表不完整：\(message) 请稍后刷新查看最新状态。"
        case .needsRepair:
            archivedActionError = "操作已在电脑端完成，但重新读取列表时发现凭据已失效，请重新配对后查看最新状态。"
        case .permissionDenied(let message):
            archivedActionError = "操作已在电脑端完成，但刷新远程列表失败：\(message)"
        case .failed(let message):
            archivedActionError = "操作已在电脑端完成，但刷新远程列表失败：\(message) 当前列表可能不是最新，请稍后刷新。"
        }
    }

    private func handleWriteFailure(_ error: Error) {
        // 任何新失败先清掉旧确认提示；archive 收到 sessionActive 时由调用方在提示文案落地后重新设置。
        sessionActivePrompt = nil
        guard let hub = error as? AIHubDirectError else {
            archivedActionError = "操作失败：\(error.localizedDescription)"
            return
        }
        if hub.requiresRepair {
            applyUnrepairableCredentialFailure(hub)
            archivedActionError = hub.localizedDescription
            return
        }
        switch hub {
        case .permissionDenied(let required, let granted, let message):
            if let granted { grantedPermissions = Set(granted) }
            archivedActionError = Self.permissionDeniedText(required: required, message: message)
        case .outsideAllowed(let message):
            archivedActionError = Self.outsideAllowedText(message)
        case .sessionActive(let message, _, let activity):
            archivedActionError = Self.sessionActiveText(message: message, activity: activity)
        case .http(let status, let code, let message, _):
            archivedActionError = Self.friendlyHTTPError(status: status, code: code, message: message)
        case .rateLimited:
            archivedActionError = hub.localizedDescription
        case .network:
            archivedActionError = "操作结果未确认：\(hub.localizedDescription) 请刷新列表确认电脑端状态后再决定是否重试。"
        case .invalidResponse, .decryptionFailed, .unsupportedCompression:
            archivedActionError = "电脑端响应无法确认操作结果：\(hub.localizedDescription) 请刷新列表确认后再决定是否重试。"
        default:
            archivedActionError = hub.localizedDescription
        }
    }

    private static func permissionDeniedText(required: String?, message: String?) -> String {
        let need = required?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !need.isEmpty {
            return "当前配对权限不足，缺少 \(need) 权限。请在电脑端插件把本设备调到「完整」档（或重新以完整权限配对）后再试；已有列表仍保留。"
        }
        if let message {
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return "当前配对权限不足：\(trimmed)" }
        }
        return "当前配对权限不足。请在电脑端插件把本设备调到「完整」档（或重新以完整权限配对）后再试。"
    }

    private static func outsideAllowedText(_ message: String?) -> String {
        if let message {
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return "路径受限：\(trimmed) 请选择电脑允许区内的目录。" }
        }
        return "路径受限：该目录不在电脑允许访问的范围内，请选择允许区内的目录。"
    }

    private static func sessionActiveText(message: String?, activity: [AIHubSessionActivity]) -> String {
        let summary = activity.map(\.summaryText).joined(separator: "、")
        if !summary.isEmpty {
            return "这个会话仍在运行（\(summary)），无法直接归档。请确认后使用「停止并归档」。"
        }
        if let message {
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return "这个会话仍在运行：\(trimmed) 请确认后使用「停止并归档」。" }
        }
        return "这个会话仍在运行，无法直接归档。请确认后使用「停止并归档」。"
    }

    private static func friendlyHTTPError(status: Int, code: String?, message: String?) -> String {
        let normalized = (code ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let trimmedMessage = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if status == 404 || normalized.contains("not-found") {
            if normalized.hasPrefix("workspace") {
                return "工作区不存在，可能已在电脑端删除，请刷新后重试。"
            }
            if normalized.hasPrefix("session") || normalized == "not-found" {
                return "会话不存在，可能已在电脑端删除，请刷新后重试。"
            }
            return "目标不存在，可能已在电脑端删除，请刷新后重试。"
        }
        if normalized == "gateway/bad-request" || normalized == "bad-request" {
            return "请求无效，电脑端拒绝了该操作。" + (trimmedMessage.isEmpty ? "" : "（\(trimmedMessage)）")
        }
        if normalized == "workspace/environment-unsupported" {
            return "当前电脑端宿主不支持多目录工作区，无法添加目录。"
        }
        if normalized == "workspace/invalid-path" {
            return "目录路径无效或不在允许范围内，请重新选择远程目录。"
        }
        if normalized == "directory-picker/unreadable" {
            return "无法读取该目录，可能不存在或没有访问权限。"
        }
        if normalized == "directory-picker/exists" {
            return "同名文件夹已存在，请换一个名称。"
        }
        if normalized == "directory-picker/create-failed" {
            return "无法创建文件夹，请检查名称或目录权限后重试。"
        }
        if normalized == "directory-picker/unavailable" {
            return "当前电脑端宿主不支持目录浏览。"
        }
        if normalized == "workspace-update-failed" || normalized == "workspace-update" {
            return "电脑端更新工作区目录失败。" + (trimmedMessage.isEmpty ? "" : "（\(trimmedMessage)）")
        }
        if normalized == "session/title-invalid" {
            return "会话标题无效，请修改后重试。"
        }
        if normalized == "session/fork-unavailable" {
            return "当前会话暂时无法分叉，请稍后重试。"
        }
        if normalized == "session/migration-required" {
            return "这个会话需要先在电脑端升级后才能分叉。"
        }
        if normalized == "session/workspace-attach-failed" {
            return "电脑端无法把分叉出的会话挂到原工作区，请稍后重试或检查电脑端状态。"
        }
        if status == 403 {
            return "电脑端拒绝了该操作（403）。" + (trimmedMessage.isEmpty ? "" : "（\(trimmedMessage)）")
        }
        if status >= 500 {
            return "电脑端暂时无法完成该操作（HTTP \(status)），请稍后重试。"
        }
        if !trimmedMessage.isEmpty { return trimmedMessage }
        if !normalized.isEmpty { return "请求失败（\(normalized)）。" }
        return "请求失败（HTTP \(status)）。"
    }

    private static func refreshFailureText(_ error: AIHubDirectError) -> String {
        switch error {
        case .http(let status, let code, let message, _):
            return friendlyHTTPError(status: status, code: code, message: message)
        default:
            return error.localizedDescription
        }
    }

    private static func isAmbiguousWriteFailure(_ error: AIHubDirectError) -> Bool {
        switch error {
        case .network, .invalidResponse, .decryptionFailed, .unsupportedCompression, .rateLimited:
            return true
        case .http(let status, _, _, _):
            return status >= 500
        default:
            return false
        }
    }

    /// 供组合操作（如创建后改名失败）复用现有中文错误分类，不写状态/日志。
    private static func writeFailureSummary(_ error: Error) -> String {
        guard let hub = error as? AIHubDirectError else {
            return error.localizedDescription
        }
        switch hub {
        case .permissionDenied(let required, _, let message):
            return permissionDeniedText(required: required, message: message)
        case .outsideAllowed(let message):
            return outsideAllowedText(message)
        case .sessionActive(let message, _, let activity):
            return sessionActiveText(message: message, activity: activity)
        case .http(let status, let code, let message, _):
            return friendlyHTTPError(status: status, code: code, message: message)
        default:
            return hub.localizedDescription
        }
    }

    private func sessionTitle(for sessionID: String) -> String? {
        if let row = sessions.first(where: { $0.id == sessionID }) { return row.title }
        if let row = archivedSessions.first(where: { $0.id == sessionID }) { return row.title }
        return nil
    }

    private func mapAllSessionRows(_ transform: (RemoteSessionRow) -> RemoteSessionRow) {
        sessions = sessions.map(transform)
        archivedSessions = archivedSessions.map(transform)
        workspaceGroups = workspaceGroups.map { $0.replacingSessions($0.sessions.map(transform)) }
        combinedWorkspaceGroups = combinedWorkspaceGroups.map { $0.replacingSessions($0.sessions.map(transform)) }
    }

    private func applyLocalSessionTitle(sessionID: String, title: String) {
        mapAllSessionRows { row in
            row.id == sessionID ? row.with(title: title) : row
        }
    }

    private func applyLocalPinned(_ pinnedIDs: [String]) {
        let pinnedSet = Set(pinnedIDs)
        mapAllSessionRows { row in
            row.with(pinned: pinnedSet.contains(row.id))
        }
    }

    private func applyLocalArchivedRemoval(sessionID: String) {
        sessions.removeAll { $0.id == sessionID }
        workspaceGroups = workspaceGroups.compactMap { group in
            let remaining = group.sessions.filter { $0.id != sessionID }
            return remaining.isEmpty ? nil : group.replacingSessions(remaining)
        }
        combinedWorkspaceGroups = combinedWorkspaceGroups.compactMap { group in
            let remaining = group.sessions.filter { $0.id != sessionID }
            return remaining.isEmpty ? nil : group.replacingSessions(remaining)
        }
    }

    private func applyLocalUnarchivedRemoval(sessionID: String) {
        archivedSessions.removeAll { $0.id == sessionID }
        combinedWorkspaceGroups = combinedWorkspaceGroups.compactMap { group in
            let remaining = group.sessions.filter { $0.id != sessionID }
            return remaining.isEmpty ? nil : group.replacingSessions(remaining)
        }
    }

    private func applyLocalWorkspaceTitle(workspaceID: String, title: String) {
        if let index = workspaceItems.firstIndex(where: { $0.id == workspaceID }) {
            workspaceItems[index] = workspaceItems[index].with(title: title)
        }
        workspaceGroups = workspaceGroups.map { $0.id == workspaceID ? $0.replacingTitle(title) : $0 }
        combinedWorkspaceGroups = combinedWorkspaceGroups.map { $0.id == workspaceID ? $0.replacingTitle(title) : $0 }
    }

    /// 重命名会话（input）。成功返回 true；失败保留 online/列表并给中文提示。
    @discardableResult
    func renameSession(sessionID: String, title: String, profile: ConnectionProfile) async -> Bool {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            archivedActionSuccess = nil
            archivedActionError = "会话标题不能为空。"
            return false
        }
        let key = RemoteWriteKey.session(sessionID)
        guard prepareWrite(key: key) else { return false }
        defer { endWrite(key) }
        guard let client = writeClientOrReportUnavailable() else { return false }
        let generation = sessionGeneration
        do {
            let reply = try await client.renameSession(sessionId: sessionID, title: trimmedTitle)
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            let replyTitle = (reply["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized: String
            if let replyTitle, !replyTitle.isEmpty { normalized = replyTitle } else { normalized = trimmedTitle }
            applyLocalSessionTitle(sessionID: sessionID, title: normalized)
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: "已将会话重命名为「\(normalized)」。")
            return true
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            handleWriteFailure(error)
            return false
        }
    }

    /// 分叉会话（dispatch，唯一非幂等写）。成功返回子会话 id；失败/刷新失败不产生子 id。
    /// 同一源会话的未确认/失败重试在 4 分钟内复用同一 requestId（插件幂等缓存 5 分钟），避免重复创建子会话。
    @discardableResult
    func forkSession(sessionID: String, profile: ConnectionProfile) async -> String? {
        let key = RemoteWriteKey.session(sessionID)
        guard prepareWrite(key: key) else { return nil }
        defer { endWrite(key) }
        guard let client = writeClientOrReportUnavailable() else { return nil }
        let generation = sessionGeneration
        let now = Date()
        let requestID: String
        if let token = forkRetryTokens[sessionID], now.timeIntervalSince(token.createdAt) < Self.forkRetryTTL {
            requestID = token.requestID
        } else {
            requestID = UUID().uuidString
            forkRetryTokens[sessionID] = ForkRetryToken(requestID: requestID, createdAt: now)
        }
        do {
            let reply = try await client.forkSession(sessionId: sessionID, requestId: requestID)
            guard sessionGeneration == generation, !Task.isCancelled else { return nil }
            guard let rawChild = reply["sessionId"] as? String,
                  !rawChild.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                // 保留同一 requestId，重试拿回同一结果，不会重复创建子会话。
                archivedActionSuccess = nil
                archivedActionError = "电脑端已返回分叉结果，但缺少新会话 ID。请稍后重试（会复用同一请求编号，不会重复分叉）。"
                return nil
            }
            let childID = rawChild.trimmingCharacters(in: .whitespacesAndNewlines)
            forkRetryTokens.removeValue(forKey: sessionID)
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: "已分叉出新会话（\(childID)）。")
            return childID
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return nil }
            if let hub = error as? AIHubDirectError, !Self.isAmbiguousWriteFailure(hub) {
                forkRetryTokens.removeValue(forKey: sessionID)
            }
            handleWriteFailure(error)
            return nil
        }
    }

    /// 置顶/取消置顶会话（files.write）。成功返回 true；回复中的完整 pinnedSessionIds 先本地应用再 fresh 重读。
    @discardableResult
    func setSessionPinned(_ pinned: Bool, sessionID: String, profile: ConnectionProfile) async -> Bool {
        let key = RemoteWriteKey.session(sessionID)
        guard prepareWrite(key: key) else { return false }
        defer { endWrite(key) }
        guard let client = writeClientOrReportUnavailable() else { return false }
        let generation = sessionGeneration
        do {
            let reply: JSONObject
            if pinned {
                reply = try await client.pinSession(sessionId: sessionID)
            } else {
                reply = try await client.unpinSession(sessionId: sessionID)
            }
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            if let pinnedIDs = reply["pinnedSessionIds"] as? [String] {
                applyLocalPinned(pinnedIDs)
            }
            let title = sessionTitle(for: sessionID) ?? "会话"
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: pinned ? "已置顶「\(title)」。" : "已取消置顶「\(title)」。")
            return true
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            handleWriteFailure(error)
            return false
        }
    }

    /// 归档会话（files.write）。`stopActivity` 仅 true 时发送；运行中未带会收到 sessionActive 提示，由 UI 先确认后再带 true 重试。
    @discardableResult
    func archiveSession(sessionID: String,
                        stopActivity: Bool = false,
                        profile: ConnectionProfile) async -> Bool {
        let key = RemoteWriteKey.session(sessionID)
        guard prepareWrite(key: key) else { return false }
        defer { endWrite(key) }
        guard let client = writeClientOrReportUnavailable() else { return false }
        let generation = sessionGeneration
        let title = sessionTitle(for: sessionID) ?? "会话"
        do {
            _ = try await client.archiveSession(sessionId: sessionID, stopActivity: stopActivity)
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            applyLocalArchivedRemoval(sessionID: sessionID)
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: stopActivity
                                            ? "已停止运行中的任务并归档「\(title)」。"
                                            : "已归档「\(title)」。")
            return true
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            handleWriteFailure(error)
            if let hub = error as? AIHubDirectError,
               case .sessionActive(let message, _, let activity) = hub {
                sessionActivePrompt = RemoteSessionActivePrompt(id: sessionID,
                                                                  title: title,
                                                                  message: message,
                                                                  activity: activity)
            }
            return false
        }
    }

    /// 恢复单个归档会话（files.write，复用现有入口签名）；成功后本地移除该归档行并 fresh 重读活跃+归档。
    func restoreArchivedSession(_ row: RemoteSessionRow, profile: ConnectionProfile) async {
        guard isRestoringSessionID == nil else { return }
        let key = RemoteWriteKey.session(row.id)
        guard prepareWrite(key: key) else { return }
        isRestoringSessionID = row.id
        defer {
            endWrite(key)
            if isRestoringSessionID == row.id { isRestoringSessionID = nil }
        }
        guard let client = writeClientOrReportUnavailable() else { return }
        let generation = sessionGeneration
        do {
            _ = try await client.unarchiveSession(sessionId: row.id)
            guard sessionGeneration == generation, !Task.isCancelled else { return }
            applyLocalUnarchivedRemoval(sessionID: row.id)
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: "已恢复「\(row.title)」，现可在会话列表中打开。")
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return }
            handleWriteFailure(error)
        }
    }

    /// 重命名工作区（files.write）。成功返回 true。
    @discardableResult
    func renameWorkspace(workspaceID: String,
                         title: String,
                         profile: ConnectionProfile) async -> Bool {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            archivedActionSuccess = nil
            archivedActionError = "工作区名称不能为空。"
            return false
        }
        let key = RemoteWriteKey.workspace(workspaceID)
        guard prepareWrite(key: key) else { return false }
        defer { endWrite(key) }
        guard let client = writeClientOrReportUnavailable() else { return false }
        let generation = sessionGeneration
        let oldTitle = workspaceItems.first(where: { $0.id == workspaceID })?.title ?? "工作区"
        do {
            let reply = try await client.renameWorkspace(workspaceId: workspaceID, title: trimmedTitle)
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            let replyTitle = ((reply["workspace"] as? JSONObject)?["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized: String
            if let replyTitle, !replyTitle.isEmpty { normalized = replyTitle } else { normalized = trimmedTitle }
            applyLocalWorkspaceTitle(workspaceID: workspaceID, title: normalized)
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: "已将工作区「\(oldTitle)」重命名为「\(normalized)」。")
            return true
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            handleWriteFailure(error)
            return false
        }
    }

    /// 删除工作区登记（files.write）；只删工作区记录，目录/会话/归档集合保留，会话按 fresh 结果落「未分组」。
    @discardableResult
    func deleteWorkspace(workspaceID: String, profile: ConnectionProfile) async -> Bool {
        let key = RemoteWriteKey.workspace(workspaceID)
        guard prepareWrite(key: key) else { return false }
        defer { endWrite(key) }
        guard let client = writeClientOrReportUnavailable() else { return false }
        let generation = sessionGeneration
        let title = workspaceItems.first(where: { $0.id == workspaceID })?.title ?? "工作区"
        do {
            _ = try await client.deleteWorkspace(workspaceId: workspaceID)
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            workspaceItems.removeAll { $0.id == workspaceID }
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: "已删除工作区「\(title)」，目录和会话仍保留。")
            return true
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            handleWriteFailure(error)
            return false
        }
    }

    /// 给工作区添加目录（files.write，path 必须绝对路径）。结果以响应的 `directories` 为准（不依赖可能为空的 `workspace`）。
    @discardableResult
    func addWorkspaceDirectory(workspaceID: String,
                               path: String,
                               profile: ConnectionProfile) async -> Bool {
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            archivedActionSuccess = nil
            archivedActionError = "目录路径不能为空。"
            return false
        }
        let key = RemoteWriteKey.workspace(workspaceID)
        guard prepareWrite(key: key) else { return false }
        defer { endWrite(key) }
        guard let client = writeClientOrReportUnavailable() else { return false }
        let generation = sessionGeneration
        do {
            let reply = try await client.addWorkspaceDirectory(workspaceId: workspaceID, path: path)
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            if let raw = reply["directories"] as? [Any] {
                let directories = raw.compactMap { $0 as? String }
                if let index = workspaceItems.firstIndex(where: { $0.id == workspaceID }) {
                    workspaceItems[index] = workspaceItems[index].with(directories: directories)
                }
            }
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: "已将目录「\(trimmedPath)」添加到工作区。")
            return true
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            handleWriteFailure(error)
            return false
        }
    }

    /// 在指定远程工作区新建空白会话（dispatch）。pending 期间工作区 `+` 可显示转圈并防重复。
    /// 成功返回真实 sessionId 构造的新行（不写入 sessions 假列表），随后由 finishSuccessfulWrite 做 fresh=1 三读；
    /// 响应缺少 sessionId 时保留“结果不确定”语义：给明确失败提示并返回 nil。
    @discardableResult
    func createSession(workspaceID: String, profile: ConnectionProfile) async -> RemoteSessionRow? {
        let key = RemoteWriteKey.workspace(workspaceID)
        guard prepareWrite(key: key) else { return nil }
        defer { endWrite(key) }
        guard let client = writeClientOrReportUnavailable() else { return nil }
        let generation = sessionGeneration
        let workspaceTitle = workspaceItems.first(where: { $0.id == workspaceID })?.title ?? "工作区"
        do {
            let reply = try await client.newSession(workspaceId: workspaceID)
            guard sessionGeneration == generation, !Task.isCancelled else { return nil }
            guard let rawSessionID = reply["sessionId"] as? String else {
                archivedActionSuccess = nil
                archivedActionError = "电脑端已返回新建结果，但缺少新会话 ID。请刷新列表确认会话是否已创建，再决定是否重试。"
                return nil
            }
            let sessionID = rawSessionID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sessionID.isEmpty else {
                archivedActionSuccess = nil
                archivedActionError = "电脑端已返回新建结果，但缺少新会话 ID。请刷新列表确认会话是否已创建，再决定是否重试。"
                return nil
            }
            let row = RemoteSessionRow(id: sessionID,
                                       title: "新会话",
                                       running: false,
                                       updatedAt: nil,
                                       preview: nil,
                                       pinned: false,
                                       pendingInteraction: nil)
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: nil)
            return row
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return nil }
            handleWriteFailure(error)
            return nil
        }
    }

    // MARK: - 目录浏览 / 新建目录 / 新建工作区

    /// 目录读取/建目录共用客户端检查：仅在线且 client 就绪时可用；不置 needsRepair、不清列表、不改提示。
    /// 离线/凭据失效抛出明确 AIHubDirectError，由 frontend 展示真实错误。
    private func directoryClientOrThrow() throws -> AIHubDirectClient {
        if isLoading || status == .connecting {
            throw AIHubDirectError.network("正在连接电脑，请稍后再试。")
        }
        if needsRepair || status == .unpaired {
            throw AIHubDirectError.invalidCredentials
        }
        guard status == .online, let client else {
            throw AIHubDirectError.network("当前未连接电脑，请先刷新远程会话后再试。")
        }
        return client
    }

    private static func directoryFallbackName(for path: String) -> String {
        let parts = path.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        if let last = parts.last, !last.isEmpty { return String(last) }
        return path
    }

    /// 解析 `listing.entries` / `listing.crumbs`：真实目录项只有 `{name,path,hidden}`（均为目录）；
    /// 若出现显式 isDirectory=false 或 type 非目录则过滤。保留路径/名称原样（含尾部空格）。
    private static func directoryEntries(from rawEntries: [JSONObject], fallbackIsDirectory: Bool) -> [RemoteDirectoryEntry] {
        var result: [RemoteDirectoryEntry] = []
        var seen = Set<String>()
        for raw in rawEntries {
            if let isDir = raw["isDirectory"] as? Bool, !isDir { continue }
            if let type = (raw["type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !type.isEmpty, type != "directory", type != "dir" {
                continue
            }
            guard let path = raw["path"] as? String,
                  !path.isEmpty,
                  !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            guard seen.insert(path).inserted else { continue }
            let rawName = (raw["name"] as? String) ?? ""
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? Self.directoryFallbackName(for: path)
                : rawName
            let hidden = (raw["hidden"] as? Bool) ?? false
            result.append(RemoteDirectoryEntry(id: path,
                                               name: name,
                                               path: path,
                                               isDirectory: fallbackIsDirectory,
                                               isHidden: hidden))
        }
        return result
    }

    /// GET `/directory/roots`（files.read）：只读目录根；错误原样抛出，不置 needsRepair/不清列表。
    func fetchDirectoryRoots(profile: ConnectionProfile) async throws -> [RemoteDirectoryRoot] {
        let client = try directoryClientOrThrow()
        let reply = try await client.directoryRoots()
        guard let rawRoots = reply["roots"] as? [JSONObject] else {
            throw AIHubDirectError.invalidResponse
        }
        var roots: [RemoteDirectoryRoot] = []
        var seen = Set<String>()
        for raw in rawRoots {
            guard let path = raw["path"] as? String,
                  !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seen.insert(path).inserted else { continue }
            let rawName = (raw["name"] as? String) ?? ""
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? Self.directoryFallbackName(for: path)
                : rawName
            roots.append(RemoteDirectoryRoot(id: path, name: name, path: path))
        }
        return roots
    }

    /// GET `/directory/list?path=…`（files.read）：返回一层目录（仅目录项；保留 hidden 标记）。
    /// 错误原样抛出，不置 needsRepair/不清列表。
    func fetchDirectoryListing(path: String?, profile: ConnectionProfile) async throws -> RemoteDirectoryListing {
        let client = try directoryClientOrThrow()
        let reply = try await client.listDirectory(path: path)
        guard let listing = reply["listing"] as? JSONObject,
              let rawPath = listing["path"] as? String,
              !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIHubDirectError.invalidResponse
        }
        guard let rawEntries = listing["entries"] as? [JSONObject] else {
            throw AIHubDirectError.invalidResponse
        }
        let rawHome = (listing["home"] as? String) ?? ""
        let home = rawHome.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : rawHome
        let rawCrumbs = (listing["crumbs"] as? [JSONObject]) ?? []
        let entries = Self.directoryEntries(from: rawEntries, fallbackIsDirectory: true)
        let crumbs = Self.directoryEntries(from: rawCrumbs, fallbackIsDirectory: true)
        let truncated = (listing["truncated"] as? Bool) ?? false
        return RemoteDirectoryListing(path: rawPath,
                                      home: home,
                                      entries: entries,
                                      crumbs: crumbs,
                                      truncated: truncated)
    }

    /// POST `/directory/create`（files.write）：在 parentPath 下建一个子文件夹，返回新建目录的远程绝对路径。
    /// 失败原样抛 AIHubDirectError（401/403 permission-denied / directory-picker/exists 等由 UI 展示）。
    func createRemoteDirectory(parentPath: String, name: String, profile: ConnectionProfile) async throws -> String {
        let client = try directoryClientOrThrow()
        let reply = try await client.createDirectory(path: parentPath, name: name)
        guard let createdPath = reply["path"] as? String,
              !createdPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIHubDirectError.invalidResponse
        }
        return createdPath
    }

    /// 把远程目录采纳为新工作区（files.write）：POST workspace/create，可选随后 renameWorkspace。
    /// 返回最新 workspaceItems 中的项（fresh 刷新失败则返回本地构造项，不丢已创建事实）。
    /// rename 失败策略：工作区**已创建**，不谎报改名成功；返回已创建工作区并保留成功提示 + 追加明确改名失败错误。
    @discardableResult
    func createWorkspace(path: String, title: String?, profile: ConnectionProfile) async -> RemoteWorkspaceItem? {
        let key = RemoteWriteKey.newWorkspace
        guard prepareWrite(key: key) else { return nil }
        defer { endWrite(key) }
        guard let client = writeClientOrReportUnavailable() else { return nil }
        let generation = sessionGeneration
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        do {
            let reply = try await client.createWorkspace(path: path)
            guard sessionGeneration == generation, !Task.isCancelled else { return nil }
            guard let workspaceObject = reply["workspace"] as? JSONObject,
                  let createdItem = RemoteWorkspaceItem.item(from: workspaceObject, fallbackPath: path) else {
                archivedActionSuccess = nil
                archivedActionError = "电脑端已返回创建工作区结果，但缺少工作区信息。请刷新工作区列表确认是否已创建，再决定是否重试。"
                return nil
            }
            var localItem = createdItem
            var renameFailureSummary: String?
            if !trimmedTitle.isEmpty, trimmedTitle != createdItem.title {
                do {
                    let renameReply = try await client.renameWorkspace(workspaceId: createdItem.id,
                                                                       title: trimmedTitle)
                    guard sessionGeneration == generation, !Task.isCancelled else { return createdItem }
                    let replyTitle = ((renameReply["workspace"] as? JSONObject)?["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolvedTitle: String
                    if let replyTitle, !replyTitle.isEmpty {
                        resolvedTitle = replyTitle
                    } else {
                        resolvedTitle = trimmedTitle
                    }
                    localItem = createdItem.with(title: resolvedTitle)
                } catch {
                    guard sessionGeneration == generation, !Task.isCancelled else { return createdItem }
                    renameFailureSummary = Self.writeFailureSummary(error)
                    if let hub = error as? AIHubDirectError, hub.requiresRepair {
                        applyUnrepairableCredentialFailure(hub)
                    }
                }
            }
            let successText = (trimmedTitle.isEmpty || renameFailureSummary != nil)
                ? "已创建工作区「\(createdItem.title)」。"
                : "已创建工作区「\(localItem.title)」。"
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: successText)
            guard sessionGeneration == generation, !Task.isCancelled else { return localItem }
            if let renameFailureSummary {
                let renameNotice = "工作区已创建（当前名称「\(createdItem.title)」），但重命名失败：\(renameFailureSummary)"
                if let existing = archivedActionError, !existing.isEmpty {
                    archivedActionError = "\(renameNotice) \(existing)"
                } else {
                    archivedActionError = renameNotice
                }
            }
            if let latest = workspaceItems.first(where: { $0.id == createdItem.id }) {
                return latest
            }
            return localItem
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return nil }
            handleWriteFailure(error)
            return nil
        }
    }
}

@MainActor
final class ConnectionRegistry: ObservableObject {
    @Published private(set) var profiles: [ConnectionProfile] = []
    private var states: [UUID: RemoteConnectionState] = [:]
    private let defaultsKey = "harness-mobile.remote-profiles.v1"

    init() { load() }

    func state(for id: UUID) -> RemoteConnectionState {
        if let existing = states[id] { return existing }
        let credentials = AIHubPairedCredentials.load(profileID: id.uuidString)
        let created = RemoteConnectionState(hasCredential: credentials != nil,
                                            grantedPermissions: RemoteConnectionState.permissionSet(from: credentials?.permissions))
        states[id] = created
        return created
    }

    /// 配对前确定目标档案 id：优先同一实例号，其次同一基址（含旧档案）；否则新 id。
    func targetProfileID(instanceId: String, baseURL: URL) -> UUID {
        let normalized = AIHubDirectAddress.normalizedBaseURL(from: baseURL.absoluteString)?.absoluteString
            ?? baseURL.absoluteString
        if let existing = profiles.first(where: { $0.instanceId == instanceId })
            ?? profiles.first(where: { $0.resolvedBaseURL?.absoluteString == normalized }) {
            return existing.id
        }
        return UUID()
    }

    @discardableResult
    func upsertPaired(profileID: UUID,
                      name: String,
                      baseURL: URL,
                      instanceId: String,
                      candidates: [AIHubPairingCandidate] = []) -> ConnectionProfile {
        let normalized = AIHubDirectAddress.normalizedBaseURL(from: baseURL.absoluteString) ?? baseURL
        let host = normalized.host ?? baseURL.host ?? ""
        let scheme = normalized.scheme?.lowercased() ?? "http"
        let port = normalized.port ?? (scheme == "https" ? 443 : 80)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? "远程电脑" : trimmedName
        let pairedAt = Date().timeIntervalSince1970
        var lines = RemoteNetworkLine.lines(from: candidates)
        if lines.isEmpty {
            lines = RemoteNetworkLine.lines(from: [AIHubPairingCandidate(url: normalized,
                                                                        urlString: normalized.absoluteString,
                                                                        label: "当前线路")])
        } else if !lines.contains(where: { $0.urlString == normalized.absoluteString }) {
            lines.append(RemoteNetworkLine(urlString: normalized.absoluteString, label: "当前线路"))
        }

        if let index = profiles.firstIndex(where: { $0.id == profileID }) {
            profiles[index].name = displayName
            profiles[index].host = host
            profiles[index].port = port
            profiles[index].baseURLString = normalized.absoluteString
            profiles[index].instanceId = instanceId
            profiles[index].pairedAt = pairedAt
            profiles[index].candidateLines = lines
            save()
            state(for: profileID).markPaired(profileID: profileID)
            return profiles[index]
        }

        let profile = ConnectionProfile(id: profileID,
                                        name: displayName,
                                        host: host,
                                        port: port,
                                        baseURLString: normalized.absoluteString,
                                        instanceId: instanceId,
                                        pairedAt: pairedAt,
                                        candidateLines: lines)
        profiles.append(profile)
        save()
        state(for: profileID).markPaired(profileID: profileID)
        return profile
    }

    /// 手动切换同一台电脑的直连线路：只改 baseURL/host/port，不动 Keychain 凭据与 instanceId。
    func selectLine(profileID: UUID,
                    urlString: String,
                    mode: RemoteNetworkSelectionMode? = nil) -> ConnectionProfile? {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }),
              let url = AIHubDirectAddress.normalizedBaseURL(from: urlString) else { return nil }
        let scheme = url.scheme?.lowercased() ?? "http"
        profiles[index].baseURLString = url.absoluteString
        profiles[index].host = url.host ?? ""
        profiles[index].port = url.port ?? (scheme == "https" ? 443 : 80)
        if let mode { profiles[index].lineMode = mode }
        save()
        return profiles[index]
    }

    /// 只更新自动/手动模式；不触碰当前线路地址或 Keychain 凭据。
    func setLineMode(profileID: UUID, mode: RemoteNetworkSelectionMode) -> ConnectionProfile? {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return nil }
        profiles[index].lineMode = mode
        save()
        return profiles[index]
    }

    /// 用 /connection-info 的最新地址替换候选（并保留当前 baseURL），不动 baseURL/lineMode/凭据。
    func replaceCandidateLines(profileID: UUID, lines: [RemoteNetworkLine]) -> ConnectionProfile? {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return nil }
        var merged: [RemoteNetworkLine] = []
        var seen = Set<String>()
        func append(_ line: RemoteNetworkLine) {
            guard let url = AIHubDirectAddress.normalizedBaseURL(from: line.urlString),
                  seen.insert(url.absoluteString).inserted else { return }
            merged.append(RemoteNetworkLine(urlString: url.absoluteString,
                                            label: line.label,
                                            kind: line.kind))
        }
        for line in lines { append(line) }
        if let current = profiles[index].resolvedBaseURL {
            let currentURL = current.absoluteString
            let existing = lines.first(where: { $0.urlString == currentURL })
            append(RemoteNetworkLine(urlString: currentURL,
                                     label: existing?.label ?? "当前线路",
                                     kind: existing?.kind ?? ConnectionProfile.inferKind(from: existing?.label ?? "")))
        }
        profiles[index].candidateLines = merged
        save()
        return profiles[index]
    }

    /// 兼容旧调用：仅添加未配对档案，不联网。新界面只通过配对流程添加。
    func add(name: String, host: String, port: Int) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedHost.isEmpty else { return }
        profiles.append(ConnectionProfile(name: trimmedName, host: trimmedHost, port: port))
        save()
    }

    func remove(at offsets: IndexSet) {
        for profile in offsets.compactMap({ profiles.indices.contains($0) ? profiles[$0] : nil }) {
            states.removeValue(forKey: profile.id)
            AIHubPairedCredentials.delete(profileID: profile.id.uuidString)
        }
        profiles.remove(atOffsets: offsets)
        save()
    }

    func remove(profileID: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        let profile = profiles[index]
        states.removeValue(forKey: profile.id)
        AIHubPairedCredentials.delete(profileID: profile.id.uuidString)
        profiles.remove(at: index)
        save()
    }

    /// 只改用户起的电脑显示名，不触碰地址、线路或凭据。
    func rename(profileID: UUID, to rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        profiles[index].name = name
        save()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([ConnectionProfile].self, from: data) else { return }
        profiles = decoded
    }

    private func save() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}

struct RemoteConnectionsView: View {
    @StateObject private var registry = ConnectionRegistry()
    let remoteDrafts: RemoteChatDraftStore
    /// 远程聊天页顶部「本机」快捷入口：只切到本机 Tab，不改变本机/远程各自的页面栈。
    var onSwitchToLocal: (() -> Void)? = nil
    @State private var showPairing = false

    init(remoteDrafts: RemoteChatDraftStore, onSwitchToLocal: (() -> Void)? = nil) {
        self.remoteDrafts = remoteDrafts
        self.onSwitchToLocal = onSwitchToLocal
    }

    var body: some View {
        NavigationStack {
            Group {
                if registry.profiles.isEmpty {
                    emptyState
                } else {
                    profileList
                }
            }
            .navigationTitle("远程")
            .navigationBarTitleDisplayMode(.large)
            .hmEnableInteractivePop()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        HMHaptics.tap()
                        showPairing = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("配对远程电脑")
                }
            }
            .sheet(isPresented: $showPairing) {
                AIHubPairingSheet(registry: registry)
            }
            .tint(HMColor.accent)
        }
    }

    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 12) {
                HMStateCard(
                    icon: "desktopcomputer",
                    title: "直连远程电脑",
                    message: "扫描电脑面板上的 AI Hub 配对二维码，或粘贴配对链接，完成加密配对后即可只读查看远程会话列表。",
                    tint: HMColor.accent,
                    actionTitle: "配对远程电脑",
                    action: { showPairing = true }
                )
                HMNotice(text: "只接受局域网、VPN 或手填的 HTTP/HTTPS 直连地址；中转与 TCP 线路不在当前版本支持范围。配对成功后二维码即失效。", tone: .info, icon: "wifi")
            }
            .padding(.horizontal, HMMetrics.pagePadding)
            .padding(.top, 30)
            .padding(.bottom, 28)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
    }

    private var profileList: some View {
        List {
            Section {
                ForEach(registry.profiles) { profile in
                    NavigationLink {
                        RemoteConnectionDetailView(profile: profile,
                                                   state: registry.state(for: profile.id),
                                                   registry: registry,
                                                   remoteDrafts: remoteDrafts,
                                                   onSwitchToLocal: onSwitchToLocal)
                    } label: {
                        RemoteProfileRow(profile: profile, state: registry.state(for: profile.id))
                    }
                }
                .onDelete { offsets in
                    let removedIDs = Set(offsets.compactMap { index -> UUID? in
                        registry.profiles.indices.contains(index) ? registry.profiles[index].id : nil
                    })
                    registry.remove(at: offsets)
                    for id in removedIDs { remoteDrafts.removeProfileDrafts(id) }
                }
            } header: {
                HMSectionLabel(title: "已配对 / 已保存的电脑")
            } footer: {
                Text("设备凭据只保存在本机 Keychain；删除档案会同时删除本机保存的远程凭据，不影响本机会话。左滑可删除。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textTertiary)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listRowBackground(HMColor.surface)
        .listRowSeparatorTint(HMColor.hairline)
    }
}

private struct RemoteProfileRow: View {
    let profile: ConnectionProfile
    @ObservedObject var state: RemoteConnectionState

    var body: some View {
        HStack(spacing: 11) {
            HMIconTile(systemName: "desktopcomputer", tint: HMColor.accent, size: 36, iconSize: 15)
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                Text(profile.displayAddress)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            HMBadge(text: state.status.title, tint: state.status.tint)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(profile.name)，\(profile.displayAddress)，\(state.status.title)")
    }
}

/// 配对流程：扫码或粘贴 dshpair 数据 → 解析确认 → 加密配对 → Keychain 保存 → 更新档案。
struct AIHubPairingSheet: View {
    @ObservedObject var registry: ConnectionRegistry
    var repairProfileID: UUID? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hmDismissScreenAction) private var dismissScreen

    @State private var inviteText = ""
    @State private var invite: AIHubPairingInvite?
    @State private var selectedCandidateID: String?
    @State private var parseError: String?
    @State private var pairingError: String?
    @State private var isPairing = false
    @State private var pairingTask: Task<Void, Never>?
    @State private var showScanner = false

    private var selectedCandidate: AIHubPairingCandidate? {
        guard let invite, let selectedCandidateID else { return nil }
        return invite.candidates.first(where: { $0.id == selectedCandidateID })
    }

    var body: some View {
        NavigationStack {
            Form {
                scannerSection
                pasteSection
                if let parseError {
                    errorSection(parseError)
                }
                if let invite {
                    inviteSummarySection(invite)
                    candidateSection(invite)
                    actionSection
                }
                if let pairingError {
                    errorSection(pairingError)
                }
            }
            .hmFormBackground()
            .hmEnableInteractivePop()
            .navigationTitle("配对远程电脑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("返回", systemImage: "chevron.backward") {
                        pairingTask?.cancel()
                        closeUtility()
                    }
                    .accessibilityLabel("返回")
                    .disabled(isPairing)
                }
            }
        }
        .tint(HMColor.accent)
        .interactiveDismissDisabled(isPairing)
        .hmInteractiveDismissOnSwipe()
        // 必须包裹 hmInteractiveDismissOnSwipe，配对中禁用根页左缘右滑退出。
        .environment(\.hmDismissDisabled, isPairing)
        .onDisappear { pairingTask?.cancel() }
        .fullScreenCover(isPresented: $showScanner) {
            AIHubQRScannerScreen { code in
                handleScanned(code)
            }
        }
    }

    /// 自管右侧整页 overlay 下走向右滑出；非 overlay（如 repair  sheet）回退 dismiss。
    private func closeUtility() {
        HMHaptics.tap()
        if let dismissScreen { dismissScreen() } else { dismiss() }
    }

    private func sectionHeader(_ title: String) -> some View {
        return Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(HMColor.textSecondary)
            .tracking(0.4)
    }

    private func sectionFooter(_ text: String) -> some View {
        return Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(HMColor.textTertiary)
            .lineSpacing(2)
    }

    private func errorSection(_ message: String) -> some View {
        return Section {
            HMNotice(text: message, tone: .error, icon: "exclamationmark.triangle.fill")
                .listRowInsets(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4))
                .listRowBackground(Color.clear)
        }
    }

    private var scannerSection: some View {
        return Section {
            Button {
                HMHaptics.tap()
                pairingError = nil
                showScanner = true
            } label: {
                HStack(spacing: 10) {
                    HMIconTile(systemName: "qrcode.viewfinder", tint: HMColor.accent, size: 32, iconSize: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("扫码配对")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Text("扫描电脑面板上的 AI Hub 配对二维码")
                            .font(.system(size: 12))
                            .foregroundStyle(HMColor.textSecondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isPairing)
            .accessibilityLabel("扫码配对")
        } header: {
            sectionHeader("扫码配对")
        } footer: {
            sectionFooter("相机只识别 dshpair:// 配对二维码；配对成功后二维码即失效。")
        }
    }

    private var pasteSection: some View {
        return Section {
            TextField("粘贴 dshpair://v1?... 或配对二维码中的 JSON", text: $inviteText, axis: .vertical)
                .font(.system(size: 13, weight: .regular, design: .monospaced))
                .lineLimit(4...8)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(isPairing)
                .onChange(of: inviteText) { _, _ in
                    if invite != nil {
                        invite = nil
                        selectedCandidateID = nil
                        pairingError = nil
                    }
                }
                .accessibilityLabel("粘贴配对链接或 JSON")
            Button {
                parseInviteText()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "text.magnifyingglass")
                    Text("解析配对内容")
                    Spacer(minLength: 4)
                }
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(HMColor.accent)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isPairing || inviteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("解析配对内容")
        } header: {
            sectionHeader("粘贴配对链接")
        } footer: {
            sectionFooter("可粘贴电脑面板提供的 dshpair://v1?... 链接，或原始配对 JSON。配对内容只在内存中解析，不会保存原始二维码或票据。")
        }
    }

    private func infoRow(icon: String, title: String, value: String, monospaced: Bool = false) -> some View {
        return HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HMColor.textTertiary)
                .frame(width: 18)
            Text(title)
                .font(.system(size: 14))
                .foregroundStyle(HMColor.textSecondary)
            Spacer(minLength: 8)
            Text(value)
                .font(monospaced ? .system(size: 13.5, weight: .medium, design: .monospaced)
                                 : .system(size: 14.5, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
    }

    private func inviteSummarySection(_ invite: AIHubPairingInvite) -> some View {
        return Section {
            infoRow(icon: "desktopcomputer", title: "电脑名称", value: invite.name)
            infoRow(icon: "number", title: "实例号", value: invite.maskedInstanceId, monospaced: true)
            HMNotice(text: "配对成功后二维码即失效；配对内容含一次性票据，请勿截图或分享。", tone: .warning, icon: "exclamationmark.triangle.fill")
                .listRowInsets(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4))
                .listRowBackground(Color.clear)
        } header: {
            sectionHeader("确认配对")
        } footer: {
            sectionFooter("请确认电脑名称与下面的连接地址。当前版本只支持局域网、VPN 或手填直连地址。")
        }
    }

    private func candidateSection(_ invite: AIHubPairingInvite) -> some View {
        return Section {
            ForEach(invite.candidates) { candidate in
                let selected = candidate.id == selectedCandidateID
                Button {
                    HMHaptics.select()
                    selectedCandidateID = candidate.id
                    pairingError = nil
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(selected ? HMColor.accent : HMColor.textTertiary)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(candidate.displayAddress)
                                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HMColor.textPrimary)
                                .lineLimit(1)
                            Text(candidate.label)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(HMColor.textSecondary)
                            if candidate.urlString != candidate.displayAddress {
                                Text(candidate.urlString)
                                    .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                                    .foregroundStyle(HMColor.textTertiary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isPairing)
                .accessibilityLabel("\(candidate.label)，\(candidate.urlString)\(selected ? "，已选" : "")")
            }
        } header: {
            sectionHeader("连接地址（\(invite.candidates.count)）")
        } footer: {
            sectionFooter("按顺序列出局域网/手填直连、IPv6 直连与 routes 中的 HTTP 线路；公网域名或 TryCloudflare 临时隧道可能经外部隧道转发，不一定是局域网直连。已忽略 relay/public 与 TCP 路由。")
        }
    }

    private var actionSection: some View {
        return Section {
            Button {
                startPairing()
            } label: {
                HStack(spacing: 8) {
                    if isPairing {
                        ProgressView()
                            .controlSize(.small)
                            .tint(HMColor.brandOn)
                    }
                    Text(isPairing ? "正在配对…" : "配对并连接")
                        .font(.system(size: 15.5, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(HMButtonStyle(kind: .primary, height: 50, fullWidth: true))
            .disabled(isPairing || selectedCandidate == nil)
            .listRowInsets(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4))
            .listRowBackground(Color.clear)
            .accessibilityLabel(isPairing ? "正在配对" : "配对并连接")
        } footer: {
            sectionFooter("将向选中的直连地址发送加密配对请求；成功后设备密钥与凭据只保存在本机 Keychain。取消不会保存任何凭据。")
        }
    }

    private func parseInviteText() {
        guard !isPairing else { return }
        do {
            let parsed = try AIHubPairingInvite.parse(inviteText)
            invite = parsed
            selectedCandidateID = parsed.candidates.first?.id
            parseError = nil
            pairingError = nil
            HMHaptics.success()
        } catch {
            invite = nil
            selectedCandidateID = nil
            pairingError = nil
            parseError = error.localizedDescription
            HMHaptics.error()
        }
    }

    private func handleScanned(_ code: String) {
        showScanner = false
        guard !isPairing else { return }
        do {
            let parsed = try AIHubPairingInvite.parse(code)
            invite = parsed
            selectedCandidateID = parsed.candidates.first?.id
            parseError = nil
            pairingError = nil
            HMHaptics.success()
        } catch {
            invite = nil
            selectedCandidateID = nil
            pairingError = nil
            parseError = error.localizedDescription
            HMHaptics.error()
        }
    }

    private func friendlyPairingMessage(_ error: AIHubDirectError) -> String {
        switch error {
        case .unauthorized:
            return "\(error.localizedDescription) 这张二维码为一次性，请重新出码后再试。"
        case .rateLimited:
            return error.localizedDescription
        case .network:
            return error.localizedDescription
        case .http(let status, _, _, _):
            if status >= 500 { return "电脑端配对服务暂时不可用（HTTP \(status)），请稍后重试。" }
            return error.localizedDescription
        default:
            return error.localizedDescription
        }
    }

    private func startPairing() {
        guard !isPairing, let invite, let candidate = selectedCandidate else { return }
        pairingTask?.cancel()
        HMHaptics.tap()
        isPairing = true
        pairingError = nil
        parseError = nil

        let targetID = repairProfileID ?? registry.targetProfileID(instanceId: invite.instanceId, baseURL: candidate.url)
        let profileKey = targetID.uuidString
        let previousRaw = KeychainStore.readAIHubCredential(profileID: profileKey)
        let registry = registry

        pairingTask = Task { @MainActor in
            defer { isPairing = false }
            do {
                let credentials = try await AIHubDirectClient.pair(baseURL: candidate.url,
                                                                  ticketBase64URL: invite.ticket,
                                                                  instanceId: invite.instanceId)
                guard !Task.isCancelled else { return }
                do {
                    try credentials.save(profileID: profileKey)
                } catch {
                    if let previousRaw {
                        try? KeychainStore.saveAIHubCredential(previousRaw, profileID: profileKey)
                    } else {
                        AIHubPairedCredentials.delete(profileID: profileKey)
                    }
                    guard !Task.isCancelled else { return }
                    pairingError = "配对已在电脑端成功，但保存本机凭据失败：\(error.localizedDescription)。请重新出码再配对。"
                    self.invite = nil
                    selectedCandidateID = nil
                    inviteText = ""
                    HMHaptics.error()
                    return
                }
                if Task.isCancelled {
                    if let previousRaw {
                        try? KeychainStore.saveAIHubCredential(previousRaw, profileID: profileKey)
                    } else {
                        AIHubPairedCredentials.delete(profileID: profileKey)
                    }
                    return
                }

                registry.upsertPaired(profileID: targetID,
                                      name: invite.name,
                                      baseURL: candidate.url,
                                      instanceId: invite.instanceId,
                                      candidates: invite.candidates)
                HMHaptics.success()
                self.invite = nil
                selectedCandidateID = nil
                inviteText = ""
                closeUtility()
            } catch let error as AIHubDirectError {
                guard !Task.isCancelled else { return }
                HMHaptics.error()
                pairingError = friendlyPairingMessage(error)
                if case .unauthorized = error {
                    self.invite = nil
                    selectedCandidateID = nil
                    inviteText = ""
                }
            } catch {
                guard !Task.isCancelled else { return }
                HMHaptics.error()
                pairingError = "配对失败：\(error.localizedDescription)"
            }
        }
    }
}

/// 全屏扫码界面：只负责相机预览、权限/不可用提示与关闭；识别到 dshpair:// 后回传并关闭。
private struct AIHubQRScannerScreen: View {
    let onCode: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var cameraMessage: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            AIHubQRScannerView(onCode: { code in
                dismiss()
                onCode(code)
            }, onError: { message in
                cameraMessage = message
            })
            .ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Spacer(minLength: 0)
                    Button {
                        HMHaptics.tap()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .frame(width: 44, height: 44)
                            .background(Color.black.opacity(0.46), in: Circle())
                            .contentShape(Circle())
                    }
                    .accessibilityLabel("关闭扫码")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                Spacer(minLength: 0)

                if let cameraMessage {
                    VStack(spacing: 12) {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(HMColor.textSecondary)
                        Text("无法扫码")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Text(cameraMessage)
                            .font(.system(size: 13))
                            .foregroundStyle(HMColor.textSecondary)
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("关闭") {
                            HMHaptics.tap()
                            dismiss()
                        }
                        .buttonStyle(HMButtonStyle(kind: .primary, height: 44, fullWidth: false))
                        .padding(.top, 2)
                    }
                    .padding(22)
                    .frame(maxWidth: 320)
                    .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .padding(.bottom, 36)
                } else {
                    HStack(spacing: 7) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 13, weight: .semibold))
                        Text("对准电脑面板上的 AI Hub 配对二维码")
                            .font(.system(size: 13.5, weight: .medium))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.58), in: Capsule())
                    .padding(.bottom, 36)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// 远程只读详情：读取 Keychain 凭据 → E2EE 拉取 sessions 与归档列表；仅提供归档恢复，不提供发送/模型/归档等其它写操作。
private struct RemoteConnectionDetailView: View {
    let profile: ConnectionProfile
    @ObservedObject var state: RemoteConnectionState
    @ObservedObject var registry: ConnectionRegistry
    let remoteDrafts: RemoteChatDraftStore
    var onSwitchToLocal: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showRepair = false
    @State private var showNetworkLines = false
    @State private var collapsedWorkspaceIDs: Set<String> = []
    @State private var searchText = ""
    @State private var contentMode: RemoteDetailContentMode = .workspaces

    /// 远程详情侧栏的两个互斥内容模式：工作区列表 / 已归档列表。
    private enum RemoteDetailContentMode: Equatable {
        case workspaces
        case archived
    }

    private var currentProfile: ConnectionProfile {
        registry.profiles.first(where: { $0.id == profile.id }) ?? profile
    }

    private var collapsedDefaultsKey: String {
        "harness-mobile.remote.collapsed-workspaces.\(profile.id.uuidString)"
    }

    private var isSearching: Bool {
        !normalizedQuery.isEmpty
    }

    private var normalizedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 工作区模式：先按搜索词过滤标题 / 预览 / 工作区名；不调用任何远端搜索接口。
    private var searchMatchedGroups: [RemoteWorkspaceGroup] {
        let query = normalizedQuery
        return state.workspaceGroups.map { group in
            let rows = group.sessions.filter { row in
                guard !query.isEmpty else { return true }
                if row.title.localizedCaseInsensitiveContains(query) { return true }
                if (row.preview ?? "").localizedCaseInsensitiveContains(query) { return true }
                return group.title.localizedCaseInsensitiveContains(query)
            }
            return RemoteWorkspaceGroup(id: group.id, title: group.title, path: group.path, sessions: rows)
        }
    }

    private var totalSearchMatchedCount: Int {
        return searchMatchedGroups.reduce(0) { $0 + $1.sessions.count }
    }

    private var filteredGroups: [RemoteWorkspaceGroup] {
        return searchMatchedGroups.filter { !$0.sessions.isEmpty }
    }

    /// 已归档模式同样受当前搜索词过滤（标题 / 预览），计数 M 与此列表一致。
    private var searchMatchedArchivedSessions: [RemoteSessionRow] {
        let query = normalizedQuery
        guard !query.isEmpty else { return state.archivedSessions }
        return state.archivedSessions.filter { row in
            if row.title.localizedCaseInsensitiveContains(query) { return true }
            return (row.preview ?? "").localizedCaseInsensitiveContains(query)
        }
    }

    private func isRemoteWorkspaceCollapsed(_ id: String) -> Bool {
        if isSearching { return false }
        return collapsedWorkspaceIDs.contains(id)
    }

    var body: some View {
        ZStack {
            HMBackdrop()
            VStack(spacing: 0) {
                profileHeader
                content
            }
        }
        .navigationTitle(currentProfile.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task { await refreshDetail() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(state.isLoading || state.status == .unpaired || state.status == .connecting)
                .accessibilityLabel(state.isLoading ? "正在刷新远程会话" : "刷新远程会话")
            }
        }
        .task(id: profile.id) {
            loadCollapsedWorkspaceIDs()
            await refreshDetail()
        }
        .onDisappear {
            state.disconnect()
        }
        .sheet(isPresented: $showRepair, onDismiss: {
            Task { await refreshDetail() }
        }) {
            AIHubPairingSheet(registry: registry, repairProfileID: currentProfile.id)
        }
        .sheet(isPresented: $showNetworkLines) {
            RemoteNetworkLinesSheet(profile: currentProfile, registry: registry, state: state)
        }
    }

    private var profileHeader: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                HMIconTile(systemName: "desktopcomputer", tint: HMColor.accent, size: 38, iconSize: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(currentProfile.name)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    Text(currentProfile.displayAddress)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                HMBadge(text: state.status.title, tint: state.status.tint)
            }
            .padding(13)

        HMDivider()

        Button {
            HMHaptics.tap()
            showNetworkLines = true
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "network")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                Text("网络线路")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                Text(currentProfile.lineMode.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HMColor.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(HMColor.control, in: Capsule())
                Text(currentProfile.displayAddress)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(HMColor.textTertiary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(state.isAutoSelecting ? "自动选择中…" : state.currentLineProbe.displayText)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(state.isAutoSelecting ? HMColor.textSecondary : state.currentLineProbe.tint)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("网络线路，\(currentProfile.lineMode.title)，当前 \(currentProfile.displayAddress)，延迟 \(state.currentLineProbe.displayText)")
        }
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    /// 统一详情刷新：先拉会话，再按当前模式自动选最快或只探测当前线路延迟。
    private func refreshDetail() async {
        await state.load(profile: currentProfile)
        guard state.status == .online else { return }
        let updated = await state.refreshConnectionInfo(profile: currentProfile, registry: registry)
        if currentProfile.lineMode == .automatic {
            await state.autoSelectBestLine(profile: updated, registry: registry)
        } else {
            await state.probeCurrentLine(profile: updated)
        }
    }

    @ViewBuilder
    private var content: some View {
        if state.needsRepair || state.status == .unpaired {
            repairState
        } else if state.isLoading || state.status == .connecting
                    || (state.sessions.isEmpty && state.status == .disconnected && state.errorMessage == nil) {
            loadingState
        } else if let error = state.errorMessage {
            errorState(error)
        } else {
            sessionList
        }
    }

    private var repairState: some View {
        VStack(spacing: 12) {
            HMStateCard(
                icon: "qrcode.viewfinder",
                title: "需要重新配对",
                message: state.errorMessage ?? "尚未配对或凭据已失效，请重新扫码配对。",
                tint: HMColor.accent,
                actionTitle: "重新配对",
                action: { showRepair = true }
            )
            Text("也可以返回远程列表，左滑删除这台电脑的档案。")
                .font(.system(size: 12))
                .foregroundStyle(HMColor.textTertiary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, HMMetrics.pagePadding)
        .padding(.top, 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
                .tint(HMColor.accent)
            Text("正在读取远程会话…")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func errorState(_ message: String) -> some View {
        return VStack(spacing: 0) {
            HMStateCard(
                icon: "wifi.exclamationmark",
                title: "无法读取远程会话",
                message: message,
                tint: HMColor.warning,
                actionTitle: "重试",
                action: {
                    Task { await refreshDetail() }
                }
            )
            Spacer(minLength: 0)
        }
        .padding(.horizontal, HMMetrics.pagePadding)
        .padding(.top, 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(HMColor.textTertiary)
            Text("这台电脑还没有会话")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
            Text("电脑上的 AI Hub 会话出现后会显示在这里；已归档会话可在「已归档」中查看。")
                .font(.system(size: 12))
                .foregroundStyle(HMColor.textTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 26)
        .accessibilityElement(children: .combine)
    }

    private var sessionList: some View {
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                HMSidebarSearchField(placeholder: "搜索远程会话", text: $searchText, dismissKeyboardOnSubmit: true)
                remoteContentModeChips
                if let notice = state.autoSelectionNotice {
                    HMNotice(text: notice, tone: .success, icon: "checkmark.circle.fill")
                }
                remoteModeContent
                remoteFooter
            }
            .padding(.horizontal, HMMetrics.pagePadding)
            .padding(.top, 6)
            .padding(.bottom, 28)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await refreshDetail() }
    }

    /// 顶部两个互斥内容模式胶囊：工作区 N / 已归档 M；计数都随当前搜索词更新。
    @ViewBuilder
    private var remoteContentModeChips: some View {
        HStack(spacing: 8) {
            HMSidebarFilterChip(title: "工作区",
                                count: totalSearchMatchedCount,
                                selected: contentMode == .workspaces) {
                selectContentMode(.workspaces)
            }
            HMSidebarFilterChip(title: "已归档",
                                count: searchMatchedArchivedSessions.count,
                                selected: contentMode == .archived) {
                selectContentMode(.archived)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 2)
        .padding(.vertical, 2)
    }

    private func selectContentMode(_ mode: RemoteDetailContentMode) {
        guard contentMode != mode else { return }
        HMHaptics.select()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            contentMode = mode
        }
    }

    @ViewBuilder
    private var remoteModeContent: some View {
        switch contentMode {
        case .workspaces:
            workspaceModeContent
        case .archived:
            archivedModeContent
        }
    }

    @ViewBuilder
    private var workspaceModeContent: some View {
        if state.sessions.isEmpty && !isSearching {
            emptyState
        } else {
            ForEach(filteredGroups) { group in
                remoteWorkspaceSection(group)
            }
            if filteredGroups.isEmpty {
                HMSidebarEmptyHint(text: isSearching ? "没有匹配的会话" : "还没有可显示的会话")
            }
        }
    }

    /// 已归档模式：只展示归档列表（搜索同时过滤）+ 恢复/归档加载结果提示 + 空态/失败提示。
    @ViewBuilder
    private var archivedModeContent: some View {
        let archivedRows = searchMatchedArchivedSessions
        archivedActionNotice
        if let notice = state.archivedGroupingNotice {
            HMNotice(text: notice, tone: .warning, icon: "exclamationmark.triangle.fill")
        }
        if !archivedRows.isEmpty {
            VStack(spacing: 4) {
                ForEach(archivedRows) { row in
                    RemoteArchivedSessionRow(
                        row: row,
                        isRestoring: state.isRestoringSessionID == row.id,
                        onRestore: {
                            Task { await state.restoreArchivedSession(row, profile: currentProfile) }
                        }
                    )
                }
            }
        } else if state.archivedGroupingNotice == nil {
            archivedEmptyState
        }
    }

    private var archivedEmptyState: some View {
        return VStack(spacing: 8) {
            Image(systemName: "archivebox")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(HMColor.textTertiary)
            Text(isSearching ? "没有匹配的归档会话" : "暂无已归档会话")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
            if !isSearching {
                Text("电脑端归档的会话会显示在这里，可恢复到工作区列表。")
                    .font(.system(size: 12))
                    .foregroundStyle(HMColor.textTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 26)
        .accessibilityElement(children: .combine)
    }

    private func remoteWorkspaceSection(_ group: RemoteWorkspaceGroup) -> some View {
        return remoteWorkspaceSectionContent(group, collapsed: isRemoteWorkspaceCollapsed(group.id))
    }

    private func remoteWorkspaceSectionContent(_ group: RemoteWorkspaceGroup, collapsed: Bool) -> some View {
        return VStack(alignment: .leading, spacing: 6) {
            HMSidebarWorkspaceHeader(
                title: group.title,
                count: group.sessions.count,
                collapsed: collapsed,
                iconName: group.isUngrouped ? "tray.fill" : "folder",
                accessibilityText: "\(group.title)，共 \(group.sessions.count) 个会话，\(collapsed ? "已折叠，轻点展开" : "已展开，轻点折叠")",
                onToggle: { toggleWorkspaceGroup(group.id) }
            ) {
                EmptyView()
            }
            if !collapsed {
                VStack(spacing: 2) {
                    ForEach(group.sessions) { row in
                        RemoteSessionRowView(profile: currentProfile,
                                             row: row,
                                             remoteDrafts: remoteDrafts,
                                             onSwitchToLocal: onSwitchToLocal)
                    }
                }
            }
        }
    }

    private var remoteFooter: some View {
        return VStack(alignment: .leading, spacing: 4) {
            if let notice = state.workspaceGroupingNotice {
                Text(notice)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(HMColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("点击会话可查看电脑端历史记录；已归档会话可恢复，不支持在此发送或操作。")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(HMColor.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var archivedActionNotice: some View {
        if let success = state.archivedActionSuccess {
            HMNotice(text: success, tone: .success, icon: "checkmark.circle.fill")
        } else if let error = state.archivedActionError {
            HMNotice(text: error, tone: .error, icon: "exclamationmark.triangle.fill")
        }
    }

    private struct RemoteArchivedSessionRow: View {
        let row: RemoteSessionRow
        let isRestoring: Bool
        let onRestore: () -> Void

        var body: some View {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    if let preview = row.preview, !preview.isEmpty {
                        Text(preview)
                            .font(.system(size: 11.5))
                            .foregroundStyle(HMColor.textTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if isRestoring {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(HMColor.textSecondary)
                        .frame(width: 52)
                } else {
                    Button {
                        HMHaptics.tap()
                        onRestore()
                    } label: {
                        Text("恢复")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(HMColor.accent)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(HMColor.control, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .disabled(isRestoring)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("已归档，\(row.title)\(isRestoring ? "，正在恢复" : "，轻点恢复")")
        }
    }

    private func loadCollapsedWorkspaceIDs() {
        let stored = UserDefaults.standard.stringArray(forKey: collapsedDefaultsKey) ?? []
        collapsedWorkspaceIDs = Set(stored)
    }

    private func toggleWorkspaceGroup(_ id: String) {
        HMHaptics.select()
        if collapsedWorkspaceIDs.contains(id) {
            collapsedWorkspaceIDs.remove(id)
        } else {
            collapsedWorkspaceIDs.insert(id)
        }
        if collapsedWorkspaceIDs.isEmpty {
            UserDefaults.standard.removeObject(forKey: collapsedDefaultsKey)
        } else {
            UserDefaults.standard.set(Array(collapsedWorkspaceIDs).sorted(), forKey: collapsedDefaultsKey)
        }
    }
}

private struct RemoteSessionRowView: View {
    let profile: ConnectionProfile
    let row: RemoteSessionRow
    let remoteDrafts: RemoteChatDraftStore
    var onSwitchToLocal: (() -> Void)? = nil

    private var updatedText: String? {
        guard let updatedAt = row.updatedAt else { return nil }
        return Self.shortTimestamp(updatedAt)
    }

    private var accessibilityText: String {
        var parts = [row.title]
        if row.running { parts.append("正在运行") }
        if let updatedText { parts.append("更新于 \(updatedText)") }
        if let preview = row.preview { parts.append(preview) }
        return parts.joined(separator: "，")
    }

    var body: some View {
        return NavigationLink {
            RemoteChatView(profile: profile,
                           session: row,
                           drafts: remoteDrafts)
                .id(row.id)
        } label: {
            HMSidebarSessionRowContent(title: row.title) {
                if row.running {
                    Circle()
                        .fill(HMColor.success)
                        .frame(width: 7, height: 7)
                } else {
                    EmptyView()
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityText)
        }
        .buttonStyle(.plain)
    }

    private static func shortTimestamp(_ raw: Double) -> String {
        let seconds = raw > 100_000_000_000 ? raw / 1000 : raw
        let date = Date(timeIntervalSince1970: seconds)
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        if calendar.isDateInToday(date) {
            formatter.dateFormat = "今天 HH:mm"
        } else if calendar.isDateInYesterday(date) {
            formatter.dateFormat = "昨天 HH:mm"
        } else if calendar.component(.year, from: date) == calendar.component(.year, from: Date()) {
            formatter.dateFormat = "M月d日 HH:mm"
        } else {
            formatter.dateFormat = "yyyy年M月d日 HH:mm"
        }
        return formatter.string(from: date)
    }
}

/// 同一台电脑的直连/自建中转/Cloudflare 候选线路测速与手动切换；仅 /health 匿名探测与本机地址切换。
struct RemoteNetworkLinesSheet: View {
    let profile: ConnectionProfile
    let registry: ConnectionRegistry
    @ObservedObject var state: RemoteConnectionState
    @Environment(\.dismiss) private var dismiss
    @State private var probes: [String: RemoteLineProbeState] = [:]
    @State private var isMeasuring = false
    @State private var switchError: String?
    @State private var measureTask: Task<Void, Never>?

    private var currentProfile: ConnectionProfile {
        registry.profiles.first(where: { $0.id == profile.id }) ?? profile
    }
    private var lines: [RemoteNetworkLine] { currentProfile.resolvedCandidateLines() }
    private var currentURLString: String? { currentProfile.resolvedBaseURL?.absoluteString }
    private var autoRowProbe: RemoteLineProbeState {
        if state.isAutoSelecting { return .measuring }
        if currentProfile.lineMode == .automatic { return state.bestAutoProbe }
        if isMeasuring { return .measuring }
        let best = lines.compactMap { line -> Int? in
            guard case .ok(let ms) = probes[line.id] else { return nil }
            return ms
        }.min()
        return best.map { .ok($0) } ?? .idle
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    autoRow
                    ForEach(lines) { line in
                        lineRow(line)
                    }
                } header: {
                    Text("线路选择")
                } footer: {
                    Text("线路地址由电脑自动下发（含配对二维码与连接信息）；自动模式优先直连，直连不可达时经自建中转/Cloudflare 兜底，手动模式固定指定线路。不支持裸 TCP 或厂家云中转。")
                }
                if let switchError {
                    Section {
                        HMNotice(text: switchError, tone: .error, icon: "exclamationmark.triangle.fill")
                    }
                }
            }
            .hmFormBackground()
            .navigationTitle("网络线路")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await measureAll() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isMeasuring)
                    .accessibilityLabel("重新测速")
                }
            }
        }
        .task { await measureAll() }
        .onDisappear { measureTask?.cancel() }
    }

    private var autoRow: some View {
        let selected = currentProfile.lineMode == .automatic
        return HStack(spacing: 10) {
            HMIconTile(systemName: selected ? "checkmark.circle.fill" : "wand.and.stars",
                       tint: selected ? HMColor.accent : HMColor.textTertiary,
                       size: 28, iconSize: 15)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("自动")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    if state.isAutoSelecting { HMBadge(text: "选择中", tint: HMColor.warning) }
                }
                Text("优先直连，直连不可达时经自建中转/Cloudflare 兜底")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textSecondary)
            }
            Spacer(minLength: 6)
            Text(autoRowProbe.displayText)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(autoRowProbe.tint)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { chooseAutomatic() }
        .accessibilityLabel("自动，优先直连，直连不可达时经自建中转/Cloudflare 兜底\(selected ? "，已选中" : "")")
    }

    @ViewBuilder
    private func lineRow(_ line: RemoteNetworkLine) -> some View {
        let isCurrent = line.urlString == currentURLString
        let probe = probes[line.id] ?? .idle
        let canSelect = !isCurrent && probe.isReachable
        HStack(spacing: 10) {
            HMIconTile(systemName: isCurrent ? "checkmark.circle.fill" : "network",
                       tint: isCurrent ? HMColor.accent : HMColor.textTertiary,
                       size: 28, iconSize: 15)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(line.label)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    if isCurrent { HMBadge(text: "当前", tint: HMColor.accent) }
                }
                Text(line.displayAddress)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                if let helper = line.kind?.helperText {
                    Text(helper)
                        .font(.system(size: 10.5))
                        .foregroundStyle(HMColor.textTertiary)
                }
                if !isCurrent && !probe.isReachable {
                    Text(Self.unavailableReason(probe))
                        .font(.system(size: 11))
                        .foregroundStyle(HMColor.textTertiary)
                }
            }
            Spacer(minLength: 6)
            Text(probe.displayText)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(probe.tint)
            if isCurrent {
                if currentProfile.lineMode == .automatic {
                    Button {
                        lockCurrent()
                    } label: {
                        Text("手动固定")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(HMColor.accent)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(HMColor.control, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("手动固定当前线路")
                }
            } else {
                Button {
                    select(line, probe: probe)
                } label: {
                    Text("切换")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(canSelect ? HMColor.onInk : HMColor.textTertiary)
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .background(canSelect ? AnyShapeStyle(HMColor.ink) : AnyShapeStyle(HMColor.control), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canSelect)
                .accessibilityLabel("切换到 \(line.label) \(line.displayAddress)")
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { if canSelect { select(line, probe: probe) } }
    }

    private static func unavailableReason(_ probe: RemoteLineProbeState) -> String {
        switch probe {
        case .idle: return "未测速，暂不可切换"
        case .measuring: return "正在测速…"
        case .failed(let reason): return "不可切换：\(reason)"
        case .ok: return ""
        }
    }

    private func measureAll() async {
        measureTask?.cancel()
        switchError = nil
        let snapshot = lines
        var initial: [String: RemoteLineProbeState] = [:]
        for line in snapshot { initial[line.id] = .measuring }
        probes = initial
        isMeasuring = true
        let task = Task { @MainActor in
            defer { isMeasuring = false }
            let instanceId = currentProfile.instanceId
                ?? AIHubPairedCredentials.load(profileID: currentProfile.id.uuidString)?.instanceId
            let result = await RemoteConnectionState.probeLines(snapshot, instanceId: instanceId)
            if !Task.isCancelled { probes = result }
        }
        measureTask = task
        await task.value
    }

    private func select(_ line: RemoteNetworkLine, probe: RemoteLineProbeState) {
        guard probe.isReachable, line.urlString != currentURLString else { return }
        guard let updated = registry.selectLine(profileID: currentProfile.id,
                                                urlString: line.urlString,
                                                mode: .manual) else {
            switchError = "切换失败：线路地址无效。"
            return
        }
        state.setCurrentLineProbe(probe)
        dismiss()
        Task { await state.load(profile: updated) }
    }

    private func lockCurrent() {
        _ = registry.setLineMode(profileID: currentProfile.id, mode: .manual)
        HMHaptics.select()
        dismiss()
    }

    private func chooseAutomatic() {
        guard let updated = registry.setLineMode(profileID: currentProfile.id, mode: .automatic) else { return }
        HMHaptics.select()
        dismiss()
        Task { await state.autoSelectBestLine(profile: updated, registry: registry) }
    }
}
