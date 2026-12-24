import SwiftUI

enum HMSolidActionTone: Equatable {
    case normal
    case warning
    case destructive
}

struct HMSolidActionItem: Identifiable {
    let id: String
    let title: String
    let icon: String
    var tone: HMSolidActionTone = .normal
    var isDisabled: Bool = false
    var startsGroup: Bool = false

    private var iconTint: Color {
        switch tone {
        case .normal: return HMColor.textSecondary
        case .warning: return HMColor.warning
        case .destructive: return HMColor.danger
        }
    }

    private var titleColor: Color {
        switch tone {
        case .normal: return HMColor.textPrimary
        case .warning: return HMColor.textPrimary
        case .destructive: return HMColor.danger
        }
    }

    var resolvedIconTint: Color { iconTint }
    var resolvedTitleColor: Color { titleColor }
}

private struct HMSolidActionContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// 实底统一操作菜单（底部 sheet）：纯色画布 + 不透明卡片 + 发丝分隔线，不使用系统 contextMenu / Material / glass。
/// 所有行固定左侧图标列（24pt 居中）+ 左对齐标题 + ≥50pt 行高；危险项红色；分组由 startsGroup 控制。
/// 以后新增长按菜单/操作面板可直接复用本组件。
struct HMSolidActionSheet: View {
    let title: String
    let subject: String?
    let items: [HMSolidActionItem]
    var footerNote: String? = nil
    let onSelect: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .body) private var dynamicScale: CGFloat = 1
    @State private var measuredContentHeight: CGFloat = 0

    /// 内容自然高度（含内边距）；Dynamic Type 放大、运行中 footer 变长时实时变化。
    private var estimatedContentHeight: CGFloat {
        let s = max(dynamicScale, 0.85)
        let headerHeight: CGFloat = 42 * s
        let rowsHeight = CGFloat(items.count) * 50 * s
        let dividersHeight = CGFloat(items.filter { $0.startsGroup }.count) * 0.8
        let cardHeight = rowsHeight + dividersHeight
        var footerHeight: CGFloat = 0
        if let footerNote, !footerNote.isEmpty {
            let charsPerLine = max(12, 24 / s)
            let lines = max(1, Int(ceil(Double(footerNote.count) / Double(charsPerLine))))
            footerHeight = CGFloat(lines) * 17 * s + 4
        }
        let cancelHeight: CGFloat = 50 * s
        let blockCount = 3 + (footerHeight > 0 ? 1 : 0) // header + card + cancel + optional footer
        let gaps = CGFloat(blockCount - 1) * 12
        return 12 + 16 + headerHeight + cardHeight + footerHeight + cancelHeight + gaps
    }

    private var maxSheetHeight: CGFloat {
        let screenHeight = UIScreen.main.bounds.height
        let reserved: CGFloat
        if verticalSizeClass == .compact {
            reserved = 20
        } else {
            reserved = screenHeight >= 780 ? 104 : 64
        }
        return max(280, screenHeight - reserved)
    }

    /// 贴合内容的 detent：普通字号/8 项菜单恰好包住 header→卡片→footer→取消；大字号/小屏/长 footer 超过上限时
    /// 使用上限高度，内部 ScrollView 仍可滚动到底，不会裁切动作。
    private var idealSheetHeight: CGFloat {
        let natural = measuredContentHeight > 1 ? measuredContentHeight : estimatedContentHeight
        return max(240, min(natural, maxSheetHeight))
    }

    var body: some View {
        ZStack {
            HMSheetSurface()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    VStack(spacing: 0) {
                        ForEach(items.indices, id: \.self) { index in
                            let item = items[index]
                            if item.startsGroup, index > 0 {
                                HMDivider(leadingInset: 50)
                            }
                            actionRow(item)
                        }
                    }
                    .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
                    if let footerNote, !footerNote.isEmpty {
                        Text(footerNote)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 4)
                    }
                    Button {
                        HMHaptics.tap()
                        dismiss()
                    } label: {
                        Text("取消")
                    }
                    .buttonStyle(HMButtonStyle(kind: .secondary, height: 48))
                    .accessibilityLabel("关闭操作菜单")
                    .padding(.top, 2)
                }
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.top, 12)
                .padding(.bottom, 16)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .background(
                    GeometryReader { geometry in
                        Color.clear.preference(key: HMSolidActionContentHeightKey.self, value: geometry.size.height)
                    }
                )
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
        }
        .onPreferenceChange(HMSolidActionContentHeightKey.self) { height in
            guard height > 1, abs(height - measuredContentHeight) > 0.5 else { return }
            measuredContentHeight = height
        }
        .hmSolidSheet()
        .presentationDetents([.height(idealSheetHeight)])
        .presentationDragIndicator(.visible)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 11) {
            HMIconTile(systemName: "ellipsis.circle.fill", tint: HMColor.accent, size: 38, iconSize: 17)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(HMColor.textPrimary)
                if let subject, !subject.isEmpty {
                    Text(subject)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
        .accessibilityElement(children: .combine)
    }

    private func actionRow(_ item: HMSolidActionItem) -> some View {
        return Button {
            guard !item.isDisabled else { return }
            HMHaptics.select()
            onSelect(item.id)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: item.icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(item.resolvedIconTint)
                    .frame(width: 26, height: 24, alignment: .center)
                Text(item.title)
                    .font(.system(size: 15, weight: item.tone == .destructive ? .semibold : .medium))
                    .foregroundStyle(item.resolvedTitleColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 6)
            }
            .padding(.horizontal, 13)
            .frame(minHeight: 50)
            .opacity(item.isDisabled ? 0.42 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(HMScaleButtonStyle(pressedScale: 0.995))
        .disabled(item.isDisabled)
        .accessibilityLabel(item.title)
        .accessibilityHint(item.isDisabled ? "当前不可用" : "")
    }
}
