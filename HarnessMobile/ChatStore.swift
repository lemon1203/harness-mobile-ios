import Foundation
import Combine

@MainActor
final class ConversationStore: ObservableObject {
    /// 统一后端入口的身份与能力；本批本机路径固定为 localDSH，命令面保持原有 DSH 逻辑不变。
    let backend: any AgentBackend = LocalDSHBackend()
    var backendKind: BackendKind { backend.kind }
    var capabilities: AgentCapabilities { backend.capabilities }

    @Published internal(set) var messages: [ChatMessage] = [] {
        didSet {
            liveFlowRevision &+= 1
            messagesRevision &+= 1
        }
    }
    /// messages 数组的内容版本（P0-B）：任何写入（append / 下标修改 / 整体赋值）都会经 didSet 递增；
    /// 非 @Published，不额外触发视图失效，只用于 ChatView 时间线快照缓存命中判断。
    internal private(set) var messagesRevision = 0
    @Published internal(set) var isSending = false {
        didSet { liveFlowRevision &+= 1 }
    }
    @Published internal(set) var errorText: String?
    @Published internal(set) var hasOfficialDeepSeekKey: Bool
    /// 官方 `settings/describe` → `llm-pi-ai` schema 解析出的推理档位枚举；schema 不可得时为完整 canonical 兜底。
    @Published internal(set) var providerReasoningLevels: [String] = ProviderModelSchema.fallbackReasoningLevels
    @Published internal(set) var pendingApproval: ApprovalInfo?
    @Published internal(set) var isRespondingApproval = false
    @Published internal(set) var isReady = false
    /// 当前 follow snapshot 是否还有更早的持久化历史；对应官方 `session/follow` opening frame 的 hasMore。
    @Published internal(set) var hasMoreHistory = false
    @Published internal(set) var isLoadingOlderHistory = false
    @Published internal(set) var olderHistoryError: String?
    /// 每次 follow snapshot 重置历史窗口时递增，供界面在新会话快照后重新启动后台顺序预取。
    @Published internal(set) var historySnapshotVersion = 0
    @Published internal(set) var models: [ModelChoice] = []
    @Published internal(set) var selectedModel: ModelChoice?
    @Published internal(set) var selectedEffort: String?
    @Published internal(set) var sessions: [SessionRow] = []
    @Published internal(set) var workspaces: [WorkspaceRow] = []
    @Published internal(set) var archivedSessionIDs: Set<String> = []
    @Published internal(set) var pinnedSessionIDs: [String] = []
    @Published internal(set) var currentTitle = "新会话"
    @Published internal(set) var teamEnabled = false
    // 默认沿用 build 8 已验证稳定的官方 chat preset。
    // Agent（含文件工具等）由空白页胶囊显式切换，避免默认多工具集与多步工具调用放大上游请求。
    @Published internal(set) var selectedPreset = "chat"
    @Published internal(set) var activityItems: [ActivityItem] = []
    /// 按 wire turn 汇总的过程步骤组（历史重建/实时增量共用；旧 `activityItems` 仅保留兼容，不再直接显示）。
    @Published internal(set) var processGroupsByTurn: [Int: ConversationActivityGroup] = [:] {
        didSet { liveFlowRevision &+= 1 }
    }
    /// 历史轮 flow 缓存条目：flow 可为 nil（该 turn 无过程证据），revision 对应该 turn 的事件证据版本。
    internal struct OfficialFlowCacheEntry {
        let flow: OfficialTurnFlow?
        let revision: Int
    }
    /// 按 turn 缓存历史 flow；仅当该 turn 的事件证据版本变化时重建（P0-4：不再被全局事件数清空整表）。
    internal var officialFlowCache: [Int: OfficialFlowCacheEntry] = [:]
    @Published internal(set) var turnStartedAt: Date? {
        didSet { liveFlowRevision &+= 1 }
    }
    @Published internal(set) var turnEndedAt: Date? {
        didSet { liveFlowRevision &+= 1 }
    }
    @Published internal(set) var lastTurnFailed = false {
        didSet { liveFlowRevision &+= 1 }
    }
    @Published internal(set) var permissionOptions: [PermissionOption] = []
    @Published internal(set) var currentPermission = "workspace-write"
    /// 新会话默认权限（官方 settings 命名空间 `permission` 的 `defaultPreset`，对之后新建的会话生效）。
    @Published internal(set) var defaultPermission = "workspace-write"
    /// 可作为新会话默认值的权限选项（官方 `permissionPresets/catalog` 的 `defaultOptions`）。
    @Published internal(set) var defaultPermissionOptions: [PermissionOption] = []
    @Published internal(set) var sessionStats = SessionStatsSummary()
    @Published internal(set) var todos: [SessionTodoItem] = []
    @Published internal(set) var goal: SessionGoal?
    /// 当前会话的轮次大纲（来自官方 `session/projections` 的 values.turnOutline；切会话时清空）。
    @Published internal(set) var turnOutline: [TurnOutlineEntry] = []
    @Published internal(set) var agentPresets: [AgentPresetOption] = []
    @Published internal(set) var agentPresetError: String?
    @Published internal(set) var slashCommands: [SlashCommandOption] = []
    /// 按会话 id 保存的草稿；未创建会话 id 时使用 pendingDraftKey。
    @Published internal(set) var drafts: [String: ChatDraft] = [:]
    /// 独立于草稿内容；空稿也要留下代次，拒绝先前输入控件的迟到回写。
    @Published internal var draftInputGenerations: [String: UInt64] = [:]
    /// 官方 `ui-conversation.busyEnter`（queue | steer，默认 queue）。
    @Published internal(set) var busyEnterMode: BusyEnterMode = .queue
    @Published internal(set) var busyEnterSaving = false
    @Published internal(set) var busyEnterError: String?
    /// 已被官方接受、等待下一轮开始落位的繁忙发送（queue / steer）。
    @Published internal(set) var pendingBusySends: [PendingBusySend] = []
    /// 繁忙发送的 session/prompt 请求在途（等待官方回执；期间保留草稿）。
    @Published internal(set) var busySendInFlight = false

    internal var client: ChatTransport?
    internal var mux: WebEngineStreamMux?
    internal var sessionId: String? {
        didSet {
            // 待建槽不是任意新 session 的别名；只撤销旧 pending 导入，A → B 不打断 A。
            if oldValue == nil, sessionId != nil {
                HMComposerImports.shared.cancel(for: Self.pendingDraftKey)
            } else if let oldValue, oldValue != sessionId {
                HMComposerImports.shared.cancelPending(for: oldValue)
            }
            // 删除/归档也能脱离会话，并不都经过 switchSession。
            if oldValue != sessionId { detachLocalSession() }
        }
    }
    internal var eventsTask: Task<Void, Never>?
    internal var followTask: Task<Void, Never>?
    internal var workspaceTask: Task<Void, Never>?
    internal var reconnectTask: Task<Void, Never>?
    internal var statsRefreshTask: Task<Void, Never>?
    internal var isReconnecting = false
    internal var connectionGeneration = 0
    internal var reconnectTicket: UUID?
    internal var followTargetSessionID: String?
    internal var followSubscription: FollowSubscription?
    internal var openingFollow: (subscription: FollowSubscription, task: Task<Void, Error>)?
    internal var eventsClientId: String?
    internal var localApprovals: [LocalApproval] = []
    /// 服务端已接受的审批事实：只在导航/会话 detach 时清理，绝不因连接代次变化或 clearLocalApprovals 抹掉。
    internal var acceptedApprovals: Set<ApprovalKey> = []
    internal var approvalResponseID: UUID?

    // 请求归属由发送时确定。HTTP attempt 与服务端每一步的 LLM attempt 是不同的身份。
    struct PromptScope: Equatable {
        let sessionID: String
        let navigationGeneration: Int
        let requestID = UUID().uuidString.lowercased()
        let attemptID = UUID()
    }

    struct LocalPrompt {
        enum Receipt { case waiting, accepted, failed }
        let scope: PromptScope
        let localMessageID: UUID
        let busyMode: BusyEnterMode?
        let startedAt: Date
        let afterSeq: Int
        let afterTurn: Int
        let hadBaseline: Bool
        var message: ChatMessage
        var draft: ChatDraft
        var draftTextRevision: Int
        var textBeforeRollback: String?
        var draftRolledBack = false
        var receipt: Receipt = .waiting
        var inboxSeq: Int?
        var echoed = false
        /// 仅由匹配 rpcId 的 user/message 显式 turn 或 turn/start..turn/end 区间证明；不作暂定猜测写入。
        var turn: Int?
        var streamAttemptID: String?
        var ended = false
        var hasEvidence: Bool { inboxSeq != nil || echoed || turn != nil }
    }

    internal var promptLedger: [String: LocalPrompt] = [:]
    internal var ordinaryRequestID: String?
    internal var busyRequest: PromptScope?
    internal var promptErrorID: String?
    internal var draftTextRevisions: [String: Int] = [:]
    /// 单飞忙发仍拥有原前缀的请求。破坏过前缀即撤销所有权，重打同文不能重新认领。
    internal var busyDraftClaim: PromptScope?
    internal var localRun = LocalRun()
    internal var stateCheckTask: Task<Void, Never>?
    internal var stateCheckID: UUID?
    internal var idleStateSamples = 0
    internal var lastIdleStateCursor: Int?
    internal var promptLookupTask: Task<Void, Never>?
    internal var assistantRevision = 0
    internal var streamAttempt: StreamAttempt?
    internal var settlementTimeout: Task<Void, Never>?
    internal var settlementReconnectCount = 0
    internal var streamBaselineFailures = 0
    internal var turnEndDates: [Int: Date] = [:]
    internal var liveAssistantId: UUID? {
        didSet { liveFlowRevision &+= 1 }
    }
    internal var activeProcessTurn: Int? {
        didSet { liveFlowRevision &+= 1 }
    }
    internal var liveThinkStepIDsByBlockIndex: [Int: String] = [:]
    internal var liveThinkRawByID: [String: String] = [:]
    internal var liveChunkToolCallIDByIndex: [Int: String] = [:]
    internal var liveChunkActiveToolCallID: String?
    /// 本机实时：只给尚未取得 seq 的流式步骤/正文记录到达顺序；落定后一律以原始事件 seq 为准。
    internal var officialLiveOrderByStepID: [String: Int] = [:] {
        didSet { liveFlowRevision &+= 1 }
    }
    internal var officialLiveOrderByReplyID: [String: Int] = [:] {
        didSet { liveFlowRevision &+= 1 }
    }
    internal var officialLiveOrderCounter = 0
    /// 本机流式 text/reasoning delta 的 75ms 合并缓冲（P0-1，与远程 appendStreamingTextDelta 同构）：
    /// applyStream 只追加缓冲；定时器/落定/切会话等边界一次性写入 messages，避免逐 token 全树重算。
    internal var pendingLocalStreamText = ""
    /// 缓冲归属的助手消息 id；nil 表示 flush 时新建气泡。捕获于缓冲首字，防止跨轮/跨会话串写。
    internal var pendingLocalStreamTarget: UUID?
    internal var pendingLocalStreamTurn: Int?
    /// 推理 delta 缓冲：相邻同 blockIndex 合并为一条，flush 时按到达顺序回放（行为等价）。
    internal var pendingLocalReasoningDeltas: [(text: String, blockIndex: Int)] = []
    internal var localStreamFlushTask: Task<Void, Never>?
    /// live flow 记忆化版本（P0-3c）：任何 live 依赖变更经 didSet 递增；同版本内只求值一次。
    internal var liveFlowRevision = 0
    internal var officialLiveFlowMemo: (revision: Int, flow: OfficialTurnFlow?)?
    /// 历史事件按有效 turn（显式 data.turn ?? 运行中 turn/start）分桶（P0-3/P0-4）：
    /// build 只扫本 turn 桶；写入处增量维护，snapshot/prepend 全量重建。
    internal var historyEventsByTurn: [Int: [JSONObject]] = [:]
    /// llm/retry、llm/retry-started、step/start、step/end 小表（到达序）：live retry chains 只扫它。
    internal var historyRetryStepEvents: [JSONObject] = [] {
        didSet { liveFlowRevision &+= 1 }
    }
    /// 每个 turn 的事件证据版本：桶内容变化即递增，只失效受影响 turn 的 flow 缓存。
    internal var historyFlowTurnRevision: [Int: Int] = [:]
    /// 分桶用的运行中 turn（最近一个带 turn 号的 turn/start）；与 build 的 currentTurn 语义一致。
    internal var historyBucketCurrentTurn: Int?
    /// 最近一个带 seq 的已追加事件 seq（O(1) 去重，等价于 historyEvents.compactMap(eventSeq).last）。
    internal var historyLastAppendedSeq: Int?
    internal var toolCalls: [String: (name: String, detail: String)] = [:]
    internal var activityIndexByCallId: [String: Int] = [:]
    internal var reasoningIndex: Int?
    /// 当前有效 follow 指向的会话 id；为空表示该次导航尚未提交或已回滚。
    internal var activeFollowSessionID: String?
    /// 最近一次完整应用（含空会话）的 follow snapshot 所属会话 id（P0-A 首帧就绪信号）。
    /// 非 @Published：由抽屉关闭门控按 16ms 轮询读取；resetHistoryState 时清 nil，旧流迟到快照不会误报就绪。
    internal var lastSnapshotAppliedSessionID: String?
    internal var turnUsage: [Int: TurnUsageTotals] = [:]
    internal var lastAssistantByTurn: [Int: UUID] = [:]
    /// 当前快照窗口 + 已向更早翻页得到的完整原始事件（按 seq 升序）；只用于重建消息/活动等派生状态。
    internal var historyEvents: [JSONObject] = []
    /// follow snapshot 的 cursor（throughSeq 截断点）；翻页请求只以它为上限，不随 live event 改写。
    internal var historyCursor: Int?
    /// 翻页版本：snapshot / 切换会话 / 新建 / 清空时递增；在途分页结果版本不符直接丢弃。
    internal var historyGeneration = 0
    internal var historyLoadToken: UUID?
    /// 本地会话导航代次：startNewSession / switchSession 开始即递增，迟到的在途写入据此放弃。
    internal var localNavigationGeneration = 0
    /// 本地导航完整提交版本：每次 startNewSession / switchSession 成功递增，供 ContentView 同步 activeChat。
    @Published internal(set) var localNavigationCommitVersion = 0
    /// 本地会话导航显式结果：completed=完整成功；superseded=被更新导航取代；failed=真实失败/早退。
    enum LocalNavigationResult {
        case completed
        case superseded
        case failed
    }
    /// 会话内 event seq → ChatMessage UUID；重建时复用，保证滚动锚点、复制状态不漂移。
    internal var historyMessageIDs: [Int: UUID] = [:]
    internal var pendingFileCalls: [String: PendingFileCall] = [:]
    internal var turnFiles: [Int: TurnFileAccumulator] = [:]
    internal var turnPresentedFiles: [Int: [TurnPresentedFile]] = [:]
    internal var didConfigure = false
    internal var configureTask: Task<Void, Never>?
    internal var defaultWorkspaceId: String?
    internal var didRunBlankCleanup = false
    /// 已移入回收站/彻底删除的会话 id：在本进程内禁止 task-8 helper 再把它们当作可复用 blank。
    internal var excludedBlankSessionIDs: Set<String> = []
    internal var draftFocusKey: String?
    static let pendingDraftKey = "__hm_pending_new_session_draft__"
    /// 历史图片缓存（attachmentId → 原始 JPEG/PNG 数据）与在途/失败标记，避免重复读取。
    internal var attachmentCache: [String: Data] = [:]
    internal var attachmentLoading: Set<String> = []
    internal var attachmentFailed: Set<String> = []

    internal struct TurnUsageTotals {
        var uncachedInput = 0
        var output = 0
        var cacheRead = 0
        var cacheWrite = 0

        var total: Int { uncachedInput + output + cacheRead + cacheWrite }
    }

    internal struct PendingFileCall {
        let turn: Int
        let name: String
        let path: String
        let newText: String?
        let noChange: Bool
    }

    internal struct TurnFileState {
        var oldText: String?
        var newText: String?
    }

    internal final class TurnFileAccumulator {
        var states: [String: TurnFileState] = [:]
        var order: [String] = []
        var textSize = 0
        var truncated = false
        var complete = false
    }

    init() { hasOfficialDeepSeekKey = ConversationStore.storedOfficialDeepSeekKeyExists() }

    var currentSessionID: String? { sessionId }
    /// 递增本地导航代次并返回新值；保证并发的会话打开/新建按最后意图生效。
    @discardableResult
    internal func nextLocalNavigationGeneration() -> Int {
        HMComposerImports.shared.cancelPending(for: currentDraftKey)
        localNavigationGeneration += 1
        detachLocalSession()
        return localNavigationGeneration
    }

    private func detachLocalSession() {
        invalidateFollow()
        followTargetSessionID = nil
        clearLocalApprovals()
        acceptedApprovals.removeAll()
        resetStreamAttempt()
        localRun = LocalRun()
        ordinaryRequestID = nil
        busyRequest = nil
        busyDraftClaim = nil
        busySendInFlight = false
        pendingBusySends.removeAll()
        promptLedger.removeAll()
        promptErrorID = nil
        idleStateSamples = 0
        lastIdleStateCursor = nil
        settlementReconnectCount = 0
        streamBaselineFailures = 0
        turnEndDates.removeAll()
        isSending = false
    }
    /// 本地导航完整成功提交：递增提交版本，供视图层与 activeChat/last-chat 对齐。
    internal func markLocalNavigationCommitted(sessionID: String) {
        guard sessionId == sessionID, activeFollowSessionID == sessionID else { return }
        localNavigationCommitVersion += 1
    }
    /// 被取代或失败的半初始化导航回滚：清 sessionId 墓碑，递增代次以允许同 id 重试。
    internal func rollbackLocalNavigation() {
        followTask?.cancel()
        activeFollowSessionID = nil
        resetHistoryState()
        sessionId = nil
        messages = []
        toolCalls = [:]
        liveAssistantId = nil
        pendingApproval = nil
        currentTitle = "新会话"
        localNavigationGeneration += 1
    }
    var workspaceForNewSession: String? { defaultWorkspaceId ?? workspaces.first?.id }
    var officialDeepSeekModels: [ModelChoice] {
        models.filter { $0.provider == OfficialDeepSeekProvider.id }
    }
    var currentPermissionDisplayName: String {
        if let match = permissionOptions.first(where: { $0.value == currentPermission }) { return match.name }
        return ConversationStore.permissionDisplayName(value: currentPermission, fallback: currentPermission)
    }

}

/// 兼容旧引用；新代码统一使用 `ConversationStore`。
typealias ChatStore = ConversationStore
