import SwiftUI

/// 本机/远程统一过程块：一级摘要 → 二级步骤列表 → 三级步骤详情。
/// 设置按 `backend` 读取有效 visibility/expansion；compact 仅一行不可点摘要，full 才可展开。
struct ConversationActivityGroupView: View {
    let activity: ConversationActivityGroup
    @Binding var choice: Bool?
    var backend: ActivityDisplayBackend = .local
    var waitingApproval: Bool = false
    var timingText: String? = nil
    var onLoadOlderSteps: (() async -> Void)? = nil
    var onLoadStepDetail: ((ConversationActivityStep) -> Void)? = nil

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedStepIDs: Set<String> = []

    private var visibility: ActivityVisibility { settings.activityVisibility(for: backend) }
    private var canExpandGroup: Bool { settings.allowsActivityExpansion(for: backend) }
    private var expansion: ActivityExpansion { settings.activityExpansion(for: backend) }

    private var steps: [ConversationActivityStep] {
        ConversationActivitySummary.resolvedSteps(activity)
    }

    private var isRunning: Bool {
        ConversationActivitySummary.isRunning(activity, steps: steps)
    }

    private var isFailed: Bool {
        ConversationActivitySummary.isFailed(activity, steps: steps)
    }

    private var headline: String {
        ConversationActivitySummary.text(for: activity, waitingApproval: waitingApproval)
    }

    private var hasExpandableContent: Bool {
        !steps.isEmpty || activity.stepsTruncated || activity.stepsLoadingMore || !(activity.stepsLoadError?.isEmpty ?? true)
    }

    private var defaultExpanded: Bool {
        switch expansion {
        case .collapsed: return false
        case .expanded: return true
        case .auto: return activity.stayOpen
        }
    }

    private var isExpanded: Bool {
        guard canExpandGroup, hasExpandableContent else { return false }
        return choice ?? defaultExpanded
    }

    private var isInteractive: Bool {
        canExpandGroup && hasExpandableContent
    }

    private var summaryTint: Color {
        if isRunning { return HMColor.accent }
        if isFailed { return HMColor.danger }
        return HMColor.success
    }

    @ViewBuilder
    var body: some View {
        if visibility == .hidden || activity.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 0) {
                summaryRow
                if isExpanded {
                    HMDivider(leadingInset: 10)
                    expandedContent
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HMColor.surface,
                        in: RoundedRectangle(cornerRadius: HMChatMetrics.cardCornerRadius,
                                             style: .continuous))
            .onChange(of: activity.turn) { _, _ in
                expandedStepIDs = []
            }
        }
    }

    private var summaryRow: some View {
        Group {
            if isInteractive {
                Button {
                    HMHaptics.tap()
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                        choice = !isExpanded
                    }
                } label: {
                    summaryLabel
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(headline)，\(isExpanded ? "已展开，轻点收起" : "已折叠，轻点展开")")
                .accessibilityHint("展开后轻点某一步查看详情")
            } else {
                summaryLabel
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(headline)
            }
        }
    }

    private var summaryLabel: some View {
        HStack(spacing: HMChatMetrics.compact) {
            Circle()
                .fill(summaryTint)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(headline)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            if let timingText, !timingText.isEmpty {
                Text(timingText)
                    .font(.system(size: 11.5, weight: .regular).monospacedDigit())
                    .foregroundStyle(HMColor.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if isInteractive {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, HMChatMetrics.controlCornerRadius)
        .padding(.vertical, HMChatMetrics.clustered)
        .contentShape(Rectangle())
    }

    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: HMChatMetrics.clustered) {
            if activity.stepsTruncated || activity.stepsLoadingMore || !(activity.stepsLoadError?.isEmpty ?? true) {
                olderStepsControl
            }
            let visible = visibleSteps
            if !visible.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(visible) { step in
                        stepRow(step)
                    }
                }
                .background(HMColor.fillSoft,
                            in: RoundedRectangle(cornerRadius: HMChatMetrics.controlCornerRadius,
                                                 style: .continuous))
            }
            if isAutoLiveLimited {
                Text("运行中仅展开最近 6 步，结束后自动收起；再次轻点摘要可展开全部步骤。")
                    .font(.system(size: 11))
                    .foregroundStyle(HMColor.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if visible.isEmpty && !activity.stepsTruncated && !activity.stepsLoadingMore {
                Text("暂无步骤记录")
                    .font(.system(size: 12))
                    .foregroundStyle(HMColor.textTertiary)
                    .padding(.vertical, 2)
            }
        }
        .padding(.horizontal, HMChatMetrics.clustered)
        .padding(.vertical, HMChatMetrics.clustered)
    }

    private var isAutoLiveLimited: Bool {
        expansion == .auto && activity.stayOpen && choice == nil && steps.count > 6
    }

    private var visibleSteps: [ConversationActivityStep] {
        let all = steps
        if isAutoLiveLimited { return Array(all.suffix(6)) }
        return all
    }

    private var remainingStepCount: Int {
        max(0, max(activity.stepCount, steps.count) - steps.count)
    }

    private var olderStepsControl: some View {
        VStack(alignment: .leading, spacing: HMChatMetrics.compact) {
            if let error = activity.stepsLoadError, !error.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(error)
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if activity.stepsLoadingMore {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(HMColor.textSecondary)
                    Text("正在加载更早步骤…")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                }
                .padding(.vertical, HMChatMetrics.compact)
            } else if activity.stepsTruncated, let onLoadOlderSteps {
                Button {
                    HMHaptics.tap()
                    Task { await onLoadOlderSteps() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.circle")
                            .font(.system(size: 12, weight: .semibold))
                        Text("加载更早步骤")
                            .font(.system(size: 12, weight: .semibold))
                        if remainingStepCount > 0 {
                            Text("（还有 \(remainingStepCount) 步）")
                                .font(.system(size: 11))
                                .foregroundStyle(HMColor.textTertiary)
                        }
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(HMColor.accent)
                    .padding(.horizontal, HMChatMetrics.controlCornerRadius)
                    .frame(minHeight: 34)
                    .background(HMColor.accentSoft,
                                in: RoundedRectangle(cornerRadius: HMChatMetrics.controlCornerRadius,
                                                     style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("加载更早步骤")
                .accessibilityHint("从电脑端补更早的步骤并去重合并")
            } else if activity.stepsTruncated {
                Text("还有更早步骤未加载（当前页面没有可用的加载入口）。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textTertiary)
            }
        }
    }

    @ViewBuilder
    private func stepRow(_ step: ConversationActivityStep) -> some View {
        let visibleIndex = visibleSteps.firstIndex(where: { $0.id == step.id })
        let isInteractive = step.detailAvailable || step.canLoadDetail || step.detailLoading || step.detailError != nil
        let isStepExpanded = expandedStepIDs.contains(step.id)
        VStack(alignment: .leading, spacing: 0) {
            if isInteractive {
                Button {
                    HMHaptics.tap()
                    toggleStep(step)
                } label: {
                    stepHeader(step, isExpanded: isStepExpanded, interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(stepAccessibilityLabel(step, isExpanded: isStepExpanded))
                .accessibilityHint(isStepExpanded ? "轻点收起该步详情" : "轻点查看该步详情")
            } else {
                stepHeader(step, isExpanded: false, interactive: false)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(stepAccessibilityLabel(step, isExpanded: false))
            }
            if isStepExpanded {
                stepDetail(step)
                    .padding(.horizontal, HMChatMetrics.clustered)
                    .padding(.bottom, HMChatMetrics.clustered)
            }
            if let visibleIndex, visibleIndex < visibleSteps.count - 1 {
                HMDivider(leadingInset: 28)
            }
        }
    }

    private func stepHeader(_ step: ConversationActivityStep, isExpanded: Bool, interactive: Bool) -> some View {
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: ConversationActivitySupport.stepIcon(step))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(stateColor(step.state, fallback: HMColor.textSecondary))
                .frame(width: 16)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: HMChatMetrics.compact) {
                HStack(spacing: HMChatMetrics.compact) {
                    Text(step.isThink ? "思考" : toolDisplayName(step.name ?? "工具"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    if let stateLabel = ConversationActivitySupport.stateLabel(step.state) {
                        HStack(spacing: HMChatMetrics.compact) {
                            Circle()
                                .fill(stateColor(step.state, fallback: HMColor.textTertiary))
                                .frame(width: 5, height: 5)
                            Text(stateLabel)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(stateColor(step.state, fallback: HMColor.textSecondary))
                        }
                    }
                    Spacer(minLength: 2)
                    if interactive {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(HMColor.textTertiary)
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    }
                }
                if let summary = step.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                } else if step.isRunning, step.isThink {
                    Text("正在分析…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.textTertiary)
                }
            }
        }
        .padding(.horizontal, HMChatMetrics.compact)
        .padding(.vertical, HMChatMetrics.clustered)
        .contentShape(Rectangle())
    }

    private func stepAccessibilityLabel(_ step: ConversationActivityStep, isExpanded: Bool) -> String {
        var parts: [String] = [step.isThink ? "思考步骤" : toolDisplayName(step.name ?? "工具步骤")]
        if let summary = step.summary, !summary.isEmpty { parts.append(summary) }
        if let state = ConversationActivitySupport.stateLabel(step.state) { parts.append(state) }
        if step.detailAvailable || step.canLoadDetail { parts.append(isExpanded ? "已展开，轻点收起" : "轻点查看详情") }
        return parts.joined(separator: "，")
    }

    private func stateColor(_ rawState: String?, fallback: Color) -> Color {
        guard let rawState else { return fallback }
        switch ConversationActivitySupport.stateTint(rawState) {
        case .primary: return HMColor.accent
        case .success: return HMColor.success
        case .warning: return HMColor.warning
        case .danger: return HMColor.danger
        case .secondary: return fallback
        }
    }

    private func toggleStep(_ step: ConversationActivityStep) {
        let opening = !expandedStepIDs.contains(step.id)
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            if opening {
                expandedStepIDs.insert(step.id)
            } else {
                expandedStepIDs.remove(step.id)
            }
        }
        if opening, !step.detailAvailable, !step.detailLoading, step.detailError == nil, step.canLoadDetail {
            onLoadStepDetail?(step)
        }
    }

    @ViewBuilder
    private func stepDetail(_ step: ConversationActivityStep) -> some View {
        VStack(alignment: .leading, spacing: HMChatMetrics.compact) {
            if step.detailLoading && !step.detailAvailable {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(HMColor.textSecondary)
                    Text("正在加载步骤详情…")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                }
                .padding(.vertical, HMChatMetrics.compact)
            } else if let error = step.detailError, !step.detailAvailable {
                VStack(alignment: .leading, spacing: HMChatMetrics.compact) {
                    Text(error)
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    if step.canLoadDetail, let onLoadStepDetail {
                        Button {
                            HMHaptics.tap()
                            onLoadStepDetail(step)
                        } label: {
                            HStack(spacing: HMChatMetrics.compact) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("重试")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(HMColor.accent)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(HMColor.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("重试加载该步骤详情")
                    }
                }
            } else if step.detailAvailable {
                detailSections(step)
            } else if step.canLoadDetail {
                Text("轻点步骤行加载详情。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textTertiary)
            } else {
                Text("这一步没有更多可加载的详情。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textTertiary)
            }
        }
        .padding(HMChatMetrics.controlCornerRadius)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.surface,
                    in: RoundedRectangle(cornerRadius: HMChatMetrics.controlCornerRadius,
                                         style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: HMChatMetrics.controlCornerRadius, style: .continuous)
                .strokeBorder(HMColor.hairline, lineWidth: 0.7)
        )
    }

    @ViewBuilder
    private func detailSections(_ step: ConversationActivityStep) -> some View {
        if step.isThink {
            detailSection(title: "思考全文", systemImage: "lightbulb") {
                ConversationSelectableTextBlock(text: step.reasoningText ?? "",
                                                emptyText: "（这一步没有可显示的思考正文）",
                                                monospaced: false)
            }
        } else {
            if let name = step.name, !name.isEmpty {
                HStack(spacing: HMChatMetrics.compact) {
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("工具：\(toolDisplayName(name))")
                        .font(.system(size: 11.5, weight: .semibold))
                    if name != toolDisplayName(name) {
                        Text("（\(name)）")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(HMColor.textTertiary)
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(HMColor.textSecondary)
            }
            detailSection(title: "参数", systemImage: "curlybraces") {
                ConversationSelectableTextBlock(text: step.argsRaw ?? "",
                                                emptyText: "（无参数记录）",
                                                monospaced: true)
            }
            detailSection(title: "输出 / 结果", systemImage: "text.alignleft") {
                ConversationSelectableTextBlock(text: step.output ?? "",
                                                emptyText: step.isRunning ? "（等待结果）" : "（无输出记录）",
                                                monospaced: true)
            }
            let failed = ConversationActivitySupport.isFailureState(step.state)
            if let error = step.errorText, !error.isEmpty {
                detailSection(title: "错误", systemImage: "exclamationmark.triangle") {
                    ConversationSelectableTextBlock(text: error, emptyText: "", monospaced: true, tint: HMColor.danger)
                }
            } else if failed {
                detailSection(title: "错误", systemImage: "exclamationmark.triangle") {
                    ConversationSelectableTextBlock(text: step.errorText ?? "该步骤未成功完成。",
                                                    emptyText: "该步骤未成功完成。",
                                                    monospaced: false,
                                                    tint: HMColor.danger)
                }
            }
            if !step.diffs.isEmpty {
                detailSection(title: "变更（\(step.diffs.count)）", systemImage: "doc.badge.ellipsis") {
                    VStack(alignment: .leading, spacing: HMChatMetrics.compact) {
                        ForEach(step.diffs) { diff in
                            ConversationDiffDetailView(diff: diff)
                        }
                    }
                }
            }
        }
        if step.truncated {
            HStack(spacing: HMChatMetrics.compact) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 10.5, weight: .semibold))
                Text("内容过长，已按电脑端上限截断，仅展示保留部分。")
                    .font(.system(size: 11))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(HMColor.warning)
        }
        if step.live {
            Text("来自运行中直播副本，落定后可能与历史略有差异。")
                .font(.system(size: 10.5))
                .foregroundStyle(HMColor.textTertiary)
        }
    }

    private func detailSection<Content: View>(title: String,
                                              systemImage: String,
                                              @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: HMChatMetrics.compact) {
            HStack(spacing: HMChatMetrics.compact) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(HMColor.textSecondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ConversationSelectableTextBlock: View {
    let text: String
    let emptyText: String
    var monospaced: Bool = false
    var tint: Color? = nil
    var collapsedLineLimit: Int = 12
    @State private var expanded = false

    private var isLong: Bool {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
        return lines > collapsedLineLimit || text.count > 700
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HMChatMetrics.compact) {
            if text.isEmpty {
                Text(emptyText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textTertiary)
            } else {
                Group {
                    if monospaced {
                        Text(text)
                            .font(.system(size: 11.5, design: .monospaced))
                    } else {
                        Text(text)
                            .font(.system(size: 12.5))
                    }
                }
                .foregroundStyle(tint ?? HMColor.textPrimary)
                .lineSpacing(3)
                .lineLimit(expanded ? nil : collapsedLineLimit)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if isLong {
                    Button {
                        HMHaptics.tap()
                        withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
                    } label: {
                        Text(expanded ? "收起" : "展开全文")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(HMColor.accent)
                            .frame(minHeight: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(expanded ? "收起全文" : "展开全文")
                }
            }
        }
        .padding(HMChatMetrics.clustered)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.fillSoft,
                    in: RoundedRectangle(cornerRadius: HMChatMetrics.controlCornerRadius,
                                         style: .continuous))
    }
}

private struct ConversationDiffDetailView: View {
    let diff: ConversationFileDiff

    private var changeSummary: String {
        var parts: [String] = []
        if let added = diff.added { parts.append("新增 \(added) 行") }
        if let removed = diff.removed { parts.append("删除 \(removed) 行") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HMChatMetrics.compact) {
            HStack(spacing: HMChatMetrics.compact) {
                Image(systemName: "doc.text")
                    .font(.system(size: 10.5, weight: .semibold))
                Text(diff.path)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .lineLimit(2)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .foregroundStyle(HMColor.textPrimary)
            if !changeSummary.isEmpty {
                Text(changeSummary)
                    .font(.system(size: 11))
                    .foregroundStyle(HMColor.textSecondary)
            }
            if let oldText = diff.oldText {
                diffBlock(title: "旧内容", text: oldText, tint: HMColor.textSecondary)
            } else if diff.newText != nil {
                Text("旧内容不可用（为空、新增或未保留）")
                    .font(.system(size: 10.5))
                    .foregroundStyle(HMColor.textTertiary)
            }
            if let newText = diff.newText {
                diffBlock(title: "新内容", text: newText, tint: HMColor.textPrimary)
            } else if diff.oldText != nil {
                Text("新内容不可用（为空、删除或未保留）")
                    .font(.system(size: 10.5))
                    .foregroundStyle(HMColor.textTertiary)
            }
            if let changeText = diff.changeText, !changeText.isEmpty {
                diffBlock(title: "变更文本", text: changeText, tint: HMColor.textPrimary)
            }
            if diff.oldText == nil, diff.newText == nil, diff.changeText == nil, changeSummary.isEmpty {
                Text("仅记录到路径变化，未返回可展示的差异正文。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(HMColor.textTertiary)
            }
        }
        .padding(HMChatMetrics.clustered)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.surface,
                    in: RoundedRectangle(cornerRadius: HMChatMetrics.controlCornerRadius,
                                         style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: HMChatMetrics.controlCornerRadius, style: .continuous)
                .strokeBorder(HMColor.hairline, lineWidth: 0.6)
        )
    }

    private func diffBlock(title: String, text: String, tint: Color) -> some View {
        return VStack(alignment: .leading, spacing: HMChatMetrics.compact) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(HMColor.textSecondary)
            ConversationSelectableTextBlock(text: text,
                                            emptyText: "（内容为空）",
                                            monospaced: true,
                                            tint: tint,
                                            collapsedLineLimit: 10)
        }
    }
}
