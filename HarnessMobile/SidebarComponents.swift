import SwiftUI
import UIKit

/// 本机与远程侧栏共用的纯展示组件：统一 Fish 式轻列表视觉，避免两端分叉。
/// 组件只负责样式与无障碍文案，不承载点击、菜单、搜索 RPC 等业务行为。

/// 根页/侧栏工作区与会话行的对齐几何：30/28 tile 列下，会话标题与工作区标题左缘统一对齐。
internal enum HMSidebarRowLayout {
    static let contentLeadingInset: CGFloat = 12
    static let workspaceTileSize: CGFloat = 28
    static let workspaceTitleSpacing: CGFloat = 10
    /// 12 + 28 + 10 = 50：工作区名称左缘，也是组内会话标题左缘。
    static let sessionTitleLeadingInset: CGFloat = contentLeadingInset + workspaceTileSize + workspaceTitleSpacing
}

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

    /// 工作区按名称 FNV 确定性取色（同名本机/远程同色、跨启动稳定）；未分组 tray 用中性灰。
    private var workspaceTileColor: Color {
        let base = iconName.hasSuffix(".fill") ? String(iconName.dropLast(".fill".count)) : iconName
        if base == "tray" { return HMIconPalette.gray }
        return HMIconPalette.providerColor(for: title)
    }

    var body: some View {
        return HStack(spacing: 0) {
            Button {
                onToggle()
            } label: {
                HStack(spacing: HMSidebarRowLayout.workspaceTitleSpacing) {
                    HMSettingsIconTile(symbol: resolvedIconName,
                                       color: workspaceTileColor,
                                       size: HMSidebarRowLayout.workspaceTileSize,
                                       iconSize: 14,
                                       cornerRadius: 8)
                    Text(title)
                        .font(.system(size: 16.5, weight: .medium))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    Text("\(count)")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(HMColor.textSecondary)
                            .frame(width: 14, height: 14)
                            .accessibilityHidden(true)
                    }
                    Spacer(minLength: 4)
                }
                // tile 从 12pt 行内左缘起，工作区名左缘 = 12 + 28 + 10 = 50，与会话行 titleLeadingInset 对齐。
                .padding(.leading, HMSidebarRowLayout.contentLeadingInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityText)
            trailing
        }
        .padding(.trailing, HMSidebarRowLayout.contentLeadingInset)
    }
}

struct HMSidebarEmptyHint: View {
    let text: String

    var body: some View {
        return Text(text)
            .font(.system(size: 14, weight: .regular))
            .foregroundStyle(HMColor.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
    }
}
