import SwiftUI

/// iOS Settings 风格的小号单色符号（22pt 列宽，系统 tint）。
struct HMSettingGlyph: View {
    let systemName: String
    var tint: Color = HMColor.textSecondary

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 16.5, weight: .regular))
            .foregroundStyle(tint)
            .frame(width: 22, alignment: .center)
            .accessibilityHidden(true)
    }
}

/// iOS inset grouped 设置分组：13pt 节头、12pt 节脚、12pt 圆角 container、系统 hairline。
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
        VStack(alignment: .leading, spacing: 8) {
            if let header, !header.isEmpty {
                Text(header)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .padding(.horizontal, 16)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HMColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: HMMetrics.radiusM, style: .continuous))
            if let footer, !footer.isEmpty {
                Text(footer)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(HMColor.textTertiary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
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
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(HMColor.textTertiary)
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
