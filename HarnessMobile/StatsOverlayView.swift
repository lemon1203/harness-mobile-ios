import SwiftUI
import Foundation

// MARK: - 统计明细（会话统计 / Token 用量 / 上下文）

enum StatsDetailSection: String, CaseIterable, Identifiable, Hashable {
    case session
    case tokens
    case context

    var id: String { rawValue }

    var title: String {
        switch self {
        case .session: return "会话统计"
        case .tokens: return "Token 用量"
        case .context: return "上下文"
        }
    }

    var icon: String {
        switch self {
        case .session: return "chart.bar.fill"
        case .tokens: return "sum"
        case .context: return "gauge"
        }
    }
}

/// 统计相关的统一格式化：底部统计条、每轮用量与明细弹层共用同一套口径。
enum HMStatsFormat {
    private static let exactFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.groupingSize = 3
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.maximumFractionDigits = 0
        formatter.minimumFractionDigits = 0
        return formatter
    }()

    /// 千分位精确整数：137709111 → "137,709,111"。
    static func exactCount(_ value: Int) -> String {
        let clamped = max(0, value)
        return exactFormatter.string(from: NSNumber(value: clamped)) ?? "\(clamped)"
    }

    /// 紧凑 token 数（与底部统计条、上下文弹层一致）：
    /// 683,000 → 683K；14,800 → 14.8K；13,500,000 → 13.5M；138,000,000 → 138M。
    static func compact(_ value: Int) -> String {
        let v = max(0, value)
        if v >= 1_000_000 {
            let tenths = (v + 50_000) / 100_000
            let whole = tenths / 10
            let frac = tenths % 10
            return frac == 0 ? "\(whole)M" : "\(whole).\(frac)M"
        }
        if v >= 10_000 {
            // 修复旧公式少十倍的问题：(v+50)/100 得到“0.1K”为单位的四舍五入值。
            let tenths = (v + 50) / 100
            if tenths >= 10_000 { return "1M" }
            let whole = tenths / 10
            let frac = tenths % 10
            return frac == 0 ? "\(whole)K" : "\(whole).\(frac)K"
        }
        return "\(v)"
    }

    static func durationMs(_ ms: Double) -> String {
        let safe = max(0, ms)
        let totalSeconds = safe / 1000
        if totalSeconds >= 60 {
            let total = Int(totalSeconds.rounded())
            return "\(total / 60)分\(total % 60)秒"
        }
        if totalSeconds >= 10 {
            return "\(Int(totalSeconds.rounded()))秒"
        }
        if totalSeconds > 0 {
            return String(format: "%.1f秒", totalSeconds)
        }
        return "0秒"
    }

    static func percent(_ value: Int?) -> String {
        guard let value else { return "—" }
        return "\(min(100, max(0, value)))%"
    }

    /// 首 token 平均（TTFT）= ttftMs / ttftSteps。
    static func averageTtft(_ stats: SessionStatsSummary) -> String {
        guard stats.ttftSteps > 0, stats.ttftMs > 0 else { return "—" }
        return durationMs(stats.ttftMs / Double(stats.ttftSteps))
    }

    /// 输出速度（TPS）= decodeTokens / (decodeMs / 1000)，四舍五入取整 tok/s。
    static func outputSpeed(_ stats: SessionStatsSummary) -> String {
        if stats.decodeMs > 0, stats.decodeTokens > 0 {
            let tps = Int((Double(stats.decodeTokens) / (stats.decodeMs / 1000)).rounded())
            return "\(tps) tok/s"
        }
        if let tps = stats.tokensPerSecond { return "\(tps) tok/s" }
        return "—"
    }

    /// 缓存命中 = cacheRead ÷ (uncachedInput + cacheRead + cacheWrite)，四舍五入百分比。
    static func cachePercent(_ stats: SessionStatsSummary) -> String {
        let prompt = stats.uncachedInputTokens + stats.cacheReadTokens + stats.cacheWriteTokens
        guard prompt > 0 else { return "—" }
        let ratio = min(1, max(0, Double(stats.cacheReadTokens) / Double(prompt)))
        return "\(Int((ratio * 100).rounded()))%"
    }
}

struct StatsDetailSheet: View {
    @ObservedObject var store: ChatStore
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var section: StatsDetailSection

    init(store: ChatStore, initialSection: StatsDetailSection) {
        self._store = ObservedObject(wrappedValue: store)
        self._section = State(initialValue: initialSection)
    }

    private var stats: SessionStatsSummary { store.sessionStats }

    var body: some View {
        ZStack {
            HMSheetBackdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    HMSegmentedPicker(
                        options: StatsDetailSection.allCases,
                        selection: $section,
                        title: { $0.title },
                        icon: { $0.icon }
                    )
                    Group {
                        switch section {
                        case .session:
                            sessionSection
                        case .tokens:
                            tokensSection
                        case .context:
                            contextSection
                        }
                    }
                    Text("数据来自官方 session/projections，随会话自动刷新；底部统计条与这里的数值使用同一份解析结果。")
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
            HMIconTile(systemName: section.icon, tint: HMColor.accent, size: 38, iconSize: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text("统计明细")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(HMColor.textPrimary)
                Text("会话统计、Token 用量与上下文占用 · 实时")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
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

    // MARK: 会话统计

    private var sessionSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 11) {
                HMIconTile(systemName: "chart.bar.fill", tint: HMColor.accent, size: 38, iconSize: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text("会话统计")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text("\(stats.turns) 轮 · \(stats.steps) 步")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(HMColor.textSecondary)
                }
                Spacer(minLength: 0)
            }

            VStack(spacing: 0) {
                statRow(icon: "cpu", tint: HMColor.accent, label: "模型用时", value: HMStatsFormat.durationMs(stats.llmMs))
                HMDivider(leadingInset: 40)
                statRow(icon: "wrench.and.screwdriver", tint: HMColor.accentDeep, label: "工具调用用时", value: HMStatsFormat.durationMs(stats.toolMs))
                HMDivider(leadingInset: 40)
                statRow(icon: "timer", tint: HMColor.warning, label: "首 token 平均（TTFT）", value: HMStatsFormat.averageTtft(stats))
                HMDivider(leadingInset: 40)
                statRow(icon: "bolt.fill", tint: HMColor.success, label: "输出速度（TPS）", value: HMStatsFormat.outputSpeed(stats))
            }
            .padding(.vertical, 2)
            .hmCard(radius: 18, fill: HMColor.surface, shadow: false)

            Text("TTFT = ttftMs ÷ ttftSteps；TPS = decodeTokens ÷ (decodeMs ÷ 1000)。无对应步骤时显示「—」。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .padding(.horizontal, 4)
        }
    }

    // MARK: Token 用量

    private var tokensSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 11) {
                HMIconTile(systemName: "sum", tint: HMColor.accent, size: 38, iconSize: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Token 用量")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text("\(HMStatsFormat.exactCount(stats.totalTokens)) tok")
                        .font(.system(size: 25, weight: .bold).monospacedDigit())
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                Spacer(minLength: 0)
            }

            VStack(spacing: 0) {
                statRow(icon: "square.stack", tint: HMColor.success, label: "缓存命中", value: HMStatsFormat.cachePercent(stats))
                HMDivider(leadingInset: 40)
                statRow(icon: "arrow.down.circle.fill", tint: HMColor.accent, label: "未缓存输入", value: "\(HMStatsFormat.exactCount(stats.uncachedInputTokens)) tok")
                HMDivider(leadingInset: 40)
                statRow(icon: "tray.fill", tint: HMColor.accentDeep, label: "缓存读取", value: "\(HMStatsFormat.exactCount(stats.cacheReadTokens)) tok")
                HMDivider(leadingInset: 40)
                statRow(icon: "arrow.up.circle.fill", tint: HMColor.warning, label: "输出", value: "\(HMStatsFormat.exactCount(stats.outputTokens)) tok")
                if stats.cacheWriteTokens > 0 {
                    HMDivider(leadingInset: 40)
                    statRow(icon: "externaldrive.fill", tint: HMColor.textSecondary, label: "缓存写入", value: "\(HMStatsFormat.exactCount(stats.cacheWriteTokens)) tok")
                }
            }
            .padding(.vertical, 2)
            .hmCard(radius: 18, fill: HMColor.surface, shadow: false)

            Text("总数 = 未缓存输入 + 缓存读取 + 缓存写入 + 输出；缓存命中 = 缓存读取 ÷（未缓存输入 + 缓存读取 + 缓存写入），四舍五入取整。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .padding(.horizontal, 4)
        }
    }

    // MARK: 上下文

    @ViewBuilder
    private var contextSection: some View {
        if stats.contextWindow <= 0 {
            HMStateCard(
                icon: "gauge",
                title: "暂无上下文数据",
                message: "会话产生用量后，这里会显示上下文占用百分比、已用 / 窗口大小与系统提示词、工具定义、对话消息的分段构成。",
                tint: HMColor.textSecondary
            )
        } else {
            contextContent
        }
    }

    private var contextContent: some View {
        let breakdownTotal = stats.systemTokens + stats.toolsTokens + stats.messageTokens
        let used = max(0, stats.contextUsedTokens)
        let percent = stats.contextPercent ?? Int((min(1, max(0, Double(used) / Double(max(stats.contextWindow, 1)))) * 100).rounded())
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("上下文已用 \(percent)%")
                        .font(.system(size: 20, weight: .bold).monospacedDigit())
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 6)
                    Text("~\(HMStatsFormat.compact(used)) / \(HMStatsFormat.compact(stats.contextWindow))")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                }

                contextBar(breakdownTotal: breakdownTotal)
                    .frame(height: 12)

                VStack(spacing: 0) {
                    legendRow(color: HMColor.accent, label: "系统提示词", value: "~\(HMStatsFormat.compact(stats.systemTokens))")
                    HMDivider(leadingInset: 26)
                    legendRow(color: HMColor.accentDeep, label: "工具定义", value: "~\(HMStatsFormat.compact(stats.toolsTokens))")
                    HMDivider(leadingInset: 26)
                    legendRow(color: HMColor.warning, label: "对话消息", value: "~\(HMStatsFormat.compact(stats.messageTokens))")
                }
                .padding(.vertical, 2)
                .background(HMColor.fillSoft.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
            }
            .padding(13)
            .hmCard(radius: 18, fill: HMColor.surface, shadow: false)

            Text(breakdownTotal > 0
                 ? "百分比按官方口径：已用 ÷ 上下文窗口，四舍五入并封顶 100%。分段条按各段占上下文窗口的比例绘制（系统提示词 / 工具定义 / 对话消息）。"
                 : "已返回上下文占用总量，但暂未返回分段明细（系统提示词 / 工具定义 / 对话消息）；进度条先显示已用总量。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .padding(.horizontal, 4)
        }
    }

    private func contextBar(breakdownTotal: Int) -> some View {
        return GeometryReader { proxy in
            let window = max(Double(stats.contextWindow), 1)
            let denominator = max(window, Double(breakdownTotal), 1)
            let usedFraction = min(1, max(0, Double(stats.contextUsedTokens) / denominator))
            let segments: [(Color, Double)] = [
                (HMColor.accent, Double(stats.systemTokens) / denominator),
                (HMColor.accentDeep, Double(stats.toolsTokens) / denominator),
                (HMColor.warning, Double(stats.messageTokens) / denominator)
            ]
            let width = max(proxy.size.width, 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(HMColor.fillSoft)
                if breakdownTotal > 0 {
                    HStack(spacing: 2) {
                        ForEach(segments.indices, id: \.self) { index in
                            let fraction = min(1, max(0, segments[index].1))
                            if fraction > 0 {
                                Rectangle()
                                    .fill(segments[index].0)
                                    .frame(width: max(1, width * CGFloat(fraction)))
                            }
                        }
                    }
                    .frame(width: width, alignment: .leading)
                    .clipped()
                } else if stats.contextUsedTokens > 0 {
                    Rectangle()
                        .fill(HMColor.warning.opacity(0.82))
                        .frame(width: max(1, width * CGFloat(usedFraction)))
                }
            }
            .clipShape(Capsule())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("上下文进度条，已用 \(stats.contextPercent ?? 0)%")
    }

    // MARK: 行组件

    private func statRow(icon: String, tint: Color, label: String, value: String) -> some View {
        return HStack(spacing: 10) {
            HMIconTile(systemName: icon, tint: tint, size: 26, iconSize: 11)
            Text(label)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 14.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(HMColor.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private func legendRow(color: Color, label: String, value: String) -> some View {
        return HStack(spacing: 9) {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(color)
                .frame(width: 9, height: 9)
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(HMColor.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }
}
