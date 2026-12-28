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

/// 官方 design-platform.css 的 deep-diving 蓝色（亮/暗两套）：
/// 亮色 base = deepseek-500 70% + blue-950 30%，shimmer = deepseek-500 30% + blue-950 70%；
/// 暗色 base = deepseek-450 55% + neutral-bluish-400 45%，shimmer = blue-300 65% + deepseek-400 35%。
private enum OfficialRunningPalette {
    static let baseUIColor = UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 125.0 / 255.0, green: 154.0 / 255.0, blue: 223.0 / 255.0, alpha: 1)
        }
        return UIColor(red: 52.0 / 255.0, green: 94.0 / 255.0, blue: 186.0 / 255.0, alpha: 1)
    }

    static let shimmerUIColor = UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 138.0 / 255.0, green: 188.0 / 255.0, blue: 254.0 / 255.0, alpha: 1)
        }
        return UIColor(red: 36.0 / 255.0, green: 61.0 / 255.0, blue: 128.0 / 255.0, alpha: 1)
    }

    static let base = Color(uiColor: baseUIColor)
    static let shimmer = Color(uiColor: shimmerUIColor)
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
                TimelineView(.animation(minimumInterval: 1.0 / 48.0, paused: false)) { context in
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
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 6) {
                OfficialRunningWhaleView(reduceMotion: reduceMotion,
                                         tint: OfficialRunningPalette.baseUIColor)
                    .frame(width: 16 * settings.chatFontScale, height: 16 * settings.chatFontScale)
                    .accessibilityHidden(true)
                OfficialShimmerText(text: OfficialTurnDisplay.runningIndicator(startedAt: startedAt, now: context.date),
                                    running: true,
                                    font: .system(size: 13 * settings.chatFontScale),
                                    color: OfficialRunningPalette.base,
                                    highlight: OfficialRunningPalette.shimmer,
                                    monospacedDigits: true)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: 32)
            .accessibilityElement(children: .combine)
        }
    }
}

/// 官方 60 帧鱼尾精灵图（10×6，每格 28×28px @2x，3.0s 一轮）；资产缺失时回退静态 OfficialRunningWhale。
private enum OfficialRunningWhaleFrames {
    static let frames: [UIImage] = {
        guard let sheet = UIImage(named: "OfficialRunningWhaleFrames")?.cgImage else { return [] }
        let columns = 10
        let rows = 6
        let side = 28
        guard sheet.width >= columns * side, sheet.height >= rows * side else { return [] }
        var result: [UIImage] = []
        result.reserveCapacity(columns * rows)
        for row in 0..<rows {
            for column in 0..<columns {
                let rect = CGRect(x: column * side, y: row * side, width: side, height: side)
                guard let cropped = sheet.cropping(to: rect) else { continue }
                result.append(UIImage(cgImage: cropped, scale: 2, orientation: .up)
                    .withRenderingMode(.alwaysTemplate))
            }
        }
        return result
    }()
}

/// 用 UIImageView 自身帧动画播放官方鱼尾，不引入定时器/DisplayLink；Reduce Motion 静止显示首帧。
private struct OfficialRunningWhaleView: UIViewRepresentable {
    let reduceMotion: Bool
    let tint: UIColor

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.backgroundColor = .clear
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        view.tintColor = tint
        let frames = OfficialRunningWhaleFrames.frames
        if !reduceMotion && !frames.isEmpty {
            if view.animationImages == nil || !view.isAnimating {
                view.animationImages = frames
                view.animationDuration = 3.0
                view.animationRepeatCount = 0
                view.image = nil
                view.startAnimating()
            }
        } else {
            if view.isAnimating { view.stopAnimating() }
            view.animationImages = nil
            if view.image == nil {
                view.image = frames.first
                    ?? UIImage(named: "OfficialRunningWhale")?.withRenderingMode(.alwaysTemplate)
            }
        }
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
                                         backend: backend, onLoadDetail: onLoadDetail)
            case .retry(let chain):
                OfficialRetryRowView(chain: chain, turnOpen: timeline.isOpen)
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
    let onLoadDetail: (ConversationActivityStep, Int?) -> Void
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var open = false

    private var mode: OfficialWorkStepsMode { settings.workStepsMode(for: backend) }
    private var running: Bool { !group.closed }
    private var showsHeader: Bool {
        mode.showsGroupHeader(closed: group.closed, runningTurn: timeline.isOpen)
    }
    private var bodyIsFlat: Bool {
        mode.showsGroupBodyFlat(closed: group.closed, runningTurn: timeline.isOpen)
    }
    private var summary: OfficialProcessSummary { group.summary }
    private var headerCategory: OfficialProcessCategory {
        if group.closed {
            return summary.counts.first?.category ?? .thinking
        }
        return summary.running ?? .thinking
    }
    private var headerTitle: String {
        return group.closed ? OfficialProcessText.completedTitle(summary)
            : OfficialProcessText.runningTitle(summary)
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
                                  limitedHeight: showsHeader && !bodyIsFlat)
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

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(members.enumerated()), id: \.offset) { _, member in
                switch member {
                case .reasoning(let step):
                    OfficialReasoningRowView(step: step,
                                             turnOpen: timeline.isOpen,
                                             backend: backend,
                                             onLoadDetail: onLoadDetail)
                case .tool(let record):
                    OfficialToolRowView(record: record, backend: backend,
                                        onLoadDetail: onLoadDetail)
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
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var requestedDetail = false

    private var running: Bool {
        step.live || OfficialToolPresentation.phase(step.state) == .running
    }
    private var bodyText: String? {
        if let text = step.reasoningText, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
        return nil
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
                    OfficialShimmerText(text: OfficialCopy.think, running: running,
                                        font: .system(size: 14 * settings.chatFontScale, weight: .medium))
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
            .accessibilityLabel(OfficialCopy.think)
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
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var requestedDetail = false
    @State private var fullScreen: OfficialLongTextTarget?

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
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            let state = OfficialRetryPresentation.viewState(
                chain, now: context.date,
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
