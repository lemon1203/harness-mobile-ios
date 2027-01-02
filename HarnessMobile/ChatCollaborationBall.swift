import SwiftUI

/// 协作悬浮球面板按需持有的子智能体目录状态：不自动轮询，只在面板打开时拉取一次；
/// 关闭面板、切会话或任务重开时取消/失效旧结果，失败/旧宿主与真实空目录由状态区分。
@MainActor
final class ChatSubagentDirectoryModel: ObservableObject {
    enum LoadState: Equatable {
        case loading, loaded, unavailable
    }

    @Published private(set) var entries: [AIHubSubagentEntry] = []
    @Published private(set) var state: LoadState
    private var generation = 0
    private var inFlightID: Int?

    init(loaderAvailable: Bool = false) {
        state = loaderAvailable ? .loading : .unavailable
    }

    /// 按 loader 是否存在恢复初态（有 loader → .loading，无 loader → .unavailable）。
    /// `preserveUnavailable` 仅用于面板关闭：已确认失效的目录保持 .unavailable，
    /// 避免自动关闭时复位成 .loading 让球立即重新出现。
    func reset(loaderAvailable: Bool, preserveUnavailable: Bool = false) {
        generation &+= 1
        inFlightID = nil
        entries = []
        if !loaderAvailable {
            state = .unavailable
        } else if preserveUnavailable && state == .unavailable {
            state = .unavailable
        } else {
            state = .loading
        }
    }

    /// 同一打开周期只发起一次（已有结果/已在途不重复请求）；返回 nil 记为 .unavailable。
    /// 取消或 generation 过期的旧响应不写状态。
    func load(loader: @MainActor () async -> AIHubSubagentDirectory?) async {
        guard inFlightID == nil, state != .loaded else { return }
        generation &+= 1
        let snapshot = generation
        inFlightID = snapshot
        state = .loading
        entries = []
        defer {
            if generation == snapshot, inFlightID == snapshot { inFlightID = nil }
        }
        let directory = await loader()
        guard !Task.isCancelled, generation == snapshot else { return }
        if let directory {
            entries = directory.entries
            state = .loaded
        } else {
            entries = []
            state = .unavailable
        }
    }
}

/// 聊天页右侧「右上中上」的 44pt 圆形玻璃入口；只让球自身响应手势，并在会话切换/全部入口失效时关闭面板。
struct ChatCollaborationBallOverlay<Store: ConversationStoreProtocol>: View {
    @ObservedObject var store: Store
    let sessionScope: String
    let topContentInset: CGFloat
    let subagentDirectoryLoader: (@MainActor () async -> AIHubSubagentDirectory?)?
    @Binding var isPresented: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var subagentModel: ChatSubagentDirectoryModel

    init(store: Store,
         sessionScope: String,
         topContentInset: CGFloat,
         subagentDirectoryLoader: (@MainActor () async -> AIHubSubagentDirectory?)?,
         isPresented: Binding<Bool>) {
        _store = ObservedObject(wrappedValue: store)
        self.sessionScope = sessionScope
        self.topContentInset = topContentInset
        self.subagentDirectoryLoader = subagentDirectoryLoader
        _isPresented = isPresented
        _subagentModel = StateObject(wrappedValue: ChatSubagentDirectoryModel(loaderAvailable: subagentDirectoryLoader != nil))
    }

    private var loaderAvailable: Bool { subagentDirectoryLoader != nil }
    private var showTasks: Bool { store.canOpenSharedTasks }
    private var showGoal: Bool { store.goal != nil || store.hasObservedGoalHistory }
    private var showSubagents: Bool { loaderAvailable && subagentModel.state != .unavailable }
    private var canShowBall: Bool { showTasks || showGoal || showSubagents }

    var body: some View {
        Group {
            if canShowBall {
                Button {
                    HMHaptics.tap()
                    isPresented = true
                } label: {
                    Image(systemName: "person.3")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .glassEffect(.regular.interactive(), in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("协作与任务")
                .accessibilityHint("共享任务、目标与子智能体")
                .accessibilityShowsLargeContentViewer {
                    Label("协作与任务", systemImage: "person.3")
                }
                .padding(.trailing, 14)
                .padding(.top, topContentInset + 72)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: canShowBall)
        .sheet(isPresented: $isPresented) {
            ChatCollaborationPanel(
                store: store,
                sessionScope: sessionScope,
                subagentDirectoryLoader: subagentDirectoryLoader,
                subagentModel: subagentModel
            )
        }
        .onChange(of: sessionScope) { _, _ in
            isPresented = false
            subagentModel.reset(loaderAvailable: loaderAvailable)
        }
        .onChange(of: loaderAvailable) { _, _ in
            isPresented = false
            subagentModel.reset(loaderAvailable: loaderAvailable)
        }
        .onChange(of: canShowBall) { _, available in
            if !available { isPresented = false }
        }
        .onChange(of: isPresented) { _, visible in
            if !visible {
                subagentModel.reset(loaderAvailable: loaderAvailable, preserveUnavailable: true)
            }
        }
        .onDisappear {
            isPresented = false
            subagentModel.reset(loaderAvailable: loaderAvailable)
        }
    }
}

/// 「协作与任务」统一只读入口面板：聚合共享任务、目标（含清除后的观察记录）与远程子智能体目录，
/// 各项打开既有只读页/既有面板；不写任务、不增删权限入口、不改变 ModelPanel 原有入口。
struct ChatCollaborationPanel<Store: ConversationStoreProtocol>: View {
    @ObservedObject var store: Store
    let sessionScope: String
    let subagentDirectoryLoader: (@MainActor () async -> AIHubSubagentDirectory?)?
    @ObservedObject var subagentModel: ChatSubagentDirectoryModel

    @Environment(\.dismiss) private var dismiss
    @State private var detail: Detail?

    private enum Detail: String, Identifiable {
        case tasks, goal, subagents
        var id: String { rawValue }
    }

    private var showTasks: Bool { store.canOpenSharedTasks }
    private var showGoal: Bool { store.goal != nil || store.hasObservedGoalHistory }
    private var showSubagents: Bool { subagentDirectoryLoader != nil && subagentModel.state != .unavailable }
    private var hasAnyRow: Bool { showTasks || showGoal || showSubagents }

    private var taskSummary: String {
        guard let board = store.sharedTaskBoard else { return "暂无共享任务" }
        if board.tasks.isEmpty && board.failure != nil { return "读取失败" }
        return board.tasks.isEmpty ? "暂无共享任务" : "\(board.tasks.count) 项"
    }

    private var goalSummary: String {
        if let goal = store.goal {
            var parts = [GoalBarView.phaseText(for: goal.phase)]
            if let rounds = goal.roundText { parts.append(rounds) }
            if store.hasObservedGoalHistory {
                parts.append("\(store.goalObservations.count) 条观察记录")
            }
            return parts.joined(separator: " · ")
        }
        return "当前目标已清除 · \(store.goalObservations.count) 条观察记录"
    }

    private var subagentSummary: String {
        switch subagentModel.state {
        case .loading:
            return "正在读取…"
        case .loaded:
            return subagentModel.entries.isEmpty ? "暂无子智能体" : "\(subagentModel.entries.count) 个"
        case .unavailable:
            return ""
        }
    }

    private var goalAccessibilityValue: String {
        if let objective = store.goal?.objective, !objective.isEmpty {
            return "\(goalSummary)，\(objective)"
        }
        return goalSummary
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: HMSheetMetrics.sectionSpacing) {
                    VStack(spacing: 8) {
                        if showTasks {
                            entryRow(
                                icon: "checklist",
                                title: "共享任务",
                                subtitle: taskSummary,
                                detail: nil,
                                accessibilityValue: taskSummary,
                                hint: "打开共享任务只读列表"
                            ) {
                                detail = .tasks
                            }
                        }
                        if showGoal {
                            entryRow(
                                icon: "scope",
                                title: "目标",
                                subtitle: goalSummary,
                                detail: store.goal?.objective,
                                accessibilityValue: goalAccessibilityValue,
                                hint: store.goal != nil ? "打开目标面板" : "打开目标观察记录只读页"
                            ) {
                                detail = .goal
                            }
                        }
                        if showSubagents {
                            entryRow(
                                icon: "person.2",
                                title: "子智能体",
                                subtitle: subagentSummary,
                                detail: nil,
                                accessibilityValue: subagentSummary,
                                hint: "打开子智能体只读目录"
                            ) {
                                detail = .subagents
                            }
                        }
                    }

                    if store.hasObservedGoalHistory {
                        Text("本次运行观察到的目标变化，非完整历史（最多保留最近 \(GoalObservationHistory.limit) 条）")
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(HMColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, HMSheetMetrics.pageHorizontalPadding)
                .padding(.top, HMSheetMetrics.pageTopPadding)
                .padding(.bottom, HMSheetMetrics.pageBottomPadding)
                .frame(maxWidth: HMSheetMetrics.maxWidth)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("协作与任务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HMSheetCloseButton(accessibilityLabel: "关闭协作与任务") { dismiss() }
                }
            }
        }
        .hmSolidSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear { store.refreshTeamProjection() }
        .task(id: sessionScope) {
            guard let loader = subagentDirectoryLoader else { return }
            await subagentModel.load(loader: loader)
        }
        .sheet(item: $detail) { item in
            detailContent(item)
        }
        .onChange(of: sessionScope) { _, _ in
            detail = nil
            dismiss()
        }
        .onChange(of: hasAnyRow) { _, available in
            if !available { dismiss() }
        }
        .onChange(of: showTasks) { _, available in
            if !available && detail == .tasks { detail = nil }
        }
        .onChange(of: showGoal) { _, available in
            if !available && detail == .goal { detail = nil }
        }
        .onChange(of: showSubagents) { _, available in
            if !available && detail == .subagents { detail = nil }
        }
    }

    private func entryRow(
        icon: String,
        title: String,
        subtitle: String,
        detail: String?,
        accessibilityValue: String,
        hint: String,
        action: @escaping () -> Void
    ) -> some View {
        return Button {
            HMHaptics.tap()
            action()
        } label: {
            HStack(spacing: 10) {
                HMIconTile(systemName: icon, tint: HMColor.textSecondary, size: 22, iconSize: 16)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 16.5, weight: .medium))
                        .foregroundStyle(HMColor.textPrimary)
                    Text(subtitle)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail, !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, HMSheetMetrics.rowHorizontalPadding)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(HMSheetRowFill(), in: RoundedRectangle(cornerRadius: HMSheetMetrics.rowCornerRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(hint)
    }

    @ViewBuilder
    private func detailContent(_ item: Detail) -> some View {
        switch item {
        case .tasks:
            SharedTasksSheetView(store: store)
        case .goal:
            if store.goal != nil {
                GoalActionSheet(store: store)
            } else {
                GoalActionSheet(store: store, observationsOnly: true)
            }
        case .subagents:
            ChatSubagentDirectorySheet(subagentModel: subagentModel)
        }
    }
}

/// 远程子智能体只读目录：沿用 SessionInfo 子代理行的字号、行高、材质与无障碍规格；
/// 纯 HStack 非 Button，不提供打开子会话、打断、续话或发送操作。
struct ChatSubagentDirectorySheet: View {
    @ObservedObject var subagentModel: ChatSubagentDirectoryModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    directoryContent
                }
                .padding(.horizontal, HMSheetMetrics.pageHorizontalPadding)
                .padding(.top, HMSheetMetrics.pageTopPadding)
                .padding(.bottom, HMSheetMetrics.pageBottomPadding)
                .frame(maxWidth: HMSheetMetrics.maxWidth)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("子智能体")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HMSheetCloseButton(accessibilityLabel: "关闭子智能体") { dismiss() }
                }
            }
        }
        .hmSolidSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private var directoryContent: some View {
        switch subagentModel.state {
        case .loading:
            statusCard("正在读取子智能体…")
        case .unavailable:
            statusCard("子智能体目录不可用")
        case .loaded:
            if subagentModel.entries.isEmpty {
                statusCard("暂无子智能体")
            } else {
                ForEach(subagentModel.entries) { entry in
                    subagentRow(entry)
                }
            }
        }
    }

    private func statusCard(_ text: String) -> some View {
        return VStack(spacing: 12) {
            HMIconTile(systemName: "person.2", tint: HMColor.textSecondary, size: 58, iconSize: 24)
            Text(text)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .hmCard(radius: 22, fill: HMColor.surface, shadow: false)
    }

    private func subagentRow(_ entry: AIHubSubagentEntry) -> some View {
        return HStack(alignment: .center, spacing: HMSettingsTokens.glyphSpacing) {
            HMSettingGlyph(systemName: "person.2")
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(.system(size: 16.5, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(entry.subtitle)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, HMSheetMetrics.rowHorizontalPadding)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .background(HMSheetRowFill(), in: RoundedRectangle(cornerRadius: HMSheetMetrics.rowCornerRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.title)
        .accessibilityValue(entry.subtitle)
    }
}
