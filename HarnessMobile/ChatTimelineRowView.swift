// 时间线行内容独立视图 + 官方行 context 构建器（build 136 Wave1-A）：从 ChatView+Timeline 抽离，供 UIKit 列表承载。
import SwiftUI
import UIKit
import PhotosUI
import Combine

// MARK: - 官方行 context（ChatView+Timeline.OfficialMessageContext 的独立等价类型）

/// `ChatView+Timeline.swift` 里 `OfficialMessageContext` 的独立版本（build 136 Wave1-A）。
/// 字段 / 默认值 / `hasVisibleContent` 与旧嵌套类型完全一致；额外 `Equatable` 便于 Wave 2 列表 diff/reconfigure。
struct HMChatOfficialMessageContext: Equatable {
    let turn: Int
    let flow: OfficialTurnFlow
    let header: OfficialTurnHeaderState?
    let showHeader: Bool
    let showCore: Bool
    let showPrefix: Bool
    let prefixItems: [OfficialFlowItem]
    let showSuffix: Bool
    let suffixItems: [OfficialFlowItem]
    let showRunningStatus: Bool
    let showOlderControl: Bool
    let isUserAnchor: Bool
    var stepDeferCollapse: Bool = false

    var hasVisibleContent: Bool {
        ChatOfficialVisibility.hasVisibleContent(showCore: showCore, showHeader: showHeader,
                                                 showPrefix: showPrefix, showSuffix: showSuffix)
    }
}

/// 尾部唯一运行状态（旧 `OfficialRunningStatusState` 的独立等价类型）：`startedAt` 为 nil 表示无运行时间。
struct HMChatOfficialRunningStatusState: Equatable {
    let startedAt: Date?
}

// MARK: - O(1) 行下标索引

/// 行 context 的 O(1) 下标索引：每个快照构建一次 O(n)，之后每行定位 O(1)。
/// 替代旧 `officialContext` 里的两处线性扫描：
/// - `snapshot.messages.lastIndex(where: { $0.role == .user })` → `lastUserIndex`；
/// - `assistantIDsByTurn[turn]?.last.flatMap { snapshot.ids.firstIndex(of: $0) }` → `lastAssistantIndexByTurn[turn]`；
/// - `assistantIDs.firstIndex(of: message.id.uuidString)` → `assistantPosition(turn:id:)`（与 `assistantIDsByTurn` 同序同口径）。
/// 其余定位（`snapshot.index(of:)`、`assistantIDsByTurn`、`segments/finalReplyID/headerState`）沿用既有快照 API
/// （本身已是 O(1) 字典 / 单次求值记忆化），不依赖 task-30 新增字段，HEAD 与当前快照均可用。
struct HMChatRowIndex {
    /// 最后一条 user 行的下标（无则 nil）。
    let lastUserIndex: Int?
    /// 每轮最后一条「有正文助手行」（与 `assistantIDsByTurn` 同口径）在 messages 中的下标。
    let lastAssistantIndexByTurn: [Int: Int]
    /// 每轮 `assistantIDsByTurn[turn]` 的 id → 该轮助手正文序号（即 `assistantIDs.firstIndex(of:)` 的值）。
    let assistantPositionByTurn: [Int: [String: Int]]

    init(lastUserIndex: Int?,
         lastAssistantIndexByTurn: [Int: Int],
         assistantPositionByTurn: [Int: [String: Int]]) {
        self.lastUserIndex = lastUserIndex
        self.lastAssistantIndexByTurn = lastAssistantIndexByTurn
        self.assistantPositionByTurn = assistantPositionByTurn
    }

    /// 从消息数组一次扫描建立索引（与 `ChatTimelineRenderSnapshot` 的 `assistantIDsByTurn` 构造口径一致）。
    init(messages: [ChatMessage]) {
        var userIndex: Int?
        var lastAssistant: [Int: Int] = [:]
        var positions: [Int: [String: Int]] = [:]
        for (index, message) in messages.enumerated() {
            if message.role == .user {
                userIndex = index
                continue
            }
            // 与 assistantIDsByTurn 同口径：仅 assistant + 非空正文 + 有 turn。
            guard message.role == .assistant, let turn = message.turn, !message.text.isEmpty else { continue }
            let position = positions[turn]?.count ?? 0
            positions[turn, default: [:]][message.id.uuidString] = position
            lastAssistant[turn] = index
        }
        self.init(lastUserIndex: userIndex,
                  lastAssistantIndexByTurn: lastAssistant,
                  assistantPositionByTurn: positions)
    }

    /// 从时间线快照构建（只读一次 `snapshot.messages`，O(n)）。
    @MainActor
    init<Store: ConversationStoreProtocol>(snapshot: ChatTimelineRenderSnapshot<Store>) {
        self.init(messages: snapshot.messages)
    }

    /// `assistantIDsByTurn[turn].firstIndex(of: id)` 的 O(1) 版本；不在该轮正文助手列表时 nil。
    func assistantPosition(turn: Int, id: String) -> Int? {
        assistantPositionByTurn[turn]?[id]
    }
}

// MARK: - 行 context 构建器（officialContext 的独立参数化实现）

/// `ChatView+Timeline.officialContext` 的独立、参数化实现（build 136 Wave1-A）。
/// 逐字等价于旧实现，唯一差别是两处线性下标改为 `HMChatRowIndex` 的 O(1) 预计算值。
///
/// 使用方式（Wave 2）：
/// - 每个时间线快照 apply 时创建一个 builder（`rowIndex` 一次 O(n)，其余 O(1)）；
/// - 可见性过滤：`builder.visibleRowIndices(for: snapshot.messages)`（或 `contexts(for:)` 自行判定）；
/// - 尾部运行状态：`builder.runningStatus(in: contexts)`（取最后一个 `showRunningStatus` 的 context）；
/// - 行视图：把 `builder.rowIndex` 传给 `ChatTimelineRowContentView`，行内按 `message` 重算 context
///   （头行折叠切换后立即按当前 `officialTurnChoices` 生效）。
@MainActor
struct HMChatRowContextBuilder<Store: ConversationStoreProtocol> {
    let store: Store
    let snapshot: ChatTimelineRenderSnapshot<Store>
    let rowIndex: HMChatRowIndex
    let settings: AppSettings
    let sessionKey: String
    /// 官方轮次总折叠选择（`"sessionKey|turn" -> Bool`）：读 context 时用当前值，`choiceBinding(for:)` 写回。
    let officialTurnChoices: Binding<[String: Bool]>

    init(store: Store,
         snapshot: ChatTimelineRenderSnapshot<Store>,
         rowIndex: HMChatRowIndex? = nil,
         settings: AppSettings,
         sessionKey: String,
         officialTurnChoices: Binding<[String: Bool]>) {
        self.store = store
        self.snapshot = snapshot
        self.rowIndex = rowIndex ?? HMChatRowIndex(snapshot: snapshot)
        self.settings = settings
        self.sessionKey = sessionKey
        self.officialTurnChoices = officialTurnChoices
    }

    /// 批量构建（与 `messages` 同序；nil 表示 legacy 行，恒可见）。
    func contexts(for messages: [ChatMessage]) -> [HMChatOfficialMessageContext?] {
        messages.map { context(for: $0) }
    }

    /// 可见行下标（与旧 `timelineRowsContent` 同口径）：legacy 行（nil context）恒可见；
    /// 官方行以 `hasVisibleContent` 判定；隐藏行不进列表、不占行距、不登记几何。
    func visibleRowIndices(for messages: [ChatMessage]) -> [Int] {
        let contextsVisible: [Bool?] = messages.map { context(for: $0).map { $0.hasVisibleContent } }
        return ChatOfficialVisibility.visibleRowIndices(contextsVisible: contextsVisible)
    }

    /// 官方轮次总折叠选择绑定：`"\(sessionKey)|\(turn)"` → Bool?（nil = 跟随 header 默认）。
    /// 与旧 `ChatView.officialChoiceBinding(for:)` 同语义（写入 true/false，nil 删除 key）。
    func choiceBinding(for turn: Int) -> Binding<Bool?> {
        let key = "\(sessionKey)|\(turn)"
        let choices = officialTurnChoices
        return Binding(
            get: { choices.wrappedValue[key] },
            set: { newValue in
                var current = choices.wrappedValue
                if let newValue { current[key] = newValue }
                else { current.removeValue(forKey: key) }
                choices.wrappedValue = current
            }
        )
    }

    /// 尾部唯一运行状态的启动时间；nil 表示当前没有运行中的 turn。
    /// 从尾向前取第一个仍标记 `showRunningStatus` 的可见行（常规只有当前运行 turn 一行），复用已算好的 context。
    func runningStatus(in contexts: [HMChatOfficialMessageContext?]) -> HMChatOfficialRunningStatusState? {
        for context in contexts.reversed() {
            guard let context, context.showRunningStatus else { continue }
            return HMChatOfficialRunningStatusState(startedAt: context.flow.timeline.startedAt ?? store.turnStartedAt)
        }
        return nil
    }

    /// 官方「加载更早步骤」：把 flow 里已加载的 reasoning/tool 步骤包成 group 走 `loadMoreActivitySteps`。
    func loadOfficialOlderSteps(turn: Int, flow: OfficialTurnFlow) {
        let steps: [ConversationActivityStep] = flow.timeline.entries.compactMap { entry in
            switch entry {
            case .reasoning(let step): return step
            case .tool(let record): return record.step
            default: return nil
            }
        }
        guard !steps.isEmpty else { return }
        let group = ConversationActivityGroup(steps: steps,
                                              stepCount: steps.count,
                                              stepsTruncated: true,
                                              turn: turn)
        Task { await store.loadMoreActivitySteps(for: group) }
    }

    /// 旧 `ChatView.rowWithoutActivity`：抑制富行自带活动组（官方过程已由 flow 渲染）时清掉 activity。
    func rowWithoutActivity(_ row: ConversationRow) -> ConversationRow {
        guard case .message(var message) = row else { return row }
        message.activity = nil
        return .message(message)
    }

    /// `ChatView+Timeline.officialContext` 的等价实现（O(1) 下标；其余逐字一致）。
    func context(for message: ChatMessage) -> HMChatOfficialMessageContext? {
        let backend = store.activityDisplayBackend
        var resolvedTurn = message.turn
        var flow: OfficialTurnFlow?
        var flowIsLive = false
        if let turn = resolvedTurn {
            flow = snapshot.flow(forTurn: turn, store: store)
        }
        if flow == nil, message.role == .user, resolvedTurn == nil,
           snapshot.lastMessageID == message.id, let live = snapshot.liveFlow(store: store) {
            flow = live
            resolvedTurn = live.timeline.turn
            flowIsLive = true
        }
        guard let flow, let turn = resolvedTurn ?? flow.timeline.turn else { return nil }
        let timeline = flow.timeline
        let switchOn = settings.showsWorkProcess(for: backend)
        let folded = settings.foldedReplies(for: backend)
        let policy = settings.presentationPolicy(for: backend)
        let rawHeader = snapshot.headerState(forTurn: turn, flow: flow, isLive: flowIsLive)
        let stepDefer = snapshot.stepDeferCollapse(for: turn, policy: policy)
        let header = rawHeader.map { OfficialTurnHeaderPresentation.displayState($0, policy: policy, stepDefer: stepDefer) }
        let choiceKey = "\(sessionKey)|\(turn)"
        let processOpen: Bool = {
            guard switchOn else { return false }
            if policy.mode == .verbose { return true }
            guard let header else { return true }
            if header.canCollapse { return officialTurnChoices.wrappedValue[choiceKey] ?? header.defaultOpen }
            return header.defaultOpen
        }()

        let assistantIDs = snapshot.assistantIDsByTurn[turn] ?? []
        let messageIndex = snapshot.index(of: message.id)
        let lastAssistantIndex = rowIndex.lastAssistantIndexByTurn[turn]
        let lastUserIndex = rowIndex.lastUserIndex
        // build 128：live 下 interleaved 用户行（在最后助手行之后）是实时过程组的新锚点（官方按新 exchange 处理）。
        let userAfterLastAssistant = message.role == .user
            && (lastAssistantIndex.map { (messageIndex ?? -1) > $0 } ?? true)
            && messageIndex == lastUserIndex
        let liveTailMovedToUser = lastUserIndex.map { user in lastAssistantIndex.map { user > $0 } ?? false } ?? false
        let segments = snapshot.segments(forTurn: turn, flow: flow, ids: assistantIDs, isLive: flowIsLive)
        let finalReplyID = snapshot.finalReplyID(forTurn: turn, flow: flow, ids: assistantIDs, isLive: flowIsLive)
        let collapsedCompleted = header != nil && timeline.terminalKind != nil && !processOpen
        // 设置页契约：关闭「显示工作过程」或 folded == .final 且过程折叠 ⇒ 只保留最终回答。
        let hideNonFinalReplies = collapsedCompleted && (!switchOn || folded == .final)
        // 优先带 footer 的 turn-tail 行，其次 flow 的 finalReplyID，再回退最后一条助手正文；过滤不能为空。
        let visibleAssistantIDs = ChatOfficialVisibility.visibleAssistantIDs(
            assistantIDs: assistantIDs, finalReplyID: finalReplyID,
            footerRowID: snapshot.footerRowID(forTurn: turn),
            hideNonFinalReplies: hideNonFinalReplies)

        if message.role == .assistant, let index = rowIndex.assistantPosition(turn: turn, id: message.id.uuidString) {
            let isVisible = visibleAssistantIDs.contains(message.id.uuidString)
            guard isVisible else {
                return HMChatOfficialMessageContext(turn: turn, flow: flow, header: header,
                                                    showHeader: false, showCore: false,
                                                    showPrefix: false, prefixItems: [],
                                                    showSuffix: false, suffixItems: [],
                                                    showRunningStatus: false,
                                                    showOlderControl: false,
                                                    isUserAnchor: false)
            }
            let isFirstVisible = visibleAssistantIDs.first == message.id.uuidString
            let isLastVisible = visibleAssistantIDs.last == message.id.uuidString
            let prefix = segments.indices.contains(index) ? segments[index] : []
            // 实时过程已挪到 interleaved 用户锚点（渲染在用户气泡之后）→ 最后助手行不再把 suffix 顶在用户气泡上面。
            let suffixMovedToUser = timeline.isOpen && isLastVisible && liveTailMovedToUser
            let suffix = isLastVisible && !suffixMovedToUser && segments.indices.contains(assistantIDs.count)
                ? segments[assistantIDs.count] : []
            let showProcess = switchOn && processOpen
            return HMChatOfficialMessageContext(
                turn: turn, flow: flow, header: header,
                showHeader: switchOn && header != nil && isFirstVisible,
                showCore: true,
                showPrefix: showProcess && !prefix.isEmpty,
                prefixItems: showProcess ? prefix : [],
                showSuffix: showProcess && !suffix.isEmpty,
                suffixItems: showProcess ? suffix : [],
                showRunningStatus: timeline.isOpen && isLastVisible,
                showOlderControl: showProcess && isFirstVisible
                    && (flow.olderStepsHasMore || flow.olderStepsLoading || flow.olderStepsError != nil),
                isUserAnchor: false,
                stepDeferCollapse: stepDefer
            )
        }

        let isInterleavedLiveUser = !assistantIDs.isEmpty && userAfterLastAssistant && timeline.isOpen
        if message.role == .user, assistantIDs.isEmpty || isInterleavedLiveUser {
            let isUserRow = assistantIDs.isEmpty ? snapshot.lastUserID(forTurn: turn) == message.id : userAfterLastAssistant
            guard isUserRow else { return nil }
            guard header != nil || timeline.isOpen || flow.hasProcessContent else { return nil }
            let segmentIndex = assistantIDs.isEmpty ? 0 : assistantIDs.count
            let items = segments.indices.contains(segmentIndex) ? segments[segmentIndex] : []
            let shouldShowProcess = switchOn && processOpen
            return HMChatOfficialMessageContext(
                turn: turn, flow: flow, header: header,
                showHeader: switchOn && header != nil,
                showCore: true,
                showPrefix: shouldShowProcess && !items.isEmpty,
                prefixItems: shouldShowProcess ? items : [],
                showSuffix: false, suffixItems: [],
                showRunningStatus: switchOn && timeline.isOpen,
                showOlderControl: shouldShowProcess
                    && (flow.olderStepsHasMore || flow.olderStepsLoading || flow.olderStepsError != nil),
                isUserAnchor: true,
                stepDeferCollapse: stepDefer
            )
        }
        // build 126：不在 assistantIDs（空正文）的纯工具步骤行，官方整条 return null，不再留空行吃 flowGap；isStreaming 仅限 sourceSeq == nil 的未落盘草稿（历史纯工具行末尾在 isSending 时不得误判）；whitespace-only assistant 不在 assistantIDs、unknownBlocks 吞掉属低风险边界未扩范围。
        if message.role == .assistant,
           ChatOfficialVisibility.isContentlessAssistantRow(
               text: message.text, imageCount: message.images.count,
               showsFooter: message.isTurnTail && message.footer != nil,
               isStreaming: store.isSending && message.sourceSeq == nil && message.id == snapshot.lastAssistantID
                   && snapshot.lastMessageID == message.id) {
            return HMChatOfficialMessageContext(turn: turn, flow: flow, header: header,
                                                showHeader: false, showCore: false, showPrefix: false,
                                                prefixItems: [], showSuffix: false, suffixItems: [],
                                                showRunningStatus: false, showOlderControl: false, isUserAnchor: false)
        }
        return nil
    }
}

// MARK: - 行交互与间距

/// 行内交互回调（值类型，由承载层提供；官方「加载更早步骤」/活动组翻页与详情直接走 `store`，无需回调）。
/// - `copiedMessageID`：刚复制的消息 id（`ChatView.copiedMessageID` 镜像）；
/// - `copyMessageText`：复制正文（`ChatView.copyMessageText`）；
/// - `openSessionImage`：打开会话图片画廊（`ChatView.openSessionImage`）。
struct HMChatRowActions {
    var copiedMessageID: UUID? = nil
    var copyMessageText: (ChatMessage) -> Void = { _ in }
    var openSessionImage: (ChatImageAttachment) -> Void = { _ in }
}

/// 旧 VStack 路径的 user 行 turnGap 补差（`ChatView+Timeline.timelineRowGaps` 的独立等价实现）：
/// 非 user 行 0；user 行不在可见首/末时补 `turnGap - flowGap`（VStack 自带 flowGap）。
/// UIKit 路径由容器 `topGapForItem` 统一给间距，行视图保持 `appliesLegacyTurnGap == false`（0/0）。
enum HMChatRowGap {
    static func gaps(for message: ChatMessage,
                     isFirstVisible: Bool,
                     isLastVisible: Bool) -> (top: CGFloat, bottom: CGFloat) {
        let gap: CGFloat = HMChatMetrics.turnGap - HMChatMetrics.flowGap
        guard message.role == .user else { return (top: 0, bottom: 0) }
        return (top: isFirstVisible ? 0 : gap, bottom: isLastVisible ? 0 : gap)
    }
}

// MARK: - 行内容视图

/// 时间线单行内容视图（build 136 Wave1-A）：`ChatView+Timeline` 里
/// `timelineRowView → officialTimelineMessageItem / legacyTimelineMessageItem` 的独立、泛型化版本，
/// 供 UIKit 列表的 `UIHostingConfiguration` cell（Wave 2）承载。
///
/// 与旧路径的差异（均为承载层职责，不在本视图内）：
/// - 不引用 `ScrollViewProxy` / `ChatTimelineWindow` / `ChatTimelineViewport`；不做行几何上报、不加 `.id`（容器负责）；
/// - 行间距：旧 VStack 路径传 `appliesLegacyTurnGap: true` + `isFirstVisible/isLastVisible`；
///   UIKit 路径保持 false（容器 `topGaps` 统一给 16pt 基础间距与 user 行补差）；
/// - 水平 gutter / readableWidth 由 Wave 2 的 `contentBuilder` 在外层施加（旧 `timelineRowsFrame` 的职责）；
/// - 行内展开状态（过程组 / 思考 / 工具 / 重试 / 活动组 / 图片网格 / 轮次折叠）统一由 `disclosure` 外置；
/// - `revealBox` 注入（build 136 Wave 2）：`legacyTimelineMessageItem` 的 `MessageBubble` 分支按消息 id 传入
///   `disclosure.revealBox(for:)`，同一消息跨 cell 复用同一揭示状态盒（流式进度保留、不重播）。
///
/// 环境要求：上层必须 `.environmentObject(settings)`（与旧路径一致；hosted cell 不继承外层环境，
/// 由 Wave 2 在 `contentBuilder` 或 `decorateContent` 注入 `settings` / `hmDayStart`）。
/// 本视图自身会把 `hmStreamTailMessageID` 设为 `snapshot.lastMessageID`（旧 `timelineRowsContent` 的等价行为）。
/// 可选 `dayStart` 传入 `HMDayChangeClock.dayStart` 时，本行直接注入 `hmDayStart`（否则沿用外层环境）。
///
/// 输入：
/// - `message`：本行消息；`snapshot`：本次求值的时间线快照；`rowIndex`：`builder.rowIndex`（每快照一份）；
/// - `sessionKey`：当前会话键（disclosure key 作用域 + 轮次折叠 key）；
/// - `actions`：复制 / 打开图片回调；`officialTurnChoices`：轮次折叠绑定（nil 时用 `disclosure.turnChoices`）；
/// - `isFirstVisible` / `isLastVisible` + `appliesLegacyTurnGap`：旧 VStack 路径的 user 行间距；
/// - `dayStart`：可选共享日切令牌（footer 跨天刷新；nil 时沿用外层环境）。
/// 容器 plan 阶段预计算的行输入（build 139 掉帧优化；build 140 收窄 richRow）：cell body 求值时不再重复跑 context/flow 映射。
/// 仅对 `precomputedRowData != nil` 生效；`context` 即使为 nil 也直接使用（不触发回退重算）。
/// `officialExists` 与 `richRow` 仅在 `context == nil`（非官方行）时预计算并生效；`context != nil` 官方行的
/// `richRow` 恒为 nil（占位、不消费），由行视图 lazy `store.conversationRow(for:)` 获取，避免 plan O(N) 全量映射。
struct HMChatPrecomputedRowData {
    let context: HMChatOfficialMessageContext?
    /// 仅 context == nil 时有效（与 officialTimelineMessageItem else 分支同公式）；context != nil 行恒传 false。
    let officialExists: Bool
    /// 仅 context == nil 时有意义（非官方富行可预计算结果，即使为 nil 也不回退）；context != nil 行恒为 nil，行内 lazy 获取。
    let richRow: ConversationRow?
}

struct ChatTimelineRowContentView<Store: ConversationStoreProtocol>: View {
    /// 非观察引用：hosted cell 不逐行订阅 store（避免任一 @Published 广播重算全部可见行）；
    /// 刷新由容器 plan key / HMChatUIKitRowToken diff reconfigure、settings 与 disclosure 驱动。
    let store: Store
    @ObservedObject var disclosure: HMChatRowDisclosureStore
    @EnvironmentObject private var settings: AppSettings

    let message: ChatMessage
    let snapshot: ChatTimelineRenderSnapshot<Store>
    let rowIndex: HMChatRowIndex
    let sessionKey: String
    var actions: HMChatRowActions = HMChatRowActions()
    /// 官方轮次总折叠选择（`"sessionKey|turn" -> Bool`）。nil 时用 `disclosure.turnChoices`（推荐：外置状态驱动重算）。
    var officialTurnChoices: Binding<[String: Bool]>? = nil
    /// 该行是否为当前可见行首/末（仅 `appliesLegacyTurnGap` 时参与 user 行间距）。
    var isFirstVisible: Bool = false
    var isLastVisible: Bool = false
    /// 旧 VStack 路径：user 行不在可见首/末时补 `turnGap - flowGap`；UIKit 路径保持 false。
    var appliesLegacyTurnGap: Bool = false
    /// 可选：共享日切令牌（`HMDayChangeClock.dayStart`）。nil 时沿用外层环境（Wave 2 在 decorateContent 注入）。
    var dayStart: Date? = nil
    /// 可选：plan 预计算的 context / officialExists（仅 context==nil）/ richRow（仅 context==nil）。
    /// nil 时回退行内现有实时计算（legacy 或未预计算路径）。
    var precomputedRowData: HMChatPrecomputedRowData? = nil

    var body: some View {
        let builder = HMChatRowContextBuilder(store: store,
                                              snapshot: snapshot,
                                              rowIndex: rowIndex,
                                              settings: settings,
                                              sessionKey: sessionKey,
                                              officialTurnChoices: resolvedTurnChoices)
        let context: HMChatOfficialMessageContext?
        if let precomputedRowData {
            context = precomputedRowData.context
        } else {
            context = builder.context(for: message)
        }
        return dayScoped(
            officialTimelineMessageItem(message: message,
                                        context: context,
                                        builder: builder,
                                        precomputed: precomputedRowData)
                .padding(.top, rowGaps.top)
                .padding(.bottom, rowGaps.bottom)
                .environment(\.hmStreamTailMessageID, snapshot.lastMessageID)
        )
    }

    @ViewBuilder
    private func dayScoped<Content: View>(_ content: Content) -> some View {
        if let dayStart {
            content.environment(\.hmDayStart, dayStart)
        } else {
            content
        }
    }

    private var resolvedTurnChoices: Binding<[String: Bool]> {
        officialTurnChoices ?? disclosure.turnChoicesBinding
    }

    private var rowGaps: (top: CGFloat, bottom: CGFloat) {
        guard appliesLegacyTurnGap else { return (top: 0, bottom: 0) }
        return HMChatRowGap.gaps(for: message, isFirstVisible: isFirstVisible, isLastVisible: isLastVisible)
    }

    // MARK: 官方行渲染（officialTimelineMessageItem 等价）

    @ViewBuilder
    private func officialTimelineMessageItem(message: ChatMessage,
                                             context: HMChatOfficialMessageContext?,
                                             builder: HMChatRowContextBuilder<Store>,
                                             precomputed: HMChatPrecomputedRowData? = nil) -> some View {
        if let context {
            if !context.hasVisibleContent {
                EmptyView()
            } else {
                VStack(alignment: .leading, spacing: HMChatMetrics.clustered) {
                    if context.isUserAnchor {
                        if context.showCore { legacyTimelineMessageItem(message, suppressLegacyActivity: true, builder: builder, context: context, precomputed: precomputed) }
                        if context.showHeader, let header = context.header {
                            OfficialTurnHeaderView(state: header,
                                                   choice: builder.choiceBinding(for: context.turn))
                        }
                        officialFlowSection(context, builder: builder)
                    } else {
                        if context.showHeader, let header = context.header {
                            OfficialTurnHeaderView(state: header,
                                                   choice: builder.choiceBinding(for: context.turn))
                        }
                        officialFlowSection(context, builder: builder)
                        if context.showCore {
                            legacyTimelineMessageItem(message, suppressLegacyActivity: true, builder: builder, context: context, precomputed: precomputed)
                        }
                        if context.showSuffix {
                            OfficialFlowItemsView(items: context.suffixItems,
                                                  timeline: context.flow.timeline,
                                                  backend: store.activityDisplayBackend,
                                                  stepDeferCollapse: context.stepDeferCollapse,
                                                  disclosure: disclosure,
                                                  disclosureScope: sessionKey) { step, turn in
                                Task { await store.loadActivityStepDetail(step, turn: turn) }
                            }
                        }
                    }
                }
            }
        } else {
            let officialExists: Bool = {
                if let precomputed { return precomputed.officialExists }
                if let turn = message.turn, snapshot.flow(forTurn: turn, store: store) != nil { return true }
                return message.role == .user && snapshot.liveFlow(store: store) != nil
            }()
            legacyTimelineMessageItem(message, suppressLegacyActivity: officialExists, builder: builder, context: nil, precomputed: precomputed)
        }
    }

    @ViewBuilder
    private func officialFlowSection(_ context: HMChatOfficialMessageContext,
                                     builder: HMChatRowContextBuilder<Store>) -> some View {
        if context.showPrefix {
            OfficialFlowItemsView(items: context.prefixItems,
                                  timeline: context.flow.timeline,
                                  backend: store.activityDisplayBackend, stepDeferCollapse: context.stepDeferCollapse,
                                  disclosure: disclosure,
                                  disclosureScope: sessionKey,
                                  olderControl: context.showOlderControl
                                    ? OfficialOlderStepsControl(hasMore: context.flow.olderStepsHasMore,
                                                                loading: context.flow.olderStepsLoading,
                                                                error: context.flow.olderStepsError)
                                    : nil,
                                  onLoadOlder: context.showOlderControl
                                    ? { builder.loadOfficialOlderSteps(turn: context.turn, flow: context.flow) }
                                    : nil,
                                  onLoadDetail: { step, turn in
                                      Task { await store.loadActivityStepDetail(step, turn: turn) }
                                  })
        }
    }

    // MARK: 旧版行渲染（legacyTimelineMessageItem 等价；富行 / MessageBubble）

    @ViewBuilder
    private func legacyTimelineMessageItem(_ message: ChatMessage,
                                           suppressLegacyActivity: Bool = false,
                                           builder: HMChatRowContextBuilder<Store>,
                                           context: HMChatOfficialMessageContext? = nil,
                                           precomputed: HMChatPrecomputedRowData? = nil) -> some View {
        let isStreamingMessage = store.isSending && message.role == .assistant
            && message.id == snapshot.lastAssistantID && snapshot.lastMessageID == message.id
        let assistantFooter: HMAssistantTurnFooterConfig? = {
            guard message.role == .assistant, message.isTurnTail, !isStreamingMessage else { return nil }
            return HMAssistantTurnFooterConfig(
                footer: message.footer,
                showsCopy: !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                copied: actions.copiedMessageID == message.id,
                onCopy: { actions.copyMessageText(message) })
        }()
        // 行内展开状态外置：按稳定消息 id（旧路径分别是 ConversationRowHost / MessageBubble 的 @State）。
        let activityChoiceKey = HMChatRowDisclosureKey.activityChoice(scope: sessionKey, messageID: message.id)
        let imagesExpandedKey = HMChatRowDisclosureKey.imagesExpanded(scope: sessionKey, messageID: message.id)
        let resolvedRichRow: ConversationRow? = {
            // richRow 仅对 context == nil 的非官方行消费预计算结果（即使为 nil 也不回退）；
            // context != nil 官方行（precomputed 非 nil 但 richRow 为 nil 占位）必须 lazy 取 store.conversationRow(for:)。
            if let precomputed, context == nil {
                return precomputed.richRow
            }
            return store.conversationRow(for: message)
        }()
        if let rawRichRow = resolvedRichRow {
            let richRow: ConversationRow = {
                var resolved = suppressLegacyActivity ? builder.rowWithoutActivity(rawRichRow) : rawRichRow
                if case .message(var richMessage) = resolved {
                    richMessage.onOpenImage = { image in
                        if let attachment = message.images.first(where: { $0.id == image.id }) {
                            actions.openSessionImage(attachment)
                        }
                    }
                    resolved = .message(richMessage)
                }
                return resolved
            }()
            // 远程富行复用共享行组件；按稳定消息 id 保持每行 activityChoice，AppSettings 决定默认折叠。
            let richActivity = richRow.messageActivity
            let loadOlderSteps: (() async -> Void)? = richActivity.map { group in
                { await store.loadMoreActivitySteps(for: group) }
            }
            let loadStepDetail: ((ConversationActivityStep) -> Void)? = richActivity.map { group in
                { step in
                    Task { await store.loadActivityStepDetail(step, turn: group.turn) }
                }
            }
            if !suppressLegacyActivity,
               store.showsLiveActivityBlock,
               store.turnStartedAt != nil,
               message.id == snapshot.lastMessageID,
               message.role == .assistant,
               richActivity == nil,
               store.liveActivityGroup != nil {
                ActivityBlock(store: store, backend: store.activityDisplayBackend)
                    .id("activity-\(message.id.uuidString)")
            }
            ConversationRowHost(row: richRow,
                                activityBackend: store.activityDisplayBackend,
                                activityTimingText: nil,
                                waitingApproval: store.pendingApproval != nil,
                                onLoadOlderSteps: loadOlderSteps,
                                onLoadStepDetail: loadStepDetail,
                                artifactInfoLoader: { path in
                                    try await store.fetchRemoteArtifactInfo(path: path)
                                },
                                artifactDownloader: { path in
                                    try await store.downloadRemoteArtifact(path: path)
                                },
                                assistantFooter: assistantFooter,
                                externalActivityChoice: disclosure.choiceBinding(for: activityChoiceKey),
                                externalImagesExpanded: disclosure.flagBinding(for: imagesExpandedKey))
                .id(message.id)
        } else if message.role != .tool {
            let showActions = message.role == .assistant && !isStreamingMessage
                && !message.text.isEmpty && message.isTurnTail
            let historyActivity = suppressLegacyActivity ? nil : store.activityGroup(for: message)
            if !suppressLegacyActivity,
               store.showsLiveActivityBlock,
               message.role == .assistant,
               message.id == snapshot.lastAssistantID,
               snapshot.lastMessageID == message.id,
               store.turnStartedAt != nil,
               historyActivity == nil,
               store.liveActivityGroup != nil {
                ActivityBlock(store: store, backend: store.activityDisplayBackend)
                    .id("activity-\(message.id.uuidString)")
            }
            let loadOlderSteps: (() async -> Void)? = historyActivity.map { group in
                { await store.loadMoreActivitySteps(for: group) }
            }
            let loadStepDetail: ((ConversationActivityStep) -> Void)? = historyActivity.map { group in
                { step in
                    Task { await store.loadActivityStepDetail(step, turn: group.turn) }
                }
            }
            // 揭示状态盒外置（build 136）：助手正文按消息 id 复用同一 box；UIKit cell 回收/复用后再回来保留逐字进度，不重播。
            let externalRevealBox: HMStreamRevealBox? = message.role == .assistant && !message.text.isEmpty
                ? disclosure.revealBox(for: message.id.uuidString)
                : nil
            // 单个 MessageBubble（身份稳定保 revealBox）；showActions 只改参数（复制行由内部门控）。
            MessageBubble(
                message: message,
                isStreaming: isStreamingMessage,
                showsCopyAction: showActions,
                copied: showActions && actions.copiedMessageID == message.id,
                onCopy: showActions ? { actions.copyMessageText(message) } : nil,
                onOpenImage: actions.openSessionImage,
                activityGroup: historyActivity,
                activityBackend: store.activityDisplayBackend,
                onLoadOlderSteps: loadOlderSteps,
                onLoadStepDetail: loadStepDetail,
                externalActivityChoice: disclosure.choiceBinding(for: activityChoiceKey),
                externalImagesExpanded: disclosure.flagBinding(for: imagesExpandedKey),
                externalRevealBox: externalRevealBox
            )
            .id(message.id)
        }
    }
}
