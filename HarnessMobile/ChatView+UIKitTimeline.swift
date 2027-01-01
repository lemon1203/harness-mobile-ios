// ChatView 的 UIKit 时间线接入层（build 136 Wave2）：全部已加载可见行进 HMChatTimelineRepresentable，legacy 可经开关回退。
import SwiftUI
import UIKit
import Combine

/// 时间线容器开关：默认走 UIKit UICollectionView 列表；启动参数 `-legacyTimeline` 或显式 UserDefaults false 回退旧 SwiftUI 路径。
enum HMChatTimelineFeature {
    static let defaultsKey = "harness-mobile.feature.uikit-timeline.v1"

    static var useUIKitList: Bool {
        if ProcessInfo.processInfo.arguments.contains("-legacyTimeline") { return false }
        if UserDefaults.standard.object(forKey: defaultsKey) != nil {
            return UserDefaults.standard.bool(forKey: defaultsKey)
        }
        return true
    }
}

// MARK: - 计划缓存 key / plan / 行 token（均 Equatable，便于稳定 diff）

struct HMChatTimelinePlanKey: Equatable {
    var sessionKey: String
    var messagesRevision: Int
    var processActivityRevision: Int
    var count: Int
    var firstID: UUID?
    var lastID: UUID?
    var isSending: Bool
    var turnStartedAt: Date?
    var hasMoreHistory: Bool
    var olderHistoryError: String?
    var isReady: Bool
    var showsLiveActivityBlock: Bool
    var hasLiveActivityGroup: Bool
    var hasLastMessageActivityGroup: Bool
    var showsWorkProcess: Bool
    var policy: OfficialPresentationPolicy
    var officialTurnChoices: [String: Bool]
    var copiedMessageID: UUID?
    var runningStatusHoldStart: Date?
    var dayStart: Date
    var pullArmed: Bool
    var liveFlow: OfficialTurnFlow?
    var hasPendingApproval: Bool
}

struct HMChatUIKitRowToken: Equatable {
    var message: ChatMessage
    var context: HMChatOfficialMessageContext?
    var turnChoice: Bool?
    var isStreaming: Bool
    var copied: Bool
    var isLastMessage: Bool
    var hasLiveActivityGroup: Bool
    var waitingApproval: Bool
    var dayStart: Date
    var isSending: Bool
    var hasTurnStarted: Bool
    /// G1（task-5 联动）：仅 `context == nil` 行计算的富行/历史活动组；覆盖「加载更早步骤」/步骤详情后 message/context 不变但 activity 变化的场景。
    var nonOfficialActivity: ConversationActivityGroup?
}

struct HMChatUIKitBarToken: Equatable {
    var error: String?
    var hasMore: Bool
    var isReady: Bool
    var pullArmed: Bool
}

struct HMChatUIKitRunningToken: Equatable {
    var active: Bool
    var startedAt: Date?
    var showsDivider: Bool
}

struct HMChatUIKitEmptyToken: Equatable {
    var isReady: Bool
    var isSending: Bool
}

@MainActor
struct HMChatTimelinePlan<Store: ConversationStoreProtocol> {
    var snapshot: ChatTimelineRenderSnapshot<Store>
    var rowIndex: HMChatRowIndex
    var items: [HMChatListItem]
    var topGaps: [HMChatListItem: CGFloat]
    var diffKeys: [HMChatListItem: HMChatRowDiffToken]
    var reloadItems: Set<HMChatListItem>
    var pinsToBottom: Bool
    var runningStatus: HMChatOfficialRunningStatusState?
    var runningShowsDivider: Bool
    var firstVisibleMessageID: UUID?
    var lastVisibleMessageID: UUID?
    var precomputedRows: [UUID: HMChatPrecomputedRowData]
}

/// 无 @Published 的计划缓存：key 不变（如键盘每帧、纯 inset 变化）直接复用 plan，避免 O(n) context/visible 重建。
@MainActor
final class HMChatTimelinePlanCache<Store: ConversationStoreProtocol> {
    private var cachedKey: HMChatTimelinePlanKey?
    private var cachedPlan: HMChatTimelinePlan<Store>?
    private var lastImageIDsByMessage: [UUID: [String]] = [:]

    func plan(store: Store,
              settings: AppSettings,
              snapshotCache: ChatTimelineSnapshotCache,
              disclosure: HMChatRowDisclosureStore,
              sessionKey: String,
              officialTurnChoices: [String: Bool],
              turnChoicesBinding: Binding<[String: Bool]>,
              copiedMessageID: UUID?,
              runningStatusHoldStart: Date?,
              dayStart: Date,
              pullArmed: Bool) -> HMChatTimelinePlan<Store> {
        let backend = store.activityDisplayBackend
        let last = store.messages.last
        let key = HMChatTimelinePlanKey(
            sessionKey: sessionKey,
            messagesRevision: store.messagesRevision,
            processActivityRevision: store.processActivityRevision,
            count: store.messages.count,
            firstID: store.messages.first?.id,
            lastID: last?.id,
            isSending: store.isSending,
            turnStartedAt: store.turnStartedAt,
            hasMoreHistory: store.hasMoreHistory,
            olderHistoryError: store.olderHistoryError,
            isReady: store.isReady,
            showsLiveActivityBlock: store.showsLiveActivityBlock,
            hasLiveActivityGroup: store.liveActivityGroup != nil,
            hasLastMessageActivityGroup: last.flatMap { store.activityGroup(for: $0) } != nil,
            showsWorkProcess: settings.showsWorkProcess(for: backend),
            policy: settings.presentationPolicy(for: backend),
            officialTurnChoices: officialTurnChoices,
            copiedMessageID: copiedMessageID,
            runningStatusHoldStart: runningStatusHoldStart,
            dayStart: dayStart,
            pullArmed: pullArmed,
            liveFlow: store.officialLiveTurnFlow,
            hasPendingApproval: store.pendingApproval != nil
        )
        if cachedKey == key, let cachedPlan { return cachedPlan }

        let snapshot = snapshotCache.snapshot(store: store, sessionKey: sessionKey)
        let rowIndex = HMChatRowIndex(snapshot: snapshot)
        let builder = HMChatRowContextBuilder(store: store,
                                              snapshot: snapshot,
                                              rowIndex: rowIndex,
                                              settings: settings,
                                              sessionKey: sessionKey,
                                              officialTurnChoices: turnChoicesBinding)
        let messages = snapshot.messages
        let allContexts = builder.contexts(for: messages)
        let visibleIndices = ChatOfficialVisibility.visibleRowIndices(
            contextsVisible: allContexts.map { $0.map { $0.hasVisibleContent } }
        )
        let visibleMessages = visibleIndices.map { messages[$0] }
        let firstVisibleID = visibleMessages.first?.id
        let lastVisibleID = visibleMessages.last?.id
        let running = builder.runningStatus(in: allContexts)
        let lastVisibleContext: HMChatOfficialMessageContext? = visibleIndices.last.map { allContexts[$0] } ?? nil
        let runningShowsDivider: Bool = {
            guard let lastMessage = visibleMessages.last else { return false }
            if lastMessage.role != .user { return true }
            if let ctx = lastVisibleContext, ctx.isUserAnchor {
                return ctx.showPrefix || ctx.showHeader
            }
            return false
        }()

        // 时间顺序（视觉顶→底，含 chrome，不含 bottomAnchor）：仅用于计算 topGaps，
        // 保证每个 item 的 topGap 与其上方相邻项的间距语义同旧版完全一致。
        var chronologicalItems: [HMChatListItem] = []
        let hasHistoryError = !(store.olderHistoryError ?? "").isEmpty
        let showBar = !snapshot.messages.isEmpty && store.isReady
            && (store.isLoadingOlderHistory || hasHistoryError || store.hasMoreHistory
                || (store.usesExplicitOlderHistoryLoading && !store.hasMoreHistory))
        if showBar { chronologicalItems.append(.historyBar) }
        if snapshot.messages.isEmpty && !store.isSending { chronologicalItems.append(.emptyState) }
        for message in visibleMessages { chronologicalItems.append(.message(message.id)) }
        let showLiveActivity = store.showsLiveActivityBlock
            && store.turnStartedAt != nil
            && last?.role != .assistant
            && last.flatMap({ store.activityGroup(for: $0) }) == nil
            && store.liveActivityGroup != nil
        if showLiveActivity { chronologicalItems.append(.liveActivity) }
        let showRunningStatus = running != nil || runningStatusHoldStart != nil
        if showRunningStatus { chronologicalItems.append(.runningStatus) }

        // build 140 flipped UITableView：items 为显示顺序（视觉底→顶），index 0 在视觉最底。
        // 更早历史在末尾 append；running/liveActivity 在最底（消息之下），emptyState 在 historyBar 之下、
        // 消息之上（仅无消息时出现），historyBar 在视觉最顶；不再产生 .bottomAnchor。
        var items: [HMChatListItem] = []
        if showRunningStatus { items.append(.runningStatus) }
        if showLiveActivity { items.append(.liveActivity) }
        items.append(contentsOf: visibleMessages.reversed().map { HMChatListItem.message($0.id) })
        if snapshot.messages.isEmpty && !store.isSending { items.append(.emptyState) }
        if showBar { items.append(.historyBar) }

        // 行 diff token 与 chrome token（均独立 Equatable struct 包装进类型擦除 HMChatRowDiffToken）。
        var diffKeys: [HMChatListItem: HMChatRowDiffToken] = [:]
        var precomputedRows: [UUID: HMChatPrecomputedRowData] = [:]
        precomputedRows.reserveCapacity(visibleMessages.count)
        var messageByID: [UUID: ChatMessage] = [:]
        messageByID.reserveCapacity(visibleMessages.count)
        for message in visibleMessages { messageByID[message.id] = message }

        for originalIndex in visibleIndices {
            let message = messages[originalIndex]
            let context = allContexts[originalIndex]
            // build 140：context != nil 官方行 richRow 交由行视图 lazy store.conversationRow(for:)，
            // 避免 plan 重建时对全部可见官方行做远程 O(N) 映射；richRow 仅 context == nil 预计算（供 G1 复用）。
            let richRow: ConversationRow? = context == nil ? store.conversationRow(for: message) : nil
            let officialExists: Bool = {
                guard context == nil else { return false }
                if let turn = message.turn, snapshot.flow(forTurn: turn, store: store) != nil {
                    return true
                }
                return message.role == .user && snapshot.liveFlow(store: store) != nil
            }()
            precomputedRows[message.id] = HMChatPrecomputedRowData(
                context: context,
                officialExists: officialExists,
                richRow: richRow
            )
            let turnChoice: Bool?
            if let turn = context?.turn {
                turnChoice = officialTurnChoices["\(sessionKey)|\(turn)"]
            } else {
                turnChoice = nil
            }
            let isStreaming = store.isSending && message.role == .assistant
                && message.id == snapshot.lastAssistantID && snapshot.lastMessageID == message.id
            // G1：仅 context == nil 的非官方行读取 legacy activity（官方行短路传 nil，不引入全局 revision，避免流式活动全量 reconfigure）。
            let nonOfficialActivity: ConversationActivityGroup? = context == nil
                ? (richRow?.messageActivity ?? store.activityGroup(for: message))
                : nil
            let token = HMChatUIKitRowToken(
                message: message,
                context: context,
                turnChoice: turnChoice,
                isStreaming: isStreaming,
                copied: copiedMessageID == message.id,
                isLastMessage: message.id == snapshot.lastMessageID,
                hasLiveActivityGroup: store.liveActivityGroup != nil,
                waitingApproval: store.pendingApproval != nil,
                dayStart: dayStart,
                isSending: store.isSending,
                hasTurnStarted: store.turnStartedAt != nil,
                nonOfficialActivity: nonOfficialActivity
            )
            diffKeys[.message(message.id)] = HMChatRowDiffToken(token)
        }
        if showBar {
            // `isLoadingOlderHistory` 故意不入 token / plan key：加载栏自己 @ObservedObject store
            // 实时更新；预取开始时它通常还在屏外，若因此重建整份 plan / reconfigure 顶部栏，
            // 会在“取前面消息”的瞬间卡一下（build 137 真机回传）。
            diffKeys[.historyBar] = HMChatRowDiffToken(
                HMChatUIKitBarToken(error: store.olderHistoryError,
                                    hasMore: store.hasMoreHistory,
                                    isReady: store.isReady,
                                    pullArmed: pullArmed)
            )
        }
        if showRunningStatus {
            let active = running != nil
            diffKeys[.runningStatus] = HMChatRowDiffToken(
                HMChatUIKitRunningToken(active: active,
                                        startedAt: active ? running?.startedAt : runningStatusHoldStart,
                                        showsDivider: runningShowsDivider)
            )
        }
        if snapshot.messages.isEmpty && !store.isSending {
            diffKeys[.emptyState] = HMChatRowDiffToken(
                HMChatUIKitEmptyToken(isReady: store.isReady, isSending: store.isSending)
            )
        }

        // topGaps：topGapForItem 按时间顺序（chronologicalItems，chrome role=.chrome，首/末可见 message id）
        // 计算，结果按 item 存入字典后随 item 携带到显示顺序数组，重排不改变任何 item 的 topGap 值。
        let gapItems: [HMChatScrollPolicy.GapItem] = chronologicalItems.map { item in
            switch item {
            case .message(let id):
                let role: HMChatScrollPolicy.ItemRole = messageByID[id]?.role == .user ? .user : .assistant
                return HMChatScrollPolicy.GapItem(id: id.uuidString, role: role)
            case .historyBar, .emptyState, .liveActivity, .runningStatus, .bottomAnchor:
                return HMChatScrollPolicy.GapItem(id: item.swiftIdentity, role: .chrome)
            }
        }
        var topGaps: [HMChatListItem: CGFloat] = [:]
        if !chronologicalItems.isEmpty {
            let firstStr = firstVisibleID?.uuidString
            let lastStr = lastVisibleID?.uuidString
            for index in chronologicalItems.indices {
                topGaps[chronologicalItems[index]] = HMChatScrollPolicy.topGapForItem(
                    at: index, in: gapItems, firstUserID: firstStr, lastUserID: lastStr
                )
            }
        }

        // 图片 id 集合变化 → reload（hosted 图片残影防护）；新增行本身全新配置无需 reload。
        var reloadItems: Set<HMChatListItem> = []
        var currentImageIDs: [UUID: [String]] = [:]
        for message in messages {
            let ids = message.images.map(\.id)
            currentImageIDs[message.id] = ids
            if let previousIDs = lastImageIDsByMessage[message.id], previousIDs != ids {
                reloadItems.insert(.message(message.id))
            }
        }
        lastImageIDsByMessage = currentImageIDs

        // 有界维护外置 revealBox 缓存：只保留最近 80 条消息与当前最后助手行的揭示盒。
        var keepIDs = Set(messages.suffix(80).map { $0.id.uuidString })
        if let lastAssistantID = snapshot.lastAssistantID {
            keepIDs.insert(lastAssistantID.uuidString)
        }
        disclosure.pruneRevealBoxes(keeping: keepIDs)

        let plan = HMChatTimelinePlan<Store>(
            snapshot: snapshot,
            rowIndex: rowIndex,
            items: items,
            topGaps: topGaps,
            diffKeys: diffKeys,
            reloadItems: reloadItems,
            pinsToBottom: !visibleMessages.isEmpty,
            runningStatus: running,
            runningShowsDivider: runningShowsDivider,
            firstVisibleMessageID: firstVisibleID,
            lastVisibleMessageID: lastVisibleID,
            precomputedRows: precomputedRows
        )
        cachedKey = key
        cachedPlan = plan
        return plan
    }
}

// MARK: - ChatView 新路径组装

extension ChatView {

    internal var uikitPlan: HMChatTimelinePlan<Store> {
        uikitPlanCache.plan(store: store,
                            settings: settings,
                            snapshotCache: snapshotCache,
                            disclosure: uikitTimelineDisclosure,
                            sessionKey: sessionKey,
                            officialTurnChoices: officialTurnChoices,
                            turnChoicesBinding: $officialTurnChoices,
                            copiedMessageID: copiedMessageID,
                            runningStatusHoldStart: runningStatusHoldStart,
                            dayStart: dayClock.dayStart,
                            pullArmed: uikitPullArmed)
    }

    internal var uikitMessagesArea: some View {
        let plan = uikitPlan
        let runningActive = plan.runningStatus != nil
        // build 137：UIViewControllerRepresentable 默认会按 safeAreaInset 收缩到 composer 上方，
        // 导致列表内容画不到输入栏下面（底部渐进模糊只剩黑底）。显式忽略容器底部安全区，
        // 让列表与旧 SwiftUI ScrollView 一样全高铺到屏幕底；底部遮挡由 uikitBottomObstruction（统一命名空间几何）计算。
        let listView = HMChatTimelineRepresentable(store: store,
                                                   configuration: makeUIKitListConfiguration(plan: plan),
                                                   callbacks: makeUIKitListCallbacks(),
                                                   headerReveal: headerReveal,
                                                   commandRequest: uikitCommandRequest)
            .ignoresSafeArea(.container, edges: .bottom)
        return uikitTimelineKeyboardEvents(
            uikitTimelineStateEvents(uikitTimelineBaseEvents(listView))
        )
        .overlay(alignment: .bottomTrailing) {
            if !followBottom && (!plan.snapshot.messages.isEmpty || store.isSending || store.turnStartedAt != nil) {
                uikitBackToBottomButton
                    .padding(.trailing, 14)
                    .padding(.bottom, uikitBottomObstruction + 12)
                    .opacity(isTimelineScrolling ? 0 : 1)
                    .allowsHitTesting(!isTimelineScrolling)
                    .accessibilityHidden(isTimelineScrolling)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isTimelineScrolling)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottomTrailing)))
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .global).maxY
        } action: { newBottom in
            timelineBottom = newBottom
        }
        .onChange(of: runningActive, initial: true) { _, active in
            syncRunningStatusHold(active: active, startedAt: plan.runningStatus?.startedAt, snapshot: plan.snapshot)
        }
        .task(id: jumpMessageID?.wrappedValue) {
            await handleUIKitJumpTask()
        }
    }

    private func makeUIKitListConfiguration(plan: HMChatTimelinePlan<Store>) -> HMChatListConfiguration {
        HMChatListConfiguration(
            sessionKey: sessionKey,
            items: plan.items,
            contentBuilder: { [self] item in self.uikitItemContent(item, plan: plan) },
            itemDiffKeys: plan.diffKeys,
            reloadItems: plan.reloadItems,
            topGaps: plan.topGaps,
            pinsToBottom: plan.pinsToBottom,
            topContentInset: topContentInset,
            topPaddingConstant: 12,
            bottomObstruction: uikitBottomObstruction,
            hasMoreHistory: store.hasMoreHistory,
            canLoadOlderHistory: store.hasMoreHistory && !store.isLoadingOlderHistory
                && (store.olderHistoryError?.isEmpty ?? true) && store.pendingBusySends.isEmpty
                && !store.busySendInFlight,
            reduceMotion: reduceMotion,
            decorateContent: { [self] content in
                AnyView(content
                    .environmentObject(self.settings)
                    .environment(\.hmDayStart, self.dayClock.dayStart))
            }
        )
    }

    private func makeUIKitListCallbacks() -> HMChatListCallbacks {
        HMChatListCallbacks(
            loadOlderHistory: { [self] in await self.store.loadOlderHistory() },
            manualLoadOlder: { [self] in
                Task { @MainActor [self] in _ = await self.store.loadOlderHistory() }
            },
            onFollowBottomChange: { [self] value in self.followBottom = value },
            onScrollingChange: { [self] value in self.isTimelineScrolling = value },
            onJumpCompleted: { [self] id, atBottom in
                if self.jumpMessageID?.wrappedValue == id {
                    self.jumpMessageID?.wrappedValue = nil
                }
                if atBottom { self.followBottom = true }
            },
            onPullArmedChange: { [self] armed in self.uikitPullArmed = armed }
        )
    }

    internal func uikitItemContent(_ item: HMChatListItem, plan: HMChatTimelinePlan<Store>) -> AnyView {
        switch item {
        case .message(let id):
            guard let index = plan.snapshot.indexByID[id], plan.snapshot.messages.indices.contains(index) else {
                return AnyView(EmptyView())
            }
            let message = plan.snapshot.messages[index]
            let row = ChatTimelineRowContentView(
                store: store,
                disclosure: uikitTimelineDisclosure,
                message: message,
                snapshot: plan.snapshot,
                rowIndex: plan.rowIndex,
                sessionKey: sessionKey,
                actions: HMChatRowActions(
                    copiedMessageID: copiedMessageID,
                    copyMessageText: { [self] msg in self.copyMessageText(msg) },
                    openSessionImage: { [self] attachment in self.openSessionImage(attachment) }
                ),
                officialTurnChoices: $officialTurnChoices,
                isFirstVisible: id == plan.firstVisibleMessageID,
                isLastVisible: id == plan.lastVisibleMessageID,
                appliesLegacyTurnGap: false,
                dayStart: dayClock.dayStart,
                precomputedRowData: plan.precomputedRows[id]
            )
            return uikitColumn(row)
        case .historyBar:
            let bar = ChatRemoteOlderHistoryBar(store: store,
                                                pullArmed: uikitPullArmed,
                                                showsManualLoad: store.usesExplicitOlderHistoryLoading,
                                                onLoad: { [self] in self.sendUIKitCommand(.retryLoadOlder) })
            return uikitColumn(bar)
        case .emptyState:
            return uikitColumn(HMUIKitEmptyStateHost(store: store) { [self] in AnyView(self.emptyState) })
        case .liveActivity:
            let activity = ActivityBlock(store: store, backend: store.activityDisplayBackend).id("activity-live")
            return uikitColumn(activity)
        case .runningStatus:
            let active = plan.runningStatus != nil
            let status = OfficialRunningStatusView(startedAt: active ? plan.runningStatus?.startedAt : runningStatusHoldStart,
                                                   showsDivider: plan.runningShowsDivider)
                .offset(y: -4)
                .opacity(active ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: active)
                .allowsHitTesting(active)
                .accessibilityHidden(!active)
                .id("hm-official-running-status")
            return uikitColumn(status)
        case .bottomAnchor:
            return AnyView(Color.clear.frame(height: 1).accessibilityHidden(true))
        }
    }

    /// 旧 timelineRowsFrame 的水平 gutter(16) + readableWidth(760) 居中；emptyState 自带内部 padding 保留。
    private func uikitColumn<Content: View>(_ content: Content) -> AnyView {
        AnyView(content
            .padding(.horizontal, HMChatMetrics.contentGutter)
            .frame(maxWidth: HMChatMetrics.readableWidth, alignment: .leading)
            .frame(maxWidth: .infinity))
    }

    // MARK: - 回底按钮（视觉与旧 backToBottomButton 一致，不依赖 ScrollViewProxy）

    private var uikitBackToBottomButton: some View {
        Button {
            HMHaptics.tap()
            followBottom = true
            sendUIKitCommand(.scrollToBottom(animated: !reduceMotion))
        } label: {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(Circle().strokeBorder(HMColor.hairline, lineWidth: 0.6))
                .shadow(color: HMColor.shadow, radius: 6, x: 0, y: 2)
                .frame(width: 44, height: 44)
                .overlay {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                }
                .modifier(HMUIKitBackToBottomBreathing(active: store.isSending && !reduceMotion))
                .contentShape(Circle())
        }
        .buttonStyle(HMScaleButtonStyle())
        .accessibilityLabel(store.isSending ? "正在生成，回到底部并跟随最新输出" : "回到底部")
    }

    // MARK: - 事件链（仅新路径挂载；legacy 分支继续走 TimelineEvents/HistoryJump 原 modifiers）

    private func uikitTimelineBaseEvents<Base: View>(_ base: Base) -> some View {
        base
            .onAppear {
                screenshotCoordinator.refresh()
                let key = draftKey
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
                    guard store.consumeDraftFocus(for: key) else { return }
                    if !store.draftText(for: key).isEmpty || !store.draftImages(for: key).isEmpty {
                        composerFocused = true
                    }
                }
                Task {
                    await store.refreshAgentPresets()
                    await store.refreshSlashCommands()
                }
            }
            .onDisappear {
                isTimelineScrolling = false
                if composerFocused || !draft.isEmpty || !pendingImages.isEmpty || !pendingFiles.isEmpty {
                    store.noteDraftFocus(for: draftKey)
                }
            }
            .onChange(of: store.currentSessionID) { _, _ in
                clearRunningStatusHold()
                isTimelineScrolling = false
                followBottom = true
                if jumpMessageID?.wrappedValue != nil {
                    jumpMessageID?.wrappedValue = nil
                }
                uikitTimelineDisclosure.reset()
                uikitPullArmed = false
                uikitCommandRequest = nil
                Task { await store.refreshSlashCommands() }
            }
            .onChange(of: store.selectedPreset) { _ in
                Task { await store.refreshSlashCommands() }
            }
            .onChange(of: draft) { newValue in
                if newValue.isEmpty { busyModeOverride = nil }
                if newValue == "/", store.slashCommands.isEmpty {
                    Task { await store.refreshSlashCommands() }
                }
            }
    }

    private func uikitTimelineStateEvents<Base: View>(_ base: Base) -> some View {
        base
            .onChange(of: scrollRequest) { _, _ in
                if followBottom { sendUIKitCommand(.scrollToBottom(animated: false)) }
            }
            .onChange(of: store.messages.last?.id) { _, _ in
                if store.messages.last?.role == .user {
                    followBottom = true
                    sendUIKitCommand(.scrollToBottom(animated: false))
                }
            }
            .onChange(of: store.isSending) { _, sending in
                if sending, followBottom { sendUIKitCommand(.scrollToBottom(animated: false)) }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    isKeyboardVisible = false
                    isTimelineScrolling = false
                } else if phase == .active, followBottom {
                    screenshotCoordinator.refresh()
                    sendUIKitCommand(.scrollToBottom(animated: false))
                } else if phase == .active {
                    screenshotCoordinator.refresh()
                }
            }
            // 底部列高/顶边变化（统计条增减、composer 多行 morph 停稳等）后的 48ms 防抖补滚：
            // 只跟随且键盘不在显隐窗口时补一次无动画贴底，上滑读历史不介入，也不与键盘跟随抢 offset。
            .onChange(of: uikitBottomObstruction) { oldGap, newGap in
                guard canRescrollUIKitForBottomObstruction, abs(newGap - oldGap) > 0.5 else { return }
                bottomColumnRescrollToken &+= 1
                let token = bottomColumnRescrollToken
                Task { @MainActor in
                    do { try await Task.sleep(for: .milliseconds(48)) } catch { return }
                    guard !Task.isCancelled, token == bottomColumnRescrollToken,
                          canRescrollUIKitForBottomObstruction else { return }
                    sendUIKitCommand(.scrollToBottom(animated: false))
                }
            }
    }

    /// UIKit 列高补滚条件：跟随且非跳转/非键盘窗口，且用户不在拖动/惯性滚动中（滚动中不发 scrollToBottom，
    /// 避免经 executeExternalCommand force flush 惯性中暂挂的前插配置）。
    private var canRescrollUIKitForBottomObstruction: Bool {
        followBottom && !isJumpScrolling && !isKeyboardVisible && !isTimelineScrolling
            && Date().timeIntervalSince(keyboardLastChangedAt) > 0.6
    }

    private func uikitTimelineKeyboardEvents<Base: View>(_ base: Base) -> some View {
        base
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
                applyUIKitKeyboardVisibility(true, note: note)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { note in
                applyUIKitKeyboardVisibility(true, note: note)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { note in
                applyUIKitKeyboardVisibility(false, note: note)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { note in
                applyUIKitKeyboardVisibility(false, note: note)
            }
    }

    private func applyUIKitKeyboardVisibility(_ visible: Bool, note: Notification) {
        let animation = reduceMotion ? nil : HMKeyboardAnimation.animation(from: note)
        withTransaction(Transaction(animation: animation)) {
            if isKeyboardVisible != visible { keyboardLastChangedAt = Date() }
            isKeyboardVisible = visible
        }
    }

    // MARK: - 命令与轮次跳转

    internal func sendUIKitCommand(_ command: HMChatListCommand) {
        uikitCommandSerial &+= 1
        uikitCommandRequest = HMChatListCommandRequest(serial: uikitCommandSerial, command: command)
    }

    @MainActor
    internal func handleUIKitJumpTask() async {
        guard let target = jumpMessageID?.wrappedValue, !Task.isCancelled else { return }
        let sessionAtStart = sessionKey
        var chosen: UUID?
        for _ in 0..<20 {
            if Task.isCancelled { return }
            guard sessionKey == sessionAtStart, jumpMessageID?.wrappedValue == target else { return }
            let snapshot = snapshotCache.snapshot(store: store, sessionKey: sessionKey)
            if snapshot.index(of: target) != nil {
                let anchor = resolvedUIKitTurnUserAnchor(for: target, in: snapshot) ?? target
                let currentItems = uikitPlan.items
                if currentItems.contains(.message(anchor)) {
                    chosen = anchor
                    break
                }
                if currentItems.contains(.message(target)) {
                    chosen = target
                    break
                }
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
        guard let chosen else {
            // 目标经过 0.8s 仍不可见（被折叠隐藏/已不在当前数据）时清掉 binding，避免永久占用跳转状态。
            if !Task.isCancelled, jumpMessageID?.wrappedValue == target {
                jumpMessageID?.wrappedValue = nil
            }
            return
        }
        guard !Task.isCancelled, sessionKey == sessionAtStart,
              jumpMessageID?.wrappedValue == target else { return }
        if chosen != target {
            // 让 binding 与实际跳转目标一致（同轮 user anchor），onJumpCompleted 才能按 id 清空。
            if jumpMessageID?.wrappedValue == target {
                jumpMessageID?.wrappedValue = chosen
            }
            return
        }
        followBottom = false
        sendUIKitCommand(.jumpToMessage(chosen))
    }

    /// 与旧 resolvedTurnUserAnchor 同口径：优先同 turn 最前 user，其次 target 前最近 user，再退 target 本身。
    internal func resolvedUIKitTurnUserAnchor(for target: UUID,
                                              in snapshot: ChatTimelineRenderSnapshot<Store>) -> UUID? {
        guard let targetIndex = snapshot.index(of: target) else { return nil }
        let messages = snapshot.messages
        let targetMessage = messages[targetIndex]
        if targetMessage.role == .user { return target }
        if let turn = targetMessage.turn,
           let sameTurnUser = messages.first(where: { $0.turn == turn && $0.role == .user }) {
            return sameTurnUser.id
        }
        return messages[..<targetIndex].last(where: { $0.role == .user })?.id
    }
}

/// 空态/欢迎页宿主：hosted cell 不继承外层 `@ObservedObject store`；用本视图订阅 store，
/// 让异步返回的预设/工作区/模型/选中态变化能刷新空态（agent/types 等不需要每次改 plan key 重建列表）。
private struct HMUIKitEmptyStateHost<Store: ConversationStoreProtocol>: View {
    @ObservedObject var store: Store
    let content: () -> AnyView

    var body: some View { content() }
}

extension ConversationStore {
    /// 本机时间线 flow 缓存失效依据（历史快照/翻页重建推进）。
    var processActivityRevision: Int { historySnapshotVersion }
}

extension RemoteConversationStore {
    /// 远程时间线 flow 缓存失效依据（活动步骤/详情懒加载推进 activityRevision）。
    var processActivityRevision: Int { activityRevision }
}

/// 生成中整圆呼吸 glow/scale（与旧 HMBackToBottomBreathing 视觉参数一致；独立类型名避免与 legacy 冲突）。
private struct HMUIKitBackToBottomBreathing: ViewModifier {
    let active: Bool
    @State private var pulsing = false

    func body(content: Content) -> some View {
        return content
            .scaleEffect(active && pulsing ? 1.06 : 1)
            .shadow(color: HMColor.accent.opacity(active && pulsing ? 0.48 : 0.12),
                    radius: active && pulsing ? 14 : 4, x: 0, y: 0)
            .onAppear {
                guard active else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    pulsing = true
                }
            }
            .onChange(of: active) { _, now in
                if now {
                    withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                        pulsing = true
                    }
                } else {
                    pulsing = false
                }
            }
    }
}
