import Foundation
import Combine
import SwiftUI
import UIKit

enum RemoteModelCatalogState: Equatable {
    case idle
    case loading
    case ready
    case unavailable(String)
}

/// 远程会话的统一 store（路线 B / M2a）：复用同一个泛型 `ChatView` 展示远程只读历史 + 文本发送/停止 + SSE 实时流。
/// - 历史基线来自 `RemoteHistoryStore`（2.8s 轮询停用，仅保留 load/refresh 兜底）；
/// - 实时 overlay 来自 `/api/mobile/v1/session/stream` 的 v2 逐帧解密事件（仅消费正文相关事件）；
/// - 所有状态变更在 MainActor；本类不持有或打印任何设备凭据/密钥/明文日志。
@MainActor
final class RemoteConversationStore: ObservableObject, ConversationStoreProtocol {

    /// 本地乐观用户消息（等流里的 user/message 确认后移除）。
    struct OptimisticSend: Identifiable, Equatable {
        let clientMessageId: String
        let text: String
        let message: ChatMessage
        /// 发送时已知的最大 seq：历史行落位时据此把无 seq 的用户气泡放到下一轮 assistant 之前。
        let boundarySeq: Int?

        var id: String { clientMessageId }
    }

    internal struct PendingRetry: Equatable {
        let text: String
        let clientMessageId: String
        var images: [Data] = []
        var files: [PendingFileAttachment] = []
    }

    internal struct ActivityStepDetailOverlay {
        var state: String?
        var name: String?
        var text: String?
        var argsRaw: String?
        var output: String?
        var errorText: String?
        var diffs: [ConversationFileDiff]
        var truncated: Bool
        var live: Bool
    }

    internal enum StreamApplyResult: Equatable {
        case applied
        /// `resync-required` 且 `final: true`：流正常收尾，只需按当前游标重连，不丢 live/草稿/历史。
        case reconnectOnly
        case resyncRequired
    }

    internal let profile: ConnectionProfile
    internal let history: RemoteHistoryStore
    /// App 根级持有的远程草稿存储（仅内存）：页面 pop / 切 Tab / 重进会话仍按 profile.id + sessionID 恢复。
    internal let draftStore: RemoteChatDraftStore
    private var cancellables = Set<AnyCancellable>()
    internal var client: AIHubDirectClient?

    // MARK: 可发布状态（协议 + 实时 overlay）

    /// 首屏 load 完成（无论成功或失败）后置 true；用于区分「正在加载」与「已加载但为空/出错」。
    @Published internal(set) var isReady = false
    @Published internal(set) var isSending = false {
        didSet {
            guard oldValue != isSending else { return }
            // Lifecycle 的权威历史终态也可能先于 SSE 收口，随后会清掉 75ms 缓冲。
            if !isSending {
                let endedAt = streamingDraftTurn.flatMap { terminalTurnEndedAt[$0] }
                sealStreamingReply(turn: streamingDraftTurn, endSeq: nil, at: endedAt ?? turnEndedAt)
            }
            rebuildMessagesSnapshot()
        }
    }
    /// 生成中已受理（`session/send` 回执 accepted，mode=queue/steer）、尚未在对话流中落位的发送。
    /// 仅用于底部待发条展示与对账；不改当前回复的 isSending / streamingDraft* / activeSend 状态。
    @Published internal(set) var pendingBusySends: [PendingBusySend] = []
    /// 远程 `session/queue` 帧的权威待发项（仅 `placement == queued`；steering 只是回执不进行）。
    /// 与本地乐观 `pendingBusySends` 按 clientMessageId 对账：命中后本地项被消费，队列项取代它显示/操作。
    @Published internal(set) var queuedBusyItems: [AIHubQueuedMessage] = []
    /// 队列动作（编辑/撤回/提前插话）在途项 id；同一时间只允许一个，nil 表示空闲。
    @Published internal(set) var busyQueueActionItemID: String?
    /// 当前连接已收到权威 `session/queue` 帧（队列基线就绪）：未连接/重连/异常/resync 窗口为 false，队列动作区据此隐藏。
    @Published internal(set) var isQueueFeedReady = false
    /// 远程忙时发送请求在途（上传/等待回执）；与当前回复的 isSending 相互独立。
    @Published internal(set) var busySendInFlight = false
    /// 远程会话默认的生成中发送方式（由 RemoteChatView 跟随 AppSettings.effectiveRemoteBusyEnterMode 同步；输入栏胶囊可临时覆盖本次）。
    @Published var busyEnterMode: BusyEnterMode = .queue
    /// 繁忙发送对账基线：clientMessageId → 受理时已知最大 seq（文本兜底匹配只认基线之后的新消息）。
    internal var busySendBaselineSeq: [String: Int] = [:]
    /// 队列动作（queue/update）在途令牌：resync/取消后作废，旧 Task 返回不得改写新队列状态或错误。
    internal var busyQueueActionToken: UUID?
    /// 最近一次队列动作写入 `transientErrorText` 的文案：下一次成功/新动作只清自己写的错误，不误清其他错误。
    internal var lastBusyQueueErrorText: String?
    /// steer 打断的旧 turn 基线：旧轮迟到的 turn/end 不得关闭已开始的新轮流式状态。
    internal var steerInterruptBaselineTurn: Int?
    @Published internal(set) var optimisticSends: [OptimisticSend] = [] {
        didSet { if oldValue != optimisticSends { rebuildMessagesSnapshot() } }
    }
    @Published internal(set) var liveMessages: [ChatMessage] = [] {
        didSet {
            guard oldValue != liveMessages else { return }
            if !sealedReplies.isEmpty {
                let remaining = Set(liveMessages.map(\.id))
                let removed = Set(sealedReplies.keys).subtracting(remaining)
                for id in removed { sealedReplies.removeValue(forKey: id) }
                removeOfficialReplies(removed)
            }
            if !unsequencedUserBoundarySeq.isEmpty || !liveUserClientMessageIDs.isEmpty {
                let remaining = Set(liveMessages.map(\.id))
                unsequencedUserBoundarySeq = unsequencedUserBoundarySeq.filter { remaining.contains($0.key) }
                liveUserClientMessageIDs = liveUserClientMessageIDs.filter { remaining.contains($0.key) }
            }
            rebuildMessagesSnapshot()
        }
    }
    /// 只有真实消息才使用 sourceSeq。流式正文的事件区间只用于定位与对账。
    struct ReplyWindow {
        let id: UUID
        let firstSeq: Int?
        let afterSeq: Int
        let precedingIDs: Set<UUID>
        var endSeq: Int?
        var nextSeq: Int?
        var historyReplyID: UUID?
        var sawEmptyMessage = false
        /// assistant/message 的落定事件 seq：历史项可按 seq 精确对应，避免误认同轮中间助手。
        var finalSeq: Int?
        /// assistant/message 的 wire message id：历史项 id 可直接对应时优先使用。
        var finalWireID: String?

        var position: Int { firstSeq ?? endSeq ?? afterSeq }
    }

    internal var streamingReply: ReplyWindow?
    internal var sealedReplies: [UUID: ReplyWindow] = [:]
    /// 无 seq 的 live 用户行 → 发送/到达时已知的最大 seq（仅用于历史行之间定位，不参与消息身份）。
    internal var unsequencedUserBoundarySeq: [UUID: Int] = [:]
    /// 无 seq 的 live 用户行 → clientMessageId（历史确认后按 cid 对账删除）。
    internal var liveUserClientMessageIDs: [UUID: String] = [:]
    internal var replyBoundarySeq: Int?
    internal var latestTurnEventSeq: Int?
    /// 已被下一次 start 取代、但还没有收到 end 的最高明确轮号。
    internal var supersededTurn: Int?
    internal var lastLiveAssistantID: UUID?
    /// 当前 turn 最近一次落定 assistant/message 的最终 ID（turn/end 挂 tail/footer 用，不取过期步骤）。
    internal var currentTurnFinalAssistantID: UUID?

    @Published internal(set) var streamingDraftText = "" {
        didSet { if oldValue != streamingDraftText { rebuildMessagesSnapshot() } }
    }
    /// 远程 text-delta 的 75ms 合并缓冲：快输出按批刷新，避免逐 token 触发 @Published 刷屏。
    internal var pendingStreamingText = ""
    internal var streamingTextFlushTask: Task<Void, Never>?
    @Published internal(set) var turnStartedAt: Date?
    @Published internal(set) var turnEndedAt: Date?
    @Published internal(set) var lastTurnFailed = false
    @Published internal(set) var activityItems: [ActivityItem] = []
    @Published internal(set) var transientErrorText: String?
    /// 底部用量统计条/明细弹层：官方 session/stats projections（与 ConversationStore 同解析口径）。
    @Published internal(set) var sessionStats = SessionStatsSummary()
    /// 默认乐观：尝试发送/停止；遇 403 permission-denied 降级 `.aiHubReadOnly`（不自动重试，保留草稿）。
    @Published internal(set) var capabilities: AgentCapabilities = .aiHubWritable
    /// 远程模型目录（GET session/models）与会话当前选择；不影响发送/停止/流/历史状态机。
    @Published internal(set) var models: [ModelChoice] = []
    @Published internal(set) var selectedModel: ModelChoice?
    @Published internal(set) var selectedEffort: String?
    @Published internal(set) var modelCatalogState: RemoteModelCatalogState = .idle
    @Published internal(set) var modelErrorText: String?
    /// 团队开关与只读任务板由 stats 基线和 SSE 整帧共同驱动。
    @Published internal(set) var teamEnabled = false
    @Published internal(set) var sharedTaskBoard: SharedTaskBoard?
    @Published internal(set) var goalObservations: [GoalObservation] = []
    /// 远程 Goal/Todo 投影（build 135）：stats 基线 + SSE `session/projection` 整帧覆盖；切会话/resync 清空。
    @Published internal(set) var goal: SessionGoal?
    @Published internal(set) var todos: [SessionTodoItem] = []
    /// 投影状态机（seq 单调/基线先后/动作令牌）；持久状态以它为准，再同步到上面的 @Published。
    internal var goalProjection = AIHubGoalProjectionState()
    /// 远程 Agent 权限（`/permission` 命令桥接；异步加载不阻塞 isReady，仅真实数据非空才显示）。
    @Published internal(set) var remotePermissionValue: String = ""
    @Published internal(set) var remotePermissionOptions: [PermissionOption] = []
    @Published internal(set) var remotePermissionErrorText: String?
    /// 被动异步读取失败：只记诊断不长期挂卡片，避免与用户主动切换的真实错误混淆。
    @Published internal(set) var remotePermissionLoadErrorText: String?
    @Published internal(set) var remotePermissionBusy = false
    /// 真实 Agent 预设目录（GET /agent-presets）与当前会话预设；旧宿主为空时诚实隐藏模式入口。
    @Published internal(set) var remoteAgentPresets: [AgentPresetOption] = []
    @Published internal(set) var remoteSelectedPreset: String = ""
    @Published internal(set) var remoteAgentPresetError: String?

    // MARK: - 远程审批 / 提问卡（SSE 挂起；作答或结算后清空）

    /// 远程审批卡：插件 SSE `approval/requested` 挂起；`approval/resolved` 或作答成功后清空。
    @Published internal(set) var pendingApproval: ApprovalInfo?
    /// 审批正在提交中（按钮禁用）。
    @Published internal(set) var isRespondingApproval = false
    /// 审批作答失败（409 not-pending / 403 / 网络）的真实错误；保留卡片期间展示，不静默清卡。
    @Published internal(set) var approvalErrorText: String?
    /// 远程提问卡：插件 SSE `question/requested` 挂起；`question/resolved` 或作答成功后清空。
    @Published internal(set) var pendingQuestion: PendingQuestionRequest?
    /// 提问正在提交中（按钮禁用）。
    @Published internal(set) var isRespondingQuestion = false
    /// 提问作答失败（409 not-pending / 400 bad-request / 网络）的真实错误；保留卡片期间展示。
    @Published internal(set) var questionErrorText: String?

    // 在途作答令牌：绑定本次提交的会话与卡身份。旧 Task 返回后据此判定是否仍能影响当前卡，
    // 避免换卡/resync 后旧请求的 accepted 清掉新卡、旧失败/defer 写错错误或复位新卡的 busy。
    struct ApprovalRespondToken: Equatable {
        let id: UUID
        let sessionID: String
        let rpcID: String
        let approvalID: String
    }
    struct QuestionRespondToken: Equatable {
        let id: UUID
        let sessionID: String
        let rpcID: String
    }
    internal var approvalRespondToken: ApprovalRespondToken?
    internal var questionRespondToken: QuestionRespondToken?

    /// 由 RemoteChatView 注入的 input/在线/归档门控；nil 表示不额外限制（兼容独立使用 store）。
    var remotePermissionGate: (() -> String?)?

    // MARK: 内部状态

    internal var fallbackMessageIDs: [String: UUID] = [:]
    internal var seqMessageIDs: [Int: UUID] = [:]
    /// 记录 `seqMessageIDs[seq]` 归属的历史项 id：同一 seq 出现多条历史行（消息 + 结构化行）时避免 UUID 冲突。
    internal var seqMessageIDOwners: [Int: String] = [:]
    // MARK: 时间线派生缓存（仅在真实输入变更时重建；getter 只读）
    /// 可见历史项（已过滤 /permission 等内部命令），与 history.items 同序。
    internal var timelineHistory: [RemoteHistoryItem] = []
    /// 历史项映射出的消息（含 metadata 行 tail/footer），顺序与 timelineHistory 对齐。
    internal var timelineHistoryMessages: [ChatMessage] = []
    internal var timelineMessageIndexByItemID: [String: Int] = [:]
    internal var timelineMessageIDs: Set<UUID> = []
    internal var timelineBaselineSeqs: Set<Int> = []
    internal var timelineBaselineClientIDs: Set<String> = []
    internal var timelineItemsByAttachmentID: [String: Set<String>] = [:]
    /// 每个 turn 的 metadata 行 id（最后一条带正文的助手行）与无 turn 助手正文行集合。
    internal var metadataRowIDByTurn: [Int: String] = [:]
    internal var metadataUntaggedTextRowIDs: Set<String> = []
    /// `messages` 的完整快照：历史基线 + live + 乐观 + 流式草稿；getter 直接返回，不在读取时重建。
    internal var messagesSnapshot: [ChatMessage] = []
    /// 只读索引：UUID → 历史项，以及本帧应显示元数据的行 id；供 `conversationRow(for:)` O(1) 查找。
    internal var historyItemByMessageID: [UUID: RemoteHistoryItem] = [:]
    internal var metadataRowIDsCache: Set<String> = []
    /// 按官方过程 turn key 分桶的历史项（含内部命令），供 buildOfficialRemoteHistoryFlow 增量取用。
    internal var historyItemsByFlowTurn: [Int: [RemoteHistoryItem]] = [:]
    internal var dismissedErrorMessage: String?
    internal var streamNoticeText: String?
    internal var activeSendClientMessageID: String?
    internal let fileRetainerToken = UUID()
    internal var pendingRetry: PendingRetry? {
        didSet {
            // 集中兜底所有赋值点（含 ActivityProcess/Lifecycle 直接置 nil）：同步外部 URL 引用并清理孤儿暂存文件。
            let newFiles = pendingRetry?.files ?? []
            draftStore.setExternalRetainer(fileRetainerToken,
                                           urls: Set(newFiles.compactMap(\.localFileURL)))
            let oldFiles = oldValue?.files ?? []
            let removedURLs = Set(oldFiles.compactMap(\.localFileURL))
                .subtracting(newFiles.compactMap(\.localFileURL))
            let removedFiles = oldFiles.filter { file in
                guard let url = file.localFileURL else { return false }
                return removedURLs.contains(url)
            }
            if !removedFiles.isEmpty { cleanupStagedFiles(removedFiles) }
        }
    }
    internal var sendTask: PendingSendTask?
    internal var didHandOffActiveSend = false
    internal var activeRestoreSnapshot: RemoteChatDraftStore.Submission?
    /// 当前发送附带的远程文件草稿快照；失败/取消恢复时与文字、图片一起回填，成功受理后清理本地暂存副本。
    internal var activeRestoreFiles: [PendingFileAttachment] = []
    internal var stopRequestInFlight = false
    /// 远程历史翻页请求在途（同一时间只允许一个历史请求；与 `history.isLoadingOlder` 一起驱动顶部“加载中”）。
    @Published internal var olderLoadInFlight = false
    /// 轮次跳转批量翻页在途：期间暂存分页、抑制逐页发布，结束时合并发布一次。
    internal var jumpBatchActive = false
    /// 过程块详情/补页缓存变更信号（只用于驱动 SwiftUI 重算；数据在下方的私有字典/集合）。
    @Published internal(set) var activityRevision = 0
    /// 实时思考正文节流刷新信号（高频 reasoning delta 不直接 bumpActivityRevision，避免清缓存/高频重绘）。
    @Published internal(set) var liveReasoningRevision = 0
    internal var reasoningDisplayDirty = false
    internal var reasoningDisplayFlushTask: Task<Void, Never>?
    internal var rawLiveActivityGroup: ConversationActivityGroup? {
        didSet { if oldValue?.turn != rawLiveActivityGroup?.turn { rebuildMessagesSnapshot() } }
    }
    internal var officialLiveTimeline: OfficialTurnTimeline?
    internal var officialLivePendingStartIndex: Int?
    internal var officialLiveToolArgsByCallID: [String: String] = [:]
    internal var officialLiveLastStepNumber: Int?
    /// 当前流式思考的条目 id（live-steps 先行条目或 reasoning-delta 创建）：续写 delta / settle 合并按它定位，
    /// 不再用可重复的块 index 直接匹配，避免多步 think index 0 相撞。
    internal var officialLiveActiveReasoningID: String?
    /// 当前 assistant/message 流式期间出现过的 think 条目 id；assistant/message 全量块到达时先按 id 移除再重建。
    internal var officialLiveStreamingReasoningIDs: Set<String> = []
    internal struct OfficialHistoryFlowCacheEntry {
        let flow: OfficialTurnFlow?
        let historyRevision: Int
        let activityRevision: Int
        let liveEvidence: Bool
    }
    /// 官方过程 flow 缓存：按 turn 记录历史/活动/实时存在版本，只重建失效 turn。
    internal var officialHistoryFlowCache: [Int: OfficialHistoryFlowCacheEntry] = [:]
    internal var turnFlowHistoryRevision: [Int: Int] = [:]
    /// `turn/end` 权威收口过的最大 turn；之后迟到/重放的同 turn live 帧只可补全步骤，不得复活发送态或 running。
    internal var lastEndedLiveTurn: Int?
    /// 权威历史/收口事件确认过的终态 turn 集合与终态 kind（completed/aborted/error/max-tokens/interrupted/forked）。
    internal var terminalLiveTurns: Set<Int> = []
    internal var historyTerminalTurns: Set<Int> = []
    internal var terminalTurnKinds: [Int: String] = [:]
    internal var terminalTurnEndedAt: [Int: Date] = [:]
    /// 翻页或增量刷新期间可能连续收到多个收尾事件；只补一次最新水位，不并发取消原请求。
    internal var pendingHistoryRefresh = false
    internal var stepDetailCache: [String: ActivityStepDetailOverlay] = [:]
    internal var stepDetailLoadingKeys: Set<String> = []
    internal var stepDetailErrors: [String: String] = [:]
    /// 远程历史图片真实字节与加载状态（只驱动 SwiftUI 重算，不记录图片字节日志）。
    @Published internal(set) var attachmentRevision = 0
    internal var remoteAttachmentCache: [String: Data] = [:]
    internal var remoteAttachmentLoading: Set<String> = []
    internal var remoteAttachmentFailed: Set<String> = []
    internal var remoteAttachmentTasks: [String: Task<Void, Never>] = [:]
    internal var attachmentRequestEpoch = UUID()
    internal var olderStepsByTurn: [Int: [ConversationActivityStep]] = [:]
    internal var olderStepsHasMoreByTurn: [Int: Bool] = [:]
    internal var olderStepsTotalCountByTurn: [Int: Int] = [:]
    internal var olderStepsLoadingTurns: Set<Int> = []
    internal var olderStepsErrorsByTurn: [Int: String] = [:]
    internal var activityRequestEpoch = UUID()
    internal var liveChunkToolCallIDByIndex: [Int: String] = [:]
    internal var liveChunkActiveToolCallID: String?
    internal var postTurnRefreshTask: Task<Void, Never>?
    internal var statsTask: Task<Void, Never>?
    internal var statsGeneration = UUID()
    internal var statsSessionID: String?
    internal var modelCatalogTask: Task<Void, Never>?
    internal var permissionTask: Task<Void, Never>?

    // 仅内存诊断环：只记事件类型/序号/turn/状态机字段，绝不记录正文、附件、路径、URL、凭据或 APIKey。
    internal let diagnosticStartedAt = Date()
    internal var diagnosticSequence = 0
    internal var diagnosticEntries: [String] = []
    internal let diagnosticEntryLimit = 200
    internal var diagnosticCurrentEventFlags: [String] = []

    internal var streamTask: Task<Void, Never>? {
        didSet {
            // stopStreaming 在页面离开时使令牌失效。流内部重连不会替换外层任务。
            if streamTask == nil, oldValue != nil { discardReplyWindows() }
        }
    }
    internal var streamTaskToken = UUID()
    internal var streamCursor = 0
    internal var streamingDraftMessageID: UUID? {
        didSet {
            guard oldValue != streamingDraftMessageID else { return }
            streamingReply = nil
            rebuildMessagesSnapshot()
        }
    }
    internal var streamingDraftTurn: Int? {
        didSet { if oldValue != streamingDraftTurn { rebuildMessagesSnapshot() } }
    }
    internal var hasFinalAssistantForCurrentTurn = false {
        didSet { if oldValue != hasFinalAssistantForCurrentTurn { rebuildMessagesSnapshot() } }
    }

    /// 当前 store 生命周期内的本地图片缓存：只缓存本次会话发出的图片像素，历史重进/切会话无缓存时仍走占位。
    internal var localSentImagesByClientID: [String: [ChatImageAttachment]] = [:]
    internal var localSentImagesBySeq: [Int: [ChatImageAttachment]] = [:]
    internal static let maxOutboundImages = 20
    internal static let inlineImageByteLimit = 1_500_000

    internal static let reconnectNotice = "实时连接中断，正在重连…"

    init(profile: ConnectionProfile, session: RemoteSessionRow, drafts: RemoteChatDraftStore) {
        self.profile = profile
        self.draftStore = drafts
        let history = RemoteHistoryStore(profile: profile, session: session)
        self.history = history
        drafts.settled
            .sink { [weak self] key in
                guard let self, self.currentDraftKey == key else { return }
                self.objectWillChange.send()
            }
            .store(in: &cancellables)
        history.objectWillChange
            .sink { [weak self] _ in
                guard let self, !self.jumpBatchActive else { return }
                self.objectWillChange.send()
            }
            .store(in: &cancellables)
        history.$items
            .sink { [weak self] items in
                self?.historyItemsDidChange(items)
            }
            .store(in: &cancellables)
    }

    var sessionID: String { history.sessionID }

}
