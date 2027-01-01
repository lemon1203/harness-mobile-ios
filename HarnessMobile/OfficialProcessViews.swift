import Foundation
import SwiftUI
import UIKit

/// 官方图标以安装包 dsh-client-ui-primitives artwork.ts 的 ICON_ARTWORK 矢量 SVG 提取为模板资产。
struct OfficialIcon: View {
    let asset: String
    var size: CGFloat = 14
    var tint: Color = HMColor.textSecondary

    var body: some View {
        Image(asset)
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(tint)
            .accessibilityHidden(true)
    }
}

/// 官方 design-platform.css 的 deep-diving base 蓝色（亮/暗两套）：
/// 亮色 base = deepseek-500 70% + blue-950 30%；暗色 base = deepseek-450 55% + neutral-bluish-400 45%。
/// 运行中图标与文字共用同一 base；文字为静态色普通 Text，不做异色或透明度扫光，避免「鱼尾和文字颜色不同」。
enum OfficialRunningPalette {
    static let baseUIColor = UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 125.0 / 255.0, green: 154.0 / 255.0, blue: 223.0 / 255.0, alpha: 1)
        }
        return UIColor(red: 52.0 / 255.0, green: 94.0 / 255.0, blue: 186.0 / 255.0, alpha: 1)
    }

    static let base = Color(uiColor: baseUIColor)
}

/// 官方 TextShimmer：文字本体保持不动，一条 15° 斜向的半透明高光从左到右扫过；
/// 周期 1.5s（首轮延迟 0.3s、扫过 1s、停 0.5s），Reduce Motion 时只显示静态底色。
struct OfficialShimmerText: View {
    let text: String
    var running: Bool
    var font: Font
    var color: Color = HMColor.textSecondary
    var highlight: Color? = nil
    var monospacedDigits: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var startDate = Date()

    private var sweepColor: Color {
        if let highlight { return highlight }
        return colorScheme == .dark ? Color.white.opacity(0.45) : Color.black.opacity(0.30)
    }

    private func styledText(_ color: Color) -> Text {
        var result = Text(text)
            .font(font)
            .foregroundColor(color)
        if monospacedDigits {
            result = result.monospacedDigit()
        }
        return result
    }

    var body: some View {
        Group {
            if running && !reduceMotion {
                // 30fps：1.5s 扫光周期每帧约 2.2% 进度，视觉与 48fps 无差但少约 37% 帧；
                // paused 与分支条件同源：非运行 / Reduce Motion 时既不创建时间线也不驱动。
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !running || reduceMotion)) { context in
                    let shifted = context.date.timeIntervalSince(startDate) - 0.3
                    let cycle = shifted >= 0 ? shifted.truncatingRemainder(dividingBy: 1.5) : 0
                    let active = shifted >= 0 && cycle < 1.0
                    let progress = active ? min(1.0, max(0.0, cycle / 1.0)) : 1.0
                    shimmerBody(progress: progress, active: active)
                }
            } else {
                styledText(color)
            }
        }
        .onChange(of: running) { _, isRunning in
            if isRunning { startDate = Date() }
        }
    }

    private func shimmerBody(progress: Double, active: Bool) -> some View {
        return styledText(color)
            .overlay {
                GeometryReader { proxy in
                    styledText(sweepColor)
                        .frame(width: proxy.size.width,
                               height: proxy.size.height,
                               alignment: .leading)
                        .mask {
                            let width = max(proxy.size.width, 1)
                            let height = max(proxy.size.height, 1)
                            let bandHeight = height * 1.6
                            let offset = active
                                ? (-width + 2 * width * CGFloat(progress))
                                : width
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: .black, location: 0.4),
                                    .init(color: .black, location: 0.6),
                                    .init(color: .clear, location: 1.0)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: width, height: bandHeight)
                            .rotationEffect(.degrees(15))
                            .offset(x: offset, y: -(bandHeight - height) / 2)
                        }
                }
            }
    }
}

/// L1：轮次总控（官方 TurnProcessNodeView）。只在轮次已关闭时出现。
struct OfficialTurnHeaderView: View {
    let state: OfficialTurnHeaderState
    @Binding var choice: Bool?
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var expanded: Bool {
        state.canCollapse ? (choice ?? state.defaultOpen) : state.defaultOpen
    }

    var body: some View {
        let labelColor: Color = state.isFailed ? HMColor.danger
            : (state.isStopped ? HMColor.warning : HMColor.textSecondary)
        Group {
            if state.canCollapse {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        choice = !expanded
                    }
                    HMHaptics.tap()
                } label: {
                    headerLabel(labelColor: labelColor, chevron: expanded
                                ? "OfficialIcon-chevron-up-outline"
                                : "OfficialIcon-chevron-down-outline")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(state.title)
                .accessibilityValue(expanded ? "已展开" : "已折叠")
                .accessibilityHint(expanded ? "收起工作过程" : "展开工作过程")
                .accessibilityAddTraits(.isButton)
            } else {
                headerLabel(labelColor: labelColor, chevron: nil)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(state.title)
            }
        }
        .frame(minHeight: 32)
    }

    private func headerLabel(labelColor: Color, chevron: String?) -> some View {
        return HStack(spacing: 5) {
            Text(state.title)
                .font(.system(size: 13.5 * settings.chatFontScale, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(labelColor)
                .lineLimit(1)
            if let chevron {
                OfficialIcon(asset: chevron, size: 12 * settings.chatFontScale,
                             tint: HMColor.textTertiary)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 32)
        .contentShape(Rectangle())
    }
}

struct OfficialRunningStatusView: View {
    let startedAt: Date?
    var showsDivider: Bool = false
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        HStack(spacing: 6) {
            HMRunningGlyphView(choice: settings.runningGlyph,
                               customImage: settings.runningGlyphImage,
                               tint: OfficialRunningPalette.base,
                               size: 16 * settings.chatFontScale)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(OfficialTurnDisplay.runningIndicator(startedAt: startedAt, now: context.date))
                    .font(.system(size: 12 * settings.chatFontScale))
                    .monospacedDigit()
                    .foregroundStyle(OfficialRunningPalette.base)
                    .lineLimit(1)
                    .lineSpacing(8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: 32)
        .overlay(alignment: .top) {
            if showsDivider {
                Rectangle()
                    .fill(HMColor.hairline)
                    .frame(height: 0.5)
                    .offset(y: -4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct OfficialOlderStepsControl: Equatable {
    let hasMore: Bool
    let loading: Bool
    let error: String?
}

/// 过程项列表：供 ChatView 在正确位置插入；回复气泡仍由现有 ChatView/ChatMessage 渲染。
struct OfficialFlowItemsView: View {
    let items: [OfficialFlowItem]
    let timeline: OfficialTurnTimeline
    let backend: ActivityDisplayBackend
    /// 官方 deferCollapse 的逐轮结果（bottom 且 next-input 且无待回声输入时 true）：最新完成轮保持平铺。
    var stepDeferCollapse: Bool = false
    /// build 136：行内展开状态外置（nil = 旧路径，各过程行继续用内部 `@State`，行为不变）。
    var disclosure: HMChatRowDisclosureStore? = nil
    /// 外置状态 key 的会话作用域（与行视图 `sessionKey` 一致，避免跨会话同 id 串状态）。
    var disclosureScope: String = ""
    var olderControl: OfficialOlderStepsControl? = nil
    var onLoadOlder: (() -> Void)? = nil
    let onLoadDetail: (ConversationActivityStep, Int?) -> Void
    @EnvironmentObject private var settings: AppSettings

    @ViewBuilder
    var body: some View {
        if let control = olderControl,
           control.hasMore || control.loading || control.error != nil {
            VStack(alignment: .leading, spacing: HMChatMetrics.compact) {
                if let error = control.error, !error.isEmpty {
                    Text(error)
                        .font(.system(size: 12.5 * settings.chatFontScale))
                        .foregroundStyle(HMColor.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if control.hasMore || control.error != nil || control.loading {
                    Button {
                        guard !control.loading else { return }
                        HMHaptics.tap()
                        onLoadOlder?()
                    } label: {
                        HStack(spacing: 6) {
                            if control.loading {
                                ProgressView().controlSize(.mini).tint(HMColor.textSecondary)
                            }
                            Text(control.loading ? "正在加载" : (control.error != nil ? "重新加载" : "加载更早"))
                                .font(.system(size: 13 * settings.chatFontScale, weight: .medium))
                                .foregroundStyle(HMColor.textSecondary)
                        }
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(control.loading)
                    .accessibilityLabel(control.loading ? "正在加载更早步骤"
                                        : (control.error != nil ? "重新加载更早步骤" : "加载更早步骤"))
                }
            }
        }
        ForEach(items) { item in
            switch item {
            case .group(let group):
                OfficialProcessGroupView(group: group, timeline: timeline,
                                         backend: backend, stepDeferCollapse: stepDeferCollapse,
                                         onLoadDetail: onLoadDetail,
                                         disclosure: disclosure, disclosureScope: disclosureScope)
            case .retry(let chain):
                OfficialRetryRowView(chain: chain, turnOpen: timeline.isOpen,
                                     externalExpanded: disclosure?.flagBinding(
                                        for: HMChatRowDisclosureKey.retryExpanded(scope: disclosureScope,
                                                                                  retryID: chain.retryId)))
            case .notice(let notice):
                OfficialTurnNoticeRow(notice: notice)
            case .reply:
                EmptyView()
            }
        }
    }
}

struct OfficialProcessGroupView: View {
    let group: OfficialProcessGroup
    let timeline: OfficialTurnTimeline
    let backend: ActivityDisplayBackend
    var stepDeferCollapse: Bool = false
    let onLoadDetail: (ConversationActivityStep, Int?) -> Void
    /// build 136：外部展开绑定（行内状态外置；nil 时用 `disclosure` 或内部 `@State`，旧调用不变）。
    var externalOpen: Binding<Bool>? = nil
    /// build 136：行内状态 store（透传给组内思考/工具行；nil = 旧路径）。
    var disclosure: HMChatRowDisclosureStore? = nil
    /// 外置状态 key 的会话作用域。
    var disclosureScope: String = ""
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var internalOpen = false

    /// 展开状态：显式外部绑定 → 外置 store → 内部 `@State`（旧路径）。
    /// 外部写入不经过 `@State`；观察 store 的行视图会重算并重新求值本视图 body。
    private var open: Bool {
        get { openBinding?.wrappedValue ?? internalOpen }
        nonmutating set {
            if let openBinding { openBinding.wrappedValue = newValue } else { internalOpen = newValue }
        }
    }
    private var openBinding: Binding<Bool>? {
        externalOpen ?? disclosure?.flagBinding(
            for: HMChatRowDisclosureKey.processGroupOpen(scope: disclosureScope, groupID: group.id))
    }

    private var policy: OfficialPresentationPolicy { settings.presentationPolicy(for: backend) }
    private var running: Bool { !group.closed }
    /// 官方 stepRunsGrouped(policy.stepGrouping, turnStatus === 'open', bottom && deferCollapse)。
    private var grouped: Bool {
        OfficialPresentationPolicy.stepRunsGrouped(policy.stepGrouping,
                                                   turnOpen: timeline.isOpen,
                                                   deferCollapse: stepDeferCollapse)
    }
    private var showsHeader: Bool { grouped }
    private var bodyIsFlat: Bool { !grouped }
    private var summary: OfficialProcessSummary { group.summary }
    private var headerCategory: OfficialProcessCategory {
        if group.closed {
            return summary.counts.first?.category ?? .thinking
        }
        return summary.running ?? .thinking
    }
    private var headerTitle: String {
        let label = group.closed ? OfficialProcessText.completedTitle(summary)
            : OfficialProcessText.runningTitle(summary)
        // 官方 ChatGroupSeat：运行中未 closed 且 liveProcessDetail 时标题 = label + ' · ' + runningDetail；detail 空不加。
        guard !group.closed, policy.liveProcessDetail else { return label }
        let detail = summary.runningDetail ?? ""
        guard !detail.isEmpty else { return label }
        return label + " · " + detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: showsHeader && (open || bodyIsFlat) ? HMChatMetrics.clustered : 0) {
            if showsHeader {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { open.toggle() }
                    HMHaptics.tap()
                } label: {
                    HStack(spacing: HMChatMetrics.compact) {
                        OfficialIcon(asset: headerCategory.iconAsset,
                                     size: 16 * settings.chatFontScale,
                                     tint: HMColor.textSecondary)
                        OfficialShimmerText(text: headerTitle, running: running,
                                            font: .system(size: 14 * settings.chatFontScale, weight: .medium))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        OfficialIcon(asset: open ? "OfficialIcon-chevron-up-outline"
                                           : "OfficialIcon-chevron-down-outline",
                                     size: 12 * settings.chatFontScale,
                                     tint: HMColor.textTertiary)
                    }
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(headerTitle)
                .accessibilityValue(open ? "已展开" : "已折叠")
                .accessibilityHint(open ? "收起步骤" : "展开步骤")
                .accessibilityAddTraits(.isButton)
            }
            if bodyIsFlat || (showsHeader && open) {
                OfficialGroupBody(members: group.members, timeline: timeline,
                                  backend: backend, onLoadDetail: onLoadDetail,
                                  limitedHeight: showsHeader && !bodyIsFlat,
                                  disclosure: disclosure, disclosureScope: disclosureScope)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(HMColor.surface,
                                in: RoundedRectangle(cornerRadius: HMChatMetrics.cardCornerRadius,
                                                     style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: HMChatMetrics.cardCornerRadius, style: .continuous)
                            .strokeBorder(HMColor.hairline.opacity(0.7), lineWidth: 0.6)
                    )
            }
        }
    }
}

private struct OfficialGroupBody: View {
    let members: [OfficialTurnEntry]
    let timeline: OfficialTurnTimeline
    let backend: ActivityDisplayBackend
    let onLoadDetail: (ConversationActivityStep, Int?) -> Void
    let limitedHeight: Bool
    var disclosure: HMChatRowDisclosureStore? = nil
    var disclosureScope: String = ""

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(members.enumerated()), id: \.offset) { _, member in
                switch member {
                case .reasoning(let step):
                    OfficialReasoningRowView(step: step,
                                             turnOpen: timeline.isOpen,
                                             backend: backend,
                                             onLoadDetail: onLoadDetail,
                                             externalExpanded: disclosure?.flagBinding(
                                                for: HMChatRowDisclosureKey.reasoningExpanded(scope: disclosureScope,
                                                                                              stepID: step.id)))
                case .tool(let record):
                    OfficialToolRowView(record: record, backend: backend,
                                        onLoadDetail: onLoadDetail,
                                        externalExpanded: disclosure?.flagBinding(
                                            for: HMChatRowDisclosureKey.toolExpanded(scope: disclosureScope,
                                                                                     stepID: record.step.id)))
                case .context(let context):
                    HStack(spacing: 8) {
                        OfficialIcon(asset: "OfficialIcon-context-injection-outline", size: 16)
                        Text(context.title)
                            .font(.system(size: 13.5))
                            .foregroundStyle(HMColor.textSecondary)
                    }
                    .frame(minHeight: 36)
                default:
                    EmptyView()
                }
            }
        }
        if limitedHeight && members.count > 8 {
            ScrollView(.vertical, showsIndicators: false) {
                content
            }
            .frame(maxHeight: 340)
        } else {
            content
        }
    }
}

/// L3 思考行 + 原位 L4 思考全文。
struct OfficialReasoningRowView: View {
    let step: ConversationActivityStep
    let turnOpen: Bool
    let backend: ActivityDisplayBackend
    let onLoadDetail: (ConversationActivityStep, Int?) -> Void
    /// build 136：外部展开绑定（行内状态外置；nil 时用内部 `@State`，旧调用不变）。
    var externalExpanded: Binding<Bool>? = nil
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var internalExpanded = false
    @State private var requestedDetail = false

    private var expanded: Bool {
        get { externalExpanded?.wrappedValue ?? internalExpanded }
        nonmutating set {
            if let externalExpanded { externalExpanded.wrappedValue = newValue } else { internalExpanded = newValue }
        }
    }

    private var running: Bool {
        step.live || OfficialToolPresentation.phase(step.state) == .running
    }
    private var bodyText: String? {
        if let text = step.reasoningText, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
        return nil
    }
    /// 官方 ReasoningRow：summary = (running ? latestCompletedParagraphFirstLine : firstLine) 去 '**'。
    private var summaryText: String {
        OfficialReasoningPreview.summary(text: bodyText ?? "", running: running)
    }
    /// 折叠且 summary 非空且 (running || policy.settledReasoningPreview) 时「思考」+ ' · ' + summary；展开后无预览。
    private var previewText: String? {
        OfficialReasoningPreview.preview(summary: summaryText,
                                         expanded: expanded,
                                         running: running,
                                         policy: settings.presentationPolicy(for: backend))
    }
    private var title: String {
        guard let previewText else { return OfficialCopy.think }
        return OfficialCopy.think + " · " + previewText
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HMChatMetrics.compact) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { expanded.toggle() }
                HMHaptics.tap()
                requestDetailIfNeeded()
            } label: {
                HStack(spacing: HMChatMetrics.clustered) {
                    OfficialIcon(asset: "OfficialIcon-think-outline",
                                 size: 16 * settings.chatFontScale,
                                 tint: HMColor.textSecondary)
                    OfficialShimmerText(text: title, running: running,
                                        font: .system(size: 14 * settings.chatFontScale, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if running {
                        ProgressView().controlSize(.mini).tint(HMColor.textSecondary)
                    }
                    OfficialIcon(asset: expanded ? "OfficialIcon-chevron-up-outline"
                                       : "OfficialIcon-chevron-down-outline",
                                 size: 12 * settings.chatFontScale,
                                 tint: HMColor.textTertiary)
                }
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(title)
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            .accessibilityHint(expanded ? "收起思考内容" : "展开思考内容")
            .accessibilityAddTraits(.isButton)

            if expanded {
                if let bodyText, !bodyText.isEmpty {
                    // HMMarkdownText 内部按 settings.chatFontScale 统一排版（含标题/代码），外层 font 不会覆盖其块级字号。
                    HMMarkdownText(text: bodyText, isStreaming: running)
                        .padding(.leading, 24)
                } else if step.detailLoading {
                    HStack(spacing: HMChatMetrics.clustered) {
                        ProgressView().controlSize(.mini)
                    }
                    .padding(.leading, 24)
                    .padding(.vertical, HMChatMetrics.compact)
                    .accessibilityLabel("正在加载")
                } else if let error = step.detailError, !error.isEmpty {
                    HStack(spacing: HMChatMetrics.clustered) {
                        Text(error).font(.system(size: 13)).foregroundStyle(HMColor.danger)
                        Button("重新加载") {
                            requestedDetail = false
                            requestDetailIfNeeded()
                        }
                        .font(.system(size: 13, weight: .medium))
                    }
                    .padding(.leading, 24)
                    .padding(.vertical, HMChatMetrics.compact)
                } else if step.canLoadDetail {
                    ProgressView().controlSize(.mini)
                        .padding(.leading, 24)
                        .padding(.vertical, HMChatMetrics.compact)
                        .accessibilityLabel("正在加载")
                        .onAppear { requestDetailIfNeeded() }
                }
            }
        }
        .onChange(of: step.detailError) { _, _ in requestedDetail = false }
    }

    private func requestDetailIfNeeded() {
        guard expanded, !requestedDetail, bodyText == nil, step.canLoadDetail, !step.detailLoading else { return }
        requestedDetail = true
        onLoadDetail(step, step.turn)
    }
}

private struct OfficialLongTextTarget: Identifiable {
    let id = UUID()
    let title: String
    let text: String
}

/// L3 工具行 + 原位 L4 输入/输出/diff；长输出只给次要“全屏查看”，不强制跳转。
struct OfficialToolRowView: View {
    let record: OfficialToolRecord
    let backend: ActivityDisplayBackend
    let onLoadDetail: (ConversationActivityStep, Int?) -> Void
    /// build 136：外部展开绑定（行内状态外置；nil 时用内部 `@State`，旧调用不变）。
    var externalExpanded: Binding<Bool>? = nil
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var internalExpanded = false
    @State private var requestedDetail = false
    @State private var fullScreen: OfficialLongTextTarget?

    private var expanded: Bool {
        get { externalExpanded?.wrappedValue ?? internalExpanded }
        nonmutating set {
            if let externalExpanded { externalExpanded.wrappedValue = newValue } else { internalExpanded = newValue }
        }
    }

    private var step: ConversationActivityStep { record.step }
    private var phase: OfficialToolPresentation.Phase {
        OfficialToolPresentation.phase(step.state)
    }
    private var category: OfficialProcessCategory {
        OfficialProcessCategory.forToolName(step.name ?? "")
    }
    private var title: String { OfficialToolPresentation.title(toolName: step.name) }
    private var hasDetail: Bool {
        step.argsRaw != nil || step.output != nil || step.errorText != nil || !step.diffs.isEmpty
    }
    private var canExpand: Bool {
        phase != .preparing && (hasDetail || step.canLoadDetail)
    }
    private var busy: Bool { phase == .preparing || phase == .running }
    private var inlineOutput: String? {
        guard let output = step.output, !output.isEmpty else { return nil }
        if output.count <= 1800 { return output }
        return String(output.prefix(1800)) + "\n…"
    }
    private var outputNeedsMore: Bool {
        (step.output ?? "").count > 1800 || (step.output ?? "").split(separator: "\n").count > 28
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HMChatMetrics.compact) {
            Button {
                guard canExpand else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { expanded.toggle() }
                HMHaptics.tap()
                requestDetailIfNeeded()
            } label: {
                HStack(spacing: HMChatMetrics.clustered) {
                    OfficialIcon(asset: category.iconAsset,
                                 size: 16 * settings.chatFontScale,
                                 tint: phase == .error ? HMColor.danger
                                    : (phase == .stopped ? HMColor.warning : HMColor.textSecondary))
                    OfficialShimmerText(text: title, running: busy,
                                        font: .system(size: 14 * settings.chatFontScale, weight: .medium))
                    Spacer(minLength: 0)
                    if busy { ProgressView().controlSize(.mini).tint(HMColor.textSecondary) }
                    if canExpand {
                        OfficialIcon(asset: expanded ? "OfficialIcon-chevron-up-outline"
                                           : "OfficialIcon-chevron-right-outline",
                                     size: 12 * settings.chatFontScale,
                                     tint: HMColor.textTertiary)
                    }
                }
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canExpand)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityHint(canExpand ? (expanded ? "收起详情" : "展开详情") : "")
            .accessibilityAddTraits(canExpand ? .isButton : AccessibilityTraits())

            if expanded {
                detailBody
                    .padding(.leading, 24)
                    .padding(.bottom, HMChatMetrics.compact)
            }
        }
        .onChange(of: step.detailError) { _, _ in requestedDetail = false }
        .sheet(item: $fullScreen) { target in
            NavigationStack {
                ScrollView {
                    Text(target.text)
                        .font(.system(size: 13 * settings.chatFontScale, design: .monospaced))
                        .foregroundStyle(HMColor.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
                .background(HMColor.canvas)
                .navigationTitle(target.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("关闭") { fullScreen = nil }
                    }
                }
            }
        }
    }

    private var accessibilityLabel: String {
        var parts = [title]
        if let status = OfficialToolPresentation.statusLabel(phase) { parts.append(status) }
        return parts.joined(separator: "，")
    }

    @ViewBuilder
    private var detailBody: some View {
        if step.detailLoading && !hasDetail {
            HStack(spacing: HMChatMetrics.clustered) {
                ProgressView().controlSize(.mini)
            }
            .padding(.vertical, HMChatMetrics.compact)
            .accessibilityLabel("正在加载")
        } else {
            VStack(alignment: .leading, spacing: HMChatMetrics.standard) {
                if let error = step.detailError, !error.isEmpty {
                    HStack(spacing: HMChatMetrics.clustered) {
                        Text(error).font(.system(size: 13)).foregroundStyle(HMColor.danger)
                        Button("重新加载") {
                            requestedDetail = false
                            requestDetailIfNeeded()
                        }
                        .font(.system(size: 13, weight: .medium))
                    }
                }
                if let args = step.argsRaw, !args.isEmpty {
                    detailSection(title: "输入") {
                        Text(prettyArgs(args))
                            .font(.system(size: 12.5 * settings.chatFontScale, design: .monospaced))
                            .foregroundStyle(HMColor.textPrimary)
                            .textSelection(.enabled)
                            .lineLimit(24)
                    }
                }
                if let output = inlineOutput {
                    detailSection(title: "输出") {
                        Text(output)
                            .font(.system(size: 12.5 * settings.chatFontScale, design: .monospaced))
                            .foregroundStyle(HMColor.textPrimary)
                            .textSelection(.enabled)
                            .lineLimit(24)
                        if outputNeedsMore, let full = step.output {
                            HStack(spacing: 14) {
                                Button("全屏查看") {
                                    fullScreen = OfficialLongTextTarget(title: title, text: full)
                                }
                            }
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .padding(.top, HMChatMetrics.compact)
                        }
                    }
                }
                if let errorText = step.errorText, !errorText.isEmpty,
                   step.output == nil || step.output != errorText {
                    detailSection(title: "失败原因") {
                        Text(errorText)
                            .font(.system(size: 12.5 * settings.chatFontScale, design: .monospaced))
                            .foregroundStyle(HMColor.danger)
                            .textSelection(.enabled)
                    }
                }
                ForEach(step.diffs) { diff in
                    OfficialInlineDiffView(diff: diff)
                }
                if step.truncated {
                    Text("内容过长，已按电脑端上限截断，仅展示保留部分。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(HMColor.textSecondary)
                }
            }
        }
    }

    private func detailSection<Content: View>(title: String,
                                              @ViewBuilder content: () -> Content) -> some View {
        return VStack(alignment: .leading, spacing: HMChatMetrics.compact) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(HMColor.textTertiary)
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func prettyArgs(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: object,
                                                       options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: pretty, encoding: .utf8) else { return raw }
        return text
    }

    private func requestDetailIfNeeded() {
        guard expanded, !requestedDetail, !hasDetail, step.canLoadDetail, !step.detailLoading else { return }
        requestedDetail = true
        onLoadDetail(step, step.turn)
    }
}

private struct OfficialInlineDiffView: View {
    let diff: ConversationFileDiff

    var body: some View {
        VStack(alignment: .leading, spacing: HMChatMetrics.compact) {
            HStack(spacing: HMChatMetrics.compact) {
                Text(diff.path)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let added = diff.added { Text("+\(added)").foregroundStyle(HMColor.success) }
                if let removed = diff.removed { Text("-\(removed)").foregroundStyle(HMColor.danger) }
            }
            .font(.system(size: 12, weight: .medium))
            if let change = diff.changeText, !change.isEmpty {
                diffText(change)
            } else {
                if let old = diff.oldText, !old.isEmpty { diffText(old, removed: true) }
                if let new = diff.newText, !new.isEmpty { diffText(new, removed: false) }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func diffText(_ text: String, removed: Bool? = nil) -> some View {
        return Text(text)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(removed == true ? HMColor.danger
                             : (removed == false ? HMColor.success : HMColor.textPrimary))
            .textSelection(.enabled)
            .lineLimit(28)
    }
}

/// L3/L4 模型重试链：独立类型，不计工具类别/次数，无假 Inspect。
struct OfficialRetryRowView: View {
    let chain: OfficialRetryChain
    let turnOpen: Bool
    /// build 136：外部展开绑定（行内状态外置；nil 时用内部 `@State`，旧调用不变）。
    var externalExpanded: Binding<Bool>? = nil
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var internalExpanded = false

    private var expanded: Bool {
        get { externalExpanded?.wrappedValue ?? internalExpanded }
        nonmutating set {
            if let externalExpanded { externalExpanded.wrappedValue = newValue } else { internalExpanded = newValue }
        }
    }

    /// `viewState` 只在 `.scheduled`（等待倒计时）或 `.started && inFlight`（进行中）时依赖当前时间；
    /// 已取消 / 已开始且不再 in-flight 时整行静止，不再挂 4Hz 时间线（文案与视觉不变）。
    private var needsLiveClock: Bool {
        switch chain.phase {
        case .scheduled: return true
        case .started: return chain.inFlight
        case .cancelled: return false
        }
    }

    var body: some View {
        if needsLiveClock {
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                retryRow(now: context.date)
            }
        } else {
            retryRow(now: Date())
        }
    }

    @ViewBuilder private func retryRow(now: Date) -> some View {
        let state = OfficialRetryPresentation.viewState(
            chain, now: now,
            isInFlight: chain.phase == .started && chain.inFlight)
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { expanded.toggle() }
                HMHaptics.tap()
            } label: {
                HStack(spacing: HMChatMetrics.clustered) {
                    OfficialIcon(asset: state.iconAsset,
                                 size: 16 * settings.chatFontScale,
                                 tint: state.isFailed ? HMColor.danger : HMColor.textSecondary)
                    OfficialShimmerText(text: state.title, running: state.isRetrying,
                                        font: .system(size: 14 * settings.chatFontScale, weight: .medium))
                        .lineLimit(1)
                    if let suffix = state.collapsedSuffix {
                        Text(suffix)
                            .font(.system(size: 13.5 * settings.chatFontScale))
                            .foregroundStyle(HMColor.textSecondary)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 0)
                    if state.isRetrying {
                        ProgressView().controlSize(.mini).tint(HMColor.textSecondary)
                    }
                    OfficialIcon(asset: expanded ? "OfficialIcon-chevron-up-outline"
                                       : "OfficialIcon-chevron-down-outline",
                                 size: 12 * settings.chatFontScale,
                                 tint: HMColor.textTertiary)
                }
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(state.title + (state.collapsedSuffix ?? ""))
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            .accessibilityHint(expanded ? "收起重试详情" : "展开重试详情")
            .accessibilityAddTraits(.isButton)

            if expanded {
                VStack(alignment: .leading, spacing: HMChatMetrics.compact) {
                    if let delay = state.delayDetail {
                        Text(delay).font(.system(size: 13)).foregroundStyle(HMColor.textSecondary)
                    }
                    if let failure = state.failureDetail {
                        Text(failure).font(.system(size: 13)).foregroundStyle(HMColor.textSecondary)
                            .textSelection(.enabled)
                    }
                    if let note = state.degradationNote {
                        Text(note).font(.system(size: 12)).foregroundStyle(HMColor.textTertiary)
                    }
                }
                .padding(.leading, 24)
                .padding(.bottom, HMChatMetrics.compact)
            }
        }
    }
}

struct OfficialTurnNoticeRow: View {
    let notice: OfficialTurnNotice
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            switch notice.kind {
            case .error:
                Circle().fill(HMColor.danger).frame(width: 8, height: 8).padding(.top, 6)
            case .maxTokens:
                Circle().fill(HMColor.warning).frame(width: 8, height: 8).padding(.top, 6)
            case .stopped, .credential, .quota:
                Circle().fill(HMColor.textTertiary).frame(width: 8, height: 8).padding(.top, 6)
            }
            VStack(alignment: .leading, spacing: HMChatMetrics.compact) {
                if let title = notice.title, !title.isEmpty {
                    Text(title)
                        .font(.system(size: 13.5 * settings.chatFontScale, weight: .medium))
                        .foregroundStyle(notice.kind == .error ? HMColor.danger : HMColor.textPrimary)
                }
                if let detail = notice.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 13 * settings.chatFontScale))
                        .foregroundStyle(HMColor.textSecondary)
                        .textSelection(.enabled)
                }
                if let code = notice.code, !code.isEmpty, code != "INTERRUPTED" {
                    Text(code)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(HMColor.textTertiary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
