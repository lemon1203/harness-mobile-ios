import Foundation

/// 唯一抽屉的数据源标识。远程按档案隔离，不混用凭据或缓存。
enum HMDrawerBackend: Equatable {
    case local
    case remote(profileID: UUID)

    var scopeKey: String {
        switch self {
        case .local: return "local"
        case .remote(let profileID): return "remote:\(profileID.uuidString)"
        }
    }

    var title: String {
        switch self {
        case .local: return "本机"
        case .remote: return "远程"
        }
    }
}

/// 单行安静状态：优先级按 OpenCode `HomeFeature+DrawerState.StatusSnapshot.indicator(for:)`。
/// 本包只接真实字段，不把 completed 当未读，也不伪造蓝色 unread。
enum HMDrawerStatus: String, Codable, CaseIterable, Equatable {
    case attention
    case running
    case unread
    case none

    var priority: Int {
        switch self {
        case .attention: return 3
        case .running: return 2
        case .unread: return 1
        case .none: return 0
        }
    }

    static func resolved(_ candidates: HMDrawerStatus...) -> HMDrawerStatus {
        candidates.max { $0.priority < $1.priority } ?? .none
    }

    /// 易变状态只在 openCode last-known 2 分钟窗口内可信；过期回落 .none。
    var isTransient: Bool { self != .none }

    var accessibilityValue: String {
        switch self {
        case .attention: return "等待你的操作"
        case .running: return "正在生成"
        case .unread: return "未读"
        case .none: return ""
        }
    }
}

/// 缓存首帧只存轻量值：不含正文、preview、路径、凭据、搜索词。
struct HMDrawerSnapshotEntry: Codable, Equatable {
    let id: String
    let title: String
    let updatedAt: Double?
    let status: HMDrawerStatus
    let pinned: Bool
    let capturedAt: Date
}

struct HMDrawerRow: Equatable, Identifiable {
    let id: String
    let title: String
    let status: HMDrawerStatus
    let updatedAt: Double?
    let pinned: Bool
    let isCurrent: Bool
    /// 仅用于本地即时过滤；不进入缓存。
    var preview: String? = nil
    let hasContextMenu: Bool
    let canPin: Bool
    let canRename: Bool
    let canFork: Bool
    let canArchive: Bool
    let canTrash: Bool
    let canPermanentDelete: Bool
    let deleteDisabled: Bool
    /// 缓存首帧的旧行：未与权威列表对账前不可打开，也不可执行写动作。
    var isCachedOnly: Bool = false
    /// 归档行：灰显、无状态指示、不可打开，长按仅可取消归档。
    var isArchived: Bool = false
    var canUnarchive: Bool = false
    /// 远程只读行：仅提供复制 ID / 刷新等只读长按动作，不显示本机写菜单。
    var isRemoteReadOnly: Bool = false
    /// 远程行：使用独立远程菜单（标签/置顶/重命名/分叉/复制 ID/刷新/归档），不复用本机独有动作。
    var isRemote: Bool = false
    /// 远程行：离线/需重新配对/读取中或该会话写动作 pending 时禁用写项（标签/复制/刷新不受影响）。
    var remoteWritesDisabled: Bool = false

    var snapshotEntry: HMDrawerSnapshotEntry {
        HMDrawerSnapshotEntry(id: id, title: title, updatedAt: updatedAt, status: status, pinned: pinned, capturedAt: Date())
    }

    var accessibilityValue: String {
        var parts: [String] = []
        if isArchived { parts.append("已归档") }
        if pinned { parts.append("已置顶") }
        let status = status.accessibilityValue
        if !status.isEmpty { parts.append(status) }
        return parts.joined(separator: "，")
    }
}

/// 一次遍历生成的抽屉快照；视图只拿 Equatable 值和闭包，不传 store。
struct HMDrawerModel: Equatable {
    let scope: String
    var pinnedRows: [HMDrawerRow] = []
    var recentRows: [HMDrawerRow] = []
    var archivedCount: Int = 0
    var isDegraded = false

    var isEmpty: Bool { pinnedRows.isEmpty && recentRows.isEmpty }
    var isAuthoritative: Bool { !isDegraded }

    var allRows: [HMDrawerRow] { pinnedRows + recentRows }

    var snapshotEntries: [HMDrawerSnapshotEntry] {
        allRows.map(\.snapshotEntry)
    }

    /// 本地搜索词不持久化；仅由当前快照推导是否搜索态。
    var isCachedOnly: Bool { isDegraded }

    // MARK: - 本机权威数据

    static func buildLocal(
        sessions: [SessionRow],
        pinnedIDs: [String],
        archivedIDs: Set<String>,
        currentSessionID: String?,
        pendingApprovalID: String?,
        isSending: Bool,
        searchText: String,
        searchIDs: Set<String>?
    ) -> HMDrawerModel {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = sessions.filter { row in
            if archivedIDs.contains(row.id) { return false }
            if let searchIDs { return searchIDs.contains(row.id) }
            return query.isEmpty || row.title.localizedCaseInsensitiveContains(query)
        }
        let byID = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var pinnedSet = Set<String>()
        var pinnedRows: [HMDrawerRow] = []
        for id in pinnedIDs {
            guard pinnedSet.insert(id).inserted, let row = byID[id] else { continue }
            pinnedRows.append(localRow(row,
                                       currentSessionID: currentSessionID,
                                       pendingApprovalID: pendingApprovalID,
                                       isSending: isSending,
                                       pinned: true))
        }
        let recent = visible.enumerated()
            .filter { pinnedSet.contains($0.element.id) == false }
            .sorted { lhs, rhs in
                if lhs.element.updatedAt != rhs.element.updatedAt {
                    return lhs.element.updatedAt > rhs.element.updatedAt
                }
                return lhs.offset < rhs.offset
            }
            .map { $0.element }
        let recentRows = recent.map { row in
            localRow(row,
                     currentSessionID: currentSessionID,
                     pendingApprovalID: pendingApprovalID,
                     isSending: isSending,
                     pinned: false)
        }
        return HMDrawerModel(scope: HMDrawerBackend.local.scopeKey,
                             pinnedRows: pinnedRows,
                             recentRows: recentRows,
                             archivedCount: archivedIDs.count,
                             isDegraded: false)
    }

    private static func localRow(_ row: SessionRow,
                                 currentSessionID: String?,
                                 pendingApprovalID: String?,
                                 isSending: Bool,
                                 pinned: Bool) -> HMDrawerRow {
        let status = HMDrawerStatus.resolved(
            row.id == pendingApprovalID ? .attention : .none,
            row.running ? .running : .none
        )
        let deleteDisabled = row.running || (row.id == currentSessionID && isSending)
        return HMDrawerRow(id: row.id,
                           title: row.title,
                           status: status,
                           updatedAt: row.updatedAt,
                           pinned: pinned,
                           isCurrent: row.id == currentSessionID,
                           hasContextMenu: true,
                           canPin: true,
                           canRename: true,
                           canFork: true,
                           canArchive: true,
                           canTrash: true,
                           canPermanentDelete: true,
                           deleteDisabled: deleteDisabled)
    }

    // MARK: - 远程权威数据（插件 0.5.226）

    static func buildRemote(
        scope: String,
        rows: [RemoteSessionRow],
        archivedCount: Int,
        currentSessionID: String?,
        searchText: String,
        workspaceTitleBySessionID: [String: String]
    ) -> HMDrawerModel {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = rows.filter { row in
            guard !query.isEmpty else { return true }
            if row.title.localizedCaseInsensitiveContains(query) { return true }
            if (row.preview ?? "").localizedCaseInsensitiveContains(query) { return true }
            return (workspaceTitleBySessionID[row.id] ?? "").localizedCaseInsensitiveContains(query)
        }
        // 服务端 /sessions 未给 pinned 排序字段：按返回顺序分桶，不猜顺序。
        let pinnedRows = visible.filter(\.pinned).map { remoteRow($0, currentSessionID: currentSessionID) }
        let recents = visible.enumerated()
            .filter { $0.element.pinned == false }
            .sorted { lhs, rhs in
                let a = lhs.element.updatedAt ?? 0
                let b = rhs.element.updatedAt ?? 0
                if a != b { return a > b }
                return lhs.offset < rhs.offset
            }
            .map { $0.element }
        let recentRows = recents.map { remoteRow($0, currentSessionID: currentSessionID) }
        return HMDrawerModel(scope: scope,
                             pinnedRows: pinnedRows,
                             recentRows: recentRows,
                             archivedCount: archivedCount,
                             isDegraded: false)
    }

    private static func remoteRow(_ row: RemoteSessionRow, currentSessionID: String?) -> HMDrawerRow {
        let status = HMDrawerStatus.resolved(
            row.pendingInteraction == nil ? .none : .attention,
            row.running ? .running : .none
        )
        return HMDrawerRow(id: row.id,
                           title: row.title,
                           status: status,
                           updatedAt: row.updatedAt,
                           pinned: row.pinned,
                           isCurrent: row.id == currentSessionID,
                           preview: row.preview,
                           hasContextMenu: false,
                           canPin: false,
                           canRename: false,
                           canFork: false,
                           canArchive: false,
                           canTrash: false,
                           canPermanentDelete: false,
                           deleteDisabled: false)
    }

    // MARK: - 缓存首帧

    static func fromCache(scope: String, entries: [HMDrawerSnapshotEntry], isDegraded: Bool) -> HMDrawerModel {
        let isLocal = scope == HMDrawerBackend.local.scopeKey
        func convert(_ entry: HMDrawerSnapshotEntry, pinned: Bool) -> HMDrawerRow {
            HMDrawerRow(id: entry.id,
                        title: entry.title,
                        status: entry.status,
                        updatedAt: entry.updatedAt,
                        pinned: pinned,
                        isCurrent: false,
                        hasContextMenu: isLocal,
                        canPin: isLocal,
                        canRename: isLocal,
                        canFork: isLocal,
                        canArchive: isLocal,
                        canTrash: isLocal,
                        canPermanentDelete: isLocal,
                        deleteDisabled: false,
                        isCachedOnly: true)
        }
        let pinnedRows = entries.filter(\.pinned).map { convert($0, pinned: true) }
        let recentRows = entries.filter { !$0.pinned }.map { convert($0, pinned: false) }
        return HMDrawerModel(scope: scope,
                             pinnedRows: pinnedRows,
                             recentRows: recentRows,
                             archivedCount: 0,
                             isDegraded: isDegraded)
    }
}
