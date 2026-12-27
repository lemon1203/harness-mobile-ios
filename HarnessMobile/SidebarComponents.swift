import SwiftUI
import UIKit

/// 本机与远程侧栏共用的纯展示组件：统一 Fish 式轻列表视觉，避免两端分叉。
/// 组件只负责样式与无障碍文案，不承载点击、菜单、搜索 RPC 等业务行为。

struct HMSidebarSearchField: View {
    let placeholder: String
    @Binding var text: String
    var onSubmit: (() -> Void)? = nil
    var onClear: (() -> Void)? = nil
    var dismissKeyboardOnSubmit = false

    var body: some View {
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(HMColor.textTertiary)
            TextField(placeholder, text: $text)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(HMColor.textPrimary)
                .tint(HMColor.accent)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit {
                    if dismissKeyboardOnSubmit {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                        to: nil, from: nil, for: nil)
                    }
                    onSubmit?()
                }
            if !text.isEmpty {
                Button {
                    HMHaptics.tap()
                    text = ""
                    onClear?()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(HMColor.textTertiary)
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(HMColor.surfaceMuted, in: Capsule())
    }
}

struct HMSidebarFilterChip: View {
    let title: String
    let count: Int
    let selected: Bool
    let action: () -> Void

    var body: some View {
        return Button {
            action()
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text("\(count)")
                    .font(.system(size: 11.5, weight: .medium))
                    .opacity(0.65)
            }
            .foregroundStyle(selected ? HMColor.accent : HMColor.textSecondary)
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background(selected ? AnyShapeStyle(HMColor.control) : AnyShapeStyle(HMColor.surface), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(HMScaleButtonStyle())
        .accessibilityLabel("\(title)，\(count) 个会话\(selected ? "，已选中" : "")")
    }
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

struct HMSidebarSessionRowContent<Trailing: View>: View {
    let title: String
    var highlighted: Bool = false
    let trailing: Trailing

    init(title: String,
         highlighted: Bool = false,
         @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.highlighted = highlighted
        self.trailing = trailing()
    }

    var body: some View {
        return HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(HMColor.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 6)
            trailing
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(highlighted ? HMColor.surfaceMuted : Color.clear,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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
