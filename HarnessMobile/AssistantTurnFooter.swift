import SwiftUI

/// 助手回合尾部配置：本机 MessageBubble 与远程富行共用同一组真实 footer / 复制入口。
struct HMAssistantTurnFooterConfig {
    var footer: TurnUsageFooter?
    var showsCopy: Bool = false
    var copied: Bool = false
    var onCopy: (() -> Void)? = nil
}

/// 官方 IconActions 助手尾部单行：复制 → 用量 pill（>480pt 才显示文案）→ 时间。
/// `footer == nil` 时只渲染复制兜底行（无 footer 时间不伪造 `Date()`）；按钮 label 负 padding 保持 28×44 命中区不撑布局。
struct HMAssistantTurnFooter: View {
    private let footer: TurnUsageFooter?
    private let showsCopy: Bool
    private let copied: Bool
    private let onCopy: (() -> Void)?
    private let usageDetail: UsageDetail
    @State private var usageDetailItem: TurnUsageDetailSnapshot? = nil
    @State private var footerRowWidth: CGFloat = 0

    init(footer: TurnUsageFooter?,
         showsCopy: Bool = false,
         copied: Bool = false,
         onCopy: (() -> Void)? = nil,
         usageDetail: UsageDetail) {
        self.footer = footer
        self.showsCopy = showsCopy
        self.copied = copied
        self.onCopy = onCopy
        self.usageDetail = usageDetail
    }

    var body: some View {
        Group {
            if let footer {
                footerRow(footer)
            } else if showsCopy {
                copyOnlyRow
            }
        }
        .sheet(item: $usageDetailItem) { item in
            TurnUsageDetailSheet(totalTokens: item.totalTokens, time: item.time)
        }
    }

    private func footerRow(_ footer: TurnUsageFooter) -> some View {
        return HStack(alignment: .center, spacing: 12) {
            if showsCopy {
                copyButton
            }
            if footer.totalTokens > 0, usageDetail == .detailed {
                Button {
                    usageDetailItem = TurnUsageDetailSnapshot(totalTokens: footer.totalTokens, time: footer.time)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "cylinder.split.1x2")
                            .font(.system(size: 15, weight: .regular))
                            .frame(width: 16, height: 16)
                        if footerRowWidth > 480 {
                            Text("用量 \(HMStatsFormat.compact(footer.totalTokens)) tok")
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(HMColor.textTertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 14)
                    .contentShape(Rectangle())
                    .padding(.horizontal, -6)
                    .padding(.vertical, -14)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("本轮用量 \(HMStatsFormat.exactCount(footer.totalTokens)) tok，轻点查看详情")
            }
            Text(hmFormatMessageClock(footer.time))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(HMColor.textTertiary)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 0)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { footerRowWidth = $0 }
    }

    private var copyOnlyRow: some View {
        HStack(spacing: 12) {
            copyButton
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 0)
        .padding(.vertical, 6)
    }

    private var copyButton: some View {
        Button {
            onCopy?()
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(copied ? HMColor.success : HMColor.textTertiary)
                .frame(width: 16, height: 16)
                .padding(.horizontal, 6)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
                .padding(.horizontal, -6)
                .padding(.vertical, -14)
        }
        .buttonStyle(.plain)
        .disabled(onCopy == nil)
        .accessibilityLabel(copied ? "已复制回复" : "复制回复")
    }
}

/// 用量详情弹窗的数据快照：footer/isTurnTail 后续迁移或清空不影响已打开的 sheet。
struct TurnUsageDetailSnapshot: Identifiable {
    let id = UUID()
    let totalTokens: Int
    let time: Date
}

/// 本轮用量详情 sheet：只呈现真实存在的 totalTokens 与时间，不伪造 input/output/cache/route 明细。
struct TurnUsageDetailSheet: View {
    let totalTokens: Int
    let time: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "cylinder.split.1x2")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .accessibilityHidden(true)
                Text("本轮用量")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                Spacer(minLength: 8)
                Text("\(HMStatsFormat.exactCount(totalTokens)) tok")
                    .font(.system(size: 17, weight: .semibold).monospacedDigit())
                    .foregroundStyle(HMColor.textPrimary)
            }
            HMDivider()
            HStack {
                Text("时间")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                Spacer(minLength: 8)
                Text(hmFormatMessageClock(time))
                    .font(.system(size: 14, weight: .regular).monospacedDigit())
                    .foregroundStyle(HMColor.textPrimary)
            }
        }
        .padding(.horizontal, HMSheetMetrics.pageHorizontalPadding)
        .padding(.top, HMSheetMetrics.pageTopPadding)
        .padding(.bottom, HMSheetMetrics.pageBottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(HMColor.canvas)
        .presentationDetents([.height(130)])
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
    }
}

/// 官方 `formatMessageClock`：今天 `HH:mm`（24h 补零），同年非今天 `M月d日 HH:mm`，跨年 `yyyy年M月d日 HH:mm`。
func hmFormatMessageClock(_ date: Date) -> String {
    let calendar = Calendar.current
    let now = Date()
    let hour = calendar.component(.hour, from: date)
    let minute = calendar.component(.minute, from: date)
    let clock = String(format: "%02d:%02d", hour, minute)
    if calendar.isDate(date, inSameDayAs: now) {
        return clock
    }
    let year = calendar.component(.year, from: date)
    let month = calendar.component(.month, from: date)
    let day = calendar.component(.day, from: date)
    if year == calendar.component(.year, from: now) {
        return String(format: "%d月%d日 %@", month, day, clock)
    }
    return String(format: "%d年%d月%d日 %@", year, month, day, clock)
}
