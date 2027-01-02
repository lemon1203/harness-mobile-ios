import SwiftUI

/// 输入栏上方的紧凑协作面板（不弹全屏 sheet）：目标卡（真实内联编辑/清除，清除后的观察记录走既有只读页）
/// → 汇总行（真实成员数 · 未完成共享任务数）→ 同一面板内展开的子智能体成员（客户端分段）/ 共享任务（只读）。
/// 只消费 store 真实投影与每次出现/打开强制刷新一次的目录（已有结果也刷新，在途请求复用）；
/// 共享任务没有任何写操作；不造耗时、不造计数。
struct ChatCollaborationPanel<Store: ConversationStoreProtocol>: View {
    @ObservedObject var store: Store
    let sessionScope: String
    let subagentDirectoryLoader: (@MainActor () async -> AIHubSubagentDirectory?)?
    let onOpenSubagent: ((AIHubSubagentEntry) -> Void)?
    @ObservedObject var subagentModel: ChatSubagentDirectoryModel
    /// 聊天页被其他呈现遮住（见 ChatView.otherPresentationPresented）：面板内“运行中”环暂停为静态。
    let animationsPaused: Bool
    /// 由球锚点几何算出的可用高度（含 420pt 上限）；内容超出时面板内部滚动。
    let maxHeight: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false
    @State private var visibleMemberCount = ChatCollaborationLayout.memberPageSize
    @State private var editingGoal = false
    @State private var editingGoalID: String?
    @State private var goalDraft = ""
    @State private var goalBusy: String?
    @State private var goalError: String?
    /// P2-2：目标操作令牌；目标身份变化 / 切会话时递增，旧请求的错误不会挂到新目标卡上。
    @State private var goalOperationToken = 0
    /// P2-2 最小安全：每次用户开始编辑或发起保存/清除都递增；旧请求迟到成功时若期间已有新的用户目标操作
    /// （例如用户新开了编辑），不得替它收口/清草稿。外部投影变化（onChange）不递增它，正常成功路径仍可自行退出编辑。
    @State private var goalEditAttempt = 0
    @State private var confirmClearGoal = false
    @State private var showGoalObservations = false
    /// 先给一个非零初值，保证首帧 ScrollView 有实际高度可排版（与 ModelPanelView 的实测口径一致）；
    /// 真实内容高度在本帧布局后立即回写，再按 `min(内容, 可用高度)` 收敛。
    @State private var contentHeight: CGFloat = 220
    @FocusState private var goalEditorFocused: Bool

    // MARK: - 真实数据口径

    private var canEditGoal: Bool { store.capabilities.canEditGoal && !store.isSending }
    private var liveScope: String { "\(store.currentSessionID ?? "")|\(store.currentDraftKey)" }

    private var membersSummary: String? {
        switch subagentModel.state {
        case .loading: return "正在读取成员…"
        case .loaded: return "\(subagentModel.entries.count) 位成员"
        case .unavailable: return nil
        }
    }

    private var unfinishedTasks: Int {
        return ChatCollaborationCounts.unfinishedSharedTasks(store.sharedTaskBoard)
    }

    private var tasksSummary: String? {
        guard let board = store.sharedTaskBoard else { return nil }
        // P1-3：失败优先明确读出「读取失败」；保留的旧任务数只作为补充，不掩盖失败。
        if hasSharedTaskFailure {
            return board.tasks.isEmpty ? "共享任务读取失败" : "读取失败 · \(unfinishedTasks) 个任务未完成"
        }
        return "\(unfinishedTasks) 个任务未完成"
    }

    /// 共享任务读取失败（解析层允许 failure 与旧 tasks 共存）。
    private var hasSharedTaskFailure: Bool {
        guard let failure = store.sharedTaskBoard?.failure else { return false }
        return !failure.isEmpty
    }

    private var summaryText: String? {
        let parts = [membersSummary, tasksSummary].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// P1-2：汇总行标题按真实来源归属——仅任务来源时写「共享任务」，不得写「子智能体」。
    private var hasMembersSource: Bool { membersSummary != nil }
    private var hasTasksSource: Bool { tasksSummary != nil }

    private var summaryTitle: String {
        return hasMembersSource ? "子智能体" : "共享任务"
    }

    private var summaryAccessibilityLabel: String {
        if hasMembersSource && hasTasksSource { return "子智能体与共享任务" }
        if hasMembersSource { return "子智能体" }
        return "共享任务"
    }

    private var summaryAccessibilityHint: String {
        let target: String
        if hasMembersSource && hasTasksSource {
            target = "成员与共享任务列表"
        } else if hasMembersSource {
            target = "成员列表"
        } else {
            target = "共享任务列表"
        }
        return isExpanded ? "收起\(target)" : "展开\(target)"
    }

    /// P2-1：面板内打开观察记录 sheet 或清除确认框时，至少让面板内运行环暂停（不改变 sheet 生命周期）。
    private var panelRingsPaused: Bool {
        return animationsPaused || showGoalObservations || confirmClearGoal
    }

    private var isSummaryRunning: Bool {
        return ChatCollaborationCounts.isRunning(isSending: store.isSending,
                                                 entries: subagentModel.entries,
                                                 directoryLoaded: subagentModel.state == .loaded,
                                                 board: store.sharedTaskBoard)
    }

    private var summaryDotTint: Color {
        // P1-3：共享任务读取失败优先 warning，不给 success 绿点；运行中也不把失败藏成 accent。
        if hasSharedTaskFailure { return HMColor.warning }
        if isSummaryRunning { return HMColor.accent }
        if subagentModel.state == .loaded { return HMColor.success }
        if let board = store.sharedTaskBoard, board.failure == nil || !board.tasks.isEmpty { return HMColor.success }
        return HMColor.textTertiary
    }

    private var visibleEntries: [AIHubSubagentEntry] {
        return Array(subagentModel.entries.prefix(max(visibleMemberCount, 0)))
    }

    private var remainingMemberCount: Int {
        return max(0, subagentModel.entries.count - visibleEntries.count)
    }

    // MARK: - 面板本体

    var body: some View {
        ScrollView(.vertical) {
            panelContent
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                    if contentHeight != newHeight { contentHeight = newHeight }
                }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(max(contentHeight, 0), maxHeight))
        .clipShape(RoundedRectangle(cornerRadius: ChatCollaborationLayout.panelCornerRadius, style: .continuous))
        .background(HMColor.surface,
                    in: RoundedRectangle(cornerRadius: ChatCollaborationLayout.panelCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: ChatCollaborationLayout.panelCornerRadius, style: .continuous)
                .strokeBorder(HMColor.hairline, lineWidth: 0.8)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 18, x: 0, y: 8)
        .frame(maxWidth: ChatCollaborationLayout.panelMaxWidth)
        // 键盘上推可把 maxHeight 压到 0：整块面板（含背景/描边）留在层级中保留 editingGoal/goalDraft 等 @State，
        // 但不拦截点击/滚动；键盘退去后高度恢复，编辑与草稿仍在。
        .allowsHitTesting(maxHeight > 0)
        .onAppear { store.refreshTeamProjection() }
        .task(id: sessionScope) {
            guard let loader = subagentDirectoryLoader else { return }
            // P1-B：面板每次出现（含 overlay 预取已 loaded 后的首次打开）都强制刷新目录；
            // 请求期间模型保留已有 entries 并置 .loading，若预取仍在途则复用该请求（不并发第二请求）。
            await subagentModel.load(loader: loader, forceRefresh: true)
        }
        .task(id: editingGoal) {
            guard editingGoal else { return }
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, editingGoal, goalBusy == nil else { return }
            goalEditorFocused = true
        }
        .onChange(of: subagentModel.state) { _, state in
            if state == .loaded { visibleMemberCount = ChatCollaborationLayout.memberPageSize }
        }
        .onChange(of: store.goal) { oldGoal, goal in
            // P2-2：目标变化（替换/清除/修订推进）时递增令牌，旧请求的错误不再挂到新状态；
            // 目标身份变化时一并清理旧操作状态与确认框。
            if oldGoal != goal {
                goalOperationToken &+= 1
                goalBusy = nil
                if oldGoal?.id != goal?.id {
                    goalError = nil
                    confirmClearGoal = false
                }
            }
            // 正在编辑的目标消失或被替换：退出编辑，避免把草稿保存到另一个目标。
            if editingGoal, goal == nil || goal?.id != editingGoalID {
                editingGoal = false
                editingGoalID = nil
                goalEditorFocused = false
            } else if editingGoal, let goal, let oldGoal, oldGoal.id == goal.id, oldGoal.revision != goal.revision {
                // 同一目标被外部更新：退出编辑并刷新草稿，避免旧草稿覆盖更新后的 objective。
                goalDraft = goal.objective
                editingGoal = false
                editingGoalID = nil
                goalEditorFocused = false
            }
        }
        .onChange(of: liveScope) { _, _ in
            goalOperationToken &+= 1
            editingGoal = false
            editingGoalID = nil
            goalEditorFocused = false
            goalBusy = nil
            goalError = nil
            isExpanded = false
        }
        .confirmationDialog("清除当前目标？", isPresented: $confirmClearGoal, titleVisibility: .visible) {
            Button("确认清除目标", role: .destructive) {
                clearGoal()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清除后模型不会继续朝这个目标推进；会话历史会保留。")
        }
        .sheet(isPresented: $showGoalObservations) {
            GoalActionSheet(store: store, observationsOnly: true)
        }
    }

    @ViewBuilder
    private var panelContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let goal = store.goal {
                goalCard(goal)
            } else if store.hasObservedGoalHistory {
                goalHistoryCard
            }
            if let summaryText {
                summaryRow(summaryText)
            }
            if isExpanded {
                if subagentModel.state != .unavailable {
                    memberSection
                }
                if store.sharedTaskBoard != nil {
                    sharedTaskSection
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 目标卡（真实 objective / phase；内联编辑与确认清除）

    private func goalPhaseTint(_ phase: String) -> Color {
        switch phase {
        case "active": return HMColor.accent
        case "blocked": return HMColor.warning
        default: return HMColor.textSecondary
        }
    }

    private func goalPhaseIcon(_ phase: String) -> String {
        switch phase {
        case "active": return "scope"
        case "paused": return "pause.circle.fill"
        case "blocked": return "exclamationmark.triangle.fill"
        default: return "scope"
        }
    }

    private func goalPhaseAccessibilityLabel(_ goal: SessionGoal) -> String {
        var text = "目标状态：\(GoalBarView.phaseText(for: goal.phase))"
        if goalBusy == "edit" { text += "，正在保存目标" }
        if goalBusy == "clear" { text += "，正在清除目标" }
        return text
    }

    private func goalActionHint(editing: Bool) -> String {
        if store.isSending { return "正在生成，暂不可\(editing ? "编辑" : "清除")目标" }
        if !store.capabilities.canEditGoal { return "当前连接不支持修改目标" }
        return editing ? "在目标卡片内修改内容并保存" : "确认后清除当前目标"
    }

    private func goalCard(_ goal: SessionGoal) -> some View {
        return VStack(alignment: .leading, spacing: 6) {
            if editingGoal {
                goalEditor(goal)
            } else {
                goalSummaryRow(goal)
            }
            if let goalError, !goalError.isEmpty {
                HMNotice(text: goalError, tone: .error, icon: "exclamationmark.triangle.fill")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func goalSummaryRow(_ goal: SessionGoal) -> some View {
        return HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 5) {
                Text(goal.objective)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("当前目标")
                    .accessibilityValue(goal.objective)
                HStack(spacing: 5) {
                    Image(systemName: goalPhaseIcon(goal.phase))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(goalPhaseTint(goal.phase))
                        .accessibilityHidden(true)
                    Text(GoalBarView.phaseText(for: goal.phase))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(goalPhaseTint(goal.phase))
                    if goalBusy != nil {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(goalPhaseAccessibilityLabel(goal))
            }
            Spacer(minLength: 0)
            if store.capabilities.canEditGoal {
                HStack(spacing: 0) {
                    goalToolButton(systemName: "pencil",
                                   label: "编辑目标",
                                   tint: HMColor.textSecondary,
                                   disabled: !canEditGoal || goalBusy != nil,
                                   hint: goalActionHint(editing: true)) {
                        beginGoalEditing(goal)
                    }
                    goalToolButton(systemName: "trash",
                                   label: "清除目标",
                                   tint: HMColor.textSecondary,
                                   disabled: !canEditGoal || goalBusy != nil,
                                   hint: goalActionHint(editing: false)) {
                        HMHaptics.tap()
                        confirmClearGoal = true
                    }
                }
            }
        }
    }

    private func goalToolButton(systemName: String, label: String, tint: Color, disabled: Bool, hint: String,
                                action: @escaping () -> Void) -> some View {
        return Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.38 : 1)
        .accessibilityLabel(label)
        .accessibilityHint(hint)
    }

    @ViewBuilder
    private func goalEditor(_ goal: SessionGoal) -> some View {
        let trimmed = goalDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let busy = goalBusy != nil
        let canSave = canEditGoal && !busy && !trimmed.isEmpty && trimmed != goal.objective
        VStack(alignment: .leading, spacing: 8) {
            Text("编辑目标")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(HMColor.textSecondary)
                .accessibilityAddTraits(.isHeader)
            TextField("目标内容", text: $goalDraft, axis: .vertical)
                .lineLimit(3...8)
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(HMColor.textPrimary)
                .tint(HMColor.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(HMColor.field, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .focused($goalEditorFocused)
                .disabled(busy)
                .accessibilityLabel("目标内容")
                .accessibilityHint("修改后点保存目标；保存失败不会改动当前目标")
            HStack(spacing: 8) {
                Button {
                    HMHaptics.tap()
                    cancelGoalEditing()
                } label: {
                    Text("取消")
                }
                .buttonStyle(HMButtonStyle(kind: .secondary, height: 44, fullWidth: false))
                .disabled(busy)
                Button {
                    saveGoal()
                } label: {
                    HStack(spacing: 6) {
                        if goalBusy == "edit" {
                            ProgressView()
                                .controlSize(.small)
                                .tint(HMColor.onInk)
                        }
                        Text("保存目标")
                    }
                }
                .buttonStyle(HMButtonStyle(kind: .primary, height: 44, fullWidth: false))
                .disabled(!canSave)
                .accessibilityLabel("保存目标")
                .accessibilityHint(busy ? "正在保存目标"
                                        : (canSave ? "保存并退出编辑" : "目标内容为空或未修改"))
                Spacer(minLength: 0)
            }
        }
    }

    private var goalHistoryCard: some View {
        let count = store.goalObservations.count
        return Button {
            HMHaptics.tap()
            showGoalObservations = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "scope")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                    .accessibilityHidden(true)
                Text("当前目标已清除 · \(count) 条观察记录")
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("当前目标已清除")
        .accessibilityValue("\(count) 条观察记录")
        .accessibilityHint("打开目标观察记录只读页")
    }

    private func beginGoalEditing(_ goal: SessionGoal) {
        guard canEditGoal, goalBusy == nil else { return }
        HMHaptics.tap()
        goalEditAttempt &+= 1
        goalDraft = goal.objective
        goalError = nil
        editingGoalID = goal.id
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            editingGoal = true
        }
    }

    private func cancelGoalEditing() {
        guard goalBusy == nil else { return }
        goalEditorFocused = false
        goalError = nil
        editingGoalID = nil
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            editingGoal = false
        }
    }

    /// 保存：真实调用 store.editGoal(objective:)，成功才退出编辑；失败保留草稿并显示真实错误（不本地假更新）。
    private func saveGoal() {
        guard canEditGoal, goalBusy == nil else { return }
        let trimmed = goalDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != store.goal?.objective else { return }
        let scope = liveScope
        let objective = goalDraft
        let targetID = store.goal?.id
        let targetRevision = store.goal?.revision
        goalOperationToken &+= 1
        let token = goalOperationToken
        goalEditAttempt &+= 1
        let attempt = goalEditAttempt
        goalBusy = "edit"
        goalError = nil
        HMHaptics.select()
        Task { @MainActor in
            do {
                try await store.editGoal(objective: objective)
            } catch {
                guard liveScope == scope, goalOperationToken == token,
                      store.goal?.id == targetID, store.goal?.revision == targetRevision else { return }
                goalBusy = nil
                HMHaptics.error()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                    goalError = error.localizedDescription
                }
                return
            }
            // P2-2 最小安全：迟到的旧成功不得关闭此后用户新开的编辑/新发起的操作（清 goalBusy、退编辑、清草稿）。
            guard liveScope == scope, goalEditAttempt == attempt else { return }
            goalBusy = nil
            HMHaptics.success()
            goalEditorFocused = false
            editingGoalID = nil
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                editingGoal = false
            }
        }
    }

    /// 清除：确认后调用 store.clearGoal()；成功以投影为准（当前目标消失→观察记录卡），失败显示真实错误。
    private func clearGoal() {
        guard canEditGoal, goalBusy == nil else { return }
        let scope = liveScope
        let targetID = store.goal?.id
        let targetRevision = store.goal?.revision
        goalOperationToken &+= 1
        let token = goalOperationToken
        goalEditAttempt &+= 1
        let attempt = goalEditAttempt
        goalBusy = "clear"
        goalError = nil
        HMHaptics.select()
        Task { @MainActor in
            do {
                try await store.clearGoal()
            } catch {
                guard liveScope == scope, goalOperationToken == token,
                      store.goal?.id == targetID, store.goal?.revision == targetRevision else { return }
                goalBusy = nil
                HMHaptics.error()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                    goalError = error.localizedDescription
                }
                return
            }
            // P2-2 最小安全：迟到的旧成功不得关闭/清空此后用户新开的编辑或新发起的操作状态。
            guard liveScope == scope, goalEditAttempt == attempt else { return }
            goalBusy = nil
            HMHaptics.success()
            goalEditorFocused = false
            editingGoalID = nil
            editingGoal = false
            goalDraft = ""
        }
    }

    // MARK: - 汇总行（真实成员数 · 未完成共享任务数；整行展开/收起）

    private func summaryAccessibilityValue(_ text: String) -> String {
        var value = text
        // P1-3：失败语义已由 text 中的「读取失败」读出；这里只做防御性补全，不另加假数据。
        if hasSharedTaskFailure, !text.contains("读取失败") { value += "，共享任务读取失败" }
        if isSummaryRunning { value += "，有成员或任务正在运行" }
        value += isExpanded ? "，已展开" : "，已收起"
        return value
    }

    private func summaryRow(_ text: String) -> some View {
        return Button {
            HMHaptics.tap()
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(summaryDotTint)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(summaryTitle)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(text)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summaryAccessibilityLabel)
        .accessibilityValue(summaryAccessibilityValue(text))
        .accessibilityHint(summaryAccessibilityHint)
    }

    // MARK: - 子智能体成员（真实 entries；客户端分段，每次多展示 6 位）

    @ViewBuilder
    private var memberSection: some View {
        switch subagentModel.state {
        case .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在读取子智能体…")
                    .font(.system(size: 13.5))
                    .foregroundStyle(HMColor.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("正在读取子智能体")
        case .unavailable:
            EmptyView()
        case .loaded:
            loadedMembers
        }
    }

    @ViewBuilder
    private var loadedMembers: some View {
        if subagentModel.entries.isEmpty {
            Text("暂无子智能体")
                .font(.system(size: 13.5))
                .foregroundStyle(HMColor.textSecondary)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        } else {
            ForEach(visibleEntries) { entry in
                memberRow(entry)
            }
            if remainingMemberCount > 0 {
                loadMoreMembersButton
            }
        }
    }

    private var loadMoreMembersButton: some View {
        let remaining = remainingMemberCount
        let step = min(ChatCollaborationLayout.memberPageSize, remaining)
        return Button {
            HMHaptics.tap()
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                visibleMemberCount += ChatCollaborationLayout.memberPageSize
            }
        } label: {
            HStack(spacing: 6) {
                Text("还有 \(remaining) 位")
                    .font(.system(size: 13))
                    .foregroundStyle(HMColor.textSecondary)
                Spacer(minLength: 6)
                Text("继续加载")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("继续加载")
        .accessibilityValue("还有 \(remaining) 位成员")
        .accessibilityHint("再显示 \(step) 位成员")
    }

    /// 成员标题可点：`.oneShot/.continuable` 且宿主提供 onOpenSubagent；external/unknown 纯文本、无假导航。
    private func memberOpenable(_ entry: AIHubSubagentEntry) -> Bool {
        guard onOpenSubagent != nil else { return false }
        return entry.mode == .oneShot || entry.mode == .continuable
    }

    /// 只使用接口真实字段：mode（必有）+ activity（仅真实 running/inactive）；不显示耗时/时间。
    private func memberAccessibilityValue(_ entry: AIHubSubagentEntry) -> String {
        var value = entry.subtitle
        if memberOpenable(entry) {
            value += "，可打开只读子会话"
        } else if entry.mode == .external || entry.mode == .unknown {
            value += "，不提供打开操作"
        }
        return value
    }

    @ViewBuilder
    private func memberStatusView(_ entry: AIHubSubagentEntry) -> some View {
        Group {
            switch entry.activity {
            case "inactive":
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(HMColor.success)
            case "running":
                ChatCollaborationRunningRing(tint: HMColor.accent, size: 16, paused: panelRingsPaused)
            default:
                Color.clear
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func memberRow(_ entry: AIHubSubagentEntry) -> some View {
        let openable = memberOpenable(entry)
        HStack(spacing: 9) {
            memberStatusView(entry)
            if openable, let onOpenSubagent {
                Button {
                    HMHaptics.tap()
                    onOpenSubagent(entry)
                } label: {
                    Text(entry.title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(entry.title)
                .accessibilityValue(memberAccessibilityValue(entry))
                .accessibilityHint("打开只读子会话")
            } else {
                Text(entry.title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .accessibilityLabel(entry.title)
                    .accessibilityValue(memberAccessibilityValue(entry))
            }
            Text(entry.subtitle)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 46)
        .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - 共享任务（只读；真实未完成计数 + 真实状态）

    private var sharedTaskSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            sharedTaskHeader
            if let board = store.sharedTaskBoard {
                if let failure = board.failure, !failure.isEmpty {
                    HMNotice(text: "共享任务读取失败：\(failure)", tone: .error,
                             icon: "exclamationmark.triangle.fill")
                        .padding(.horizontal, 2)
                }
                if board.tasks.isEmpty {
                    if board.failure == nil {
                        Text("暂无共享任务")
                            .font(.system(size: 13.5))
                            .foregroundStyle(HMColor.textSecondary)
                            .padding(.horizontal, 12)
                            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    }
                } else {
                    ForEach(board.tasks) { task in
                        sharedTaskRow(task)
                    }
                }
            }
        }
    }

    private var sharedTaskHeader: some View {
        let countText = tasksSummary ?? ""
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("共享任务")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(HMColor.textSecondary)
            Spacer(minLength: 6)
            Text(countText)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(HMColor.textTertiary)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("共享任务")
        .accessibilityValue(countText)
    }

    @ViewBuilder
    private func sharedTaskMarker(_ marker: ChatCollaborationTaskMarker) -> some View {
        Group {
            switch marker {
            case .completed:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(HMColor.success)
            case .running:
                ChatCollaborationRunningRing(tint: HMColor.accent, size: 15, paused: panelRingsPaused)
            case .pending:
                Image(systemName: "circle")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(HMColor.textTertiary)
            case .blocked:
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HMColor.warning)
            case .unknown:
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textTertiary)
            }
        }
        .frame(width: 18, height: 18)
    }

    @ViewBuilder
    private func sharedTaskRow(_ task: SharedTeamTask) -> some View {
        let marker = ChatCollaborationTaskMarker(task: task)
        let statusText = ChatCollaborationTaskMarker.text(for: task)
        HStack(spacing: 9) {
            sharedTaskMarker(marker)
            Text(task.subject)
                .font(.system(size: 14, weight: marker == .completed ? .regular : .medium))
                .foregroundStyle(marker == .completed ? HMColor.textSecondary : HMColor.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(task.id)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(HMColor.textTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 116, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(task.subject)
        .accessibilityValue("\(statusText)，ID \(task.id)")
    }
}

/// 面板内共享的“运行中”轻量指示：30fps TimelineView 截弧旋转；
/// Reduce Motion / 后台静态；面板关闭即随视图移除（不持有 Timer）。状态不只用颜色：行 VO 值含真实状态文案。
private struct ChatCollaborationRunningRing: View {
    var tint: Color = HMColor.accent
    var size: CGFloat = 16
    var paused: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let animating = !reduceMotion && !paused && scenePhase == .active
        return TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animating)) { context in
            let angle: Angle = animating
                ? Angle(radians: context.date.timeIntervalSinceReferenceDate * 2.4) : Angle.zero
            Circle()
                .trim(from: 0, to: 0.72)
                .stroke(tint, style: StrokeStyle(lineWidth: max(1.4, size * 0.11), lineCap: .round))
                .rotationEffect(angle)
                .padding(size * 0.08)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
