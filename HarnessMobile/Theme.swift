import SwiftUI
import UIKit

// MARK: - 设计令牌（颜色 / 圆角 / 间距 / 字体）
//
// 单色 · 原生 iOS + Fish Pocket 气质：纯白画布、低对比浅灰 field/grouped/bubble、靠留白分组；
// 不画卡片描边、不堆标签横幅；颜色只用于运行状态小圆点、语义警告与代码改动。
// 浅/深色两套由我们自己的 HMColor 动态令牌实现，不依赖外部 Assets。

enum HMColor {
    // 纯白画布 / 分组列表（22pt 大圆角、无描边）
    static let canvas = dynamic(light: 0xFFFFFF, dark: 0x0C0C0D)
    static let surface = dynamic(light: 0xF5F5F6, dark: 0x141416)
    static let surfaceMuted = dynamic(light: 0xECECEE, dark: 0x222225)
    static let codeSurface = dynamic(light: 0xF3F3F4, dark: 0x1A1A1C)
    static let field = dynamic(light: 0xF3F3F4, dark: 0x1A1A1C)
    static let control = dynamic(light: 0xE5E5E8, dark: 0x2A2A2E)
    static let fillSoft = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.035, darkAlpha: 0.05)
    static let fillStrong = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.075, darkAlpha: 0.10)

    // 文字阶：主 16pt、次 13–14pt、弱图标
    static let textPrimary = dynamic(light: 0x0C0C0D, dark: 0xF2F2F3)
    static let textSecondary = dynamic(light: 0x6B6B72, dark: 0x9A9AA0)
    static let textTertiary = dynamic(light: 0xA3A3AA, dark: 0x6E6E74)

    // 主操作（墨色）；强调一律收敛到墨色
    static let ink = textPrimary
    static let onInk = dynamic(light: 0xFFFFFF, dark: 0x0C0C0D)

    static let accent = ink
    static let accentDeep = textSecondary
    static let accentSoft = control
    static let accentSurface = surfaceMuted
    static let accentGlow = Color.clear

    // 用户气泡 / 搜索框 / 选中行（纯浅灰，无渐变）
    static let bubbleStart = surfaceMuted
    static let bubbleEnd = surfaceMuted
    static let brand = ink
    static let brandOn = onInk

    // 语义色：运行状态与警告/错误
    static let success = dynamic(light: 0x12A06A, dark: 0x3DD68C)
    static let warning = dynamic(light: 0xD98A00, dark: 0xF5A524)
    static let danger = Color(uiColor: .systemRed)

    // 描边（#E3E3E6 / #2E2E32），阴影几乎不用
    static let hairline = dynamic(light: 0xE3E3E6, dark: 0x2E2E32)
    static let stroke = hairline
    static let shadow = Color.black.opacity(0.02)
    static let panelShadow = Color.black.opacity(0.06)

    static let composerTint = field
    static let composerStroke = hairline
    static let solidStroke = hairline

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
    static let radiusXS: CGFloat = 6
    static let radiusS: CGFloat = 10
    static let radiusM: CGFloat = 22
    static let radiusL: CGFloat = 22
    static let radiusXL: CGFloat = 28
    static let radiusComposer: CGFloat = 28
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

enum HMHaptics {
    /// 长期持有 generator 并在手势按下/触发前 `prepare()`：
    /// 每次新建后立刻触发会让 Taptic Engine 来不及就绪，iOS 27 上常被直接丢弃（滑块拖动、
    /// `HMSegmentedPicker` 选择等表现为无震动）。`UIFeedbackGenerator` 自动遵循系统“触感”开关；
    /// Reduce Motion 只减弱界面动效、不抑制触感，这里强制主线程触发。
    private static let softImpact = UIImpactFeedbackGenerator(style: .soft)
    private static let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private static let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private static let selection = UISelectionFeedbackGenerator()
    private static let notification = UINotificationFeedbackGenerator()

    private static func perform(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }

    /// 在按下/拖动开始前预热：不产生震动，只让随后的首个 `select()`/`tap()` 不丢。
    static func prepare() {
        perform {
            softImpact.prepare()
            lightImpact.prepare()
            mediumImpact.prepare()
            selection.prepare()
            notification.prepare()
        }
    }

    /// 手势提交抽屉开/合的轻触感（对齐 OpenCode `.snap`）。
    static func snap() {
        perform {
            softImpact.prepare()
            softImpact.impactOccurred(intensity: 0.7)
        }
    }

    static func tap() {
        perform {
            lightImpact.prepare()
            lightImpact.impactOccurred()
        }
    }

    static func press() {
        perform {
            mediumImpact.prepare()
            mediumImpact.impactOccurred(intensity: 0.8)
        }
    }

    static func select() {
        perform {
            selection.prepare()
            selection.selectionChanged()
        }
    }

    static func success() {
        perform {
            notification.prepare()
            notification.notificationOccurred(.success)
        }
    }

    static func warning() {
        perform {
            notification.prepare()
            notification.notificationOccurred(.warning)
        }
    }

    static func error() {
        perform {
            notification.prepare()
            notification.notificationOccurred(.error)
        }
    }
}

// MARK: - 按压缩放

struct HMScaleButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        return configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .opacity(configuration.isPressed ? 0.86 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, pressed in
                // 手指按下时预热 Taptic Engine；真正的值变化/点击才在 action 里触发震动。
                if pressed { HMHaptics.prepare() }
            }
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
        case .accent: return HMColor.ink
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
            Capsule().fill(HMColor.surface)
        }
    }
}

// MARK: - 通用容器 / 背景 / 小组件

/// 全屏或页面内背景：中性画布 + 顶部极淡的强调色光晕。
struct HMBackdrop: View {
    var body: some View {
        HMColor.canvas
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

// MARK: - 全站原生 Liquid Glass chrome
//
// 自用 iOS 27.3：底部 Tab、聊天头、sheet 顶部工具按钮、附件 + / 发送 / 图片预览操作统一使用
// 系统原生 Glass 按钮，尺寸/热区/间距由系统决定；仅系统 Reduce Transparency / Increase Contrast 自动降级。

/// 统一圆形玻璃图标按钮：iOS 26+ 用单层 `.glassEffect(.regular.interactive(), in: .circle)`，
/// 由系统决定尺寸、热区与按压；只用于自定义 chrome（不能放进原生 `.toolbar`，避免双层玻璃）。
struct HMGlassChromeButton: View {
    let systemName: String
    let label: String
    var isEnabled: Bool = true
    var size: CGFloat = 44
    var action: () -> Void

    /// 图标固定 20pt 方格 + `(size-20)/2` 内边距 = 稳定圆形点击区（默认 44pt），
    /// 不随 SF Symbol 固有宽度抖动。
    private var icon: some View {
        Image(systemName: systemName)
            .font(.system(size: 20, weight: .medium))
            .frame(width: 20, height: 20)
            .padding((size - 20) / 2)
            .contentShape(Circle())
    }

    @ViewBuilder
    var body: some View {
        if #available(iOS 26.0, *) {
            Button(action: action) {
                icon
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .disabled(!isEnabled)
            .accessibilityLabel(label)
        } else {
            Button(action: action) {
                icon
            }
            .buttonStyle(.borderless)
            .disabled(!isEnabled)
            .accessibilityLabel(label)
        }
    }
}

/// 自定义 chrome 单层玻璃胶囊（模式/标题/浮层容器）。
struct HMGlassCapsuleModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content.background(.ultraThinMaterial, in: Capsule())
        }
    }
}

/// 玻璃容器材质（composer / 浮层）：iOS 26+ 用 `.glassEffect(.regular)`，旧系统用系统超薄材质。
struct HMGlassContainerModifier: ViewModifier {
    var cornerRadius: CGFloat = 28

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            content
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }
}

/// 原生底部 Sheet（会话信息卡 / Agent 权限卡 / 模型卡）统一排版指标。
/// 三者共用原生 sheet 表面、宽度与行胶囊规格，不叠加自绘玻璃容器。
enum HMSheetMetrics {
    static let horizontalPadding: CGFloat = 18
    static let topPadding: CGFloat = 28
    static let bottomPadding: CGFloat = 24
    static let maxWidth: CGFloat = 640
    static let rowCornerRadius: CGFloat = 20
    static let rowMinHeight: CGFloat = 48
    static let rowHorizontalPadding: CGFloat = 16
}

/// 上述三张原生 Sheet 的行胶囊底色：与系统 sheet 材质叠加，仅用于区分可点行。
/// 作为 ShapeStyle 使用，可直接传给 `.background(_:in:)`。
struct HMSheetRowFill: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> some ShapeStyle {
        return rowColor(in: environment)
    }

    private func rowColor(in environment: EnvironmentValues) -> Color {
        switch (environment.colorScheme, environment.colorSchemeContrast) {
        case (.dark, .increased): return .white.opacity(0.16)
        case (.dark, _): return .white.opacity(0.085)
        case (_, .increased): return .black.opacity(0.11)
        default: return .black.opacity(0.055)
        }
    }
}

private struct HMSolidSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var fill: Color = HMColor.surface
    var stroke: Color = HMColor.hairline
    var shadow: Bool = true

    func body(content: Content) -> some View {
        return content
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(stroke, lineWidth: 1))
            .shadow(color: shadow ? HMColor.shadow : Color.clear,
                    radius: shadow ? 8 : 0,
                    x: 0,
                    y: shadow ? 3 : 0)
    }
}

extension View {
    /// 统一实底控件/浮层表面：纯色 + 发丝描边 + 克制阴影（无 Material、无高光假玻璃）。
    func hmSolid<S: InsettableShape>(in shape: S,
                                     fill: Color = HMColor.surface,
                                     stroke: Color = HMColor.hairline,
                                     shadow: Bool = true) -> some View {
        return modifier(HMSolidSurface(shape: shape, fill: fill, stroke: stroke, shadow: shadow))
    }

    /// sheet 页面统一原生玻璃材质底（系统自动降级）。
    func hmSolidSheet() -> some View {
        return self.presentationBackground(HMColor.canvas.opacity(0.72))
    }
}

/// 通栏页头背景：不透明画布色 + 可选底部发丝线。
struct HMHeaderBarBackdrop: View {
    var fill: Color = HMColor.canvas
    var hairlineOnBottom: Bool = true

    private var alignment: Alignment { hairlineOnBottom ? .bottom : .top }

    var body: some View {
        ZStack(alignment: alignment) {
            Rectangle().fill(fill)
            Rectangle()
                .fill(HMColor.hairline)
                .frame(height: 0.5)
                .frame(maxHeight: .infinity, alignment: alignment)
        }
    }
}

/// 所有底部 sheet 的统一背景：不透明画布色（无 Material / 高光 / 渐变）。
struct HMSheetSurface: View {
    var body: some View {
        HMColor.canvas
            .ignoresSafeArea()
    }
}

/// 单色小图标（原方形彩色底板已去掉，改为 iOS 原生克制的图标列）。
struct HMIconTile: View {
    let systemName: String
    var tint: Color = HMColor.accent
    var size: CGFloat = 34
    var iconSize: CGFloat = 15

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: iconSize, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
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
        return Text(title)
            .font(.system(size: 13, weight: .regular))
            .foregroundStyle(HMColor.textSecondary)
            .padding(.horizontal, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// 品牌标识：单色墨色圆角方块 + 反白星芒，自绘组合，不依赖任何素材。
struct HMBrandMark: View {
    var size: CGFloat = 40
    var iconSize: CGFloat = 18

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                .fill(HMColor.brand)
            Image(systemName: "sparkles")
                .font(.system(size: iconSize, weight: .bold))
                .foregroundStyle(HMColor.brandOn)
        }
        .frame(width: size, height: size)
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
            .font(.system(size: iconSize, weight: .medium))
            .foregroundStyle(HMColor.accent)
            .frame(width: size, height: size)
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
                            .font(.system(size: 13, weight: active ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(active ? HMColor.accent : HMColor.textSecondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background(active ? AnyShapeStyle(HMColor.accentSoft) : AnyShapeStyle(Color.clear), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(HMScaleButtonStyle())
                .accessibilityLabel(title(option))
                .accessibilityAddTraits(active ? [.isSelected] : [])
            }
        }
        .padding(3)
        .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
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
                    .fill(HMColor.brand)
                Image(systemName: symbol)
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(HMColor.brandOn)
            }
            .frame(width: size, height: size)

            Circle()
                .fill(isActive ? HMColor.accent : HMColor.success)
                .frame(width: 9, height: 9)
                .overlay(Circle().strokeBorder(HMColor.canvas, lineWidth: 2))
                .offset(x: 3, y: 3)
        }
        .frame(width: size + 3, height: size + 3)
    }
}
