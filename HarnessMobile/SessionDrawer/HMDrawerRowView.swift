import SwiftUI

/// OpenCode 同款 18pt 开口运行环：0.72 弧、1.8pt 圆头、secondary 色；
/// Reduce Motion 停转但保留静态环，30fps 只重绘该小视图，不重算整页。
private struct HMRunningRing: View {
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
            let angle = reduceMotion
                ? Angle.degrees(0)
                : Angle(radians: context.date.timeIntervalSinceReferenceDate * 2.4)
            Circle()
                .trim(from: 0, to: 0.72)
                .stroke(HMColor.textSecondary, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                .rotationEffect(angle)
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}

/// 唯一抽屉的安静单行：44pt 热区、18pt 状态指示槽、Dynamic Type / VoiceOver 完整。
/// 空闲行只显示标题；running 显示旋转开口环，attention 显示橙点，归档行灰显无指示。
struct HMDrawerRowView: View {
    let row: HMDrawerRow
    let onSelect: () -> Void
    let onAction: (HMDrawerAction, HMDrawerRow) -> Void
    /// 标题左缘：默认 12pt；工作区/未分组/归档组内行传 34pt（12 + 14 图标 + 8 gap），与文件夹名左对齐。
    var titleLeadingInset: CGFloat = 12
    /// 行尾附加操作槽宽：仅远程行传 44（覆盖在行尾的 Menu/ProgressView），让选择按钮右侧内容与状态指示左让。
    var trailingAccessoryWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    /// 空闲行 86% primary；Increase Contrast 时 100%。
    private var quietPrimaryOpacity: Double {
        contrast == .increased ? 1 : 0.86
    }

    private var statusColor: Color {
        switch row.status {
        case .attention: return HMColor.warning
        case .running: return HMColor.textSecondary
        case .unread: return Color(uiColor: .systemBlue)
        case .none: return .clear
        }
    }

    private var titleWeight: Font.Weight {
        if row.isArchived { return .regular }
        if row.isCurrent { return .semibold }
        if row.status != .none { return .medium }
        return .regular
    }

    private var titleColor: Color {
        if row.isArchived { return HMColor.textTertiary }
        if row.isCachedOnly { return HMColor.textSecondary }
        if row.isCurrent || row.status != .none { return HMColor.textPrimary }
        return HMColor.textPrimary.opacity(quietPrimaryOpacity)
    }

    private var accessibilityHint: String {
        if row.isRemote {
            if row.isArchived {
                return row.hasContextMenu ? "已归档，取消归档后可查看，长按或点按更多操作打开菜单" : "已归档，取消归档后可查看"
            }
            return row.hasContextMenu ? "轻点打开会话，长按或点按更多操作打开菜单" : "轻点打开会话"
        }
        if row.isArchived {
            return row.hasContextMenu ? "已归档，取消归档后可查看，长按打开操作菜单" : "已归档，取消归档后可查看"
        }
        if row.isCachedOnly { return "轻点刷新会话列表" }
        return row.hasContextMenu ? "轻点打开会话，长按打开操作菜单" : "轻点打开会话"
    }

    @ViewBuilder
    private var indicator: some View {
        if !row.isArchived {
            switch row.status {
            case .running:
                HMRunningRing(reduceMotion: reduceMotion)
            case .attention, .unread:
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
            case .none:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var buttonBody: some View {
        Button(action: onSelect) {
            HStack(spacing: 8) {
                Text(row.title)
                    .font(.body.weight(titleWeight))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                Spacer(minLength: 6)
                indicator
                    .frame(width: 18, height: 18)
            }
            .padding(.leading, titleLeadingInset)
            .padding(.trailing, 12 + trailingAccessoryWidth)
            .frame(height: 44)
            .background(row.isArchived ? Color.clear
                        : (row.isCurrent ? HMColor.surfaceMuted : Color.clear),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .opacity(row.isCachedOnly ? 0.72 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.title)
        .accessibilityValue(row.accessibilityValue)
        .accessibilityAddTraits(row.isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(accessibilityHint)
    }

    @ViewBuilder
    private var remoteAccessibilityActions: some View {
        let canWrite = !row.remoteWritesDisabled
        if row.isArchived {
            Button("标签…") { onAction(.tags, row) }
            Button("任务提醒…") { onAction(.alerts, row) }
            if row.canUnarchive && canWrite {
                Button("取消归档") { onAction(.unarchive, row) }
            }
            Button("复制会话 ID") { onAction(.copyID, row) }
        } else {
            Button("标签…") { onAction(.tags, row) }
            Button("任务提醒…") { onAction(.alerts, row) }
            if row.canPin && canWrite {
                Button(row.pinned ? "取消置顶" : "置顶会话") { onAction(.pin, row) }
            }
            if row.canRename && canWrite {
                Button("重命名") { onAction(.rename, row) }
            }
            if row.canFork && canWrite {
                Button("分叉会话") { onAction(.fork, row) }
            }
            Button("复制会话 ID") { onAction(.copyID, row) }
            Button("刷新远程会话") { onAction(.refresh, row) }
            if row.canArchive && canWrite {
                Button("归档会话") { onAction(.archive, row) }
            }
        }
    }

    var body: some View {
        if row.hasContextMenu && !row.isCachedOnly && row.isRemote {
            buttonBody
                .contextMenu { hmDrawerMenuItems(for: row, perform: onAction) }
                .accessibilityActions { remoteAccessibilityActions }
        } else if row.hasContextMenu && !row.isCachedOnly && row.isArchived {
            buttonBody
                .contextMenu { hmDrawerMenuItems(for: row, perform: onAction) }
                .accessibilityAction(named: Text("任务提醒…")) { onAction(.alerts, row) }
                .accessibilityAction(named: Text("取消归档")) { onAction(.unarchive, row) }
                .accessibilityAction(named: Text("复制会话 ID")) { onAction(.copyID, row) }
        } else if row.hasContextMenu && !row.isCachedOnly && row.isRemoteReadOnly {
            buttonBody
                .contextMenu { hmDrawerMenuItems(for: row, perform: onAction) }
                .accessibilityAction(named: Text("任务提醒…")) { onAction(.alerts, row) }
                .accessibilityAction(named: Text("复制会话 ID")) { onAction(.copyID, row) }
                .accessibilityAction(named: Text("刷新远程会话")) { onAction(.refresh, row) }
        } else if row.hasContextMenu && !row.isCachedOnly {
            buttonBody
                .contextMenu { hmDrawerMenuItems(for: row, perform: onAction) }
                .accessibilityAction(named: Text("任务提醒…")) { onAction(.alerts, row) }
                .accessibilityAction(named: Text(row.pinned ? "取消置顶" : "置顶会话")) { onAction(.pin, row) }
                .accessibilityAction(named: Text("重命名")) { onAction(.rename, row) }
                .accessibilityAction(named: Text("分叉会话")) { onAction(.fork, row) }
                .accessibilityAction(named: Text("归档会话")) { onAction(.archive, row) }
                .accessibilityAction(named: Text("移入回收站")) { onAction(.trash, row) }
                .accessibilityAction(named: Text("彻底删除…")) { onAction(.permanentDelete, row) }
        } else {
            buttonBody
        }
    }
}
