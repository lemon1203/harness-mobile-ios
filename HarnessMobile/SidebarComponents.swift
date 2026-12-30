import SwiftUI
import UIKit

/// 本机与远程侧栏共用的纯展示组件：统一 Fish 式轻列表视觉，避免两端分叉。
/// 组件只负责样式与无障碍文案，不承载点击、菜单、搜索 RPC 等业务行为。

struct HMSidebarWorkspaceHeader<Trailing: View>: View {
    let title: String
    let count: Int
    let collapsed: Bool
    let iconName: String
    let isPinned: Bool
    let accessibilityText: String
    let onToggle: () -> Void
    let trailing: Trailing

    init(title: String,
         count: Int,
         collapsed: Bool,
         iconName: String = "folder",
         isPinned: Bool = false,
         accessibilityText: String,
         onToggle: @escaping () -> Void,
         @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.count = count
        self.collapsed = collapsed
        self.iconName = iconName
        self.isPinned = isPinned
        self.accessibilityText = accessibilityText
        self.onToggle = onToggle
        self.trailing = trailing()
    }

    /// 文件夹行不再有 chevron：collapsed 用 folder/tray，expanded 用 folder.fill/tray.fill。
    private var resolvedIconName: String {
        let base = iconName.hasSuffix(".fill") ? String(iconName.dropLast(".fill".count)) : iconName
        return collapsed ? base : base + ".fill"
    }

    var body: some View {
        return HStack(spacing: 0) {
            Button {
                onToggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: resolvedIconName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(HMColor.textSecondary)
                        .frame(width: 14, height: 14)
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                    Text("\(count)")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(HMColor.textTertiary)
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(HMColor.textSecondary)
                            .frame(width: 14, height: 14)
                            .accessibilityHidden(true)
                    }
                    Spacer(minLength: 4)
                }
                // 图标从 12pt 行内左缘起，folder 名左缘 = 12 + 14 + 8 = 34，与会话行 titleLeadingInset 对齐。
                .padding(.leading, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityText)
            trailing
        }
        .padding(.trailing, 12)
    }
}

struct HMSidebarEmptyHint: View {
    let text: String

    var body: some View {
        return Text(text)
            .font(.system(size: 13, weight: .regular))
            .foregroundStyle(HMColor.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
    }
}
