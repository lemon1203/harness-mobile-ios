import SwiftUI

// MARK: - 权限图标（盾牌 + 语义徽记）
//
// read-only       盾牌 + 对勾     仅可查看
// workspace-write 盾牌 + 铅笔     工作区内修改
// danger-full-access 盾牌 + 感叹号 完全访问（更高权限，需二次确认）
// auto / custom   各自语义徽记
// 所有选项共用固定尺寸的图标底座，文字从同一位置开始，右侧只为当前项显示勾。

struct HMPermissionStyle {
    let tint: Color
    let badgeSymbol: String

    init(value: String) {
        switch value {
        case "read-only":
            tint = HMColor.success
            badgeSymbol = "checkmark"
        case "workspace-write":
            tint = HMColor.accent
            badgeSymbol = "pencil"
        case "danger-full-access":
            tint = HMColor.warning
            badgeSymbol = "exclamationmark"
        case "auto":
            tint = HMColor.accentDeep
            badgeSymbol = "bolt.fill"
        case "custom":
            tint = HMColor.textSecondary
            badgeSymbol = "gearshape.fill"
        default:
            tint = HMColor.textSecondary
            badgeSymbol = "ellipsis"
        }
    }
}

struct HMPermissionGlyph: View {
    let value: String
    var size: CGFloat = 32

    var body: some View {
        let style = HMPermissionStyle(value: value)
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                .fill(style.tint.opacity(0.12))
            Image(systemName: "shield.fill")
                .font(.system(size: size * 0.58, weight: .semibold))
                .foregroundStyle(
                    LinearGradient(
                        colors: [style.tint, style.tint.opacity(0.72)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            Image(systemName: style.badgeSymbol)
                .font(.system(size: size * 0.23, weight: .heavy))
                .foregroundStyle(HMColor.onInk)
        }
        .frame(width: size, height: size)
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                .strokeBorder(style.tint.opacity(0.18), lineWidth: 0.8)
        )
        .accessibilityHidden(true)
    }
}

func hmPermissionHint(value: String, fallback: String?) -> String {
    switch value {
    case "read-only":
        return "仅可查看：不能修改文件或执行会改变状态的操作"
    case "workspace-write":
        return "可在当前工作区内创建、修改文件；工作区外的操作需要审批"
    case "danger-full-access":
        return "完全访问（完全权限）：可修改工作区之外的文件或执行更多操作，切换前会再次确认"
    case "auto":
        return "自动：由系统按操作风险判断所需权限，切换前会再次确认"
    case "custom":
        return "由当前沙盒与审批设置组合出的自定义权限"
    default:
        if let fallback, !fallback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return fallback
        }
        return ""
    }
}

/// 权限选择底部 sheet：输入栏当前会话权限与设置里的新会话默认权限共用同一套样式。
/// 只负责展示与回调选择；实际的 RPC、危险权限二次确认仍由调用方处理（语义不变）。
struct PermissionPickerSheet: View {
    let title: String
    let subtitle: String
    let options: [PermissionOption]
    let selectedValue: String
    let footerNote: String
    let onChoose: (PermissionOption) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            HMSheetBackdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header

                    if options.isEmpty {
                        HMStateCard(
                            icon: "checkmark.shield",
                            title: "暂未获取到权限选项",
                            message: "请确认引擎已就绪后重试；当前不会修改任何权限设置。",
                            tint: HMColor.textSecondary
                        )
                    } else {
                        VStack(spacing: 8) {
                            ForEach(options) { option in
                                optionRow(option)
                            }
                        }
                    }

                    Text(footerNote)
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.textTertiary)
                        .lineSpacing(2)
                        .padding(.horizontal, 4)
                        .padding(.bottom, 8)
                }
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.top, 10)
                .padding(.bottom, 20)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
        }
        .hmSheetChrome()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 11) {
            HMPermissionGlyph(value: selectedValue, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(HMColor.textPrimary)
                Text(subtitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineSpacing(2)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Button {
                HMHaptics.tap()
                dismiss()
            } label: {
                Text("完成")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(HMColor.fillSoft, in: Capsule())
                    .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .contentShape(Capsule())
            }
            .buttonStyle(HMScaleButtonStyle())
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private func optionRow(_ option: PermissionOption) -> some View {
        let isSelected = option.value == selectedValue
        let hint = hmPermissionHint(value: option.value, fallback: option.description)
        Button {
            HMHaptics.select()
            if !isSelected { onChoose(option) }
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: 11) {
                // 固定宽度图标列：文字起点不随选中状态/勾选图标变化。
                HMPermissionGlyph(value: option.value, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.name)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    if !hint.isEmpty {
                        Text(hint)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineSpacing(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 6)
                // 右侧只为当前项显示勾；未选中项保留同宽占位，保证行高/对齐稳定。
                Group {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(HMColor.accent)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 22, height: 22)
                .padding(.top, 5)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? HMColor.accentSurface : HMColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(isSelected ? HMColor.accent.opacity(0.32) : HMColor.hairline, lineWidth: isSelected ? 1.1 : 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .accessibilityLabel("\(option.name)\(isSelected ? "，当前已选" : "")")
        .accessibilityHint(hint.isEmpty ? "" : hint)
    }
}
