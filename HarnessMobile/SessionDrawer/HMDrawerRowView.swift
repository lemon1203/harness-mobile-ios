import SwiftUI

/// 唯一抽屉的安静单行：44pt 热区、单一尾状态、Dynamic Type / VoiceOver 完整。
struct HMDrawerRowView: View {
    let row: HMDrawerRow
    let onSelect: () -> Void
    let onAction: (HMDrawerAction, HMDrawerRow) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var statusColor: Color {
        switch row.status {
        case .attention: return HMColor.warning
        case .running: return HMColor.success
        case .unread: return Color(uiColor: .systemBlue)
        case .none: return .clear
        }
    }

    private var titleWeight: Font.Weight {
        if row.isCurrent { return .semibold }
        if row.status != .none { return .medium }
        return .regular
    }

    private var titleColor: Color {
        row.isCachedOnly ? HMColor.textSecondary : (row.status == .none ? HMColor.textSecondary : HMColor.textPrimary)
    }

    @ViewBuilder
    private var statusDot: some View {
        if row.status != .none {
            Circle()
                .fill(statusColor)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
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
                statusDot
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(row.isCurrent ? HMColor.surfaceMuted : Color.clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .opacity(row.isCachedOnly ? 0.72 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.title)
        .accessibilityValue(row.isCachedOnly ? "\(row.accessibilityValue)，缓存待刷新" : row.accessibilityValue)
        .accessibilityAddTraits(row.isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(row.isCachedOnly ? "轻点刷新会话列表" : "轻点打开会话，长按打开操作菜单")
    }

    var body: some View {
        Group {
            if row.hasContextMenu && !row.isCachedOnly {
                buttonBody
                    .contextMenu {
                        hmDrawerMenuItems(for: row, perform: onAction)
                    }
                    .accessibilityAction(named: Text(row.pinned ? "取消置顶" : "置顶会话")) { onAction(.pin, row) }
                    .accessibilityAction(named: Text("重命名")) { onAction(.rename, row) }
                    .accessibilityAction(named: Text("分叉会话")) { onAction(.fork, row) }
                    .accessibilityAction(named: Text("归档会话")) { onAction(.archive, row) }
                    .accessibilityAction(named: Text("移入回收站")) { onAction(.trash, row) }
                    .accessibilityAction(named: Text("彻底删除…")) { onAction(.permanentDelete, row) }
            } else {
                buttonBody
                    .accessibilityHint(row.isCachedOnly ? "轻点刷新会话列表" : "轻点打开会话")
            }
        }
    }
}
