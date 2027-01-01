import SwiftUI

// MARK: - 权限图标（单色盾牌 + 语义徽记，无底板）
//
// read-only       盾牌 + 对勾     仅可查看
// workspace-write 盾牌 + 铅笔     工作区内修改
// danger-full-access 盾牌 + 感叹号 完全访问（更高权限，需二次确认）
// auto / custom   各自语义徽记
// 单色语言：盾牌为 tint 单色填充（无圆角底板 / 渐变 / 描边），徽记用 onInk（≈画布色）
// 做反白镂空视觉，深浅色均可读。尺寸收敛为两档：行内 16pt、sheet 行/输入栏控件 22pt；
// 所有选项共用固定尺寸的图标列，文字从同一位置开始，右侧只为当前项显示勾。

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
            Image(systemName: "shield.fill")
                .font(.system(size: size * 0.86, weight: .semibold))
                .foregroundStyle(style.tint)
            Image(systemName: style.badgeSymbol)
                .font(.system(size: size * 0.34, weight: .heavy))
                .foregroundStyle(HMColor.onInk)
        }
        .frame(width: size, height: size)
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

/// 权限选择原生底部 sheet：与 `HMSessionInfoSheet` 共用原生 sheet 表面、宽度/内边距、自适应 detent
/// 与行胶囊规格（无标题栏 / X / 第二层玻璃背景）。
/// 只负责展示与回调选择；实际的 RPC、危险权限二次确认仍由调用方处理（语义不变）。
struct PermissionPickerSheet: View {
    let subtitle: String
    let options: [PermissionOption]
    let selectedValue: String
    let footerNote: String
    let onChoose: (PermissionOption) -> Void
    /// 远程权限读取在途（options 尚空）：空态显示进行态，不显示误导性死文本。
    var isLoading: Bool = false
    /// 远程权限读取失败/被门控跳过的真实原因：空态展示真实原因。
    var loadErrorMessage: String? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// 已被判定关闭、关闭动画进行中：冻结内容高度 → detent 回写。
    @Environment(\.hmSheetDismissing) private var sheetDismissing
    @State private var contentHeight: CGFloat = 320

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(HMColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if options.isEmpty {
                    emptyStateRow
                } else {
                    VStack(spacing: 8) {
                        ForEach(options) { option in
                            optionRow(option)
                        }
                    }
                }

                if !footerNote.isEmpty {
                    Text(footerNote)
                        .font(.footnote)
                        .foregroundStyle(HMColor.textSecondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, HMSheetMetrics.rowHorizontalPadding)
                }
            }
            .padding(.horizontal, HMSheetMetrics.horizontalPadding)
            .padding(.top, HMSheetMetrics.topPadding)
            .padding(.bottom, HMSheetMetrics.bottomPadding)
            .frame(maxWidth: HMSheetMetrics.maxWidth)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { height in
                // 关闭动画期间不再改 detent：避免对已判定关闭的 sheet 再次改高度造成回弹/卡顿。
                guard !sheetDismissing else { return }
                contentHeight = height
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .scrollContentBackground(.hidden)
        .presentationDetents([.height(contentHeight), .large])
        .presentationDragIndicator(.visible)
    }

    /// 空态（build 135）：远程加载中显示进行态；有真实失败/门控原因时显示原因；都没有时只给中性说明，
    /// 不再显示「请确认引擎已就绪」这种对远程冷启动不成立、会误导的死文本。沿用既有行胶囊样式/槽位。
    @ViewBuilder
    private var emptyStateRow: some View {
        let reason = (loadErrorMessage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        Group {
            if isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(HMColor.textSecondary)
                    Text("正在读取远程权限…")
                        .font(.callout)
                        .foregroundStyle(HMColor.textSecondary)
                }
            } else {
                Text(reason.isEmpty ? "暂未获取到权限选项，当前不会修改任何权限设置。" : "暂未获取到权限选项：\(reason)")
                    .font(.callout)
                    .foregroundStyle(HMColor.textSecondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: HMSheetMetrics.rowMinHeight, alignment: .leading)
        .padding(.horizontal, HMSheetMetrics.rowHorizontalPadding)
        .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 10 : 0)
        .background(HMSheetRowFill(), in: RoundedRectangle(cornerRadius: HMSheetMetrics.rowCornerRadius, style: .continuous))
        .accessibilityElement(children: .combine)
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
            // 固定三列网格：图标列（固定宽，glyph 居中）｜文字列（标题+说明左对齐）｜✓ 固定宽槽。
            // 图标与 ✓ 均按整行垂直居中，说明与标题同列左对齐、不做魔法缩进，避免堆叠错位。
            HStack(alignment: .center, spacing: 10) {
                // 图标列：固定 28pt 宽，glyph 居中（不随 SF Symbol 固有宽度抖动）。
                HMPermissionGlyph(value: option.value, size: 22)
                    .frame(width: 28, height: 28, alignment: .center)

                // 文字列：标题与说明左对齐，占满剩余宽度，把 ✓ 挤到行尾。
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.name)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .fixedSize(horizontal: false, vertical: true)
                    if !hint.isEmpty {
                        Text(hint)
                            .font(.footnote)
                            .foregroundStyle(HMColor.textSecondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)

                // ✓ 固定宽槽：未选中也占槽（opacity 0 占位），保证选中/未选行文字不被挤、右缘对齐。
                Group {
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(HMColor.accent)
                            .accessibilityHidden(true)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 22, height: 22)
                .opacity(isSelected ? 1 : 0)
            }
            .frame(maxWidth: .infinity, minHeight: HMSheetMetrics.rowMinHeight, alignment: .leading)
            .padding(.horizontal, HMSheetMetrics.rowHorizontalPadding)
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 10 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(HMSheetRowFill(), in: RoundedRectangle(cornerRadius: HMSheetMetrics.rowCornerRadius, style: .continuous))
        .accessibilityLabel("\(option.name)\(isSelected ? "，当前已选" : "")")
        .accessibilityHint(hint.isEmpty ? "" : hint)
    }
}
