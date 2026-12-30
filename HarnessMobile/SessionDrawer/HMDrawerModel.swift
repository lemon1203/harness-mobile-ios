import Foundation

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
