import Foundation
import Combine

@MainActor
final class ConversationStore: ObservableObject {
    /// 统一后端入口的身份与能力；本批本机路径固定为 localDSH，命令面保持原有 DSH 逻辑不变。
    let backend: any AgentBackend = LocalDSHBackend()
    var backendKind: BackendKind { backend.kind }
    var capabilities: AgentCapabilities { backend.capabilities }

    @Published internal(set) var messages: [ChatMessage] = []
    @Published internal(set) var isSending = false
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
    @Published internal(set) var processGroupsByTurn: [Int: ConversationActivityGroup] = [:]
    internal var officialFlowCache: [Int: OfficialTurnFlow] = [:]
    internal var officialFlowCacheKey = ""
    @Published internal(set) var turnStartedAt: Date?
    @Published internal(set) var turnEndedAt: Date?
    @Published internal(set) var lastTurnFailed = false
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
    internal var sessionId: String?
    internal var eventsTask: Task<Void, Never>?
    internal var followTask: Task<Void, Never>?
    internal var workspaceTask: Task<Void, Never>?
    internal var reconnectTask: Task<Void, Never>?
    internal var statsRefreshTask: Task<Void, Never>?
    internal var isReconnecting = false
    internal var eventsClientId: String?
    internal var liveAssistantId: UUID?
    internal var activeProcessTurn: Int?
    internal var liveThinkStepIDsByBlockIndex: [Int: String] = [:]
    internal var liveThinkRawByID: [String: String] = [:]
    internal var liveChunkToolCallIDByIndex: [Int: String] = [:]
    internal var liveChunkActiveToolCallID: String?
    /// 本机实时：只给尚未取得 seq 的流式步骤/正文记录到达顺序；落定后一律以原始事件 seq 为准。
    internal var officialLiveOrderByStepID: [String: Int] = [:]
    internal var officialLiveOrderByReplyID: [String: Int] = [:]
    internal var officialLiveOrderCounter = 0
    internal var toolCalls: [String: (name: String, detail: String)] = [:]
    internal var activityIndexByCallId: [String: Int] = [:]
    internal var reasoningIndex: Int?
    /// 当前有效 follow 指向的会话 id；为空表示该次导航尚未提交或已回滚。
    internal var activeFollowSessionID: String?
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
        localNavigationGeneration += 1
        return localNavigationGeneration
    }
    /// 本地导航完整成功提交：递增提交版本，供视图层与 activeChat/last-chat 对齐。
    internal func markLocalNavigationCommitted(sessionID: String) {
        activeFollowSessionID = sessionID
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
