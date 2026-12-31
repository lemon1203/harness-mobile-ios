import SwiftUI

/// 设置页统一返回按钮：44pt 圆形图标按钮（仅 chevron 图标，不显示文字）。
/// 宿主位于原生 `.toolbar`（系统已提供玻璃 chrome），不再叠 `HMGlassChromeButton` 的 glassEffect，避免双层玻璃；
/// `accessibilityLabel` 仍由调用方传入供 VoiceOver。
struct HMSettingsBackButton: View {
    let action: () -> Void
    let accessibilityLabel: String

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.backward")
                .font(.system(size: 20, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .contentShape(Circle())
        .fixedSize()
        .accessibilityLabel(accessibilityLabel)
    }
}

/// 设置首页入口行：30pt 彩色 tile + 17pt 标题 + 15pt 当前值 + chevron。
struct HMSettingsHubRow: View {
    let title: String
    let value: String
    let icon: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(title: String, value: String, icon: String) {
        self.title = title
        self.value = value
        self.icon = icon
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                accessibilityContent
            } else {
                compactContent
            }
        }
        .padding(.horizontal, HMSettingsTokens.horizontalPadding)
        .frame(minHeight: 58)
        .contentShape(Rectangle())
        .accessibilityLabel("\(title)，当前\(value)")
    }

    private var compactContent: some View {
        return HStack(spacing: HMSettingsTokens.hubIconSpacing) {
            HMSettingsIconTile(symbol: icon,
                               color: HMIconPalette.color(for: icon),
                               size: HMSettingsTokens.hubIconSize)
            Text(title)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(HMColor.textPrimary)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 10)
            Text(value)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .truncationMode(.tail)
                .multilineTextAlignment(.trailing)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(HMColor.textTertiary)
        }
    }

    private var accessibilityContent: some View {
        return HStack(alignment: .top, spacing: HMSettingsTokens.hubIconSpacing) {
            HMSettingsIconTile(symbol: icon,
                               color: HMIconPalette.color(for: icon),
                               size: HMSettingsTokens.hubIconSize)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(HMColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(value)
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(HMColor.textTertiary)
                .padding(.top, 4)
        }
        .padding(.vertical, 12)
    }
}

/// 入口 Hero 卡标签（配合外层 `NavigationLink` 使用）：大彩色 tile + 标题/摘要 + chevron，下方可接真实状态行。
struct HMSettingsHeroCard: View {
    struct Metric: Identifiable {
        let title: String
        let value: String
        var isEnabled: Bool? = nil

        var id: String { title }
    }

    let icon: String
    var color: Color
    let title: String
    var subtitle: String? = nil
    var metrics: [Metric] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                HMSettingsIconTile(symbol: icon, color: color, size: 48, iconSize: 22, cornerRadius: 13)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 18)

            ForEach(metrics) { metric in
                VStack(alignment: .leading, spacing: 0) {
                    HMDivider(leadingInset: 16)
                    metricRow(metric)
                }
            }
        }
        .contentShape(Rectangle())
    }

    private func metricRow(_ metric: Metric) -> some View {
        return HStack(spacing: 10) {
            Text(metric.title)
                .font(.system(size: 14.5, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
            Spacer(minLength: 10)
            HStack(spacing: 6) {
                if let isEnabled = metric.isEnabled {
                    Circle()
                        .fill(isEnabled ? HMColor.success : HMColor.textTertiary)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
                Text(metric.value)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .frame(minHeight: 46)
        .accessibilityElement(children: .combine)
    }
}

/// 组内单选/选项行：选中态用 accent 图标 + 13pt 粗体 ✓，保留 `.isSelected` trait。
struct HMSettingsOptionRow: View {
    let title: String
    var detail: String? = nil
    var icon: String = ""
    var isSelected: Bool = false
    var customIcon: AnyView? = nil
    var detailWraps: Bool = false
    var showsTrailingCheckmark: Bool = true

    var body: some View {
        HStack(alignment: detailWraps ? .top : .center, spacing: HMSettingsTokens.glyphSpacing) {
            if let customIcon {
                // 详情选项行保持 22pt 单色图标列，不放大图标底板。
                customIcon.frame(width: HMSettingsTokens.glyphWidth, alignment: .center)
            } else {
                HMSettingGlyph(systemName: icon,
                               tint: isSelected ? HMColor.accent : HMColor.textSecondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 16.5, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineSpacing(detailWraps ? 2 : 1.5)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineLimit(detailWraps ? nil : 1)
                        .minimumScaleFactor(detailWraps ? 1 : 0.85)
                }
            }
            Spacer(minLength: 8)
            if showsTrailingCheckmark {
                Group {
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(HMColor.accent)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 16, height: 16)
                .padding(.top, detailWraps ? 1 : 0)
            }
        }
        .padding(.horizontal, HMSettingsTokens.horizontalPadding)
        .padding(.vertical, detailWraps ? 12 : 0)
        .frame(minHeight: 58)
        .contentShape(Rectangle())
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

/// 组内「标题 + 说明 + 开关」行。
struct HMSettingsToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: HMSettingsTokens.glyphSpacing) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 16.5, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .tint(HMColor.accent)
                .accessibilityLabel(title)
        }
        .padding(.horizontal, HMSettingsTokens.horizontalPadding)
        .padding(.vertical, 12)
        .frame(minHeight: (subtitle?.isEmpty ?? true) ? 54 : 64)
    }
}

/// 组内「标题 + 值」信息行；可选图标/副标题/值着色用于状态行。
struct HMSettingsInfoRow: View {
    let title: String
    let value: String
    var icon: String? = nil
    var iconTint: Color = HMColor.textSecondary
    var subtitle: String? = nil
    var valueTint: Color? = nil
    var monospacedValue: Bool = false

    var body: some View {
        HStack(spacing: HMSettingsTokens.glyphSpacing) {
            if let icon {
                HMSettingGlyph(systemName: icon, tint: iconTint)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15.5, weight: .regular))
                    .foregroundStyle(HMColor.textPrimary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                }
            }
            Spacer(minLength: 10)
            Text(value)
                .font(monospacedValue
                      ? Font.system(size: 14, weight: .regular).monospacedDigit()
                      : Font.system(size: 14, weight: .regular))
                .foregroundStyle(valueTint ?? HMColor.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, HMSettingsTokens.horizontalPadding)
        .frame(minHeight: subtitle == nil ? 52 : 62)
        .accessibilityElement(children: .combine)
    }
}

/// 组内多行说明行（图标 + 长文本）。
struct HMSettingsNoteRow: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: HMSettingsTokens.glyphSpacing) {
            HMSettingGlyph(systemName: icon, tint: HMColor.textSecondary)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, HMSettingsTokens.horizontalPadding)
        .padding(.vertical, 11)
    }
}

/// 分隔线：默认 `.row` 对齐详情 22pt 图标列文字起点（46pt）；首页 hub 行之间用 `.hub`（56pt）；`.control` 为 14pt。
struct HMSettingsDivider: View {
    enum Inset {
        case row
        case hub
        case control
        case none
        case exact(CGFloat)

        var points: CGFloat {
            switch self {
            case .row: return HMSettingsTokens.rowDividerInset
            case .hub: return HMSettingsTokens.hubDividerInset
            case .control: return HMSettingsTokens.controlDividerInset
            case .none: return 0
            case .exact(let value): return value
            }
        }
    }

    var inset: Inset = .row

    var body: some View {
        HMDivider(leadingInset: inset.points)
    }
}

/// 状态反馈统一包装：按 error > warning > success > info 展示单条 `HMNotice`，
/// 可选关闭按钮；不新增自动消失。
struct HMSettingsStatusNotice: View {
    enum Tone {
        case error, warning, success, info
    }

    let text: String
    var tone: Tone = .info
    var icon: String? = nil
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            HMNotice(text: text, tone: hmTone, icon: icon)
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(HMColor.textSecondary)
                        .frame(width: 26, height: 26)
                        .background(HMColor.fillSoft, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(HMScaleButtonStyle())
                .accessibilityLabel("关闭提示")
            }
        }
    }

    private var hmTone: HMNotice.Tone {
        switch tone {
        case .error: return .error
        case .warning: return .warning
        case .success: return .success
        case .info: return .info
        }
    }
}

/// 设置首页引擎状态卡：22pt 圆角、16pt 内边距、状态点 + 标题 + 说明 + 44pt 热区按钮（窄屏换行）。
struct HMSettingsStatusCard: View {
    let isReady: Bool
    let title: String
    let detail: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var actionDisabled: Bool = false
    var actionAccessibilityLabel: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Circle()
                    .fill(isReady ? HMColor.success : HMColor.warning)
                    .frame(width: 8, height: 8)
                    .padding(.top, 6)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text(detail)
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
            }
            if let actionTitle, let action {
                HStack {
                    Spacer(minLength: 0)
                    Button(action: action) {
                        Text(actionTitle)
                    }
                    .buttonStyle(HMButtonStyle(kind: .secondary, height: 44, fullWidth: false))
                    .disabled(actionDisabled)
                    .accessibilityLabel(actionAccessibilityLabel ?? actionTitle)
                }
            }
        }
        .padding(16)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: HMMetrics.radiusL, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

/// 设置页文本输入（HMColor.field + 10pt 圆角，无系统 roundedBorder）。
/// keyboardType / textContentType / textInputAutocapitalization / autocorrectionDisabled 由调用方原样透传。
struct HMSettingsTextField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        TextField(placeholder, text: $text)
            .font(.system(size: 16, weight: .regular))
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(HMColor.field, in: RoundedRectangle(cornerRadius: HMMetrics.radiusS, style: .continuous))
    }
}

/// 设置页密码输入（与 `HMSettingsTextField` 同规范）。
struct HMSettingsSecureField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        SecureField(placeholder, text: $text)
            .font(.system(size: 16, weight: .regular))
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(HMColor.field, in: RoundedRectangle(cornerRadius: HMMetrics.radiusS, style: .continuous))
    }
}

/// 危险操作独立分组样式（仅视觉容器，不改确认弹层形态）。
struct HMSettingsDangerSection<Content: View>: View {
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
                    .foregroundStyle(HMColor.danger)
                    .padding(.horizontal, 18)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                HMColor.danger.opacity(0.11),
                in: RoundedRectangle(cornerRadius: HMMetrics.radiusL, style: .continuous)
            )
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
