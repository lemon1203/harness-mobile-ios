import SwiftUI
import UIKit

// ChatView+NativeTimeline.swift — WP-8 原生固定高度时间线桥接层（新建文件；不改旧 141 路径）。
// - 轻量增量 plan（HMNativeLightPlanCache）：不走旧 HMChatTimelinePlan 的全表 richRow/diffKeys 预计算；
//   上下文与 item/topGap 与 141 同口径，richRow 交给行级增量适配器按需 lazy 映射。
// - 行级增量 + changedRowIDs + 预计算 layout 提交；reveal 协调器由宿主 VC 持有并同步。
// - 深历史跳转在宿主 VC 有界 pump（本文件提供 store 分页闭包与 user 锚点解析）。
// - lead 启用方式：ChatView 分支在 HMNativeTimelineFeature.isEnabled 时走 nativeMessagesArea。

enum HMNativeTimelineFeature {
    static let defaultsKey = "harness-mobile.feature.native-timeline.v1"

    static var isEnabled: Bool {
        let args = ProcessInfo.processInfo.arguments
        // build 142 起原生固定高度时间线为默认路径；旧 UIKit/legacy SwiftUI 路径仅作回退保留。
        if args.contains("-legacyTimeline")
            || args.contains("-legacyUIKitTimeline")
            || args.contains("-legacyNativeTimeline") { return false }
        if args.contains("-nativeTimeline") { return true }
        if UserDefaults.standard.object(forKey: defaultsKey) != nil {
            return UserDefaults.standard.bool(forKey: defaultsKey)
        }
        // 兼容此前显式关闭 UIKit 时间线的本机设置（uikit-timeline=false 仍走 legacy）。
        if UserDefaults.standard.object(forKey: HMChatTimelineFeature.defaultsKey) != nil,
           UserDefaults.standard.bool(forKey: HMChatTimelineFeature.defaultsKey) == false {
            return false
        }
        return true
    }
}

// MARK: - 轻量 plan（不含 richRow / diffKeys 全量映射）

struct HMNativeLightPlan<Store: ConversationStoreProtocol> {
    let key: HMChatTimelinePlanKey
    let snapshot: ChatTimelineRenderSnapshot<Store>
    let rowIndex: HMChatRowIndex
    let items: [HMChatListItem]
    let topGaps: [HMChatListItem: CGFloat]
    let precomputedRows: [UUID: HMChatPrecomputedRowData]
    let runningStatus: HMChatOfficialRunningStatusState?
    let runningShowsDivider: Bool
}

@MainActor
final class HMNativeLightPlanCache {
    static let shared = HMNativeLightPlanCache()
    private var entries: [String: Any] = [:]
    private var order: [String] = []

    func lightPlan<Store: ConversationStoreProtocol>(
        store: Store,
        settings: AppSettings,
        snapshotCache: ChatTimelineSnapshotCache,
        sessionKey: String,
        officialTurnChoices: [String: Bool],
        turnChoicesBinding: Binding<[String: Bool]>,
        copiedMessageID: UUID?,
        runningStatusHoldStart: Date?,
        dayStart: Date,
        pullArmed: Bool
    ) -> HMNativeLightPlan<Store> {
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
            hasPendingApproval: store.pendingApproval != nil)
        if let cached = entries[sessionKey] as? HMNativeLightPlan<Store>, cached.key == key {
            return cached
        }

        let snapshot = snapshotCache.snapshot(store: store, sessionKey: sessionKey)
        let rowIndex = HMChatRowIndex(snapshot: snapshot)
        let builder = HMChatRowContextBuilder(
            store: store, snapshot: snapshot, rowIndex: rowIndex, settings: settings,
            sessionKey: sessionKey, officialTurnChoices: turnChoicesBinding)
        let messages = snapshot.messages
        let allContexts = builder.contexts(for: messages)
        let visibleIndices = ChatOfficialVisibility.visibleRowIndices(
            contextsVisible: allContexts.map { $0.map { $0.hasVisibleContent } })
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

        var items: [HMChatListItem] = []
        if showRunningStatus { items.append(.runningStatus) }
        if showLiveActivity { items.append(.liveActivity) }
        items.append(contentsOf: visibleMessages.reversed().map { HMChatListItem.message($0.id) })
        if snapshot.messages.isEmpty && !store.isSending { items.append(.emptyState) }
        if showBar { items.append(.historyBar) }

        var messageByID: [UUID: ChatMessage] = [:]
        messageByID.reserveCapacity(visibleMessages.count)
        for message in visibleMessages { messageByID[message.id] = message }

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
            for index in chronologicalItems.indices {
                topGaps[chronologicalItems[index]] = HMChatScrollPolicy.topGapForItem(
                    at: index, in: gapItems,
                    firstUserID: firstVisibleID?.uuidString, lastUserID: lastVisibleID?.uuidString)
            }
        }

        // richRow 恒 nil（交给行级增量适配器在 token 未命中时才 lazy 映射，绝不全表 eager 映射）。
        var precomputedRows: [UUID: HMChatPrecomputedRowData] = [:]
        precomputedRows.reserveCapacity(visibleIndices.count)
        for originalIndex in visibleIndices {
            let message = messages[originalIndex]
            let context = allContexts[originalIndex]
            let officialExists: Bool = {
                guard context == nil else { return false }
                if let turn = message.turn, snapshot.flow(forTurn: turn, store: store) != nil { return true }
                return message.role == .user && snapshot.liveFlow(store: store) != nil
            }()
            precomputedRows[message.id] = HMChatPrecomputedRowData(
                context: context, officialExists: officialExists, richRow: nil)
        }

        let result = HMNativeLightPlan<Store>(
            key: key, snapshot: snapshot, rowIndex: rowIndex, items: items,
            topGaps: topGaps, precomputedRows: precomputedRows,
            runningStatus: running, runningShowsDivider: runningShowsDivider)
        entries[sessionKey] = result
        order.removeAll { $0 == sessionKey }
        order.append(sessionKey)
        while order.count > 4 {
            let evict = order.removeFirst()
            entries.removeValue(forKey: evict)
        }
        return result
    }
}

// MARK: - 薄泛型 Representable

@MainActor
struct HMNativeTimelineRepresentable<Store: ConversationStoreProtocol>: UIViewControllerRepresentable {
    let store: Store
    let lightPlan: HMNativeLightPlan<Store>
    let settings: AppSettings
    let disclosure: HMChatRowDisclosureStore
    let sessionKey: String
    let officialTurnChoices: [String: Bool]
    let officialTurnChoicesBinding: Binding<[String: Bool]>
    let copiedMessageID: UUID?
    let dayStart: Date
    let pullArmed: Bool
    let runningStatusHoldStart: Date?
    let topContentInset: CGFloat
    let bottomObstruction: CGFloat
    let reduceMotion: Bool
    let linkOpenMode: LinkOpenMode
    let typewriterRate: Double
    let effectiveReduceMotion: Bool
    let commandRequest: HMChatListCommandRequest?
    let headerReveal: HMChatHeaderReveal?
    let emptyStateContent: AnyView
    let onCopyMessageText: (ChatMessage) -> Void
    let onOpenSessionImage: (ChatImageAttachment) -> Void
    let jumpBinding: Binding<UUID?>?
    let onFollowBottomChange: (Bool) -> Void
    let onScrollingChange: (Bool) -> Void
    let onJumpCompleted: (UUID, Bool) -> Void
    let onJumpBegan: () -> Void
    let onJumpAborted: (UUID) -> Void
    let onPullArmedChange: (Bool) -> Void

    typealias UIViewControllerType = HMNativeTimelineHostViewController

    func makeUIViewController(context: Context) -> HMNativeTimelineHostViewController {
        let vc = HMNativeTimelineHostViewController(nibName: nil, bundle: nil)
        vc.loadViewIfNeeded()
        vc.applyInput(makeInput())
        return vc
    }

    func updateUIViewController(_ uiViewController: HMNativeTimelineHostViewController, context: Context) {
        uiViewController.applyInput(makeInput())
    }

    static func dismantleUIViewController(_ uiViewController: HMNativeTimelineHostViewController,
                                          coordinator: ()) {
        uiViewController.tearDown()
    }

    static func resolveUserAnchor(for target: UUID,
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

    private func makeInput() -> HMNativeTimelineHostInput {
        let plan = lightPlan
        let currentStore = store
        let currentSettings = settings
        let currentDisclosure = disclosure
        let currentSessionKey = sessionKey
        let currentDayStart = dayStart
        let choicesBinding = officialTurnChoicesBinding
        let currentChoices = officialTurnChoices
        let currentJumpBinding = jumpBinding

        let turnBinding = Binding<[String: Bool]>(
            get: { currentChoices },
            set: { newValue in choicesBinding.wrappedValue = newValue })
        let builder = HMChatRowContextBuilder(
            store: currentStore, snapshot: plan.snapshot, rowIndex: plan.rowIndex,
            settings: currentSettings, sessionKey: currentSessionKey, officialTurnChoices: turnBinding)
        let adapter = HMNativeStoreRowAdapter(
            store: currentStore, settings: currentSettings, builder: builder,
            sessionKey: currentSessionKey, dayStart: currentDayStart)

        let makeBundle: (CGFloat, CGFloat, [String: Bool], [String: Bool], [String: Bool], [UUID: Bool],
                         [HMNativeRowID: HMNativeCachedRow], Bool) -> HMNativeTimelineBundleData = {
            width, availableHeight, flags, choices, activitySteps, settledMap, previousCache, forceReloadAll in
            let incremental = adapter.buildIncrementalBundle(
                items: plan.items, topGaps: plan.topGaps, precomputedRows: plan.precomputedRows,
                runningStatus: plan.runningStatus, runningShowsDivider: plan.runningShowsDivider,
                availableViewportHeight: availableHeight,
                disclosureFlags: flags, disclosureChoices: choices,
                activityStepExpanded: activitySteps, viewportWidth: width,
                officialTurnChoices: currentChoices, copiedMessageID: copiedMessageID,
                pullArmed: pullArmed, runningStatusHoldStart: runningStatusHoldStart,
                revealSettledByID: settledMap, previousCache: previousCache,
                forceReloadAll: forceReloadAll)
            return HMNativeTimelineBundleData(
                models: incremental.models, layouts: incremental.layouts,
                changedRowIDs: incremental.changedRowIDs, cache: incremental.cache)
        }

        let makeSingleRow: (UUID, Bool?, CGFloat) -> (model: HMNativeRowModel, layout: HMNativeRowLayout)? = {
            messageID, settledOverride, width in
            guard let index = plan.snapshot.index(of: messageID),
                  plan.snapshot.messages.indices.contains(index) else { return nil }
            let message = plan.snapshot.messages[index]
            let precomputed = plan.precomputedRows[messageID]
            let env = adapter.makeEnvironment(
                viewportWidth: width, officialTurnChoices: currentChoices,
                copiedMessageID: copiedMessageID, pullArmed: pullArmed)
            let disclosureSnap = HMNativeExpansionSnapshot(
                flags: currentDisclosure.flags, choices: currentDisclosure.choices,
                turnChoices: currentChoices)
            let topGap = plan.topGaps[.message(messageID)] ?? 0
            let model = adapter.messageModel(
                for: message, context: precomputed?.context,
                precomputed: precomputed, topGap: topGap, env: env,
                disclosure: disclosureSnap, revealSettled: settledOverride)
            let layout = HMNativeRowHeightCalculator.layout(
                model: model, viewportWidth: width, fontScale: env.fontScale)
            return (model, layout)
        }

        let emptyContent = AnyView(emptyStateContent
            .environmentObject(currentSettings)
            .environment(\.hmDayStart, currentDayStart))
        let makeEmptyStateViewController: () -> UIViewController = {
            let hosting = UIHostingController(rootView: emptyContent)
            hosting.view.backgroundColor = .clear
            return hosting
        }

        var imageOwnerMessage: [String: ChatMessage] = [:]
        var attachmentByImageID: [String: ChatImageAttachment] = [:]
        for message in currentStore.messages where !message.images.isEmpty {
            for attachment in message.images {
                attachmentByImageID[attachment.id] = attachment
                imageOwnerMessage[attachment.id] = message
            }
        }

        let preloadedImage: (String) -> UIImage? = { imageID in
            guard let message = imageOwnerMessage[imageID] else { return nil }
            if let rich = currentStore.conversationRow(for: message), case .message(let m) = rich,
               let match = m.images.first(where: { $0.id == imageID }) {
                return match.uiImage
            }
            return nil
        }
        let imageData: (String) -> Data? = { attachmentByImageID[$0]?.data }

        let isRemoteStore = currentStore is RemoteConversationStore

        return HMNativeTimelineHostInput(
            sessionKey: currentSessionKey,
            streamTailMessageID: plan.snapshot.lastMessageID,
            fontScale: currentSettings.chatFontScale,
            linkOpenMode: linkOpenMode,
            topContentInset: topContentInset,
            bottomObstruction: bottomObstruction,
            listReduceMotion: reduceMotion,
            revealReduceMotion: effectiveReduceMotion,
            revealRate: typewriterRate,
            hasMoreHistory: currentStore.hasMoreHistory,
            canLoadOlderHistory: currentStore.hasMoreHistory && !currentStore.isLoadingOlderHistory
                && (currentStore.olderHistoryError?.isEmpty ?? true) && currentStore.pendingBusySends.isEmpty
                && !currentStore.busySendInFlight,
            turnChoices: currentChoices,
            disclosureFlags: currentDisclosure.flags,
            disclosureChoices: currentDisclosure.choices,
            commandRequest: commandRequest,
            settings: currentSettings,
            makeBundle: makeBundle,
            makeSingleRow: makeSingleRow,
            makeEmptyStateViewController: makeEmptyStateViewController,
            preloadedImage: preloadedImage,
            imageData: imageData,
            copyMessage: { id in
                guard let message = currentStore.messages.first(where: { $0.id == id }) else { return }
                onCopyMessageText(message)
            },
            openImage: { imageID, _ in
                guard let attachment = attachmentByImageID[imageID] else { return }
                onOpenSessionImage(attachment)
            },
            setFlag: { key, value in currentDisclosure.setFlag(value, for: key) },
            setChoice: { key, value in currentDisclosure.setChoice(value, for: key) },
            setTurnChoice: { turn, value in
                var next = currentChoices
                let key = "\(currentSessionKey)|\(turn)"
                if let value { next[key] = value } else { next.removeValue(forKey: key) }
                choicesBinding.wrappedValue = next
            },
            loadOfficialOlder: { adapter.loadOfficialOlderForRow(rowMessageID: $0) },
            loadActivityOlder: { adapter.loadActivityOlderSteps(messageID: $0) },
            loadStepDetail: { stepID, turn, rowID in
                adapter.loadStepDetail(stepID: stepID, turn: turn, rowMessageID: rowID)
            },
            fullToolOutput: { stepID, rowID in
                adapter.fullToolOutput(stepID: stepID, rowMessageID: rowID)
            },
            manualLoadOlder: { Task { await currentStore.loadOlderHistory() } },
            loadOlderPageAsync: { _ in await currentStore.loadOlderHistory() },
            jumpRequestID: currentJumpBinding?.wrappedValue,
            isJumpBindingActive: { targetID in currentJumpBinding?.wrappedValue == targetID },
            jumpTargetInStore: { targetID in currentStore.messages.contains { $0.id == targetID } },
            jumpResolveAnchor: { targetID in
                let fresh = ChatTimelineRenderSnapshot(store: currentStore)
                return Self.resolveUserAnchor(for: targetID, in: fresh) ?? targetID
            },
            jumpHasMoreHistory: { currentStore.hasMoreHistory },
            jumpIsLoadingOlder: { currentStore.isLoadingOlderHistory },
            jumpBusyBlocked: {
                currentStore.busySendInFlight || !currentStore.pendingBusySends.isEmpty
                    || (!isRemoteStore && currentStore.isSending)
            },
            jumpErrorReason: { currentStore.olderHistoryError },
            jumpLoadOlderPage: { await currentStore.loadOlderHistory() },
            onJumpBegan: onJumpBegan,
            clearJumpRequest: { targetID in
                if currentJumpBinding?.wrappedValue == targetID { currentJumpBinding?.wrappedValue = nil }
            },
            onJumpAborted: onJumpAborted,
            onFollowBottomChange: onFollowBottomChange,
            onScrollingChange: onScrollingChange,
            onJumpCompleted: onJumpCompleted,
            onPullArmedChange: onPullArmedChange,
            onHeaderScrolled: { distance in self.headerReveal?.scrolled(distance, revealDistance: 24) })
    }
}

// MARK: - ChatView 扩展：原生时间线入口

extension ChatView {
    internal var nativeMessagesArea: some View {
        let plan = HMNativeLightPlanCache.shared.lightPlan(
            store: store, settings: settings, snapshotCache: snapshotCache,
            sessionKey: sessionKey, officialTurnChoices: officialTurnChoices,
            turnChoicesBinding: $officialTurnChoices, copiedMessageID: copiedMessageID,
            runningStatusHoldStart: runningStatusHoldStart, dayStart: dayClock.dayStart,
            pullArmed: uikitPullArmed)
        let runningActive = plan.runningStatus != nil
        let emptyContent = AnyView(emptyState
            .environmentObject(settings)
            .environment(\.hmDayStart, dayClock.dayStart))
        let list = HMNativeTimelineRepresentable(
            store: store, lightPlan: plan, settings: settings,
            disclosure: uikitTimelineDisclosure, sessionKey: sessionKey,
            officialTurnChoices: officialTurnChoices, officialTurnChoicesBinding: $officialTurnChoices,
            copiedMessageID: copiedMessageID, dayStart: dayClock.dayStart,
            pullArmed: uikitPullArmed, runningStatusHoldStart: runningStatusHoldStart,
            topContentInset: topContentInset, bottomObstruction: uikitBottomObstruction,
            reduceMotion: reduceMotion, linkOpenMode: settings.linkOpenMode,
            typewriterRate: settings.typewriterSpeed.revealRate,
            effectiveReduceMotion: reduceMotion || settings.typewriterSpeed.isInstant,
            commandRequest: uikitCommandRequest, headerReveal: headerReveal,
            emptyStateContent: emptyContent,
            onCopyMessageText: { self.copyMessageText($0) },
            onOpenSessionImage: { self.openSessionImage($0) },
            jumpBinding: jumpMessageID,
            onFollowBottomChange: { self.followBottom = $0 },
            onScrollingChange: { self.isTimelineScrolling = $0 },
            onJumpCompleted: { id, atBottom in
                if self.jumpMessageID?.wrappedValue == id { self.jumpMessageID?.wrappedValue = nil }
                self.isJumpScrolling = false
                if atBottom { self.followBottom = true }
            },
            onJumpBegan: {
                self.followBottom = false
                self.isJumpScrolling = true
            },
            onJumpAborted: { _ in self.isJumpScrolling = false },
            onPullArmedChange: { self.uikitPullArmed = $0 })

        return list
            .ignoresSafeArea(.container, edges: .bottom)
            .overlay(alignment: .bottomTrailing) {
                if !followBottom && (!plan.snapshot.messages.isEmpty || store.isSending || store.turnStartedAt != nil) {
                    nativeBackToBottomButton
                        .padding(.trailing, 14)
                        .padding(.bottom, bottomColumnGap + 12)
                        .opacity(isTimelineScrolling ? 0 : 1)
                        .allowsHitTesting(!isTimelineScrolling)
                        .accessibilityHidden(isTimelineScrolling)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isTimelineScrolling)
                }
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.frame(in: .global).maxY
            } action: { newBottom in
                timelineBottom = newBottom
            }
            .onChange(of: store.currentSessionID) { _, _ in
                followBottom = true
                isTimelineScrolling = false
                isJumpScrolling = false
                jumpMessageID?.wrappedValue = nil
                uikitTimelineDisclosure.reset()
                uikitPullArmed = false
                uikitCommandRequest = nil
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
            .onChange(of: scrollRequest) { _, _ in
                if followBottom { sendUIKitCommand(.scrollToBottom(animated: false)) }
            }
            .onChange(of: uikitBottomObstruction) { oldGap, newGap in
                guard followBottom, !isTimelineScrolling, !isKeyboardVisible,
                      abs(newGap - oldGap) > 0.5 else { return }
                sendUIKitCommand(.scrollToBottom(animated: false))
            }
            .onChange(of: runningActive, initial: true) { _, active in
                syncRunningStatusHold(active: active, startedAt: plan.runningStatus?.startedAt, snapshot: plan.snapshot)
            }
    }

    private var nativeBackToBottomButton: some View {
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
                .contentShape(Circle())
        }
        .buttonStyle(HMScaleButtonStyle())
        .accessibilityLabel(store.isSending ? "正在生成，回到底部并跟随最新输出" : "回到底部")
    }
}
