import Foundation
import Combine

/// 路线 B 第 1 批：聊天界面（ChatView 及其子视图）实际消费的 store 能力协议。
///
/// 仅声明视图读取的状态（只读 `{ get }`）与视图发起的命令；不声明 `@Published`、不要求具体类、
/// 不包含会话/供应商/网搜/回收站/工作台等管理界面专用的本机 DSH 能力。
/// `ConversationStore`（本机）通过空扩展显式遵循；后续远程 `RemoteConversationStore` 也应实现本协议，
/// 以便将 `ChatView` 及子视图泛型化为 `Store: ConversationStoreProtocol`。
/// 属性只要求 getter：当前聊天视图没有任何 `$store.` / `$chat.` 投影绑定；写入一律经命令方法。
@MainActor
protocol ConversationStoreProtocol: ObservableObject {

    // MARK: - 会话状态（只读）

    var currentSessionID: String? { get }
    var currentTitle: String { get }
    var isReady: Bool { get }
    var isSending: Bool { get }
    var messages: [ChatMessage] { get }
    /// messages 的内容版本（P0-B）：任何写入（append / 下标修改 / 整体替换）都递增；非 @Published，
    /// 视图不因它本身重绘，只作时间线快照缓存的失效依据；默认实现 0（如远程草稿 store）。
    var messagesRevision: Int { get }
    /// 活动/过程派生版本（flow 缓存失效依据）：远程 `activityRevision`、本机 `historySnapshotVersion`；
    /// 默认 0（草稿 store）。时间线 plan 缓存把它纳入 key，避免懒加载步骤/详情只改活动数据时仍读旧 flow。
    var processActivityRevision: Int { get }
    var errorText: String? { get }
    /// 是否允许本机专属的聊天能力（例如工作台入口）；远程只读后端可为 false。
    var capabilities: AgentCapabilities { get }
    /// 新建会话草稿页（本机/远程）显示同一张共享欢迎页；既有远程会话保持原空态。
    var showsNewSessionWelcome: Bool { get }
    /// 草稿页诚实禁用原因（只读/离线/零工作区/旧宿主）；nil 表示可正常新建。
    var welcomeDisabledReason: String? { get }
    /// 草稿页模式/工作区/建议任务控件是否禁用（发送中或连接受限）。
    var welcomeControlsDisabled: Bool { get }
    /// 草稿尚未落地会话、无法读取/选择模型时隐藏模型胶囊，不放假「选择模型」入口。
    var hidesModelChip: Bool { get }
    /// 新建会话草稿尚未落地 sessionID 时允许 composer 发送（首次发送才创建会话）。
    var canSendWithoutSessionID: Bool { get }
    /// 草稿已发起首次创建（session/new 已发出或已返回）：锁定工作区/预设选择，避免与已创建会话不匹配。
    var welcomeSelectionLocked: Bool { get }
    /// 既有远程会话无法真实读取/切换 Agent 预设时隐藏 composer 的模式胶囊，不放假当前档。
    var hidesAgentChip: Bool { get }
    /// 草稿无权限切换入口时隐藏 composer 的权限胶囊，不放假按钮。
    var hidesPermissionChip: Bool { get }

    // MARK: - 轮次 / 审批 / 活动过程（只读）

    var pendingApproval: ApprovalInfo? { get }
    var isRespondingApproval: Bool { get }
    /// 审批作答失败（409 not-pending / 403 / 网络）时保留卡片并显示的真实错误；无错误为 nil。
    var approvalErrorText: String? { get }
    var lastTurnFailed: Bool { get }
    var turnStartedAt: Date? { get }
    var turnEndedAt: Date? { get }
    var activityItems: [ActivityItem] { get }

    /// 远程提问卡：当前等待作答的一批题；本地/无提问为 nil。
    var pendingQuestion: PendingQuestionRequest? { get }
    var isRespondingQuestion: Bool { get }
    /// 提问作答失败（409/400/网络）时保留卡片并显示的真实错误；无错误为 nil。
    var questionErrorText: String? { get }

    // MARK: - 历史分页状态（只读）

    var hasMoreHistory: Bool { get }
    var isLoadingOlderHistory: Bool { get }
    /// 翻页请求当前是否会被 store 拒绝（例如远程 refresh/首次加载/轮询占用了历史状态）。
    /// 用于把“未发起”与“真空页”分开，避免误记空页退避/暂停连续补页。
    var isOlderHistoryStoreBusy: Bool { get }
    var olderHistoryError: String? { get }
    var pendingBusySends: [PendingBusySend] { get }
    var busySendInFlight: Bool { get }
    var busyEnterMode: BusyEnterMode { get }
    /// 远程 `session/queue` 权威待发队列项（仅 `placement == queued`）；本机/草稿默认空。
    var queuedBusyItems: [AIHubQueuedMessage] { get }
    /// 队列动作（编辑/撤回/提前插话）在途项 id；同一时间一个，nil 表示空闲。
    var busyQueueActionItemID: String? { get }
    /// 队列动作是否可用：远程需实时流已连接（`session/queue` 在线）且能力位允许；本机/草稿默认 false。
    var busyQueueActionsAvailable: Bool { get }

    // MARK: - 权限 / 模型 / 预设 / 团队（只读）

    var permissionOptions: [PermissionOption] { get }
    var currentPermission: String { get }
    var currentPermissionDisplayName: String { get }
    var models: [ModelChoice] { get }
    var selectedModel: ModelChoice? { get }
    var selectedEffort: String? { get }
    var agentPresets: [AgentPresetOption] { get }
    var agentPresetError: String? { get }
    var selectedPreset: String { get }
    var slashCommands: [SlashCommandOption] { get }
    var teamEnabled: Bool { get }
    /// 有真实投影才开放；这两个只读入口不要求 input、canManageTeam 或 canEditGoal。
    var sharedTaskBoard: SharedTaskBoard? { get }
    var canOpenSharedTasks: Bool { get }
    var goalObservations: [GoalObservation] { get }
    var hasObservedGoalHistory: Bool { get }

    // MARK: - 会话列表 / 统计 / 目标待办（只读）

    var sessions: [SessionRow] { get }
    var workspaces: [WorkspaceRow] { get }
    var workspaceForNewSession: String? { get }
    var sessionStats: SessionStatsSummary { get }
    var goal: SessionGoal? { get }
    var todos: [SessionTodoItem] { get }

    // MARK: - 草稿状态（只读辅助）

    var currentDraftKey: String { get }
    func draftText(for key: String) -> String
    /// 只在外部替换正文时换代，键盘连续编辑（含 marked text）保持同一代。
    func draftInputGeneration(for key: String) -> UInt64
    func draftImages(for key: String) -> [PendingImageAttachment]
    func draftFiles(for key: String) -> [PendingFileAttachment]

    // MARK: - 展示与翻页差异（远程覆写；本机保持原行为）

    /// 是否使用显式单页翻更早历史（顶部下拉松手 / 点击按钮）；本机仍用自动预取 + 16 行窗口。
    var usesExplicitOlderHistoryLoading: Bool { get }
    /// 是否渲染独立的本轮 ActivityBlock；远程本轮仅实时正文，历史活动组内嵌在富行里。
    var showsLiveActivityBlock: Bool { get }
    /// 过程块设置作用域（本机 `.local`，远程一律 `.remote`）。
    var activityDisplayBackend: ActivityDisplayBackend { get }
    /// 当前实时/最新轮的过程组（运行中 ActivityBlock 专用；历史行由消息/映射携带）。
    var liveActivityGroup: ConversationActivityGroup? { get }
    /// 官方四级过程展示（时间线 DTO）：历史轮按 turn 读取，实时轮单独读取。
    var officialLiveTurnFlow: OfficialTurnFlow? { get }
    func officialTurnFlow(forTurn turn: Int) -> OfficialTurnFlow?
    /// 可选富行映射：非 nil 时 ChatView 直接用共享 `ConversationRowView` 渲染该行（本机默认 nil）。
    func conversationRow(for message: ChatMessage) -> ConversationRow?
    /// 历史最终助手行要挂载的该 turn 过程组（已显示/运行中的实时块不重复挂；本机按 turn 实现）。
    func activityGroup(for message: ChatMessage) -> ConversationActivityGroup?
    /// 远程 `turn-steps` 加载更早步骤（本机无分页，空实现）。
    func loadMoreActivitySteps(for group: ConversationActivityGroup) async
    /// 远程 `/session/step` 懒加载某步详情并回写缓存（本机详情已内联，空实现）。
    func loadActivityStepDetail(_ step: ConversationActivityStep, turn: Int?) async
    /// 远程文件状态（`/session/artifacts`）；本机元数据不用远程路径，默认报未接入。
    func fetchRemoteArtifactInfo(path: String) async throws -> AIHubRemoteArtifactInfo
    /// 远程文件下载到 App 临时目录并返回该临时副本 URL；本机默认报未接入。
    func downloadRemoteArtifact(path: String) async throws -> URL

    // MARK: - 草稿命令

    /// 程序填入（欢迎页、斜杠命令等）与当前原生输入控件的编辑必须分开。
    func setDraftText(_ text: String, for key: String?)
    func editDraftText(_ text: String, for key: String)
    func appendDraftImages(_ images: [PendingImageAttachment], for key: String?)
    func removeDraftImage(id: UUID, for key: String?)
    func appendDraftFiles(_ files: [PendingFileAttachment], for key: String?)
    func removeDraftFile(id: UUID, for key: String?)
    func clearDraft(for key: String?)
    func noteDraftFocus(for key: String)
    func consumeDraftFocus(for key: String) -> Bool

    // MARK: - 发送 / 停止 / 命令 / 审批

    func send(_ rawText: String, images: [Data], busyMode: BusyEnterMode?)
    func cancelCurrentTurn()
    /// 编辑一条已排队消息（`session/queue/update` kind=edit）；返回是否已受理，失败保留真实错误。
    @discardableResult
    func editQueuedBusyItem(id: String, text: String) async -> Bool
    /// 撤回一条已排队消息（kind=remove）；返回是否已受理，失败保留真实错误。
    @discardableResult
    func removeQueuedBusyItem(id: String) async -> Bool
    /// 把一条已排队消息提前插话（kind=steer）；仅运行中可用，失败保留真实错误。
    @discardableResult
    func steerQueuedBusyItem(id: String) async -> Bool
    func executeSlashCommand(_ line: String, images: [Data]) async -> SlashCommandResult
    func respondApproval(allow: Bool)
    func respondQuestion(_ answers: [UserQuestionAnswerItem])
    func setPermission(_ value: String) async
    func dismissError()

    // MARK: - 历史 / 预设 / 模型 / 团队命令

    /// true 表示分页取得进展（抓到页、游标前进或历史项变化），不保证新增可见行；到头看 hasMoreHistory，忙、取消或无进展返回 false。
    func loadOlderHistory() async -> Bool
    func refreshAgentPresets() async
    func refreshSlashCommands() async
    func switchPreset(_ preset: String) async
    func selectModel(_ choice: ModelChoice, effort: String?) async
    func setTeamEnabled(_ enabled: Bool) async
    func refreshTeamProjection()

    // MARK: - 会话入口与目标命令

    @discardableResult
    func startNewSession(in workspace: WorkspaceRow?) async -> Bool
    /// ChatView 内「新建工作区」sheet（AddWorkspaceView）需要；本机走官方 workspace/create + rename。
    func createWorkspace(title: String) async throws -> WorkspaceRow
    func pauseGoal() async throws
    func resumeGoal() async throws
    func editGoal(objective: String) async throws
    func clearGoal() async throws
}

/// 本地默认：本机 DSH 不实现远程提问卡，读为空态、作答为空操作；`ConversationStore` 无需覆写。
extension ConversationStoreProtocol {
    var messagesRevision: Int { 0 }
    var processActivityRevision: Int { 0 }
    var isOlderHistoryStoreBusy: Bool { isLoadingOlderHistory }
    var approvalErrorText: String? { nil }
    var pendingQuestion: PendingQuestionRequest? { nil }
    var isRespondingQuestion: Bool { false }
    var questionErrorText: String? { nil }
    func respondQuestion(_ answers: [UserQuestionAnswerItem]) { }
    var showsNewSessionWelcome: Bool { false }
    var welcomeDisabledReason: String? { nil }
    var welcomeControlsDisabled: Bool { false }
    var hidesModelChip: Bool { false }
    var canSendWithoutSessionID: Bool { false }
    var welcomeSelectionLocked: Bool { false }
    var hidesAgentChip: Bool { false }
    var hidesPermissionChip: Bool { false }
    var sharedTaskBoard: SharedTaskBoard? { nil }
    var canOpenSharedTasks: Bool { sharedTaskBoard != nil }
    var goalObservations: [GoalObservation] { [] }
    var hasObservedGoalHistory: Bool { !goalObservations.isEmpty }
    func refreshTeamProjection() { }
    var queuedBusyItems: [AIHubQueuedMessage] { [] }
    var busyQueueActionItemID: String? { nil }
    var busyQueueActionsAvailable: Bool { false }
    @discardableResult
    func editQueuedBusyItem(id: String, text: String) async -> Bool { false }
    @discardableResult
    func removeQueuedBusyItem(id: String) async -> Bool { false }
    @discardableResult
    func steerQueuedBusyItem(id: String) async -> Bool { false }
}

/// 本机 DSH 实现显式遵循统一聊天界面协议（零行为改动；原有 `ConversationStore` 成员全部保留）。
extension ConversationStore: ConversationStoreProtocol {
    var usesExplicitOlderHistoryLoading: Bool { false }
    // 本机发送中/忙发在途时 loadOlderHistory 会直接返回 false；手动下拉与重试同样视为“未发起”。
    var isOlderHistoryStoreBusy: Bool {
        isLoadingOlderHistory || !pendingBusySends.isEmpty || busySendInFlight
    }
    var showsLiveActivityBlock: Bool { true }
    func conversationRow(for message: ChatMessage) -> ConversationRow? { nil }
    func fetchRemoteArtifactInfo(path: String) async throws -> AIHubRemoteArtifactInfo {
        throw ArtifactRemoteFileError.serviceUnavailable
    }
    func downloadRemoteArtifact(path: String) async throws -> URL {
        throw ArtifactRemoteFileError.serviceUnavailable
    }
}
