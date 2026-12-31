import SwiftUI

/// 设置页共享布局 token（供 `SettingsComponents` / `SettingsUIKit` / 各设置页使用）。
/// 间距与行高分隔线统一由此推导，避免各页面散落魔数。
internal enum HMSettingsTokens {
    static let horizontalPadding: CGFloat = 14
    static let glyphWidth: CGFloat = 22
    static let glyphSpacing: CGFloat = 10
    /// 首页彩色 tile 尺寸与间距：文字起点 = 14 + 30 + 12 = 56pt。
    static let hubIconSize: CGFloat = 30
    static let hubIconSpacing: CGFloat = 12
    /// 详情列表分隔线（`.row`）左侧缩进 = 行内边距 + 22pt 图标列 + 10pt 间距 = 46pt。
    static let rowDividerInset: CGFloat = horizontalPadding + glyphWidth + glyphSpacing
    /// 首页 hub 分隔线（`.hub`）左侧缩进 = 行内边距 + 30pt tile + 12pt 间距 = 56pt。
    static let hubDividerInset: CGFloat = horizontalPadding + hubIconSize + hubIconSpacing
    /// 控件块内部左侧缩进 = 行内边距 = 14pt。
    static let controlDividerInset: CGFloat = horizontalPadding
    static let sectionSpacing: CGFloat = 20
    static let topPadding: CGFloat = 14
    static let bottomPadding: CGFloat = 28
    static let maxContentWidth: CGFloat = 720
}

/// 设置与入口卡彩色图标色板：固定饱和度色（深浅色共用），白色符号在渐变底上保持可读。
internal enum HMIconPalette {
    static let blue = Color(red: 0.0, green: 0.478, blue: 1.0)          // #007AFF
    static let indigo = Color(red: 0.345, green: 0.337, blue: 0.839)    // #5856D6
    static let purple = Color(red: 0.651, green: 0.251, blue: 0.839)    // #A640D6
    static let pink = Color(red: 0.910, green: 0.263, blue: 0.576)      // #E84393
    static let red = Color(red: 0.941, green: 0.267, blue: 0.220)       // #F04438
    static let orange = Color(red: 0.898, green: 0.431, blue: 0.0)      // #E56E00
    static let green = Color(red: 0.098, green: 0.620, blue: 0.282)     // #199E48
    static let teal = Color(red: 0.0, green: 0.620, blue: 0.604)        // #009E9A
    static let cyan = Color(red: 0.0, green: 0.584, blue: 0.820)        // #0095D1
    static let brown = Color(red: 0.588, green: 0.443, blue: 0.282)     // #967148
    /// 未知符号 tile 专用固定深灰底（白符号对比约 4.9:1，深浅色均清晰）。
    static let gray = Color(red: 0.431, green: 0.431, blue: 0.451)      // #6E6E73
    /// DeepSeek 品牌蓝。
    static let deepseek = Color(red: 0.302, green: 0.420, blue: 0.996)  // #4D6BFE

    private static let providerTints: [Color] = [blue, teal, purple, orange, green, indigo, pink]

    /// 按设置行 / 功能符号语义取色；未知符号回退中性灰。
    static func color(for symbol: String) -> Color {
        let normalized = symbol.hasSuffix(".fill") ? String(symbol.dropLast(5)) : symbol
        switch normalized {
        case "cpu": return blue
        case "cup.and.saucer": return orange
        case "circle.lefthalf.filled": return purple
        case "textformat.size": return teal
        case "sparkles": return pink
        case "list.bullet.rectangle": return green
        case "paperplane": return indigo
        case "checkmark.shield", "shield.lefthalf.filled": return orange
        case "photo.on.rectangle.angled": return cyan
        case "archivebox": return brown
        case "bell": return red
        case "info.circle", "magnifyingglass": return blue
        case "shippingbox": return indigo
        default: return gray
        }
    }

    /// 自定义供应商按名称确定性取色（FNV-1a，避免 Swift 随机化 hashValue 跨启动变色）。
    static func providerColor(for name: String) -> Color {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for scalar in name.unicodeScalars {
            hash ^= UInt64(scalar.value)
            hash = hash &* 1_099_511_628_211
        }
        return providerTints[Int(hash % UInt64(providerTints.count))]
    }
}

/// OpenCode `SettingsIcon` 风格彩色圆角 tile：默认 30×30、圆角 8、白 15 semibold 符号。
struct HMSettingsIconTile: View {
    let symbol: String
    var color: Color
    var size: CGFloat = 30
    var iconSize: CGFloat = 15
    var cornerRadius: CGFloat = 8

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: iconSize, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Fish 风格小号单色符号（22pt 列宽，灰阶）。
struct HMSettingGlyph: View {
    let systemName: String
    var tint: Color = HMColor.textSecondary

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 16, weight: .regular))
            .foregroundStyle(tint)
            .frame(width: 22, alignment: .center)
            .accessibilityHidden(true)
    }
}

/// Fish 分组列表：14pt 节头 / 13.5pt 节脚 + 22pt 圆角 `#F5F5F6` 容器，无描边。
struct HMSettingsGroup<Content: View>: View {
    var header: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: () -> Content

    init(header: String? = nil, footer: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.header = header
        self.footer = footer
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let header, !header.isEmpty {
                Text(header)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                    .padding(.horizontal, 18)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HMColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: HMMetrics.radiusL, style: .continuous))
            if let footer, !footer.isEmpty {
                Text(footer)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 18)
            }
        }
    }
}

/// 组内的“标题 + 分段选择”区块：克制的小标题、说明可选、控件与标题同列左对齐。
struct HMSettingControlBlock<Control: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var control: () -> Control

    init(title: String, subtitle: String? = nil, @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.subtitle = subtitle
        self.control = control
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            control()
        }
        .padding(.horizontal, 14)
        .padding(.top, 11)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
