import SwiftUI

/// 本机/远程会话顶部共用的浮层菜单卡片（HM 玻璃容器，不用系统白色 sheet）。
struct HMChatMenuCard<Content: View>: View {
    var width: CGFloat = 292
    let content: Content

    init(width: CGFloat = 292, @ViewBuilder content: () -> Content) {
        self.width = width
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .padding(.vertical, 4)
        .frame(width: width, alignment: .leading)
        .modifier(HMGlassContainerModifier(cornerRadius: 18))
        .shadow(color: HMColor.shadow, radius: 10, x: 0, y: 6)
    }
}

/// 浮层菜单里的单行操作：图标 + 标题 + 可选右侧值/说明；保持与旧本机标题菜单一致的 40pt 行高。
struct HMChatMenuRow: View {
    let icon: String
    let title: String
    var value: String? = nil
    var hint: String = ""
    let action: () -> Void

    var body: some View {
        Button {
            action()
        } label: {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(HMColor.textPrimary)
                Spacer(minLength: 6)
                if let value {
                    Text(value)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(hint.isEmpty ? "" : hint)
    }
}
