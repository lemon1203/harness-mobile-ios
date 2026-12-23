import SwiftUI
import UIKit

// MARK: - 设计令牌（颜色 / 圆角 / 间距 / 字体）
//
// 一套统一的视觉语言：中性画布 + 克制的墨色主操作 + 少量靛蓝强调色。
// 所有颜色都是动态 UIColor，自动跟随系统浅色 / 深色外观。

enum HMColor {
    // 画布与表面
    static let canvas = dynamic(light: 0xF5F5F7, dark: 0x0B0B0D)
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x161619)
    static let surfaceMuted = dynamic(light: 0xECECF0, dark: 0x222227)
    static let codeSurface = dynamic(light: 0xF0F0F4, dark: 0x101013)
    static let fillSoft = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.045, darkAlpha: 0.065)
    static let fillStrong = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.08, darkAlpha: 0.11)

    // 文本
    static let textPrimary = dynamic(light: 0x111114, dark: 0xF5F5F7)
    static let textSecondary = dynamic(light: 0x66666E, dark: 0xA3A3AC)
    static let textTertiary = dynamic(light: 0x84848D, dark: 0x86868F)

    // 主操作（墨色）
    static let ink = dynamic(light: 0x0E0E11, dark: 0xF2F2F4)
    static let onInk = dynamic(light: 0xFFFFFF, dark: 0x0E0E11)

    // 强调色（只用于运行态、选中态、模型档位与少量高光）
    static let accent = dynamic(light: 0x3D66F5, dark: 0x7D9DFF)
    static let accentDeep = dynamic(light: 0x6A45F0, dark: 0xA88BFF)
    static let accentSoft = dynamic(light: 0x3D66F5, dark: 0x7D9DFF, lightAlpha: 0.10, darkAlpha: 0.17)
    static let accentSurface = dynamic(light: 0x3D66F5, dark: 0x7D9DFF, lightAlpha: 0.055, darkAlpha: 0.10)
    static let accentGlow = dynamic(light: 0x3D66F5, dark: 0x6C8CFF, lightAlpha: 0.08, darkAlpha: 0.15)

    // 用户消息气泡（白字对比度在深浅色下都足够）
    static let bubbleStart = dynamic(light: 0x3D66F5, dark: 0x3A5BE0)
    static let bubbleEnd = dynamic(light: 0x6A45F0, dark: 0x5C3FD9)

    // 语义色
    static let success = dynamic(light: 0x0E8A5E, dark: 0x3DD68C)
    static let warning = dynamic(light: 0xB8730A, dark: 0xF5A524)
    static let danger = dynamic(light: 0xD93A40, dark: 0xFF6B6B)

    // 描边、分隔与阴影
    static let hairline = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.075, darkAlpha: 0.095)
    static let stroke = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.13, darkAlpha: 0.16)
    static let shadow = dynamic(light: 0x000000, dark: 0x000000, lightAlpha: 0.07, darkAlpha: 0.42)
    static let panelShadow = dynamic(light: 0x000000, dark: 0x000000, lightAlpha: 0.16, darkAlpha: 0.58)

    // 输入容器表面
    static let composerTint = dynamic(light: 0xFFFFFF, dark: 0x17171B, lightAlpha: 0.80, darkAlpha: 0.84)
    static let composerStroke = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.085, darkAlpha: 0.15)

    private static func dynamic(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            return UIColor.hmHex(isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }
}

private extension UIColor {
    static func hmHex(_ hex: UInt32, alpha: CGFloat = 1) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha
        )
    }
}

enum HMMetrics {
    static let radiusXS: CGFloat = 8
    static let radiusS: CGFloat = 12
    static let radiusM: CGFloat = 16
    static let radiusL: CGFloat = 20
    static let radiusXL: CGFloat = 26
    static let pagePadding: CGFloat = 16
    static let readableWidth: CGFloat = 760
}

enum HMSpacing {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 22
}

enum HMFont {
    static let hero = Font.system(size: 30, weight: .bold)
    static let pageTitle = Font.system(size: 28, weight: .bold)
    static let section = Font.system(size: 18, weight: .semibold)
    static let cardTitle = Font.system(size: 15.5, weight: .semibold)
    static let body = Font.system(.body)
    static let callout = Font.system(.callout)
    static let subheadline = Font.system(.subheadline)
    static let footnote = Font.system(.footnote)
    static let caption = Font.system(.caption)
    static let micro = Font.system(size: 11, weight: .semibold)
    static let mono = Font.system(.footnote, design: .monospaced)
}

// MARK: - 触感反馈

@MainActor
enum HMHaptics {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func press() { UIImpactFeedbackGenerator(style: .medium).impactOccurred(intensity: 0.8) }
    static func select() { UISelectionFeedbackGenerator().selectionChanged() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
    static func error() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
}

// MARK: - 按压缩放

struct HMScaleButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        return configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .opacity(configuration.isPressed ? 0.86 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == HMScaleButtonStyle {
    static var hmPress: HMScaleButtonStyle { HMScaleButtonStyle() }
}

// MARK: - 胶囊按钮（主要 / 次要 / 危险 / 强调）

struct HMButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, destructive, accent }
    var kind: Kind = .primary
    var height: CGFloat = 48
    var fullWidth: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        return configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 20)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: height)
            .background(pillBackground)
            .overlay(Capsule().strokeBorder(border, lineWidth: kind == .secondary ? 1 : 0))
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.84 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }

    private var foreground: Color {
        switch kind {
        case .primary: return HMColor.onInk
        case .secondary: return HMColor.textPrimary
        case .destructive: return HMColor.danger
        case .accent: return Color.white
        }
    }

    private var border: Color {
        switch kind {
        case .secondary: return HMColor.stroke.opacity(0.8)
        default: return Color.clear
        }
    }

    @ViewBuilder
    private var pillBackground: some View {
        switch kind {
        case .primary:
            Capsule().fill(HMColor.ink)
        case .secondary:
            Capsule().fill(HMColor.fillSoft)
        case .destructive:
            Capsule().fill(HMColor.danger.opacity(0.11))
        case .accent:
            Capsule().fill(LinearGradient(colors: [HMColor.bubbleStart, HMColor.bubbleEnd], startPoint: .leading, endPoint: .trailing))
        }
    }
}

// MARK: - 通用容器 / 背景 / 小组件

/// 全屏或页面内背景：中性画布 + 顶部极淡的强调色光晕。
struct HMBackdrop: View {
    var body: some View {
        ZStack {
            HMColor.canvas
            LinearGradient(colors: [HMColor.accentGlow, HMColor.accentGlow.opacity(0)], startPoint: .top, endPoint: .center)
        }
        .ignoresSafeArea()
    }
}

struct HMCardModifier: ViewModifier {
    var radius: CGFloat = HMMetrics.radiusL
    var fill: Color = HMColor.surface
    var shadow: Bool = true

    func body(content: Content) -> some View {
        return content
            .background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(HMColor.hairline, lineWidth: 0.8)
            )
            .shadow(color: shadow ? HMColor.shadow : Color.clear, radius: 14, x: 0, y: 6)
    }
}

extension View {
    func hmCard(radius: CGFloat = HMMetrics.radiusL, fill: Color = HMColor.surface, shadow: Bool = true) -> some View {
        return modifier(HMCardModifier(radius: radius, fill: fill, shadow: shadow))
    }

    /// 设置、表单类页面统一使用：隐藏系统滚动背景并铺上画布。
    func hmFormBackground() -> some View {
        return self
            .scrollContentBackground(.hidden)
            .background { HMBackdrop() }
            .tint(HMColor.accent)
    }
}

/// 圆角方形图标底座（图标自带淡色底与描边）。
struct HMIconTile: View {
    let systemName: String
    var tint: Color = HMColor.accent
    var size: CGFloat = 34
    var iconSize: CGFloat = 15

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: iconSize, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.30, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                    .strokeBorder(tint.opacity(0.16), lineWidth: 0.8)
            )
            .accessibilityHidden(true)
    }
}

/// 小型胶囊徽标。
struct HMBadge: View {
    let text: String
    var tint: Color = HMColor.textSecondary

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.11), in: Capsule())
    }
}

/// 细分隔线。
struct HMDivider: View {
    var leadingInset: CGFloat = 0

    var body: some View {
        Rectangle()
            .fill(HMColor.hairline)
            .frame(height: 0.5)
            .padding(.leading, leadingInset)
            .accessibilityHidden(true)
    }
}

/// 页面内小节标题。
struct HMSectionLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(HMColor.textSecondary)
            .tracking(0.6)
            .padding(.horizontal, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// 品牌标识：靛蓝到紫的渐变圆角方块 + 星芒，自绘组合，不依赖任何素材。
struct HMBrandMark: View {
    var size: CGFloat = 40
    var iconSize: CGFloat = 18

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [HMColor.bubbleStart, HMColor.bubbleEnd],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.28), Color.white.opacity(0)],
                        startPoint: .top,
                        endPoint: .center
                    )
                )
            Image(systemName: "sparkles")
                .font(.system(size: iconSize, weight: .bold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.9)
        )
        .accessibilityHidden(true)
    }
}

/// 顶部栏的圆形图标按钮底座（返回 / 工作台等）。
struct HMBarIcon: View {
    let systemName: String
    var size: CGFloat = 34
    var iconSize: CGFloat = 14

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: iconSize, weight: .semibold))
            .foregroundStyle(HMColor.textPrimary)
            .frame(width: size, height: size)
            .background(HMColor.fillSoft, in: Circle())
            .overlay(Circle().strokeBorder(HMColor.hairline, lineWidth: 0.8))
            .contentShape(Circle())
    }
}

/// 表单 / 设置内的提示条。
struct HMNotice: View {
    enum Tone { case info, success, warning, error }
    let text: String
    var tone: Tone = .info
    var icon: String? = nil

    private var tint: Color {
        switch tone {
        case .info: return HMColor.textSecondary
        case .success: return HMColor.success
        case .warning: return HMColor.warning
        case .error: return HMColor.danger
        }
    }

    private var symbol: String {
        if let icon { return icon }
        switch tone {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(tone == .error ? HMColor.danger : HMColor.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(tint.opacity(tone == .info ? 0.06 : 0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(tint.opacity(tone == .info ? 0.10 : 0.18), lineWidth: 0.8)
        )
    }
}

/// 居中的空状态 / 错误状态卡片内容。
struct HMStateCard: View {
    let icon: String
    let title: String
    var message: String? = nil
    var tint: Color = HMColor.accent
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 14) {
            HMIconTile(systemName: icon, tint: tint, size: 58, iconSize: 24)
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
                .multilineTextAlignment(.center)
            if let message, !message.isEmpty {
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(HMColor.textSecondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let actionTitle, let action {
                Button {
                    HMHaptics.tap()
                    action()
                } label: {
                    Text(actionTitle)
                }
                .buttonStyle(HMButtonStyle(kind: .primary, height: 46, fullWidth: false))
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 30)
        .frame(maxWidth: .infinity)
        .hmCard(radius: 22, fill: HMColor.surface, shadow: false)
    }
}

/// 设置页使用的墨色选中胶囊分段控件（泛型：选项需 Hashable + Identifiable）。
struct HMSegmentedPicker<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var icon: ((Option) -> String)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options) { option in
                let active = option == selection
                Button {
                    guard option != selection else { return }
                    HMHaptics.select()
                    withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                        selection = option
                    }
                } label: {
                    HStack(spacing: 5) {
                        if let icon {
                            Image(systemName: icon(option))
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text(title(option))
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(active ? HMColor.onInk : HMColor.textSecondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(active ? AnyShapeStyle(HMColor.ink) : AnyShapeStyle(Color.clear), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(HMScaleButtonStyle())
                .accessibilityLabel(title(option))
                .accessibilityAddTraits(active ? [.isSelected] : [])
            }
        }
        .padding(4)
        .background(HMColor.surfaceMuted.opacity(0.85), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
    }
}

/// 设置行 / 底部面板中的“图标底座 + 标题 + 说明”行头。
struct HMSettingRowHeader: View {
    let icon: String
    let title: String
    let subtitle: String
    var tint: Color = HMColor.textSecondary

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            HMIconTile(systemName: icon, tint: tint, size: 32, iconSize: 13)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                Text(subtitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }
}

/// 会话头部的身份标记：渐变圆角方块 + 当前工作方式图标 + 右下角状态点（生成中=强调色，空闲=绿色）。
struct HMChatIdentityMark: View {
    let symbol: String
    var isActive: Bool = false
    var size: CGFloat = 34

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [HMColor.bubbleStart, HMColor.bubbleEnd],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: symbol)
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.2), lineWidth: 0.8)
            )

            Circle()
                .fill(isActive ? HMColor.accent : HMColor.success)
                .frame(width: 9, height: 9)
                .overlay(Circle().strokeBorder(HMColor.canvas, lineWidth: 2))
                .offset(x: 3, y: 3)
        }
        .frame(width: size + 3, height: size + 3)
    }
}
