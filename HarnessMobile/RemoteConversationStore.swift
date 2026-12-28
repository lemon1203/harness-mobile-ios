import Combine
import Foundation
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
        let restoreImages: [PendingImageAttachment]

        var id: String { clientMessageId }
    }

    private struct PendingRetry: Equatable {
        let text: String
        let clientMessageId: String
        var images: [Data] = []
        var files: [PendingFileAttachment] = []
    }

    private struct ActivityStepDetailOverlay {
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

    private enum StreamApplyResult: Equatable {
        case applied
        /// `resync-required` 且 `final: true`：流正常收尾，只需按当前游标重连，不丢 live/草稿/历史。
        case reconnectOnly
        case resyncRequired
    }

    private let profile: ConnectionProfile
    private let history: RemoteHistoryStore
    /// App 根级持有的远程草稿存储（仅内存）：页面 pop / 切 Tab / 重进会话仍按 profile.id + sessionID 恢复。
    private let draftStore: RemoteChatDraftStore
    private var cancellables = Set<AnyCancellable>()
    private var client: AIHubDirectClient?

    // MARK: 可发布状态（协议 + 实时 overlay）

    /// 首屏 load 完成（无论成功或失败）后置 true；用于区分「正在加载」与「已加载但为空/出错」。
    @Published private(set) var isReady = false
    @Published private(set) var isSending = false {
        didSet { if oldValue != isSending { rebuildMessagesSnapshot() } }
    }
    @Published private(set) var optimisticSends: [OptimisticSend] = [] {
        didSet { if oldValue != optimisticSends { rebuildMessagesSnapshot() } }
    }
    @Published private(set) var liveMessages: [ChatMessage] = [] {
        didSet { if oldValue != liveMessages { rebuildMessagesSnapshot() } }
    }
    @Published private(set) var streamingDraftText = "" {
        didSet { if oldValue != streamingDraftText { rebuildMessagesSnapshot() } }
    }
    /// 远程 text-delta 的 75ms 合并缓冲：快输出按批刷新，避免逐 token 触发 @Published 刷屏。
    private var pendingStreamingText = ""
    private var streamingTextFlushTask: Task<Void, Never>?
    @Published private(set) var turnStartedAt: Date?
    @Published private(set) var turnEndedAt: Date?
    @Published private(set) var lastTurnFailed = false
    @Published private(set) var activityItems: [ActivityItem] = []
    @Published private(set) var transientErrorText: String?
    /// 底部用量统计条/明细弹层：官方 session/stats projections（与 ConversationStore 同解析口径）。
    @Published private(set) var sessionStats = SessionStatsSummary()
    /// 默认乐观：尝试发送/停止；遇 403 permission-denied 降级 `.aiHubReadOnly`（不自动重试，保留草稿）。
    @Published private(set) var capabilities: AgentCapabilities = .aiHubWritable
    /// 远程模型目录（GET session/models）与会话当前选择；不影响发送/停止/流/历史状态机。
    @Published private(set) var models: [ModelChoice] = []
    @Published private(set) var selectedModel: ModelChoice?
    @Published private(set) var selectedEffort: String?
    @Published private(set) var modelCatalogState: RemoteModelCatalogState = .idle
    @Published private(set) var modelErrorText: String?
    /// 远程会话智能体团队协作开关（来自 `/session/stats` projections.agentTeam.enabled）。
    @Published private(set) var teamEnabled = false
    /// 远程 Agent 权限（`/permission` 命令桥接；异步加载不阻塞 isReady，仅真实数据非空才显示）。
    @Published private(set) var remotePermissionValue: String = ""
    @Published private(set) var remotePermissionOptions: [PermissionOption] = []
    @Published private(set) var remotePermissionErrorText: String?
    /// 被动异步读取失败：只记诊断不长期挂卡片，避免与用户主动切换的真实错误混淆。
    @Published private(set) var remotePermissionLoadErrorText: String?
    @Published private(set) var remotePermissionBusy = false

    // MARK: - 远程审批 / 提问卡（SSE 挂起；作答或结算后清空）

    /// 远程审批卡：插件 SSE `approval/requested` 挂起；`approval/resolved` 或作答成功后清空。
    @Published private(set) var pendingApproval: ApprovalInfo?
    /// 审批正在提交中（按钮禁用）。
    @Published private(set) var isRespondingApproval = false
    /// 审批作答失败（409 not-pending / 403 / 网络）的真实错误；保留卡片期间展示，不静默清卡。
    @Published private(set) var approvalErrorText: String?
    /// 远程提问卡：插件 SSE `question/requested` 挂起；`question/resolved` 或作答成功后清空。
    @Published private(set) var pendingQuestion: PendingQuestionRequest?
    /// 提问正在提交中（按钮禁用）。
    @Published private(set) var isRespondingQuestion = false
    /// 提问作答失败（409 not-pending / 400 bad-request / 网络）的真实错误；保留卡片期间展示。
    @Published private(set) var questionErrorText: String?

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
    private var approvalRespondToken: ApprovalRespondToken?
    private var questionRespondToken: QuestionRespondToken?

    /// 由 RemoteChatView 注入的 input/在线/归档门控；nil 表示不额外限制（兼容独立使用 store）。
    var remotePermissionGate: (() -> String?)?

    // MARK: 内部状态

    private var fallbackMessageIDs: [String: UUID] = [:]
    private var seqMessageIDs: [Int: UUID] = [:]
    /// 记录 `seqMessageIDs[seq]` 归属的历史项 id：同一 seq 出现多条历史行（消息 + 结构化行）时避免 UUID 冲突。
    private var seqMessageIDOwners: [Int: String] = [:]
    // MARK: 时间线派生缓存（仅在真实输入变更时重建；getter 只读）
    /// 可见历史项（已过滤 /permission 等内部命令），与 history.items 同序。
    private var timelineHistory: [RemoteHistoryItem] = []
    /// 历史项映射出的消息（含 metadata 行 tail/footer），顺序与 timelineHistory 对齐。
    private var timelineHistoryMessages: [ChatMessage] = []
    private var timelineMessageIndexByItemID: [String: Int] = [:]
    private var timelineMessageIDs: Set<UUID> = []
    private var timelineBaselineSeqs: Set<Int> = []
    private var timelineBaselineClientIDs: Set<String> = []
    private var timelineItemsByAttachmentID: [String: Set<String>] = [:]
    /// 每个 turn 的 metadata 行 id（最后一条带正文的助手行）与无 turn 助手正文行集合。
    private var metadataRowIDByTurn: [Int: String] = [:]
    private var metadataUntaggedTextRowIDs: Set<String> = []
    /// `messages` 的完整快照：历史基线 + live + 乐观 + 流式草稿；getter 直接返回，不在读取时重建。
    private var messagesSnapshot: [ChatMessage] = []
    /// 只读索引：UUID → 历史项，以及本帧应显示元数据的行 id；供 `conversationRow(for:)` O(1) 查找。
    private var historyItemByMessageID: [UUID: RemoteHistoryItem] = [:]
    private var metadataRowIDsCache: Set<String> = []
    /// 按官方过程 turn key 分桶的历史项（含内部命令），供 buildOfficialRemoteHistoryFlow 增量取用。
    private var historyItemsByFlowTurn: [Int: [RemoteHistoryItem]] = [:]
    private var dismissedErrorMessage: String?
    private var streamNoticeText: String?
    private var activeSendClientMessageID: String?
    private var pendingRetry: PendingRetry?
    private var sendTask: Task<Void, Never>?
    private var didHandOffActiveSend = false
    private var activeRestoreSnapshot: (clientMessageId: String, text: String, images: [PendingImageAttachment])?
    /// 当前发送附带的远程文件草稿快照；失败/取消恢复时与文字、图片一起回填，成功受理后清理本地暂存副本。
    private var activeRestoreFiles: [PendingFileAttachment] = []
    private var stopRequestInFlight = false
    /// 远程历史翻页请求在途（同一时间只允许一个历史请求；与 `history.isLoadingOlder` 一起驱动顶部“加载中”）。
    @Published private var olderLoadInFlight = false
    /// 轮次跳转批量翻页在途：期间暂存分页、抑制逐页发布，结束时合并发布一次。
    private var jumpBatchActive = false
    /// 过程块详情/补页缓存变更信号（只用于驱动 SwiftUI 重算；数据在下方的私有字典/集合）。
    @Published private(set) var activityRevision = 0
    /// 实时思考正文节流刷新信号（高频 reasoning delta 不直接 bumpActivityRevision，避免清缓存/高频重绘）。
    @Published private(set) var liveReasoningRevision = 0
    private var reasoningDisplayDirty = false
    private var reasoningDisplayFlushTask: Task<Void, Never>?
    private var rawLiveActivityGroup: ConversationActivityGroup? {
        didSet { if oldValue?.turn != rawLiveActivityGroup?.turn { rebuildMessagesSnapshot() } }
    }
    private var officialLiveTimeline: OfficialTurnTimeline?
    private var officialLivePendingStartIndex: Int?
    private var officialLiveToolArgsByCallID: [String: String] = [:]
    private var officialLiveLastStepNumber: Int?
    private struct OfficialHistoryFlowCacheEntry {
        let flow: OfficialTurnFlow?
        let historyRevision: Int
        let activityRevision: Int
        let liveEvidence: Bool
    }
    /// 官方过程 flow 缓存：按 turn 记录历史/活动/实时存在版本，只重建失效 turn。
    private var officialHistoryFlowCache: [Int: OfficialHistoryFlowCacheEntry] = [:]
    private var turnFlowHistoryRevision: [Int: Int] = [:]
    /// `turn/end` 权威收口过的最大 turn；之后迟到/重放的同 turn live 帧只可补全步骤，不得复活发送态或 running。
    private var lastEndedLiveTurn: Int?
    /// 权威历史/收口事件确认过的终态 turn 集合与终态 kind（completed/aborted/error/max-tokens/interrupted/forked）。
    private var terminalLiveTurns: Set<Int> = []
    private var historyTerminalTurns: Set<Int> = []
    private var terminalTurnKinds: [Int: String] = [:]
    private var terminalTurnEndedAt: [Int: Date] = [:]
    private var pendingAuthoritativeRefreshAfterOlderLoad = false
    private var stepDetailCache: [String: ActivityStepDetailOverlay] = [:]
    private var stepDetailLoadingKeys: Set<String> = []
    private var stepDetailErrors: [String: String] = [:]
    /// 远程历史图片真实字节与加载状态（只驱动 SwiftUI 重算，不记录图片字节日志）。
    @Published private(set) var attachmentRevision = 0
    private var remoteAttachmentCache: [String: Data] = [:]
    private var remoteAttachmentLoading: Set<String> = []
    private var remoteAttachmentFailed: Set<String> = []
    private var remoteAttachmentTasks: [String: Task<Void, Never>] = [:]
    private var attachmentRequestEpoch = UUID()
    private var olderStepsByTurn: [Int: [ConversationActivityStep]] = [:]
    private var olderStepsHasMoreByTurn: [Int: Bool] = [:]
    private var olderStepsTotalCountByTurn: [Int: Int] = [:]
    private var olderStepsLoadingTurns: Set<Int> = []
    private var olderStepsErrorsByTurn: [Int: String] = [:]
    private var activityRequestEpoch = UUID()
    private var liveChunkToolCallIDByIndex: [Int: String] = [:]
    private var liveChunkActiveToolCallID: String?
    private var postTurnRefreshTask: Task<Void, Never>?
    private var statsTask: Task<Void, Never>?
    private var statsGeneration = UUID()
    private var statsSessionID: String?
    private var modelCatalogTask: Task<Void, Never>?
    private var permissionTask: Task<Void, Never>?

    // 仅内存诊断环：只记事件类型/序号/turn/状态机字段，绝不记录正文、附件、路径、URL、凭据或 APIKey。
    private let diagnosticStartedAt = Date()
    private var diagnosticSequence = 0
    private var diagnosticEntries: [String] = []
    private let diagnosticEntryLimit = 200
    private var diagnosticCurrentEventFlags: [String] = []

    private var streamTask: Task<Void, Never>?
    private var streamTaskToken = UUID()
    private var streamCursor = 0
    private var streamingDraftMessageID: UUID? {
        didSet { if oldValue != streamingDraftMessageID { rebuildMessagesSnapshot() } }
    }
    private var streamingDraftTurn: Int? {
        didSet { if oldValue != streamingDraftTurn { rebuildMessagesSnapshot() } }
    }
    private var hasFinalAssistantForCurrentTurn = false {
        didSet { if oldValue != hasFinalAssistantForCurrentTurn { rebuildMessagesSnapshot() } }
    }

    /// 当前 store 生命周期内的本地图片缓存：只缓存本次会话发出的图片像素，历史重进/切会话无缓存时仍走占位。
    private var localSentImagesByClientID: [String: [ChatImageAttachment]] = [:]
    private var localSentImagesBySeq: [Int: [ChatImageAttachment]] = [:]
    private static let maxOutboundImages = 20
    private static let inlineImageByteLimit = 1_500_000

    private static let reconnectNotice = "实时连接中断，正在重连…"

    init(profile: ConnectionProfile, session: RemoteSessionRow, drafts: RemoteChatDraftStore) {
        self.profile = profile
        self.draftStore = drafts
        let history = RemoteHistoryStore(profile: profile, session: session)
        self.history = history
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

    // MARK: - 生命周期（由 RemoteChatView 调用）

    func load() async {
        dismissedErrorMessage = nil
        await history.load()
        guard !Task.isCancelled else { return }
        if history.errorMessage == nil { clearRemoteAttachmentFailuresAndRemap() }
        startMissingRemoteAttachmentLoads(for: history.items)
        let beforeReconcile = diagnosticSnapshot()
        streamCursor = max(streamCursor, history.lastSeq)
        reconcileOptimisticWithHistory()
        reconcileRuntimeStateWithAuthoritativeHistory("load")
        appendDiagnostic("load done \(diagnosticHistorySummary()) before[\(beforeReconcile)] after[\(diagnosticSnapshot())]")
        if !isReady { isReady = true }
        scheduleStatsRefresh()
        // 目录加载不阻塞 isReady / 首屏历史；失败只记录在模型状态里，不破坏会话。
        startModelCatalogLoad(fresh: false)
    }

    func refreshRemote() async {
        // 同一时间只允许一个历史请求：翻页在途时不并发刷新（避免 beginOperation 取消在途翻页）。
        guard !olderLoadInFlight else {
            pendingAuthoritativeRefreshAfterOlderLoad = true
            diagnosticFlag("refreshDeferred(olderLoad)")
            scheduleStatsRefresh()
            reconcileRuntimeStateWithAuthoritativeHistory("refresh-deferred")
            appendDiagnostic("refreshRemote deferred olderLoad=1 \(diagnosticHistorySummary()) \(diagnosticSnapshot())")
            return
        }
        dismissedErrorMessage = nil
        let beforeReconcile = diagnosticSnapshot()
        await history.refresh()
        guard !Task.isCancelled else { return }
        if history.errorMessage == nil { clearRemoteAttachmentFailuresAndRemap() }
        startMissingRemoteAttachmentLoads(for: history.items)
        streamCursor = max(streamCursor, history.lastSeq)
        reconcileOptimisticWithHistory()
        reconcileRuntimeStateWithAuthoritativeHistory("refreshRemote")
        appendDiagnostic("refreshRemote done \(diagnosticHistorySummary()) before[\(beforeReconcile)] after[\(diagnosticSnapshot())]")
        if !isReady { isReady = true }
        scheduleStatsRefresh()
        startModelCatalogLoad(fresh: true)
    }

    // MARK: - 远程模型目录 / 切换（仅会话级，不修改电脑默认）

    /// 轻量显式触发：仅在门控允许时发一次裸 `/permission`，不随每次 refresh 重复发送命令。
    func startRemotePermissionLoad() {
        let sid = sessionID
        guard !sid.isEmpty else { return }
        permissionTask?.cancel()
        permissionTask = Task { @MainActor [weak self] in
            await self?.loadRemotePermission(sessionID: sid)
        }
    }

    /// 主动读取当前会话权限（使用 makeClient() 调用 RemotePermissionSupport.load）；门控不满足时直接返回。
    func loadRemotePermission() async {
        await loadRemotePermission(sessionID: sessionID)
    }

    private func loadRemotePermission(sessionID sid: String) async {
        if let blocked = remotePermissionGate?() {
            remotePermissionLoadErrorText = blocked
            return
        }
        do {
            let client = try makeClient()
            let snapshot = try await RemotePermissionSupport.load(client: client, sessionId: sid)
            try Task.checkCancellation()
            guard sessionID == sid else { return }
            remotePermissionValue = snapshot.value
            remotePermissionOptions = snapshot.options
            remotePermissionErrorText = nil
            remotePermissionLoadErrorText = nil
            appendDiagnostic("permission loaded options=\(snapshot.options.count)")
        } catch is CancellationError {
            return
        } catch {
            guard sessionID == sid else { return }
            remotePermissionLoadErrorText = errorMessage(of: error)
            appendDiagnostic("permission load failed \(diagnosticErrorSummary(error))")
        }
    }

    /// 切换当前会话权限（使用 makeClient() 调用 RemotePermissionSupport.set）；成功用返回值更新真实状态。
    func setRemotePermission(_ value: String) async {
        guard !remotePermissionBusy else { return }
        if let blocked = remotePermissionGate?() {
            remotePermissionErrorText = blocked
            return
        }
        let sid = sessionID
        guard !sid.isEmpty else {
            remotePermissionErrorText = "远程会话尚未就绪，无法切换权限。"
            return
        }
        guard !isSending else {
            remotePermissionErrorText = "正在生成，停止后可切换权限。"
            return
        }
        remotePermissionBusy = true
        remotePermissionErrorText = nil
        remotePermissionLoadErrorText = nil
        defer { remotePermissionBusy = false }
        do {
            let client = try makeClient()
            let snapshot = try await RemotePermissionSupport.set(client: client, sessionId: sid, value: value)
            try Task.checkCancellation()
            guard sessionID == sid else { return }
            remotePermissionValue = snapshot.value
            remotePermissionOptions = snapshot.options
            remotePermissionErrorText = nil
            remotePermissionLoadErrorText = nil
            appendDiagnostic("permission set ok options=\(snapshot.options.count)")
        } catch is CancellationError {
            return
        } catch {
            guard sessionID == sid else { return }
            remotePermissionErrorText = errorMessage(of: error)
            appendDiagnostic("permission set failed \(diagnosticErrorSummary(error))")
        }
    }

    var remotePermissionName: String {
        guard !remotePermissionValue.isEmpty else { return "" }
        if let hit = remotePermissionOptions.first(where: { $0.value == remotePermissionValue }) {
            return hit.name
        }
        return ConversationStore.permissionDisplayName(value: remotePermissionValue, fallback: remotePermissionValue)
    }

    /// 异步读取 session/models；不阻塞 load()/isReady，失败保留当前显示并记录真实错误。
    func startModelCatalogLoad(fresh: Bool = false) {
        modelCatalogTask?.cancel()
        let sid = sessionID
        guard !sid.isEmpty else { return }
        if models.isEmpty { modelCatalogState = .loading }
        modelCatalogTask = Task { @MainActor [weak self] in
            await self?.loadModelCatalog(fresh: fresh, sessionID: sid)
        }
    }

    private func loadModelCatalog(fresh: Bool, sessionID sid: String) async {
        do {
            let client = try makeClient()
            let reply = try await client.sessionModels(sessionId: sid, fresh: fresh)
            try Task.checkCancellation()
            guard sessionID == sid else { return }
            guard (reply["ok"] as? Bool) != false else { throw AIHubDirectError.invalidResponse }
            applyModelCatalog(reply)
            appendDiagnostic("models loaded count=\(models.count)")
        } catch is CancellationError {
            return
        } catch {
            guard sessionID == sid else { return }
            if models.isEmpty {
                modelCatalogState = .unavailable(errorMessage(of: error))
            }
            appendDiagnostic("models load failed \(diagnosticErrorSummary(error))")
        }
    }

    private func applyModelCatalog(_ reply: JSONObject) {
        var choices: [ModelChoice] = []
        for group in reply["groups"] as? [JSONObject] ?? [] {
            let provider = (group["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !provider.isEmpty else { continue }
            let rawProviderName = (group["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let providerName = rawProviderName.isEmpty ? provider : rawProviderName
            for raw in group["models"] as? [JSONObject] ?? [] {
                let modelID = (raw["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !modelID.isEmpty else { continue }
                let rawName = (raw["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let name = rawName.isEmpty ? modelID : rawName
                let reasoning = raw["reasoning"] as? JSONObject
                var efforts: [String] = []
                var seenEfforts = Set<String>()
                for item in reasoning?["efforts"] as? [JSONObject] ?? [] {
                    let rawID = (item["id"] as? String ?? item["name"] as? String ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !rawID.isEmpty, seenEfforts.insert(rawID).inserted else { continue }
                    efforts.append(rawID)
                }
                let rawDefault = (reasoning?["defaultEffort"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                choices.append(ModelChoice(provider: provider,
                                           providerName: providerName,
                                           model: modelID,
                                           name: name,
                                           efforts: efforts,
                                           defaultEffort: rawDefault.isEmpty ? nil : rawDefault))
            }
        }
        models = choices

        let current = (reply["current"] as? JSONObject) ?? (reply["defaultModel"] as? JSONObject)
        let provider = (current?["provider"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (current?["model"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawEffort = (current?["reasoningEffort"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let effort = rawEffort.isEmpty ? nil : rawEffort
        if !provider.isEmpty, !model.isEmpty {
            if let match = choices.first(where: { $0.provider == provider && $0.model == model }) {
                selectedModel = match
                selectedEffort = effort ?? match.defaultEffort
            } else {
                // 当前模型不在返回目录里：保留真实 provider/model 作展示，不伪造目录项或 provider 名称。
                selectedModel = ModelChoice(provider: provider,
                                            providerName: provider,
                                            model: model,
                                            name: model,
                                            efforts: effort.map { [$0] } ?? [],
                                            defaultEffort: effort)
                selectedEffort = effort
            }
        } else if let first = choices.first {
            selectedModel = first
            selectedEffort = first.defaultEffort
        } else {
            selectedModel = nil
            selectedEffort = nil
        }
        modelCatalogState = choices.isEmpty ? .unavailable("远程电脑没有返回可切换的模型。") : .ready
        modelErrorText = nil
    }

    /// 对话页 header 用：目录已加载时优先会话当前选择；未加载/失败时回退历史真实最新模型，不猜默认值。
    var headerModelDisplayName: String? {
        if let selected = selectedModel?.name.trimmingCharacters(in: .whitespacesAndNewlines), !selected.isEmpty {
            return selected
        }
        return latestModelDisplayName
    }

    /// 统计只随首屏/权威刷新/生成收口拉取，不跟每个 token 走；迟到响应按 sessionID + 代次丢弃，失败保留旧值或空态。
    private func scheduleStatsRefresh(delayMilliseconds: Int = 0) {
        diagnosticFlag("stats(\(delayMilliseconds)ms)")
        statsTask?.cancel()
        let sid = sessionID
        let generation = UUID()
        statsGeneration = generation
        statsTask = Task { @MainActor [weak self] in
            if delayMilliseconds > 0 {
                do {
                    try await Task.sleep(for: .milliseconds(delayMilliseconds))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, let self,
                  self.sessionID == sid,
                  self.statsGeneration == generation else { return }
            do {
                let client = try self.makeClient()
                let projections = try await client.sessionStats(sessionId: sid)
                guard !Task.isCancelled,
                      self.sessionID == sid,
                      self.statsGeneration == generation,
                      self.statsSessionID == nil || self.statsSessionID == sid else { return }
                self.sessionStats = ConversationStore.parseSessionStats(projections)
                self.applyTeamProjection(projections)
                self.statsSessionID = sid
                self.reconcileRuntimeStateWithAuthoritativeHistory("stats")
            } catch is CancellationError {
                // 被更新的请求或取消取代。
            } catch {
                // 统计是辅助信息：保留已有值（或空态），不打断聊天、不写错误横幅。
            }
        }
    }

    /// 仅当 host 在 projections 中返回 `agentTeam` 键时开启 canManageTeam，旧宿主诚实隐藏该行。
    private func applyTeamProjection(_ projections: JSONObject) {
        var updated = capabilities
        if let agentTeam = projections["agentTeam"] as? JSONObject {
            updated.canManageTeam = true
            teamEnabled = (agentTeam["enabled"] as? Bool) ?? false
        } else {
            updated.canManageTeam = false
            teamEnabled = false
        }
        capabilities = updated
    }

    // MARK: - 权威终态跟踪 / 运行态对账 / 末尾诊断环

    private static let terminalLifecycleKinds: Set<String> = [
        "completed", "aborted", "error", "max-tokens", "interrupted", "forked",
    ]

    /// 仅接受明确终态；running/缺失/未知不算，且不会覆盖同轮已记录的终态。
    private func canonicalTerminalKind(_ raw: String?) -> String? {
        let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return Self.terminalLifecycleKinds.contains(value) ? value : nil
    }

    /// 终态 → 过程组 lifecycle：aborted/interrupted/forked 统一 stopped（失败态），其余保留可读 kind。
    private func mappedTerminalLifecycleState(_ kind: String) -> String {
        switch kind {
        case "completed": return "completed"
        case "error": return "error"
        case "max-tokens": return "max-tokens"
        default: return "stopped"
        }
    }

    /// 该 turn 是否已被权威历史/终态事件收口：显式终态集合命中，或不超过已知最大终态 turn E。
    private func isFinishedTurnNumber(_ turn: Int) -> Bool {
        if terminalLiveTurns.contains(turn) { return true }
        if let ended = lastEndedLiveTurn, turn <= ended { return true }
        return false
    }

    private func markTurnTerminal(turn: Int, kind: String, endedAt: Date? = nil) {
        let canonical = canonicalTerminalKind(kind) ?? (kind == "completed" ? "completed" : "error")
        terminalLiveTurns.insert(turn)
        terminalTurnKinds[turn] = canonical
        if let endedAt { terminalTurnEndedAt[turn] = endedAt }
        lastEndedLiveTurn = max(lastEndedLiveTurn ?? turn, turn)
    }

    /// 每轮 history.load/refresh 后从权威条目只按 `item.turn + turnLifecycleState` 种终态（running 不覆盖终态）。
    @discardableResult
    private func seedTerminalTurnsFromAuthoritativeHistory() -> (turn: Int, kind: String, endedAt: Date?)? {
        var latest: (turn: Int, kind: String, seq: Int, endedAt: Date?)?
        for item in history.items {
            guard let turn = item.turn,
                  let kind = canonicalTerminalKind(item.turnLifecycleState) else { continue }
            let endedAt = normalizedDate(item.time)
            terminalLiveTurns.insert(turn)
            historyTerminalTurns.insert(turn)
            // 同一轮若已有 explicit terminal 不被后到的 running/缺省覆盖；终态之间以更晚条目为准。
            terminalTurnKinds[turn] = kind
            if let endedAt { terminalTurnEndedAt[turn] = endedAt }
            lastEndedLiveTurn = max(lastEndedLiveTurn ?? turn, turn)
            if latest == nil
                || turn > (latest?.turn ?? turn)
                || (turn == (latest?.turn ?? turn) && item.seq >= (latest?.seq ?? item.seq)) {
                latest = (turn, kind, item.seq, endedAt)
            }
        }
        return latest.map { ($0.turn, $0.kind, $0.endedAt) }
    }

    /// 权威对账：只在明确终态且不存在更高 turn 的新活动/未决乐观发送时清运行态；
    /// 新 turn/更高 live 证据始终保留。清 raw 后 UI 会自动改用权威历史里的已完成过程组。
    private func reconcileRuntimeStateWithAuthoritativeHistory(_ reason: String) {
        let before = diagnosticSnapshot()
        let historySummary = diagnosticHistorySummary()
        let latestTerminal = seedTerminalTurnsFromAuthoritativeHistory()
        let highestHistoryTurn = history.items.compactMap(\.turn).max()
        let highestLiveTurn = liveMessages.compactMap(\.turn).max()
        let runtimeTurns = [rawLiveActivityGroup?.turn, streamingDraftTurn].compactMap { $0 }
        let runtimeTurn = runtimeTurns.max()
        var outcome = "noop"

        if let runtimeTurn {
            if isFinishedTurnNumber(runtimeTurn) {
                let kind = terminalTurnKinds[runtimeTurn]
                    ?? (runtimeTurn == latestTerminal?.turn ? latestTerminal?.kind : nil)
                    ?? "completed"
                closeRuntimeForTerminal(turn: runtimeTurn,
                                        kind: kind,
                                        endedAt: terminalTurnEndedAt[runtimeTurn] ?? latestTerminal?.endedAt)
                outcome = "closedActive turn=\(runtimeTurn) kind=\(kind)"
            } else {
                outcome = "keptActive turn=\(runtimeTurn) E=\(lastEndedLiveTurn.map(String.init) ?? "-")"
            }
        } else if let terminal = latestTerminal,
                  optimisticSends.isEmpty,
                  activeSendClientMessageID == nil {
            let higherHistory = highestHistoryTurn.map { $0 > terminal.turn } ?? false
            let higherLive = highestLiveTurn.map { $0 > terminal.turn } ?? false
            let freshUnstartedSend = isSending && optimisticSends.isEmpty
                && activeSendClientMessageID == nil && rawLiveActivityGroup == nil
                && streamingDraftMessageID != nil && streamingDraftTurn == nil
                && turnStartedAt == nil && !hasFinalAssistantForCurrentTurn
            if higherHistory || higherLive {
                outcome = "keptNewerTurn history=\(highestHistoryTurn.map(String.init) ?? "-") live=\(highestLiveTurn.map(String.init) ?? "-") terminal=\(terminal.turn)"
            } else if freshUnstartedSend {
                outcome = "keptFreshUnstartedSend terminal=\(terminal.turn)"
            } else if isSending || rawLiveActivityGroup != nil || streamingDraftTurn != nil
                        || streamingDraftMessageID != nil || hasVisibleOrPendingStreamingText
                        || hasFinalAssistantForCurrentTurn {
                let kind = terminalTurnKinds[terminal.turn] ?? terminal.kind
                closeRuntimeForTerminal(turn: terminal.turn, kind: kind, endedAt: terminal.endedAt)
                outcome = "closedLatest turn=\(terminal.turn) kind=\(kind)"
            } else {
                outcome = "alreadyIdle terminal=\(terminal.turn):\(terminal.kind)"
            }
        } else if !optimisticSends.isEmpty || activeSendClientMessageID != nil {
            outcome = "keptPendingSend optimistic=\(optimisticSends.count) active=\(activeSendClientMessageID != nil ? 1 : 0)"
        }

        let after = diagnosticSnapshot()
        appendDiagnostic("reconcile \(reason) \(historySummary) highestHistory=\(highestHistoryTurn.map(String.init) ?? "-") highestLive=\(highestLiveTurn.map(String.init) ?? "-") outcome=\(outcome) before[\(before)] after[\(after)]")
    }

    /// 收口当前运行态：只清 sending/draft/live 组；最终消息保持在 liveMessages 或权威 history 中。
    private func closeRuntimeForTerminal(turn: Int, kind: String, endedAt: Date?) {
        markTurnTerminal(turn: turn, kind: kind, endedAt: endedAt)
        let canonical = terminalTurnKinds[turn] ?? canonicalTerminalKind(kind) ?? "error"
        isSending = false
        lastTurnFailed = canonical != "completed"
        turnEndedAt = endedAt ?? turnEndedAt ?? Date()
        resetStreamingDraftText()
        streamingDraftMessageID = nil
        streamingDraftTurn = nil
        hasFinalAssistantForCurrentTurn = false
        activeSendClientMessageID = nil
        didHandOffActiveSend = false
        activeRestoreSnapshot = nil
        activeRestoreFiles = []
        sendTask = nil
        if let raw = rawLiveActivityGroup, raw.turn == nil || (raw.turn ?? 0) <= turn {
            if historyTerminalTurns.contains(turn) {
                // 权威历史已含该轮终态：清 live 覆盖层，直接改用历史里的已完成过程组与终态元数据。
                rawLiveActivityGroup = nil
            } else {
                // 只有实时 turn/end 证据（历史可能尚未落盘）：就地按终态收口 live 组，避免过程块消失。
                var group = raw
                let completed = canonical == "completed"
                for index in group.steps.indices {
                    let stepState = ConversationActivitySupport.normalizedState(group.steps[index].state)
                    if stepState == nil || stepState == "running" {
                        group.steps[index].state = completed ? "ok" : "stopped"
                    }
                }
                group.lifecycleState = mappedTerminalLifecycleState(canonical)
                group.stayOpen = !completed
                group.stepsTruncated = false
                group.stepsLoadingMore = false
                group.stepsLoadError = nil
                group.stepCount = max(group.stepCount, group.steps.count)
                rawLiveActivityGroup = group
            }
            liveChunkToolCallIDByIndex.removeAll()
            liveChunkActiveToolCallID = nil
            bumpActivityRevision()
        }
    }

    // MARK: 诊断环（紧凑、无正文/密钥）

    private func appendDiagnostic(_ message: String) {
        diagnosticSequence &+= 1
        let elapsed = Int(Date().timeIntervalSince(diagnosticStartedAt) * 1000)
        diagnosticEntries.append("#\(diagnosticSequence) +\(elapsed)ms \(message)")
        if diagnosticEntries.count > diagnosticEntryLimit {
            diagnosticEntries.removeFirst(diagnosticEntries.count - diagnosticEntryLimit)
        }
    }

    private func diagnosticFlag(_ flag: String) {
        if !diagnosticCurrentEventFlags.contains(flag) {
            diagnosticCurrentEventFlags.append(flag)
        }
    }

    private func diagnosticSnapshot() -> String {
        let rawTurn = rawLiveActivityGroup?.turn.map(String.init) ?? "-"
        let rawLife = rawLiveActivityGroup?.lifecycleState ?? "-"
        let rawSteps = rawLiveActivityGroup?.steps.count ?? 0
        return "send=\(isSending ? 1 : 0) raw=\(rawTurn):\(rawLife):\(rawSteps) lastEnd=\(lastEndedLiveTurn.map(String.init) ?? "-") terms=\(terminalLiveTurns.count) pending=\(optimisticSends.count) activeSend=\(activeSendClientMessageID != nil ? 1 : 0) handoff=\(didHandOffActiveSend ? 1 : 0) draft=\(streamingDraftMessageID != nil ? 1 : 0) draftTurn=\(streamingDraftTurn.map(String.init) ?? "-") final=\(hasFinalAssistantForCurrentTurn ? 1 : 0)"
    }

    private func diagnosticHistorySummary() -> String {
        var latestTerminal: (turn: Int, state: String, seq: Int)?
        var latestLifecycle: (turn: Int, state: String, seq: Int)?
        for item in history.items {
            if let raw = item.turnLifecycleState, !raw.isEmpty {
                let candidate = (item.turn ?? -1, raw.lowercased(), item.seq)
                if latestLifecycle == nil || candidate.0 > (latestLifecycle?.turn ?? -1)
                    || (candidate.0 == latestLifecycle?.turn && candidate.2 > (latestLifecycle?.seq ?? -1)) {
                    latestLifecycle = candidate
                }
                if canonicalTerminalKind(raw) != nil {
                    if latestTerminal == nil || candidate.0 > (latestTerminal?.turn ?? -1)
                        || (candidate.0 == latestTerminal?.turn && candidate.2 > (latestTerminal?.seq ?? -1)) {
                        latestTerminal = candidate
                    }
                }
            }
        }
        return "histItems=\(history.items.count) histMaxTurn=\(history.items.compactMap(\.turn).max().map(String.init) ?? "-") life=\(latestLifecycle.map { "\($0.turn):\($0.state)" } ?? "-") terminal=\(latestTerminal.map { "\($0.turn):\($0.state)" } ?? "-")"
    }

    private func diagnosticErrorSummary(_ error: Error) -> String {
        if let hub = error as? AIHubDirectError {
            switch hub {
            case .invalidBaseURL: return "invalidBaseURL"
            case .invalidTicket: return "invalidTicket"
            case .invalidRequest: return "invalidRequest"
            case .invalidCredentials: return "invalidCredentials"
            case .network: return "network"
            case .http(let status, let code, _, _): return "http:\(status):\(code ?? "-")"
            case .permissionDenied: return "permissionDenied"
            case .outsideAllowed: return "outsideAllowed"
            case .sessionActive: return "sessionActive"
            case .unauthorized: return "unauthorized"
            case .rateLimited: return "rateLimited"
            case .invalidResponse: return "invalidResponse"
            case .decryptionFailed: return "decryptionFailed"
            case .unsupportedCompression: return "unsupportedCompression"
            }
        }
        if error is CancellationError { return "cancelled" }
        return String(describing: type(of: error))
    }

    /// 兼容旧调用；M2a 的 RemoteChatView 不再启动 history 2.8s 轮询。
    func startPolling() { history.startPolling() }
    func stopPolling() { history.stopPolling() }

    func startStreaming() {
        guard streamTask == nil else { return }
        streamCursor = max(streamCursor, history.lastSeq)
        let token = UUID()
        streamTaskToken = token
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runStreamLoop(token: token)
            if self.streamTaskToken == token {
                self.streamTask = nil
            }
        }
        streamTask = task
    }

    func stopStreaming() {
        if streamTask != nil { appendDiagnostic("stream stop \(diagnosticSnapshot())") }
        streamTaskToken = UUID()
        streamTask?.cancel()
        streamTask = nil
    }

    func cancel() {
        // prompt 已交给电脑端时不要取消 sendTask：让它自然收尾，避免 getDelivery 在取消态失败后误恢复草稿重发。
        // 旧 store 随页面释放，sendTask 的 [weak self] 在 store 释放后自然返回。
        if !didHandOffActiveSend {
            sendTask?.cancel()
            sendTask = nil
            didHandOffActiveSend = false
            activeRestoreSnapshot = nil
            cleanupStagedFiles(activeRestoreFiles)
            activeRestoreFiles = []
            let hadLocalSentImages = !localSentImagesByClientID.isEmpty || !localSentImagesBySeq.isEmpty
            localSentImagesByClientID.removeAll()
            localSentImagesBySeq.removeAll()
            if hadLocalSentImages { remapHistoryUserItems(all: true) }
        }
        postTurnRefreshTask?.cancel()
        postTurnRefreshTask = nil
        modelCatalogTask?.cancel()
        modelCatalogTask = nil
        permissionTask?.cancel()
        permissionTask = nil
        if jumpBatchActive {
            history.cancelOlderJumpBatch()
            jumpBatchActive = false
            olderLoadInFlight = false
        }
        pendingAuthoritativeRefreshAfterOlderLoad = false
        officialLiveTimeline = nil
        resetReasoningDisplayRefresh()
        for task in remoteAttachmentTasks.values { task.cancel() }
        remoteAttachmentTasks.removeAll()
        remoteAttachmentLoading.removeAll()
        attachmentRequestEpoch = UUID()
        officialLivePendingStartIndex = nil
        officialLiveToolArgsByCallID.removeAll()
        officialLiveLastStepNumber = nil
        appendDiagnostic("cancel \(diagnosticSnapshot())")
        statsTask?.cancel()
        statsTask = nil
        statsGeneration = UUID()
        statsSessionID = nil
        sessionStats = SessionStatsSummary()
        teamEnabled = false
        var resetCaps = capabilities
        resetCaps.canManageTeam = false
        capabilities = resetCaps
        stopStreaming()
        history.cancel()
        invalidateActivityRequests()
    }

    private func bumpActivityRevision() {
        activityRevision &+= 1
    }

    private func invalidateActivityRequests() {
        activityRequestEpoch = UUID()
        let hadLoading = !stepDetailLoadingKeys.isEmpty || !olderStepsLoadingTurns.isEmpty
        stepDetailLoadingKeys.removeAll()
        olderStepsLoadingTurns.removeAll()
        if hadLoading { bumpActivityRevision() }
    }

    private func makeClient() throws -> AIHubDirectClient {
        if let client { return client }
        guard let baseURL = profile.resolvedBaseURL else { throw AIHubDirectError.invalidBaseURL }
        guard let credentials = AIHubPairedCredentials.load(profileID: profile.id.uuidString) else {
            throw AIHubDirectError.invalidCredentials
        }
        let created = AIHubDirectClient(baseURL: baseURL, credentials: credentials)
        client = created
        return created
    }

    // MARK: - 会话状态

    var currentSessionID: String? { history.sessionID }
    var currentTitle: String { history.title }
    /// 只读展示：远程会话真实 cwd（来自 GET /session）；未取得时为 nil，不猜测路径。
    var currentDirectory: String? { history.subtitle }

    /// 一键复制的精简诊断环：最多最近 200 条，仅事件类型/seq/turn/运行态字段，不含正文、路径、凭据或密钥。
    var diagnosticLogText: String {
        var lines = diagnosticEntries
        lines.append("NOW \(diagnosticSnapshot()) \(diagnosticHistorySummary())")
        return lines.joined(separator: "\n")
    }

    /// 远程标题胶囊第二行：模式用 GET /session 的 agentPreset + 既有 HMPresetDisplay 中文映射；只读展示，不提供切换。
    var headerPresetDisplayName: String? {
        guard let raw = history.sessionDetail?.agentPreset?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return HMPresetDisplay.name(for: raw)
    }

    /// 最近一条带非空 actualModel.model 的历史项；模型名为主，provider 不抢主名、缺失不补假值。
    var latestModelDisplayName: String? {
        history.items.compactMap { item -> (seq: Int, model: String)? in
            guard let raw = item.actualModel?.model.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { return nil }
            return (seq: item.seq, model: raw)
        }
        .max(by: { $0.seq < $1.seq })?.model
    }

    var errorText: String? {
        if let transient = transientErrorText, !transient.isEmpty { return transient }
        if let modelError = modelErrorText, !modelError.isEmpty { return modelError }
        guard let message = history.errorMessage else { return nil }
        return message == dismissedErrorMessage ? nil : message
    }

    // MARK: - 流式正文 75ms 合并刷新

    private var hasVisibleOrPendingStreamingText: Bool {
        !streamingDraftText.isEmpty || !pendingStreamingText.isEmpty
    }

    private func appendStreamingTextDelta(_ text: String) {
        guard !text.isEmpty else { return }
        pendingStreamingText.append(text)
        guard streamingTextFlushTask == nil else { return }
        streamingTextFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(75))
            guard !Task.isCancelled else { return }
            self?.flushStreamingTextDelta()
        }
    }

    private func flushStreamingTextDelta() {
        streamingTextFlushTask?.cancel()
        streamingTextFlushTask = nil
        guard !pendingStreamingText.isEmpty else { return }
        streamingDraftText.append(pendingStreamingText)
        pendingStreamingText = ""
    }

    private func resetStreamingDraftText() {
        streamingTextFlushTask?.cancel()
        streamingTextFlushTask = nil
        pendingStreamingText = ""
        if !streamingDraftText.isEmpty { streamingDraftText = "" }
    }

    // MARK: - 实时思考正文节流刷新（leading + 75ms trailing）

    private func notifyReasoningDisplayChanged() {
        reasoningDisplayDirty = true
        guard reasoningDisplayFlushTask == nil else { return }
        reasoningDisplayFlushTask = Task { @MainActor [weak self] in
            self?.reasoningDisplayDirty = false
            self?.liveReasoningRevision &+= 1
            try? await Task.sleep(for: .milliseconds(75))
            guard !Task.isCancelled, let self else { return }
            self.reasoningDisplayFlushTask = nil
            if self.reasoningDisplayDirty { self.notifyReasoningDisplayChanged() }
        }
    }

    private func resetReasoningDisplayRefresh() {
        reasoningDisplayFlushTask?.cancel()
        reasoningDisplayFlushTask = nil
        reasoningDisplayDirty = false
    }

    /// 纯读快照：历史/实时/乐观/草稿任一输入变化时由对应 didSet 或 history items 增量回调重建，
    /// 视图 body、messageIDs、conversationRow 等高频读取不再全量映射 history.items，也不在 getter 写缓存。
    var messages: [ChatMessage] { messagesSnapshot }

    // MARK: - 时间线派生缓存维护（仅在真实输入变更时调用）

    private static func isHistoryImageRole(_ item: RemoteHistoryItem) -> Bool {
        item.role == "user" || item.role == "assistant"
    }

    private static func flowTurnKeys(for item: RemoteHistoryItem) -> [Int] {
        var keys: [Int] = []
        if let turn = item.turn { keys.append(turn) }
        if item.id.hasPrefix("turn-"),
           let turn = Int(item.id.dropFirst("turn-".count)),
           "turn-\(turn)" == item.id,
           !keys.contains(turn) {
            keys.append(turn)
        }
        return keys
    }

    /// 一个 turn 内最后一条带正文的助手行（同 seq 取较小 id，与原 metadataRowIDs 口径一致）。
    private static func latestAssistantTextRowID(in bucket: [RemoteHistoryItem], turn: Int) -> String? {
        var best: (id: String, seq: Int)?
        for item in bucket where item.turn == turn && item.role == "assistant" && !item.text.isEmpty {
            if let existing = best, existing.seq >= item.seq { continue }
            best = (item.id, item.seq)
        }
        return best?.id
    }

    private func historyItemsDidChange(_ items: [RemoteHistoryItem]) {
        let delta = history.lastItemsDelta
        if delta.isReset {
            rebuildTimelineFromScratch(items)
            startMissingRemoteAttachmentLoads(for: items)
        } else if deltaFlipsTimelineVisibility(delta) {
            // 既有行因更新而进出时间线（极少见：command 文本形态变化）：回退全量重建保持语义。
            rebuildTimelineFromScratch(items)
            startMissingRemoteAttachmentLoads(for: items)
        } else {
            applyTimelineDelta(delta)
            startMissingRemoteAttachmentLoads(for: delta.changedItems)
        }
        rebuildMessagesSnapshot()
    }

    private func deltaFlipsTimelineVisibility(_ delta: RemoteHistoryStore.ItemsDelta) -> Bool {
        guard !delta.updated.isEmpty else { return false }
        let insertedIDs = Set(delta.insertedFront.map(\.id)).union(delta.insertedBack.map(\.id))
        for item in delta.updated where !insertedIDs.contains(item.id) {
            let visible = !Self.isInternalPermissionCommand(item)
            let wasVisible = timelineMessageIndexByItemID[item.id] != nil
            if visible != wasVisible { return true }
        }
        return false
    }

    private func rebuildTimelineFromScratch(_ items: [RemoteHistoryItem]) {
        historyItemsByFlowTurn.removeAll(keepingCapacity: true)
        for item in items {
            for key in Self.flowTurnKeys(for: item) {
                historyItemsByFlowTurn[key, default: []].append(item)
            }
        }
        officialHistoryFlowCache.removeAll()
        turnFlowHistoryRevision.removeAll()

        var visible: [RemoteHistoryItem] = []
        var mappedMessages: [ChatMessage] = []
        var indexByItemID: [String: Int] = [:]
        var messageIDs: Set<UUID> = []
        var itemByMessageID: [UUID: RemoteHistoryItem] = [:]
        var baselineSeqs: Set<Int> = []
        var baselineClientIDs: Set<String> = []
        var attachmentIndex: [String: Set<String>] = [:]
        var byTurn: [Int: [RemoteHistoryItem]] = [:]
        for item in items {
            // /permission 与 /permission <value> 是权限桥接的内部命令，不进聊天时间线；
            // 其他 command/compaction 行与媒体快照不受影响。
            if Self.isInternalPermissionCommand(item) { continue }
            visible.append(item)
            // 全部历史项（普通正文、工具/思考/图片、结构化系统行、未知项兜底）都进入统一时间线；
            // 渲染时再由 conversationRow(for:) 决定走共享富行还是现有 MessageBubble。
            let mapped = mapTimelineMessage(item)
            indexByItemID[item.id] = mappedMessages.count
            mappedMessages.append(mapped)
            messageIDs.insert(mapped.id)
            itemByMessageID[mapped.id] = item
            baselineSeqs.insert(item.seq)
            if item.role == "user", let cid = normalizedClientMessageID(item.clientMessageId) {
                baselineClientIDs.insert(cid)
            }
            if let turn = item.turn { byTurn[turn, default: []].append(item) }
            if Self.isHistoryImageRole(item) {
                for image in item.images + item.unavailableImages {
                    let attachmentID = image.attachmentId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !attachmentID.isEmpty {
                        attachmentIndex[attachmentID, default: []].insert(item.id)
                    }
                }
            }
        }
        var rowByTurn: [Int: String] = [:]
        for (turn, bucket) in byTurn {
            if let rowID = Self.latestAssistantTextRowID(in: bucket, turn: turn) {
                rowByTurn[turn] = rowID
            }
        }
        var untagged: Set<String> = []
        for item in visible where item.turn == nil && item.role == "assistant" && !item.text.isEmpty {
            untagged.insert(item.id)
        }
        timelineHistory = visible
        timelineHistoryMessages = mappedMessages
        timelineMessageIndexByItemID = indexByItemID
        timelineMessageIDs = messageIDs
        historyItemByMessageID = itemByMessageID
        timelineBaselineSeqs = baselineSeqs
        timelineBaselineClientIDs = baselineClientIDs
        timelineItemsByAttachmentID = attachmentIndex
        metadataRowIDByTurn = rowByTurn
        metadataUntaggedTextRowIDs = untagged
        metadataRowIDsCache = Set(rowByTurn.values).union(untagged)
        // 用量/耗时 footer 与复制入口只挂在每轮最终助手正文（metadata 行）上，中间步骤/中间回复不重复挂载。
        for index in timelineHistoryMessages.indices {
            guard timelineHistoryMessages[index].role == .assistant,
                  let item = historyItemByMessageID[timelineHistoryMessages[index].id],
                  metadataRowIDsCache.contains(item.id) else { continue }
            timelineHistoryMessages[index].isTurnTail = true
            if let time = normalizedDate(item.time) {
                timelineHistoryMessages[index].footer = TurnUsageFooter(totalTokens: totalTokens(item.usage), time: time)
            }
        }
    }

    /// 增量应用：只在新增/更新的历史项上做映射与 metadata 局部重算，不重扫全量历史。
    private func applyTimelineDelta(_ delta: RemoteHistoryStore.ItemsDelta) {
        var affectedTurns: Set<Int> = []

        // 1) 官方过程分桶 + 受影响 turn 的 flow 版本
        if !delta.insertedFront.isEmpty {
            var byKey: [Int: [RemoteHistoryItem]] = [:]
            for item in delta.insertedFront {
                for key in Self.flowTurnKeys(for: item) { byKey[key, default: []].append(item) }
            }
            for (key, list) in byKey {
                historyItemsByFlowTurn[key] = list + (historyItemsByFlowTurn[key] ?? [])
                affectedTurns.insert(key)
            }
        }
        if !delta.insertedBack.isEmpty {
            var byKey: [Int: [RemoteHistoryItem]] = [:]
            for item in delta.insertedBack {
                for key in Self.flowTurnKeys(for: item) { byKey[key, default: []].append(item) }
            }
            for (key, list) in byKey {
                historyItemsByFlowTurn[key] = (historyItemsByFlowTurn[key] ?? []) + list
                affectedTurns.insert(key)
            }
        }
        for item in delta.updated {
            for key in Self.flowTurnKeys(for: item) {
                var bucket = historyItemsByFlowTurn[key] ?? []
                if let index = bucket.firstIndex(where: { $0.id == item.id }) {
                    bucket[index] = item
                } else {
                    bucket.append(item)
                    bucket.sort { $0.seq == $1.seq ? $0.id < $1.id : $0.seq < $1.seq }
                }
                historyItemsByFlowTurn[key] = bucket
                affectedTurns.insert(key)
            }
        }
        // 同 seq 多行（消息/结构化行）时保证桶内按 (seq,id) 全局稳定序，metadata 取行与 flow 顺序一致。
        for key in affectedTurns {
            historyItemsByFlowTurn[key]?.sort { $0.seq == $1.seq ? $0.id < $1.id : $0.seq < $1.seq }
        }
        for turn in affectedTurns {
            turnFlowHistoryRevision[turn, default: 0] &+= 1
        }

        // 2) 可见历史项/消息增量（内部 permission 命令不进入时间线）
        let frontVisible = delta.insertedFront.filter { !Self.isInternalPermissionCommand($0) }
        let backVisible = delta.insertedBack.filter { !Self.isInternalPermissionCommand($0) }
        let updatedVisible = delta.updated.filter { !Self.isInternalPermissionCommand($0) }
        if !frontVisible.isEmpty {
            let mapped = frontVisible.map { mapTimelineMessage($0) }
            let count = mapped.count
            if !timelineMessageIndexByItemID.isEmpty {
                for (id, index) in timelineMessageIndexByItemID {
                    timelineMessageIndexByItemID[id] = index + count
                }
            }
            timelineHistoryMessages.insert(contentsOf: mapped, at: 0)
            timelineHistory.insert(contentsOf: frontVisible, at: 0)
            for index in 0..<count {
                let item = frontVisible[index]
                let message = mapped[index]
                timelineMessageIndexByItemID[item.id] = index
                timelineMessageIDs.insert(message.id)
                historyItemByMessageID[message.id] = item
                timelineBaselineSeqs.insert(item.seq)
                if item.role == "user", let cid = normalizedClientMessageID(item.clientMessageId) {
                    timelineBaselineClientIDs.insert(cid)
                }
            }
        }
        if !backVisible.isEmpty {
            let mapped = backVisible.map { mapTimelineMessage($0) }
            let start = timelineHistoryMessages.count
            timelineHistoryMessages.append(contentsOf: mapped)
            timelineHistory.append(contentsOf: backVisible)
            for index in 0..<mapped.count {
                let item = backVisible[index]
                let message = mapped[index]
                timelineMessageIndexByItemID[item.id] = start + index
                timelineMessageIDs.insert(message.id)
                historyItemByMessageID[message.id] = item
                timelineBaselineSeqs.insert(item.seq)
                if item.role == "user", let cid = normalizedClientMessageID(item.clientMessageId) {
                    timelineBaselineClientIDs.insert(cid)
                }
            }
        }
        for item in updatedVisible {
            guard let index = timelineMessageIndexByItemID[item.id],
                  timelineHistory.indices.contains(index),
                  timelineHistoryMessages.indices.contains(index) else { continue }
            timelineHistory[index] = item
            remapHistoryMessage(itemID: item.id)
            timelineBaselineSeqs.insert(item.seq)
            if item.role == "user", let cid = normalizedClientMessageID(item.clientMessageId) {
                timelineBaselineClientIDs.insert(cid)
            }
        }
        for item in frontVisible + backVisible + updatedVisible where Self.isHistoryImageRole(item) {
            for image in item.images + item.unavailableImages {
                let attachmentID = image.attachmentId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !attachmentID.isEmpty {
                    timelineItemsByAttachmentID[attachmentID, default: []].insert(item.id)
                }
            }
        }

        // 3) metadata 行：只重算受新项影响的 turn；无 turn 的助手正文行单独维护
        for turn in affectedTurns {
            let oldID = metadataRowIDByTurn[turn]
            let newID = Self.latestAssistantTextRowID(in: historyItemsByFlowTurn[turn] ?? [], turn: turn)
            if oldID != newID {
                if let oldID { applyMetadataFlag(itemID: oldID, enabled: false) }
                if let newID { metadataRowIDByTurn[turn] = newID } else { metadataRowIDByTurn.removeValue(forKey: turn) }
            }
            if let newID { applyMetadataFlag(itemID: newID, enabled: true) }
        }
        for item in delta.insertedFront + delta.insertedBack + delta.updated where item.turn == nil && item.role == "assistant" {
            if !item.text.isEmpty && !Self.isInternalPermissionCommand(item) {
                // 新插入或内容更新的无 turn 助手正文行都需重新挂上 metadata 标记（更新时已重映射为新消息）。
                metadataUntaggedTextRowIDs.insert(item.id)
                applyMetadataFlag(itemID: item.id, enabled: true)
            } else if metadataUntaggedTextRowIDs.remove(item.id) != nil {
                applyMetadataFlag(itemID: item.id, enabled: false)
            }
        }
        metadataRowIDsCache = Set(metadataRowIDByTurn.values).union(metadataUntaggedTextRowIDs)
    }

    private func applyMetadataFlag(itemID: String, enabled: Bool) {
        guard let index = timelineMessageIndexByItemID[itemID],
              timelineHistory.indices.contains(index),
              timelineHistoryMessages.indices.contains(index) else { return }
        if enabled, timelineHistoryMessages[index].role == .assistant {
            timelineHistoryMessages[index].isTurnTail = true
            let item = timelineHistory[index]
            if let time = normalizedDate(item.time) {
                timelineHistoryMessages[index].footer = TurnUsageFooter(totalTokens: totalTokens(item.usage), time: time)
            }
        } else {
            timelineHistoryMessages[index].isTurnTail = false
            timelineHistoryMessages[index].footer = nil
        }
    }

    /// 组合 history 基线与 live/乐观/流式草稿，写入完整消息快照（只在输入变化时调用）。
    private func rebuildMessagesSnapshot() {
        var result = timelineHistoryMessages
        var seenSeqs = timelineBaselineSeqs
        var seenIDs = timelineMessageIDs
        let orderedLive: [ChatMessage]
        if liveMessages.count <= 1 {
            orderedLive = liveMessages
        } else {
            orderedLive = liveMessages.sorted { lhs, rhs in
                switch (lhs.sourceSeq, rhs.sourceSeq) {
                case let (left?, right?): return left < right
                case (_?, nil): return true
                case (nil, _?): return false
                default: return false
                }
            }
        }
        for live in orderedLive {
            if let seq = live.sourceSeq, seenSeqs.contains(seq) { continue }
            if seenIDs.contains(live.id) { continue }
            result.append(live)
            seenIDs.insert(live.id)
            if let seq = live.sourceSeq { seenSeqs.insert(seq) }
        }
        for optimistic in optimisticSends where !timelineBaselineClientIDs.contains(optimistic.clientMessageId) {
            result.append(optimistic.message)
        }
        if isSending, !hasFinalAssistantForCurrentTurn,
           !streamingDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let draftID: UUID
            if let existing = streamingDraftMessageID {
                draftID = existing
            } else {
                // 不在 getter 里写 @Published 状态；用本 store 内稳定回退。
                draftID = stableMessageID(for: "remote-draft-\(history.sessionID)")
            }
            result.append(ChatMessage(role: .assistant,
                                      text: streamingDraftText,
                                      id: draftID,
                                      sourceSeq: nil,
                                      turn: streamingDraftTurn ?? rawLiveActivityGroup?.turn))
        }
        messagesSnapshot = result
    }

    private func remapHistoryMessage(itemID: String) {
        guard let index = timelineMessageIndexByItemID[itemID],
              timelineHistory.indices.contains(index),
              timelineHistoryMessages.indices.contains(index) else { return }
        let item = timelineHistory[index]
        let mapped = mapTimelineMessage(item)
        let old = timelineHistoryMessages[index]
        timelineHistoryMessages[index] = mapped
        if old.id != mapped.id {
            historyItemByMessageID.removeValue(forKey: old.id)
            timelineMessageIDs.remove(old.id)
            historyItemByMessageID[mapped.id] = item
            timelineMessageIDs.insert(mapped.id)
        } else {
            historyItemByMessageID[mapped.id] = item
        }
    }

    private func remapHistoryItems(withAttachmentID attachmentID: String) {
        guard let itemIDs = timelineItemsByAttachmentID[attachmentID], !itemIDs.isEmpty else { return }
        for itemID in itemIDs { remapHistoryMessage(itemID: itemID) }
        rebuildMessagesSnapshot()
    }

    /// 清失败标记后只重映射受影响行（下一轮预取再按需重试），替代全量清空后等待整表重算。
    private func clearRemoteAttachmentFailuresAndRemap() {
        guard !remoteAttachmentFailed.isEmpty else { return }
        let failed = remoteAttachmentFailed
        remoteAttachmentFailed.removeAll()
        var changed = false
        for attachmentID in failed {
            guard let itemIDs = timelineItemsByAttachmentID[attachmentID] else { continue }
            for itemID in itemIDs {
                remapHistoryMessage(itemID: itemID)
                changed = true
            }
        }
        if changed { rebuildMessagesSnapshot() }
    }

    /// 本地刚发图片/回声更新后，已映射的历史用户行需重映射以注入真实像素。
    private func remapHistoryUserItems(seq: Int? = nil, clientMessageID: String? = nil, all: Bool = false) {
        let normCID = normalizedClientMessageID(clientMessageID)
        var changed = false
        for index in timelineHistory.indices where timelineHistory[index].role == "user" {
            let item = timelineHistory[index]
            if !all {
                let matchSeq = seq.map { item.seq == $0 } ?? false
                let matchCID = normCID.map { normalizedClientMessageID(item.clientMessageId) == $0 } ?? false
                guard matchSeq || matchCID else { continue }
            }
            remapHistoryMessage(itemID: item.id)
            changed = true
        }
        if changed { rebuildMessagesSnapshot() }
    }

    /// 插件 `/permission` 桥接产生的命令行：name 为 permission，或 done 行无 name 但文本是已知输出形状。
    private static func isInternalPermissionCommand(_ item: RemoteHistoryItem) -> Bool {
        guard item.kind == "command", item.role == nil else { return false }
        let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name == "permission" { return true }
        let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.hasPrefix("current preset ") || text.hasPrefix("preset ") || text.hasPrefix("unknown preset")
    }

    /// 远程会话信息/媒体 Sheet：来自真实已加载历史项与已取回的图片字节。
    var remoteMediaSnapshot: SessionMediaSnapshot {
        SessionMediaSnapshot(remoteHistoryItems: history.items, attachmentData: remoteAttachmentCache)
    }

    // MARK: - 远程历史图片真实加载（磁盘缓存优先，失败/取消可恢复）

    private func startMissingRemoteAttachmentLoads(for items: [RemoteHistoryItem]) {
        for item in items {
            for image in item.images + item.unavailableImages {
                guard !image.unavailable else { continue }
                let attachmentID = image.attachmentId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !attachmentID.isEmpty,
                      remoteAttachmentCache[attachmentID] == nil,
                      !remoteAttachmentLoading.contains(attachmentID),
                      !remoteAttachmentFailed.contains(attachmentID) else { continue }
                remoteAttachmentLoading.insert(attachmentID)
                let sid = sessionID
                let epoch = attachmentRequestEpoch
                let task = Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        if let cached = await RemoteAttachmentCache.load(attachmentID) {
                            self.finishRemoteAttachmentLoad(attachmentID, sid: sid, epoch: epoch,
                                                            data: cached, cancelled: Task.isCancelled)
                            return
                        }
                        let client = try makeClient()
                        let fetched = try await client.fetchSessionAttachment(sessionId: sid,
                                                                              attachmentId: attachmentID)
                        if !Task.isCancelled {
                            await RemoteAttachmentCache.store(fetched.data, for: attachmentID)
                        }
                        self.finishRemoteAttachmentLoad(attachmentID, sid: sid, epoch: epoch,
                                                        data: fetched.data, cancelled: Task.isCancelled)
                    } catch is CancellationError {
                        self.finishRemoteAttachmentLoad(attachmentID, sid: sid, epoch: epoch,
                                                        data: nil, cancelled: Task.isCancelled)
                    } catch {
                        self.finishRemoteAttachmentLoad(attachmentID, sid: sid, epoch: epoch,
                                                        data: nil, cancelled: Task.isCancelled)
                    }
                }
                remoteAttachmentTasks[attachmentID] = task
            }
        }
    }

    private func finishRemoteAttachmentLoad(_ attachmentID: String,
                                            sid: String,
                                            epoch: UUID,
                                            data: Data?,
                                            cancelled: Bool) {
        guard sessionID == sid, attachmentRequestEpoch == epoch,
              remoteAttachmentTasks[attachmentID] != nil else { return }
        remoteAttachmentTasks.removeValue(forKey: attachmentID)
        remoteAttachmentLoading.remove(attachmentID)
        if !cancelled {
            if let data, !data.isEmpty {
                remoteAttachmentCache[attachmentID] = data
                remoteAttachmentFailed.remove(attachmentID)
            } else {
                remoteAttachmentFailed.insert(attachmentID)
            }
        }
        if !cancelled {
            remapHistoryItems(withAttachmentID: attachmentID)
        }
        attachmentRevision &+= 1
    }

    /// 历史图片 → ChatImageAttachment：已加载真实像素/加载中/失败三态，user 与 assistant 均适用。
    private func historyImages(for item: RemoteHistoryItem) -> [ChatImageAttachment] {
        let descriptors = item.images + item.unavailableImages
        return descriptors.enumerated().map { index, image in
            let attachmentID = image.attachmentId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let imageType = (image.mediaType ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let mediaType = imageType.isEmpty ? "image/jpeg" : imageType
            if !attachmentID.isEmpty {
                let failed = image.unavailable || remoteAttachmentFailed.contains(attachmentID)
                return ChatImageAttachment(id: "\(item.id)-img-\(index)-\(attachmentID)",
                                           attachmentId: attachmentID,
                                           mediaType: mediaType,
                                           name: image.name,
                                           width: image.width,
                                           height: image.height,
                                           bytes: image.bytes,
                                           data: failed ? nil : remoteAttachmentCache[attachmentID],
                                           failed: failed)
            }
            let hasInline = !(image.inlineData?.isEmpty ?? true)
            let failed = image.unavailable || !hasInline
            return ChatImageAttachment(id: "\(item.id)-img-\(index)-inline",
                                       attachmentId: nil,
                                       mediaType: mediaType,
                                       name: image.name,
                                       width: image.width,
                                       height: image.height,
                                       bytes: image.bytes,
                                       data: failed ? nil : image.inlineData,
                                       failed: failed)
        }
    }

    // MARK: - 远程历史基线映射（保留 task-22 口径）

    private func stableMessageID(for rawID: String) -> UUID {
        if let uuid = UUID(uuidString: rawID) { return uuid }
        if let existing = fallbackMessageIDs[rawID] { return existing }
        let generated = UUID()
        fallbackMessageIDs[rawID] = generated
        return generated
    }

    private func normalizedDate(_ raw: Double?) -> Date? {
        guard let raw, raw.isFinite, raw > 0 else { return nil }
        // 与既有 RemoteSessionRowView 的时间戳口径一致：大于 1e11 视为毫秒，否则视为秒。
        let seconds = raw > 100_000_000_000 ? raw / 1000 : raw
        guard seconds.isFinite, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    private func totalTokens(_ usage: RemoteTokenUsage?) -> Int {
        guard let usage else { return 0 }
        return usage.uncachedInputTokens + usage.outputTokens + usage.cacheReadTokens + usage.cacheWriteTokens
    }

    private func baselineMessageID(for item: RemoteHistoryItem) -> UUID {
        if let owner = seqMessageIDOwners[item.seq] {
            if owner == item.id, let existing = seqMessageIDs[item.seq] { return existing }
            // 同一 seq 出现多条历史项（如消息与结构化行）时，后续项按 item.id 单独派生稳定 UUID，避免 ForEach 重复 id。
            return stableMessageID(for: "item:\(item.id)")
        }
        if let existing = seqMessageIDs[item.seq] {
            // live 事件先占用了该 seq 的 UUID：首个历史项接管它，保证刷新后与 live/乐观行同一身份。
            seqMessageIDOwners[item.seq] = item.id
            return existing
        }
        let id = stableMessageID(for: item.id)
        seqMessageIDs[item.seq] = id
        seqMessageIDOwners[item.seq] = item.id
        return id
    }

    /// 历史项 → 时间线 ChatMessage：保留稳定 UUID、seq、角色与真实图片；尾标记/footer 在元数据行确定后统一挂载，富行内容由 conversationRow 提供。
    private func mapTimelineMessage(_ item: RemoteHistoryItem) -> ChatMessage {
        let role: ChatMessage.Role
        switch item.role {
        case "user": role = .user
        case "assistant": role = .assistant
        default: role = .tool // 系统/结构化/未知原始行：不参与 lastAssistant/copy 判定，只走富行映射
        }
        let text = (role == .user || role == .assistant) ? item.text : ""
        var message = ChatMessage(role: role,
                                  text: text,
                                  id: baselineMessageID(for: item),
                                  sourceSeq: item.seq,
                                  turn: item.turn)
        if role == .user || role == .assistant {
            if !item.fileChanges.isEmpty {
                message.changedFiles = item.fileChanges.map { change in
                    TurnChangedFile(path: change.path, added: change.added, removed: change.removed)
                }
            }
            if !item.presentedFiles.isEmpty {
                message.presentedFiles = item.presentedFiles.map { file in
                    TurnPresentedFile(path: file.path, description: file.description)
                }
            }
        }
        if role == .user || role == .assistant {
            if role == .user,
               let localImages = localSentImagesForUserItem(item),
               !localImages.isEmpty {
                message.images = localImages
                localSentImagesBySeq[item.seq] = localImages
            } else {
                let images = historyImages(for: item)
                if !images.isEmpty { message.images = images }
            }
        }
        return message
    }

    /// 本次 store 生命周期内发出的图片按 clientMessageId 或 seq 命中历史/回声用户项时才注入真实像素。
    private func localSentImagesForUserItem(_ item: RemoteHistoryItem) -> [ChatImageAttachment]? {
        if let cid = normalizedClientMessageID(item.clientMessageId),
           let images = localSentImagesByClientID[cid], !images.isEmpty {
            return images
        }
        return localSentImagesBySeq[item.seq]
    }

    // MARK: - 统一富行映射（复用 RemoteHistoryUIMapper / ConversationRowView）

    func conversationRow(for message: ChatMessage) -> ConversationRow? {
        // 命中本地真实图片的 user 项：让 ChatView 走 MessageBubble/LocalChatUIMapper，可点开预览。
        if message.role == .user, !message.images.isEmpty {
            return nil
        }
        guard let item = historyItemByMessageID[message.id] else { return nil }
        let showMetadata = metadataRowIDsCache.contains(item.id)
        var row = RemoteHistoryUIMapper.row(for: item, showMetadata: showMetadata)
        if case .message(var messageRow) = row {
            if !message.images.isEmpty {
                messageRow.images = LocalChatUIMapper.conversationImages(from: message.images)
            }
            if let activity = messageRow.activity {
                let turn = item.turn ?? activity.turn
                if let liveTurn = rawLiveActivityGroup?.turn, let turn, turn == liveTurn {
                    // 当前实时轮优先由 ChatView 的 live ActivityBlock（backend=.remote）展示；历史行同轮不再重复。
                    messageRow.activity = nil
                } else {
                    messageRow.activity = decoratedActivityGroup(activity, fallbackTurn: item.turn)
                }
            }
            row = .message(messageRow)
        }
        switch row {
        case .system:
            return row
        case .message(let messageRow):
            // 工具调用/思考步骤/图片/未知块/无正文占位：走共享 ConversationRowView。
            if messageRow.activity != nil
                || !messageRow.images.isEmpty
                || !messageRow.unsupportedBlocks.isEmpty
                || messageRow.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return row
            }
            // 纯正文 user/assistant 继续走现有 MessageBubble，保留复制与用量/时间 footer。
            return nil
        }
    }

    var activityDisplayBackend: ActivityDisplayBackend { .remote }

    var liveActivityGroup: ConversationActivityGroup? {
        guard let raw = rawLiveActivityGroup else { return nil }
        return decoratedActivityGroup(raw, fallbackTurn: raw.turn, isLive: true)
    }

    func activityGroup(for message: ChatMessage) -> ConversationActivityGroup? { nil }

    // MARK: - 官方过程时间线（远程历史确定性近似 + 实时 SSE 顺序）

    private func officialHistoryDate(_ raw: Double?) -> Date? {
        normalizedDate(raw)
    }

    private func officialRemoteRawArgs(_ value: Any?) -> String? {
        if let text = value as? String { return text.isEmpty ? nil : text }
        guard let value, JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    private func officialToolResultText(_ raw: Any?) -> String? {
        if let text = raw as? String { return text.isEmpty ? nil : text }
        guard let blocks = raw as? [JSONObject] else { return nil }
        let text = blocks.filter { ($0["type"] as? String) == "text" }
            .compactMap { $0["text"] as? String }.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }

    private func officialRemoteStep(for raw: RemoteTurnStep,
                                    turn: Int,
                                    open: Bool,
                                    inline: RemoteToolCall?) -> ConversationActivityStep {
        let isThink = raw.kind == "think"
        var state = raw.state ?? inline?.state
        if isThink, state == nil { state = open ? "running" : "ok" }
        if !isThink, state == nil { state = open ? "running" : "ok" }
        let name = raw.name ?? inline?.name
        let argsRaw = isThink ? nil : inline?.argsRaw
        let output = isThink ? nil : inline?.output
        let kind = isThink ? "think" : "tool"
        let callID = isThink ? nil : (raw.callId ?? inline?.callId)
        let summary: String?
        if isThink {
            summary = raw.summary
        } else {
            let detail = OfficialToolDetail.summary(toolName: name, rawArgs: argsRaw)
            summary = detail ?? (raw.summary?.isEmpty == false ? raw.summary : inline?.phase?.displayText ?? name)
        }
        let step = ConversationActivityStep(
            kind: kind,
            name: name,
            summary: summary,
            state: state,
            callID: callID,
            turn: turn,
            index: raw.index,
            seq: raw.seq,
            resultSeq: raw.resultSeq,
            detailAvailable: isThink ? false : (argsRaw != nil || output != nil),
            canLoadDetail: isThink ? raw.index != nil : !(callID ?? "").isEmpty,
            argsRaw: argsRaw,
            output: output,
            errorText: (!isThink && (state == "error" || state == "failed")) ? output : nil
        )
        return step
    }

    /// 远程历史：不声称同 assistant/message 内严格原始交织；用 blocks 相对序 + steps.seq/index + 回复分隔，
    /// 同 seq 同时含过程与正文时采用稳定近似并写入 degradationNotes（须插件补 sourceIndex 才能严格）。
    private func buildOfficialRemoteHistoryFlow(turn targetTurn: Int) -> OfficialTurnFlow? {
        let historyRevision = turnFlowHistoryRevision[targetTurn, default: 0]
        let draftTurn = streamingDraftTurn ?? rawLiveActivityGroup?.turn
        let hasDraftForTurn = isSending && !hasFinalAssistantForCurrentTurn
            && !streamingDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && draftTurn == targetTurn
        let liveEvidence = liveMessages.contains(where: { $0.turn == targetTurn }) || hasDraftForTurn
        if let cached = officialHistoryFlowCache[targetTurn],
           cached.historyRevision == historyRevision,
           cached.activityRevision == activityRevision,
           cached.liveEvidence == liveEvidence {
            return cached.flow
        }
        // 按 turn 分桶（含 lifecycle "turn-N" 行），顺序为 (seq,id)；不再全量过滤/排序 history.items。
        let targetItems = historyItemsByFlowTurn[targetTurn] ?? []
        guard !targetItems.isEmpty || liveEvidence else {
            officialHistoryFlowCache[targetTurn] = OfficialHistoryFlowCacheEntry(flow: nil,
                                                                                 historyRevision: historyRevision,
                                                                                 activityRevision: activityRevision,
                                                                                 liveEvidence: liveEvidence)
            return nil
        }

        var timeline = OfficialTurnTimeline(turn: targetTurn, startedAt: nil, endedAt: nil,
                                            terminalKind: nil, isOpen: false, entries: [],
                                            hasInterleavedInput: false, degradationNotes: [])
        var lifecycleStates: [(item: RemoteHistoryItem, state: String)] = []
        for item in targetItems {
            if let raw = item.turnLifecycleState?.lowercased(), !raw.isEmpty {
                lifecycleStates.append((item, raw))
                if timeline.startedAt == nil {
                    timeline.startedAt = officialHistoryDate(item.turnLifecycleStartedAt)
                }
                if let ended = officialHistoryDate(item.turnLifecycleEndedAt) { timeline.endedAt = ended }
            }
        }
        let terminalStates: Set<String> = ["completed", "aborted", "error", "max-tokens", "interrupted", "forked"]
        if let terminal = lifecycleStates.last(where: { terminalStates.contains($0.state) }) {
            timeline.terminalKind = terminal.state
            timeline.isOpen = false
        } else if lifecycleStates.contains(where: { $0.state == "running" }) {
            timeline.isOpen = true
        } else if !targetItems.isEmpty {
            // 旧宿主/缺生命周期字段：保持过程可见，标记降级，不用工具/正文时间冒充官方起止时间。
            timeline.terminalKind = "completed"
            timeline.isOpen = false
            timeline.degradationNotes.append("远程历史缺少 turnLifecycle，按已完成展示且不显示耗时")
        }

        // 所有 inline tool-call（可能只带三张轮尾卡参数；其余在 /session/step 按需取）。
        var inlineTools: [String: RemoteToolCall] = [:]
        for item in targetItems {
            for call in item.toolCalls where !call.callId.isEmpty {
                inlineTools[call.callId] = call
            }
        }

        // turnProcess 摘要工具统一来源：steps 按 seq/index 归位；无 seq 的步骤稳定放最前。
        let processSteps = targetItems.flatMap { $0.turnProcess?.steps ?? [] }
        var stepsBySeq: [Int: [(index: Int, step: RemoteTurnStep)]] = [:]
        var seqlessSteps: [(index: Int, step: RemoteTurnStep)] = []
        for (index, raw) in processSteps.enumerated() {
            if let seq = raw.seq { stepsBySeq[seq, default: []].append((index, raw)) }
            else { seqlessSteps.append((index, raw)) }
        }
        for seq in stepsBySeq.keys {
            stepsBySeq[seq]?.sort {
                let leftIndex = $0.step.index ?? Int.max
                let rightIndex = $1.step.index ?? Int.max
                return leftIndex == rightIndex ? $0.index < $1.index : leftIndex < rightIndex
            }
        }
        let usesProcessSteps = !processSteps.isEmpty
        if !usesProcessSteps, targetItems.contains(where: { !$0.toolCalls.isEmpty }) {
            timeline.degradationNotes.append("远程历史缺少 turnProcess 步骤清单：工具行按所属消息块稳定近似排序")
        }
        var usedStepKeys = Set<String>()
        var mixedSeqs = Set<Int>()
        var replyMeta: [(messageID: String, hasToolCall: Bool, seq: Int)] = []
        var seenRetryIDs = Set<String>()
        var structuredTurnError = false
        var structuredMaxTokens = false
        var structuredAborted = false

        func appendProcessStep(_ raw: RemoteTurnStep) {
            let inline = raw.callId.flatMap { inlineTools[$0] }
            var step = officialRemoteStep(for: raw, turn: targetTurn, open: timeline.isOpen, inline: inline)
            applyDetailOverlay(&step, key: activityDetailKey(for: step))
            if step.isThink {
                timeline.entries.append(.reasoning(step))
            } else {
                let order = timeline.entries.count
                timeline.entries.append(.tool(OfficialToolRecord(step: step, startedAt: nil, order: order)))
            }
        }

        if !seqlessSteps.isEmpty {
            for (_, raw) in seqlessSteps { appendProcessStep(raw) }
            timeline.degradationNotes.append("部分远程过程步骤缺少 seq：按返回顺序前置")
        }

        for item in targetItems {
            let seqSteps = stepsBySeq[item.seq] ?? []

            if item.kind == "retry" {
                let retryID = item.id
                guard seenRetryIDs.insert(retryID).inserted else { continue }
                let status = item.status?.lowercased()
                let phase: OfficialRetryChain.Phase = status == "started" ? .started
                    : (status == "cancelled" ? .cancelled : .scheduled)
                let chain = OfficialRetryChain(
                    retryId: retryID,
                    turn: item.turn ?? targetTurn,
                    step: item.step,
                    retry: item.retry ?? 1,
                    maxRetries: item.maxRetries,
                    mode: nil,
                    delayMs: item.delayMs,
                    phase: phase,
                    failureCode: item.retryFailureCode,
                    failureMessage: item.retryFailureMessage ?? item.errorText,
                    scheduledAt: item.time.map { Date(timeIntervalSince1970: $0 > 100_000_000_000 ? $0 / 1000 : $0) },
                    updatedAt: nil,
                    confirmedFailed: nil
                )
                timeline.entries.append(.retry(chain))
                continue
            }
            if item.kind == "turn-error" {
                structuredTurnError = true
                let detail = OfficialRetryPresentation.localizedFailure(
                    code: item.errorCode, message: item.errorText ?? item.detailMessage ?? item.text)
                    ?? item.errorText ?? item.detailMessage ?? item.text
                let stoppedTitle = item.errorCode == "ACCOUNT_SIGNED_OUT" || item.errorCode == "INTERRUPTED"
                timeline.entries.append(.notice(OfficialTurnNotice(
                    id: item.id, kind: .error,
                    title: stoppedTitle ? OfficialCopy.taskStopped : OfficialCopy.turnError,
                    detail: detail, code: item.errorCode)))
                continue
            }
            if item.kind == "max-tokens" {
                structuredMaxTokens = true
                timeline.entries.append(.notice(OfficialTurnNotice(id: item.id, kind: .maxTokens,
                                                                   title: OfficialCopy.maxTokens,
                                                                   detail: OfficialCopy.maxTokensHint, code: nil)))
                continue
            }
            if item.kind == "turn-aborted" {
                structuredAborted = true
                timeline.entries.append(.notice(OfficialTurnNotice(id: item.id, kind: .stopped,
                                                                   title: OfficialCopy.stoppedLabel,
                                                                   detail: nil, code: nil)))
                continue
            }
            if item.role == "user" {
                // 远程历史可见输入出现在过程开始之后（steering）：整轮保持展开；不伪造排序之外的细节。
                if !timeline.entries.isEmpty { timeline.hasInterleavedInput = true }
                continue
            }
            guard item.role == "assistant" else { continue }
            let hasText = !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

            // 有 turnProcess 时步骤由清单给顺序；否则退回 item 自身 tool-call 块（老宿主降级）。
            if seqSteps.isEmpty, !usesProcessSteps {
                var blockIndex = 0
                for block in item.blocks {
                    if case .toolCall(let call) = block {
                        let step = ConversationActivityStep(
                            kind: "tool", name: call.name,
                            summary: OfficialToolDetail.summary(toolName: call.name, rawArgs: call.argsRaw)
                                ?? call.phase?.displayText,
                            state: call.state ?? (timeline.isOpen ? "running" : "ok"),
                            callID: call.callId.isEmpty ? nil : call.callId,
                            turn: targetTurn, seq: item.seq,
                            detailAvailable: call.argsRaw != nil || call.output != nil,
                            canLoadDetail: !call.callId.isEmpty,
                            argsRaw: call.argsRaw, output: call.output,
                            errorText: call.state == "error" ? call.output : nil)
                        var applied = step
                        applyDetailOverlay(&applied, key: activityDetailKey(for: applied))
                        timeline.entries.append(.tool(OfficialToolRecord(step: applied, startedAt: nil,
                                                                         order: timeline.entries.count)))
                        blockIndex += 1
                    }
                }
            } else if seqSteps.isEmpty, usesProcessSteps, hasText {
                // 此条是阶段/最终回复；其过程步骤已在其它 seq 或不存在。
            } else if !seqSteps.isEmpty, hasText {
                mixedSeqs.insert(item.seq)
            }
            for (_, raw) in seqSteps {
                let key = "\(raw.kind)|\(raw.callId ?? "")|\(raw.seq ?? -1)|\(raw.index ?? -1)"
                if usedStepKeys.insert(key).inserted { appendProcessStep(raw) }
            }

            if hasText {
                let messageID = baselineMessageID(for: item).uuidString
                var blockIndex = 0
                for block in item.blocks {
                    if case .text(let text) = block, !text.isEmpty {
                        let replyID = "\(messageID)-\(blockIndex)"
                        timeline.entries.append(.reply(OfficialReplyRecord(
                            id: replyID, messageID: messageID, text: text, isFinal: false)))
                    }
                    blockIndex += 1
                }
                let hasToolCallBlock = item.blocks.contains {
                    if case .toolCall = $0 { return true }
                    return false
                }
                replyMeta.append((messageID: messageID, hasToolCall: hasToolCallBlock, seq: item.seq))
            }
        }

        // 步骤 seq 未匹配任何可见 history item（例如增量页缺口）：仍按稳定顺序补出，不丢过程。
        if usesProcessSteps {
            for raw in processSteps {
                guard raw.seq != nil else { continue }
                let key = "\(raw.kind)|\(raw.callId ?? "")|\(raw.seq ?? -1)|\(raw.index ?? -1)"
                if usedStepKeys.insert(key).inserted { appendProcessStep(raw) }
            }
        }

        if let final = replyMeta.last(where: { !$0.hasToolCall }) {
            for index in timeline.entries.indices {
                guard case .reply(var reply) = timeline.entries[index],
                      reply.messageID == final.messageID else { continue }
                reply = OfficialReplyRecord(id: reply.id, messageID: reply.messageID,
                                            text: reply.text, isFinal: true)
                timeline.entries[index] = .reply(reply)
            }
        }

        // 终态收口：运行步骤按 stopped；重试历史不猜最后一步失败，只对终态 scheduled 标 cancelled。
        if !timeline.isOpen, timeline.terminalKind != nil {
            for index in timeline.entries.indices {
                switch timeline.entries[index] {
                case .tool(var record):
                    let phase = OfficialToolPresentation.phase(record.step.state)
                    if phase == .running || phase == .preparing {
                        record.step.state = "stopped"
                        timeline.entries[index] = .tool(record)
                    }
                case .retry(var chain):
                    if chain.phase == .scheduled { chain.phase = .cancelled }
                    timeline.entries[index] = .retry(chain)
                default:
                    break
                }
            }
            if let kind = timeline.terminalKind {
                if kind == "error", !structuredTurnError {
                    let terminalItem = lifecycleStates.last(where: { terminalStates.contains($0.state) })?.item
                    let code = terminalItem?.errorCode
                    let rawDetail = terminalItem?.errorText ?? terminalItem?.detailMessage
                    let detail = OfficialRetryPresentation.localizedFailure(code: code, message: rawDetail)
                        ?? rawDetail
                    let stoppedTitle = code == "ACCOUNT_SIGNED_OUT" || code == "INTERRUPTED"
                    timeline.entries.append(.notice(OfficialTurnNotice(
                        id: "history-error-\(targetTurn)", kind: .error,
                        title: stoppedTitle ? OfficialCopy.taskStopped : OfficialCopy.turnError,
                        detail: detail ?? "本轮执行出错（error）。", code: code)))
                } else if kind == "max-tokens", !structuredMaxTokens {
                    timeline.entries.append(.notice(OfficialTurnNotice(
                        id: "history-max-\(targetTurn)", kind: .maxTokens,
                        title: OfficialCopy.maxTokens, detail: OfficialCopy.maxTokensHint, code: nil)))
                } else if (kind == "aborted" || kind == "interrupted"), !structuredAborted {
                    timeline.entries.append(.notice(OfficialTurnNotice(
                        id: "history-stop-\(targetTurn)", kind: .stopped,
                        title: OfficialCopy.stoppedLabel, detail: nil, code: nil)))
                }
            }
        }
        if !mixedSeqs.isEmpty {
            timeline.degradationNotes.append("远程历史同 seq 同时含过程与正文，缺少 sourceIndex：采用过程先、正文后的稳定近似")
        }
        var existingStepIDs = Set<String>()
        for entry in timeline.entries {
            switch entry {
            case .reasoning(let step): _ = existingStepIDs.insert(step.id)
            case .tool(let record): _ = existingStepIDs.insert(record.step.id)
            default: break
            }
        }
        var olderEntries: [OfficialTurnEntry] = []
        for raw in olderStepsByTurn[targetTurn] ?? [] where !existingStepIDs.contains(raw.id) {
            var step = raw
            applyDetailOverlay(&step, key: activityDetailKey(for: step))
            if step.isThink {
                olderEntries.append(.reasoning(step))
            } else {
                olderEntries.append(.tool(OfficialToolRecord(step: step, startedAt: nil,
                                                             order: -1_000_000 + olderEntries.count)))
            }
        }
        timeline.entries.insert(contentsOf: olderEntries.map { entry -> OfficialTurnEntry in
            if case .tool(var record) = entry {
                record.order = 0
                return .tool(record)
            }
            return entry
        }, at: 0)
        var flow = OfficialTurnFlow(timeline: timeline)
        let truncated = targetItems.contains { $0.turnProcess?.stepsTruncated == true }
        flow.olderStepsHasMore = olderStepsHasMoreByTurn[targetTurn] ?? truncated
        flow.olderStepsLoading = olderStepsLoadingTurns.contains(targetTurn)
        flow.olderStepsError = olderStepsErrorsByTurn[targetTurn]
        officialHistoryFlowCache[targetTurn] = OfficialHistoryFlowCacheEntry(flow: flow,
                                                                             historyRevision: historyRevision,
                                                                             activityRevision: activityRevision,
                                                                             liveEvidence: liveEvidence)
        return flow
    }

    func officialTurnFlow(forTurn turn: Int) -> OfficialTurnFlow? {
        let live = officialLiveTurnFlow
        if isSending, let live, live.timeline.turn == turn || live.timeline.turn == nil {
            return live
        }
        if let historyFlow = buildOfficialRemoteHistoryFlow(turn: turn) {
            if let live, live.timeline.turn == turn,
               live.timeline.terminalKind != nil,
               historyFlow.timeline.terminalKind == nil || historyFlow.timeline.isOpen {
                return live
            }
            if historyFlow.timeline.terminalKind != nil || historyFlow.timeline.isOpen {
                return historyFlow
            }
        }
        if let live, live.timeline.turn == turn { return live }
        return buildOfficialRemoteHistoryFlow(turn: turn)
    }

    var officialLiveTurnFlow: OfficialTurnFlow? {
        if let timeline = officialLiveTimeline {
            return OfficialTurnFlow(timeline: officialLiveOverlaidTimeline(timeline))
        }
        guard isSending, let raw = rawLiveActivityGroup else { return nil }
        var timeline = OfficialTurnTimeline(turn: raw.turn, startedAt: turnStartedAt,
                                            endedAt: turnEndedAt, terminalKind: nil,
                                            isOpen: true, entries: [], hasInterleavedInput: false,
                                            degradationNotes: ["实时过程来自 live-steps 摘要（尚无 chunk 顺序）"])
        for (index, step) in raw.steps.enumerated() {
            var copy = step
            copy.live = OfficialToolPresentation.phase(copy.state) == .running
            if copy.isThink { timeline.entries.append(.reasoning(copy)) }
            else { timeline.entries.append(.tool(OfficialToolRecord(step: copy,
                                                                     startedAt: nil, order: index))) }
        }
        return OfficialTurnFlow(timeline: officialLiveOverlaidTimeline(timeline))
    }

    /// 实时流程叠加详情缓存/loading/error；实时文本更全时优先实时，liveness/state 始终以 live timeline 为准。
    private func officialLiveOverlaidTimeline(_ timeline: OfficialTurnTimeline) -> OfficialTurnTimeline {
        var overlaid = timeline
        overlaid.entries = timeline.entries.map { entry in
            switch entry {
            case .reasoning(var step):
                let liveText = step.reasoningText
                let liveFlag = step.live
                let liveState = step.state
                applyDetailOverlay(&step, key: activityDetailKey(for: step))
                if let liveText, !liveText.isEmpty, liveText.count > (step.reasoningText?.count ?? 0) {
                    step.reasoningText = liveText
                }
                step.live = liveFlag
                step.state = liveState
                return .reasoning(step)
            case .tool(var record):
                let liveFlag = record.step.live
                let liveState = record.step.state
                applyDetailOverlay(&record.step, key: activityDetailKey(for: record.step))
                record.step.live = liveFlag
                record.step.state = liveState
                return .tool(record)
            default:
                return entry
            }
        }
        return overlaid
    }

    private func officialLiveReset(turn: Int?, startedAt: Date?) {
        resetReasoningDisplayRefresh()
        officialLiveTimeline = OfficialTurnTimeline(turn: turn, startedAt: startedAt, endedAt: nil,
                                                    terminalKind: nil, isOpen: true, entries: [],
                                                    hasInterleavedInput: false, degradationNotes: [])
        officialLivePendingStartIndex = nil
        officialLiveToolArgsByCallID.removeAll()
        officialLiveLastStepNumber = nil
    }

    @discardableResult
    private func officialLiveEnsure(turn: Int?, at time: Date?) -> Bool {
        if officialLiveTimeline == nil {
            officialLiveReset(turn: turn ?? streamingDraftTurn ?? rawLiveActivityGroup?.turn,
                              startedAt: turnStartedAt ?? time)
        }
        let resolved = turn ?? streamingDraftTurn ?? rawLiveActivityGroup?.turn
        if let resolved, officialLiveTimeline?.turn == nil { officialLiveTimeline?.turn = resolved }
        if let resolved, let ended = lastEndedLiveTurn, isFinishedLiveTurn(resolved), resolved <= ended {
            // 已终态轮迟到帧只允许更新已存在项，不重新打开时间线。
            return officialLiveTimeline?.turn == resolved
        }
        return officialLiveTimeline?.isOpen == true
    }

    private func officialLiveMarkPendingIfNeeded() {
        if officialLivePendingStartIndex == nil {
            officialLivePendingStartIndex = officialLiveTimeline?.entries.count ?? 0
        }
    }

    private func officialLiveApplyReasoningDelta(_ chunk: JSONObject, turn: Int?, at time: Date?) {
        let index = ConversationActivitySupport.intValue(chunk["index"])
            ?? ConversationActivitySupport.intValue(chunk["blockIndex"]) ?? 0
        guard let delta = chunk["text"] as? String, !delta.isEmpty,
              officialLiveEnsure(turn: turn, at: time) else { return }
        officialLiveMarkPendingIfNeeded()
        let resolvedTurn = officialLiveTimeline?.turn
        let id = ConversationActivityStep.stableID(kind: "think", callId: nil,
                                                    turn: resolvedTurn, seq: nil, index: index)
        if var entries = officialLiveTimeline?.entries,
           let entryIndex = entries.firstIndex(where: {
               if case .reasoning(let step) = $0 { return step.id == id }
               return false
           }), case .reasoning(var step) = entries[entryIndex] {
            let text = (step.reasoningText ?? "") + delta
            step.reasoningText = text
            step.summary = ConversationActivitySupport.reasoningSummary(text)
            step.state = "running"
            step.live = true
            entries[entryIndex] = .reasoning(step)
            officialLiveTimeline?.entries = entries
        } else {
            let step = ConversationActivityStep(kind: "think",
                                                summary: ConversationActivitySupport.reasoningSummary(delta),
                                                state: "running",
                                                turn: resolvedTurn,
                                                index: index,
                                                detailAvailable: true,
                                                canLoadDetail: true,
                                                reasoningText: delta,
                                                live: true)
            officialLiveTimeline?.entries.append(.reasoning(step))
        }
        notifyReasoningDisplayChanged()
    }

    private func officialLiveApplyToolDelta(_ chunk: JSONObject, turn: Int?, at time: Date?) {
        guard officialLiveEnsure(turn: turn, at: time) else { return }
        officialLiveFinishStreamingReasoning()
        let chunkIndex = intValue(chunk["index"])
        let callID = stringValue(chunk["id"])
            ?? chunkIndex.flatMap { liveChunkToolCallIDByIndex[$0] }
            ?? liveChunkActiveToolCallID
        guard let callID, !callID.isEmpty else { return }
        officialLiveMarkPendingIfNeeded()
        let name = stringValue(chunk["name"]) ?? officialLiveTimeline?.entries.compactMap { entry -> String? in
            if case .tool(let record) = entry, record.step.callID == callID { return record.step.name }
            return nil
        }.first
        let argDelta = stringValue(chunk["arguments"]) ?? stringValue(chunk["argumentsDelta"])
            ?? stringValue(chunk["argumentsText"])
        if let argDelta { officialLiveToolArgsByCallID[callID, default: ""] += argDelta }
        let args = officialLiveToolArgsByCallID[callID]
        let resolvedTurn = officialLiveTimeline?.turn
        let state = "running"
        let id = ConversationActivityStep.stableID(kind: "tool", callId: callID, turn: resolvedTurn,
                                                    seq: nil, index: nil)
        if var entries = officialLiveTimeline?.entries,
           let entryIndex = entries.firstIndex(where: {
               if case .tool(let record) = $0 { return record.step.id == id }
               return false
           }), case .tool(var record) = entries[entryIndex] {
            if let name, !name.isEmpty { record.step.name = name }
            record.step.argsRaw = args
            record.step.summary = OfficialToolDetail.summary(toolName: record.step.name, rawArgs: args)
                ?? record.step.summary
            record.step.detailAvailable = args != nil || record.step.output != nil
            entries[entryIndex] = .tool(record)
            officialLiveTimeline?.entries = entries
        } else {
            let step = ConversationActivityStep(id: id, kind: "tool", name: name,
                                                summary: OfficialToolDetail.summary(toolName: name, rawArgs: args),
                                                state: state, callID: callID,
                                                turn: resolvedTurn,
                                                detailAvailable: args != nil,
                                                canLoadDetail: true,
                                                argsRaw: args, live: true)
            let order = officialLiveTimeline?.entries.count ?? 0
            let record = OfficialToolRecord(step: step, startedAt: time, order: order)
            let entry = OfficialTurnEntry.tool(record)
            officialLiveTimeline?.entries.append(entry)
        }
    }

    private func officialLiveApplyTextDelta(_ text: String, turn: Int?, messageID: UUID?, at time: Date?) {
        guard !text.isEmpty, officialLiveEnsure(turn: turn, at: time) else { return }
        officialLiveMarkPendingIfNeeded()
        let id = (messageID ?? streamingDraftMessageID ?? UUID()).uuidString
        if var entries = officialLiveTimeline?.entries {
            // 正文开始输出时，此前仍在流式的推理已结束（官方 ReasoningRow 的 running 只属于当前块）。
            var changed = false
            for index in entries.indices {
                if case .reasoning(var step) = entries[index],
                   step.live || OfficialToolPresentation.phase(step.state) == .running {
                    step.live = false
                    step.state = "ok"
                    entries[index] = .reasoning(step)
                    changed = true
                }
            }
            if changed { officialLiveTimeline?.entries = entries }
        }
        if var entries = officialLiveTimeline?.entries,
           let entryIndex = entries.firstIndex(where: {
               if case .reply(let reply) = $0 { return reply.messageID == id }
               return false
           }), case .reply(var reply) = entries[entryIndex] {
            reply = OfficialReplyRecord(id: reply.id, messageID: id,
                                        text: reply.text + text, isFinal: false)
            entries[entryIndex] = .reply(reply)
            officialLiveTimeline?.entries = entries
        } else {
            officialLiveTimeline?.entries.append(.reply(OfficialReplyRecord(
                id: id, messageID: id, text: text, isFinal: false)))
        }
    }

    private func officialLiveApplyAssistantMessage(_ data: JSONObject,
                                                    messageObject: JSONObject,
                                                    turn: Int?,
                                                    at time: Date?,
                                                    replyMessageID: UUID?) {
        guard officialLiveEnsure(turn: turn, at: time) else { return }
        var entries = officialLiveTimeline?.entries ?? []
        let pendingStart = officialLivePendingStartIndex
        let blocks = messageObject["content"] as? [JSONObject] ?? data["content"] as? [JSONObject] ?? []
        if let pendingStart, pendingStart <= entries.count {
            // 流式草稿/增量被本条完整 assistant/message 原子替换；保留此前已落定步骤。
            entries.removeSubrange(pendingStart..<entries.count)
        }
        officialLivePendingStartIndex = nil
        let resolvedTurn = officialLiveTimeline?.turn
        let text = blocks.filter { ($0["type"] as? String) == "text" }
            .compactMap { $0["text"] as? String }.joined()
        var replyInserted = false
        for (index, block) in blocks.enumerated() {
            let blockType = block["type"] as? String ?? ""
            if blockType == "reasoning" || blockType == "thinking" {
                let reasoning = block["text"] as? String ?? ""
                guard !reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let step = ConversationActivityStep(kind: "think",
                                                    summary: ConversationActivitySupport.reasoningSummary(reasoning),
                    state: "ok",
                    turn: resolvedTurn, index: index,
                    detailAvailable: true,
                    canLoadDetail: true,
                    reasoningText: reasoning, live: false)
                entries.append(.reasoning(step))
            } else if blockType == "tool-call" {
                let callID = (block["id"] as? String) ?? (block["callId"] as? String) ?? ""
                let name = block["name"] as? String
                let args = officialRemoteRawArgs(block["arguments"])
                let state = (block["state"] as? String) ?? "running"
                let step = ConversationActivityStep(kind: "tool", name: name,
                                                    summary: OfficialToolDetail.summary(toolName: name, rawArgs: args),
                                                    state: state,
                                                    callID: callID.isEmpty ? nil : callID,
                                                    turn: resolvedTurn, detailAvailable: args != nil,
                                                    canLoadDetail: !callID.isEmpty,
                                                    argsRaw: args, live: true)
                if !callID.isEmpty, let existing = entries.firstIndex(where: {
                    if case .tool(let record) = $0 { return record.step.callID == callID }
                    return false
                }), case .tool(var record) = entries[existing] {
                    record.step = step
                    entries[existing] = .tool(record)
                } else {
                    entries.append(.tool(OfficialToolRecord(step: step, startedAt: time, order: entries.count)))
                }
            } else if blockType == "text", !text.isEmpty, !replyInserted {
                replyInserted = true
                let id = (replyMessageID ?? streamingDraftMessageID ?? UUID()).uuidString
                entries.append(.reply(OfficialReplyRecord(id: id, messageID: id, text: text, isFinal: false)))
            }
        }
        officialLiveTimeline?.entries = entries
        notifyReasoningDisplayChanged()
    }

    private func officialLiveApplyToolCall(_ data: JSONObject, at time: Date?) {
        let eventTurn = intValue(data["turn"])
        if let eventTurn, isFinishedTurnNumber(eventTurn) { return }
        guard officialLiveEnsure(turn: eventTurn, at: time) else { return }
        officialLiveFinishStreamingReasoning()
        guard let callID = stringValue(data["callId"]) ?? stringValue(data["id"]), !callID.isEmpty else { return }
        let name = stringValue(data["name"])
        let args = officialRemoteRawArgs(data["arguments"])
        let state = stringValue(data["state"]) ?? "running"
        var entries = officialLiveTimeline?.entries ?? []
        let id = ConversationActivityStep.stableID(kind: "tool", callId: callID,
                                                    turn: officialLiveTimeline?.turn, seq: nil, index: nil)
        if let existing = entries.firstIndex(where: {
            if case .tool(let record) = $0 { return record.step.id == id }
            return false
        }), case .tool(var record) = entries[existing] {
            if let name { record.step.name = name }
            if let args { record.step.argsRaw = args }
            record.step.state = state
            record.step.summary = OfficialToolDetail.summary(toolName: record.step.name, rawArgs: record.step.argsRaw)
            entries[existing] = .tool(record)
        } else {
            let step = ConversationActivityStep(id: id, kind: "tool", name: name,
                                                summary: OfficialToolDetail.summary(toolName: name, rawArgs: args),
                                                state: state, callID: callID,
                                                turn: officialLiveTimeline?.turn,
                                                detailAvailable: args != nil,
                                                canLoadDetail: true, argsRaw: args, live: true)
            entries.append(.tool(OfficialToolRecord(step: step, startedAt: time, order: entries.count)))
        }
        officialLiveTimeline?.entries = entries
    }

    private func officialLiveFinishStreamingReasoning() {
        guard var entries = officialLiveTimeline?.entries else { return }
        var changed = false
        for index in entries.indices {
            guard case .reasoning(var step) = entries[index], step.live else { continue }
            step.live = false
            step.state = "ok"
            entries[index] = .reasoning(step)
            changed = true
        }
        if changed {
            officialLiveTimeline?.entries = entries
            notifyReasoningDisplayChanged()
        }
    }

    private func officialLiveApplyToolResult(_ data: JSONObject) {
        let message = data["message"] as? JSONObject ?? [:]
        let source = message["source"] as? JSONObject ?? data["source"] as? JSONObject
        guard let callID = stringValue(data["callId"]) ?? stringValue(data["toolCallId"])
            ?? stringValue(message["toolCallId"]) ?? stringValue(source?["callId"]), !callID.isEmpty,
              var timeline = officialLiveTimeline,
              let eventTurn = intValue(data["turn"]) ?? timeline.turn,
              timeline.turn == nil || timeline.turn == eventTurn else { return }
        if timeline.turn == nil { timeline.turn = eventTurn; officialLiveTimeline?.turn = eventTurn }
        let messageIsError = (message["isError"] as? Bool) == true
            || (data["error"] != nil && !(data["error"] is NSNull))
        let errorCode = (data["error"] as? JSONObject)?["code"] as? String
        let state = (errorCode == "stopped" || errorCode == "aborted" || errorCode == "cancelled") ? "stopped"
            : (messageIsError ? "error" : "ok")
        let output = officialToolResultText(message["content"]) ?? stringValue(data["output"])
        let errorText = ConversationActivitySupport.errorText(data["error"])
            ?? ConversationActivitySupport.errorText(message["error"])
        var entries = timeline.entries
        let id = ConversationActivityStep.stableID(kind: "tool", callId: callID,
                                                    turn: timeline.turn, seq: nil, index: nil)
        if let existing = entries.firstIndex(where: {
            if case .tool(let record) = $0 { return record.step.id == id || record.step.callID == callID }
            return false
        }), case .tool(var record) = entries[existing] {
            record.step.state = state
            if let output { record.step.output = output }
            if let errorText { record.step.errorText = errorText }
            record.step.live = timeline.isOpen
            record.step.detailAvailable = record.step.argsRaw != nil || output != nil || errorText != nil
            entries[existing] = .tool(record)
        } else if timeline.isOpen || timeline.terminalKind != nil {
            let step = ConversationActivityStep(id: id, kind: "tool", state: state,
                                                callID: callID, turn: timeline.turn,
                                                detailAvailable: output != nil || errorText != nil,
                                                canLoadDetail: true, output: output,
                                                errorText: errorText, live: timeline.isOpen)
            entries.append(.tool(OfficialToolRecord(step: step, startedAt: nil, order: entries.count)))
        }
        officialLiveTimeline?.entries = entries
    }

    private func officialLiveApplyRetry(_ data: JSONObject, started: Bool, at time: Date?) {
        let eventTurn = intValue(data["turn"]) ?? officialLiveTimeline?.turn ?? streamingDraftTurn
        if let eventTurn, isFinishedTurnNumber(eventTurn) { return }
        guard officialLiveEnsure(turn: eventTurn, at: time) else { return }
        guard let retryId = stringValue(data["retryId"]), !retryId.isEmpty else { return }
        let failure = data["failure"] as? JSONObject
        var entries = officialLiveTimeline?.entries ?? []
        if let index = entries.firstIndex(where: {
            if case .retry(let chain) = $0 { return chain.retryId == retryId }
            return false
        }), case .retry(var chain) = entries[index] {
            if let retry = intValue(data["retry"]) { chain.retry = retry }
            if let turn = intValue(data["turn"]) { chain.turn = turn }
            if let step = intValue(data["step"]) { chain.step = step }
            if let max = intValue(data["maxRetries"]) { chain.maxRetries = max }
            if let mode = stringValue(data["mode"]) { chain.mode = mode }
            if let delay = numberValue(data["delayMs"]) { chain.delayMs = delay }
            if started {
                chain.phase = .started
                chain.inFlight = true
                chain.failureCode = nil
                chain.failureMessage = nil
            } else {
                chain.phase = .scheduled
                chain.inFlight = false
                chain.scheduledAt = time
                chain.failureCode = stringValue(failure?["code"])
                chain.failureMessage = stringValue(failure?["message"])
            }
            chain.updatedAt = time
            entries[index] = .retry(chain)
        } else {
            var chain = OfficialRetryChain(
                retryId: retryId, turn: eventTurn, step: intValue(data["step"]),
                retry: intValue(data["retry"]) ?? 1,
                maxRetries: intValue(data["maxRetries"]), mode: stringValue(data["mode"]),
                delayMs: numberValue(data["delayMs"]),
                phase: started ? .started : .scheduled,
                failureCode: started ? nil : stringValue(failure?["code"]),
                failureMessage: started ? nil : stringValue(failure?["message"]),
                scheduledAt: started ? nil : time, updatedAt: time)
            chain.inFlight = started
            entries.append(.retry(chain))
        }
        officialLiveTimeline?.entries = entries
    }

    private func officialLiveClose(turn: Int?, kind: String, reason: JSONObject?, at time: Date?) {
        if let endedTurn = turn, let current = officialLiveTimeline?.turn,
           current != endedTurn, officialLiveTimeline?.isOpen == true {
            return
        }
        if officialLiveTimeline == nil {
            officialLiveReset(turn: turn ?? streamingDraftTurn ?? rawLiveActivityGroup?.turn,
                              startedAt: turnStartedAt)
        }
        officialLiveTimeline?.turn = turn ?? officialLiveTimeline?.turn
        officialLiveTimeline?.endedAt = time ?? Date()
        officialLiveTimeline?.terminalKind = kind
        officialLiveTimeline?.isOpen = false
        var entries = officialLiveTimeline?.entries ?? []
        for index in entries.indices {
            switch entries[index] {
            case .tool(var record):
                let phase = OfficialToolPresentation.phase(record.step.state)
                if phase == .running || phase == .preparing {
                    record.step.state = "stopped"
                    record.step.live = false
                    entries[index] = .tool(record)
                } else {
                    record.step.live = false
                    entries[index] = .tool(record)
                }
            case .reasoning(var step):
                if OfficialToolPresentation.phase(step.state) == .running { step.state = "ok" }
                step.live = false
                entries[index] = .reasoning(step)
            case .retry(var chain):
                chain.inFlight = false
                if chain.phase == .scheduled { chain.phase = .cancelled }
                if chain.phase == .started {
                    if let step = chain.step, let last = officialLiveLastStepNumber {
                        chain.confirmedFailed = kind == "error" && step == last
                    } else {
                        chain.confirmedFailed = nil
                    }
                }
                entries[index] = .retry(chain)
            default:
                break
            }
        }
        let error = reason?["error"] as? JSONObject
        if kind == "error" {
            let code = stringValue(error?["code"])
            let message = stringValue(error?["message"])
            let localized = OfficialRetryPresentation.localizedFailure(code: code, message: message)
            let title = (code == "ACCOUNT_SIGNED_OUT" || code == "INTERRUPTED") ? OfficialCopy.taskStopped : OfficialCopy.turnError
            entries.append(.notice(OfficialTurnNotice(id: "live-error-\(turn.map(String.init) ?? "current")",
                                                      kind: .error, title: title,
                                                      detail: localized ?? "本轮执行出错（error）。", code: code)))
        } else if kind == "max-tokens" {
            entries.append(.notice(OfficialTurnNotice(id: "live-max-\(turn.map(String.init) ?? "current")",
                                                      kind: .maxTokens, title: OfficialCopy.maxTokens,
                                                      detail: OfficialCopy.maxTokensHint, code: nil)))
        } else if kind == "aborted" || kind == "interrupted" {
            entries.append(.notice(OfficialTurnNotice(id: "live-stop-\(turn.map(String.init) ?? "current")",
                                                      kind: .stopped, title: OfficialCopy.stoppedLabel,
                                                      detail: nil, code: nil)))
        }
        officialLiveTimeline?.entries = entries
        officialLivePendingStartIndex = nil
    }

    private func officialLiveCloseStep(_ step: Int) {
        guard var entries = officialLiveTimeline?.entries else { return }
        for index in entries.indices {
            guard case .retry(var chain) = entries[index] else { continue }
            if chain.step == step {
                if chain.phase == .scheduled {
                    chain.phase = .cancelled
                    chain.inFlight = false
                    entries[index] = .retry(chain)
                } else if chain.phase == .started, chain.inFlight {
                    chain.inFlight = false
                    entries[index] = .retry(chain)
                }
            }
        }
        officialLiveTimeline?.entries = entries
    }

    private func officialLiveMergeMissingSteps(_ group: ConversationActivityGroup) {
        if officialLiveTimeline == nil {
            // 只建一个空壳，保留紧随其后的 opening 与非步骤顺序；需要进入 pending 以免后续 full/false 误触发 isSending。
            guard isSending else { return }
            guard officialLiveEnsure(turn: group.turn, at: turnStartedAt) else { return }
        }
        var entries = officialLiveTimeline?.entries ?? []
        for step in group.steps {
            if step.isThink {
                if let entryIndex = entries.firstIndex(where: {
                    if case .reasoning(let existing) = $0 { return existing.index == step.index }
                    return false
                }), case .reasoning(var existing) = entries[entryIndex] {
                    if let summary = step.summary, !summary.isEmpty { existing.summary = summary }
                    if let state = step.state, !state.isEmpty {
                        existing.state = state
                        if state != "running" { existing.live = false }
                    }
                    if existing.seq == nil { existing.seq = step.seq }
                    if existing.resultSeq == nil { existing.resultSeq = step.resultSeq }
                    entries[entryIndex] = .reasoning(existing)
                } else {
                    entries.append(.reasoning(step))
                }
            } else if let callID = step.callID, !callID.isEmpty {
                let exists = entries.contains {
                    if case .tool(let existing) = $0 { return existing.step.callID == callID }
                    return false
                }
                if !exists {
                    entries.append(.tool(OfficialToolRecord(step: step, startedAt: nil, order: entries.count)))
                }
            }
        }
        officialLiveTimeline?.entries = entries
    }

    // MARK: - 轮次 / 审批 / 活动过程 / 历史分页 / 本机专属默认

    var hasMoreHistory: Bool { history.hasMore }
    var isLoadingOlderHistory: Bool { history.isLoadingOlder || olderLoadInFlight }
    var olderHistoryError: String? { history.olderErrorMessage }
    var pendingBusySends: [PendingBusySend] { [] }
    var busySendInFlight: Bool { false }
    var busyEnterMode: BusyEnterMode { .queue }
    var usesExplicitOlderHistoryLoading: Bool { true }
    var showsLiveActivityBlock: Bool {
        guard let group = rawLiveActivityGroup else { return false }
        return !group.isEmpty
    }

    /// 显式翻页：一次调用只请求一页（limit 50，游标与 hasMore 语义由 RemoteHistoryStore 维护）。
    /// 返回 true 仅表示有新的历史项进入时间线（可恢复阅读锚点）；返回 false 不表示已到最早——是否到头只看 `hasMoreHistory`。
    func loadOlderHistory() async -> Bool {
        guard !olderLoadInFlight,
              history.hasMore,
              !history.isLoadingOlder,
              !history.isLoading,
              !history.isRefreshing else { return false }
        let beforeFirstID = history.items.first?.id
        let versionBefore = history.itemsVersion
        olderLoadInFlight = true
        defer {
            olderLoadInFlight = false
            if pendingAuthoritativeRefreshAfterOlderLoad {
                pendingAuthoritativeRefreshAfterOlderLoad = false
                diagnosticFlag("refreshAfterOlderLoad")
                Task { @MainActor [weak self] in
                    await self?.refreshRemote()
                }
            }
        }
        await history.loadOlder()
        guard !Task.isCancelled else { return false }
        let publishedDelta = history.itemsVersion != versionBefore
        if publishedDelta {
            // 只预取本页新增/更新的历史项，不再每页全量扫描 history.items。
            startMissingRemoteAttachmentLoads(for: history.lastItemsDelta.changedItems)
        }
        if history.olderErrorMessage == nil { clearRemoteAttachmentFailuresAndRemap() }
        reconcileRuntimeStateWithAuthoritativeHistory("olderLoad")
        // reset 回退（同 seq 跨页边界）时不能只看增量列表，mergeOlder 只增不减，按有新增行处理。
        let addedRows = publishedDelta
            && (history.lastItemsDelta.isReset || history.lastItemsDelta.hasInsertions)
        return addedRows || history.items.first?.id != beforeFirstID
    }

    // MARK: - 统一过程块：历史 enrich、步骤补页、详情懒加载、实时 live-steps

    private func activityDetailKey(for step: ConversationActivityStep) -> String {
        "\(sessionID)|\(step.id)"
    }

    private func applyDetailOverlay(_ step: inout ConversationActivityStep, key: String) {
        if let overlay = stepDetailCache[key] {
            step.detailAvailable = true
            if let state = overlay.state { step.state = state }
            if let name = overlay.name, !name.isEmpty { step.name = name }
            if let text = overlay.text { step.reasoningText = text }
            if let argsRaw = overlay.argsRaw { step.argsRaw = argsRaw }
            if let output = overlay.output { step.output = output }
            if let errorText = overlay.errorText { step.errorText = errorText }
            if !overlay.diffs.isEmpty { step.diffs = overlay.diffs }
            if overlay.truncated { step.truncated = true }
            step.live = overlay.live
        }
        step.detailLoading = stepDetailLoadingKeys.contains(key)
        step.detailError = stepDetailErrors[key]
    }

    /// 把远程历史行/实时组的步骤叠加：已加载的更早步骤（去重 prepend）、总数/truncated、详情缓存/loading/error。
    private func decoratedActivityGroup(_ base: ConversationActivityGroup,
                                        fallbackTurn: Int?,
                                        isLive: Bool = false) -> ConversationActivityGroup {
        var group = base
        let turn = group.turn ?? fallbackTurn
        group.turn = turn
        if !isLive, let turn {
            let older = olderStepsByTurn[turn] ?? []
            if !older.isEmpty || !group.steps.isEmpty {
                var byID: [String: ConversationActivityStep] = [:]
                var order: [String] = []
                for step in older + group.steps {
                    if byID[step.id] == nil { order.append(step.id) }
                    // 同 id 以内联（group.steps 在后）为准，保留内联摘要与身份。
                    byID[step.id] = step
                }
                group.steps = order.compactMap { byID[$0] }
            }
            if let total = olderStepsTotalCountByTurn[turn] {
                group.stepCount = max(group.stepCount, total)
            }
            if let hasMore = olderStepsHasMoreByTurn[turn] {
                group.stepsTruncated = hasMore
            }
            group.stepsLoadingMore = olderStepsLoadingTurns.contains(turn)
            group.stepsLoadError = olderStepsErrorsByTurn[turn]
        }
        group.stepCount = max(group.stepCount, group.steps.count)
        for index in group.steps.indices {
            let key = activityDetailKey(for: group.steps[index])
            applyDetailOverlay(&group.steps[index], key: key)
        }
        return group
    }

    /// 构造 `/session/turn-steps` 的不透明 cursor：JSON.stringify([kind, callId ?? "", seq ?? "", index ?? ""])。
    private func stepCursorIdentity(for step: ConversationActivityStep) -> String? {
        let kind = step.isThink ? "think" : "tool"
        let seqValue: Any = step.seq.map { $0 as Any } ?? ""
        let indexValue: Any = step.index.map { $0 as Any } ?? ""
        let tuple: [Any] = [kind, step.callID ?? "", seqValue, indexValue]
        guard JSONSerialization.isValidJSONObject(tuple),
              let data = try? JSONSerialization.data(withJSONObject: tuple, options: []),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    /// 共享过程块“加载更早步骤”按钮的真实实现：按当前最老一步身份取上一页（默认24），prepend 并去重。
    func loadMoreActivitySteps(for group: ConversationActivityGroup) async {
        guard let turn = group.turn else { return }
        if turn < 1 {
            olderStepsErrorsByTurn[turn] = "当前轮（turn \(turn)）暂不支持分页加载更早步骤，仅显示内联步骤。"
            bumpActivityRevision()
            return
        }
        guard group.stepsTruncated else { return }
        guard !olderStepsLoadingTurns.contains(turn) else { return }
        guard let oldest = group.steps.first, let cursor = stepCursorIdentity(for: oldest) else {
            olderStepsErrorsByTurn[turn] = "最老步骤缺少分页位置，暂时只能显示内联步骤。"
            bumpActivityRevision()
            return
        }
        let sid = sessionID
        let epoch = activityRequestEpoch
        olderStepsLoadingTurns.insert(turn)
        olderStepsErrorsByTurn.removeValue(forKey: turn)
        bumpActivityRevision()
        defer {
            if activityRequestEpoch == epoch, olderStepsLoadingTurns.remove(turn) != nil {
                bumpActivityRevision()
            }
        }
        do {
            let client = try makeClient()
            let reply = try await client.sessionTurnSteps(sessionId: sid, turn: turn, cursor: cursor, limit: 24)
            try Task.checkCancellation()
            guard activityRequestEpoch == epoch, sessionID == sid else { return }
            guard (reply["ok"] as? Bool) != false else {
                throw TurnOutlineResponseError(message: "电脑端未返回更早步骤，请稍后重试。")
            }
            let rawSteps = reply["steps"] as? [JSONObject] ?? []
            let parsed = rawSteps.compactMap { RemoteTurnStep.parse($0) }
            let mapped = parsed.map { RemoteHistoryUIMapper.activityStep(from: $0, turn: turn, toolCall: nil) }
            let hasMore = ConversationActivitySupport.boolValue(reply["hasMore"]) ?? false
            if hasMore {
                guard !rawSteps.isEmpty else {
                    throw TurnOutlineResponseError(message: "这一页没有返回更早步骤，请稍后重试。")
                }
                guard let nextCursor = ConversationActivitySupport.stringValue(reply["nextCursor"]),
                      !nextCursor.isEmpty, nextCursor != cursor else {
                    throw TurnOutlineResponseError(message: "更早步骤的分页位置没有向前推进，请稍后重试。")
                }
            }
            let existing = olderStepsByTurn[turn] ?? []
            var seenIDs = Set(existing.map(\.id))
            var page: [ConversationActivityStep] = []
            for step in mapped {
                if seenIDs.insert(step.id).inserted {
                    page.append(step)
                }
            }
            olderStepsByTurn[turn] = page + existing
            olderStepsHasMoreByTurn[turn] = hasMore
            if let count = ConversationActivitySupport.intValue(reply["count"]) {
                olderStepsTotalCountByTurn[turn] = max(count, olderStepsByTurn[turn]?.count ?? 0)
            }
            olderStepsErrorsByTurn.removeValue(forKey: turn)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, activityRequestEpoch == epoch, sessionID == sid else { return }
            olderStepsErrorsByTurn[turn] = activityErrorMessage(error, fallback: "加载更早步骤失败")
        }
    }

    /// 共享过程块步骤详情懒加载：唯一 `/session/step`；缓存 key=sessionId+步骤身份，切会话/离开页面丢弃在途结果。
    func loadActivityStepDetail(_ step: ConversationActivityStep, turn: Int?) async {
        let key = activityDetailKey(for: step)
        if stepDetailCache[key] != nil || stepDetailLoadingKeys.contains(key) { return }
        let kind = step.isThink ? "think" : "tool"
        if kind == "think", step.index == nil {
            stepDetailErrors[key] = "这一步缺少 index，无法加载思考详情。"
            bumpActivityRevision()
            return
        }
        if kind == "tool", (step.callID ?? "").isEmpty {
            stepDetailErrors[key] = "这一步缺少 callId，无法加载工具详情。"
            bumpActivityRevision()
            return
        }
        let sid = sessionID
        let epoch = activityRequestEpoch
        // live 副本没有 seq/resultSeq；若历史快照已落定同一步，优先借其位置回退历史详情（直播桶清理后仍可读）。
        let persisted = persistedStepIdentity(for: step, turn: turn ?? step.turn)
        let requestSeq = step.seq ?? persisted.seq
        let requestResultSeq = step.resultSeq ?? persisted.resultSeq
        stepDetailLoadingKeys.insert(key)
        stepDetailErrors.removeValue(forKey: key)
        bumpActivityRevision()
        defer {
            if activityRequestEpoch == epoch, stepDetailLoadingKeys.remove(key) != nil {
                bumpActivityRevision()
            }
        }
        do {
            let client = try makeClient()
            let reply = try await client.sessionStep(sessionId: sid,
                                                     kind: kind,
                                                     callId: kind == "tool" ? step.callID : nil,
                                                     index: kind == "think" ? step.index : nil,
                                                     seq: requestSeq,
                                                     resultSeq: requestResultSeq)
            try Task.checkCancellation()
            guard activityRequestEpoch == epoch, sessionID == sid else { return }
            guard (reply["ok"] as? Bool) != false, let raw = reply["step"] as? JSONObject else {
                throw TurnOutlineResponseError(message: "步骤详情响应缺少 step。")
            }
            let overlay = parseStepDetail(raw, keyPrefix: key)
            if kind == "think",
               (overlay.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                stepDetailErrors[key] = "这一步暂无可显示的思考正文。"
            } else {
                stepDetailCache[key] = overlay
                stepDetailErrors.removeValue(forKey: key)
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, activityRequestEpoch == epoch, sessionID == sid else { return }
            stepDetailErrors[key] = activityErrorMessage(error, fallback: "加载步骤详情失败")
        }
    }

    private func parseStepDetail(_ raw: JSONObject, keyPrefix: String) -> ActivityStepDetailOverlay {
        let errorText = ConversationActivitySupport.stringValue(raw["errorText"])
            ?? ConversationActivitySupport.errorText(raw["error"])
        return ActivityStepDetailOverlay(
            state: ConversationActivitySupport.stringValue(raw["state"]),
            name: ConversationActivitySupport.stringValue(raw["name"]),
            text: raw["text"] as? String,
            argsRaw: ConversationActivitySupport.stringValue(raw["argsRaw"]),
            output: ConversationActivitySupport.stringValue(raw["output"]),
            errorText: errorText,
            diffs: ConversationFileDiff.parseList(raw["diffs"], idPrefix: "\(keyPrefix)-"),
            truncated: ConversationActivitySupport.boolValue(raw["truncated"]) ?? false,
            live: ConversationActivitySupport.boolValue(raw["live"]) ?? false
        )
    }

    private func persistedStepIdentity(for step: ConversationActivityStep,
                                       turn: Int?) -> (seq: Int?, resultSeq: Int?) {
        guard let turn else { return (nil, nil) }
        for item in historyItemsByFlowTurn[turn] ?? [] where item.turn == turn {
            guard let process = item.turnProcess else { continue }
            for raw in process.steps {
                if step.isThink {
                    if raw.kind == "think", raw.index == step.index {
                        return (raw.seq, raw.resultSeq)
                    }
                } else if let callID = step.callID, !callID.isEmpty, raw.callId == callID {
                    return (raw.seq, raw.resultSeq)
                }
            }
        }
        return (nil, nil)
    }

    private func activityErrorMessage(_ error: Error, fallback: String) -> String {
        if let messageError = error as? TurnOutlineResponseError {
            return messageError.localizedDescription
        }
        guard let hub = error as? AIHubDirectError else {
            return "\(fallback)：\(error.localizedDescription)"
        }
        switch hub {
        case .invalidBaseURL, .invalidCredentials, .invalidTicket, .unauthorized(_), .rateLimited(_),
             .permissionDenied, .outsideAllowed, .sessionActive:
            return hub.localizedDescription
        case .invalidRequest(let message):
            return message.isEmpty ? "\(fallback)：请求参数无效。" : message
        case .network(let message):
            return "\(fallback)：无法连接电脑端（\(message)）"
        case .http(let status, let code, let message, _):
            if status == 404 || code == "turn-not-found" || code == "step-not-found" || code == "session-not-found" {
                return "这一步或更早步骤已不在电脑上，可能已被清理。"
            }
            if status == 403 || code == "subagent-unauthorized" {
                return "没有权限读取远程过程详情，请检查电脑端权限或重新配对。"
            }
            if status == 401 {
                return "设备凭据已失效，请返回远程列表重新配对。"
            }
            if status >= 500 {
                return "电脑端过程服务暂时不可用（HTTP \(status)），请稍后重试。"
            }
            if let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return message
            }
            return hub.localizedDescription
        case .invalidResponse, .decryptionFailed, .unsupportedCompression:
            return "\(fallback)：响应无法解析，请重试或检查电脑端插件版本。"
        }
    }

    // MARK: - 远程文件卡：状态查询与下载到 App 临时目录

    /// POST `/session/artifacts`：只查询单条状态/大小/mtime；denied/missing 是正常可见状态，不是本机文件。
    func fetchRemoteArtifactInfo(path: String) async throws -> AIHubRemoteArtifactInfo {
        let remotePath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !remotePath.isEmpty else {
            throw AIHubDirectError.invalidRequest("缺少远程文件路径。")
        }
        let sid = sessionID
        let client = try makeClient()
        let infos = try await client.remoteArtifactInfos(sessionId: sid, paths: [remotePath])
        guard sessionID == sid else { throw ArtifactRemoteFileError.serviceUnavailable }
        guard let info = infos.first(where: { $0.path == remotePath }) ?? infos.first else {
            throw ArtifactRemoteFileError.invalidResponse
        }
        return info
    }

    /// 下载 `/session/file` 到 App 临时目录；本地文件名只由随机 UUID + 受限扩展名组成，
    /// 远程路径仅传给 E2EE 下载 API，不参与拼接本地路径。返回的临时 URL 才可用于 QuickLook/分享。
    func downloadRemoteArtifact(path: String) async throws -> URL {
        let remotePath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !remotePath.isEmpty else {
            throw AIHubDirectError.invalidRequest("缺少远程文件路径。")
        }
        let sid = sessionID
        let client = try makeClient()
        let fm = FileManager.default
        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("HarnessRemoteArtifacts", isDirectory: true)
        let directory = base.appendingPathComponent(Self.artifactDirectoryToken(sid), isDirectory: true)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
        } catch {
            throw AIHubFileTransferError.localFile(error.localizedDescription)
        }
        let ext = Self.artifactFileExtension(remotePath)
        let filename = "remote-\(UUID().uuidString.lowercased())" + (ext.isEmpty ? "" : ".\(ext)")
        let destination = directory.appendingPathComponent(filename, isDirectory: false)
        do {
            _ = try await client.downloadRemoteFile(sessionId: sid, path: remotePath, to: destination)
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }
        guard sessionID == sid else {
            try? fm.removeItem(at: destination)
            throw AIHubDirectError.invalidRequest("会话已切换，已丢弃远程文件副本。")
        }
        return destination
    }

    private static func artifactDirectoryToken(_ sid: String) -> String {
        var hash: UInt64 = 5381
        for scalar in sid.unicodeScalars {
            hash = ((hash << 5) &+ hash) ^ UInt64(scalar.value)
        }
        return String(hash, radix: 16)
    }

    private static func artifactFileExtension(_ remotePath: String) -> String {
        let raw = (remotePath as NSString).pathExtension.lowercased()
        let chars = raw.unicodeScalars.filter { scalar in
            (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 97 && scalar.value <= 122)
        }.map { String(describing: $0) }.joined()
        return String(chars.prefix(12))
    }

    /// 纯定位（不解析 UUID、不写任何缓存）：在已发布/暂存历史中找目标轮的首选可见行。
    private func remoteHistoryTarget(forTurn entry: TurnOutlineEntry, nextSeq: Int?) -> RemoteHistoryItem? {
        let upper = nextSeq ?? Int.max
        let items = history.jumpVisibleItems
        let matches = items.filter { item in
            if item.turn == entry.turn { return true }
            return item.seq >= entry.seq && item.seq < upper
        }
        guard !matches.isEmpty else { return nil }
        let ordered = matches.sorted { lhs, rhs in
            lhs.seq == rhs.seq ? lhs.id < rhs.id : lhs.seq < rhs.seq
        }
        guard let target = ordered.first(where: { $0.role == "user" || $0.role == "assistant" }) ?? ordered.first,
              !Self.isInternalPermissionCommand(target) else { return nil }
        return target
    }

    /// 读取已映射时间线的稳定 UUID：只查索引，不调用 baselineMessageID，无副作用。
    private func mappedMessageID(forHistoryItemID itemID: String) -> UUID? {
        guard let index = timelineMessageIndexByItemID[itemID],
              timelineHistoryMessages.indices.contains(index) else { return nil }
        return timelineHistoryMessages[index].id
    }

    /// live-only / 乐观 / 草稿兜底：从统一 messages 快照按 turn 字段或 seq 区间定位（纯读）。
    private func remoteLiveMessageID(forTurn entry: TurnOutlineEntry, nextSeq: Int?) -> UUID? {
        let upper = nextSeq ?? Int.max
        let snapshot = messages
        let candidates = snapshot.filter { message in
            guard message.role == .user || message.role == .assistant else { return false }
            if let turn = message.turn, turn == entry.turn { return true }
            if let seq = message.sourceSeq { return seq >= entry.seq && seq < upper }
            return false
        }
        guard !candidates.isEmpty else { return nil }
        let ordered = candidates.sorted { lhs, rhs in
            let leftSeq = lhs.sourceSeq ?? Int.max
            let rightSeq = rhs.sourceSeq ?? Int.max
            if leftSeq != rightSeq { return leftSeq < rightSeq }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        guard let target = ordered.first(where: { $0.role == .user }) ?? ordered.first else { return nil }
        // live-only 命中后回读统一 messages，确认该稳定 UUID 仍在（未被完成/重连清掉）；不强制刷新、不丢 live。
        let current = messages
        return current.contains(where: { $0.id == target.id }) ? target.id : nil
    }

    /// 在本机已加载/暂存的远程历史项中定位目标轮（turn == wire 轮号，或 seq 落在该轮事件区间内），返回稳定 ChatMessage UUID。
    /// 命中暂存页时先合并发布（映射在 @Published items 的同步回调里完成），再从已映射时间线读 UUID；
    /// 不在 commit 之前调用 baselineMessageID，避免提前写 seqMessageIDOwners 等缓存。
    private func remoteMessageID(forTurn entry: TurnOutlineEntry, nextSeq: Int?) -> UUID? {
        if let target = remoteHistoryTarget(forTurn: entry, nextSeq: nextSeq) {
            if jumpBatchActive { finishOlderJumpBatch(publish: true) }
            if let id = mappedMessageID(forHistoryItemID: target.id) { return id }
        }
        return remoteLiveMessageID(forTurn: entry, nextSeq: nextSeq)
    }

    /// 结束跳转批量：publish=true 合并发布暂存页（items/游标/hasMore/错误/anchor 一次写入），false 丢弃。
    /// 附件增量预取、失败重试与运行态对账在批量结束时只做一次，避免每页全量重算。
    private func finishOlderJumpBatch(publish: Bool) {
        guard jumpBatchActive else { return }
        if publish {
            let published = history.commitOlderJumpBatch()
            jumpBatchActive = false
            if published {
                startMissingRemoteAttachmentLoads(for: history.lastItemsDelta.changedItems)
            }
            if history.olderErrorMessage == nil { clearRemoteAttachmentFailuresAndRemap() }
            reconcileRuntimeStateWithAuthoritativeHistory("jumpOlderLoad")
        } else {
            history.cancelOlderJumpBatch()
            jumpBatchActive = false
        }
        olderLoadInFlight = false
        if pendingAuthoritativeRefreshAfterOlderLoad {
            pendingAuthoritativeRefreshAfterOlderLoad = false
            diagnosticFlag("refreshAfterOlderLoad")
            Task { @MainActor [weak self] in
                await self?.refreshRemote()
            }
        }
    }

    /// 轮次导航跳转（远程）：不用 beforeSeq=entry.seq+1 拿孤页、不拼窗口、不动 streamCursor；
    /// 跨页跳转在 RemoteHistoryStore 暂存多页，结束时一次性发布（items/游标/hasMore/错误），
    /// 每页消费之间仍检查取消、切会话、authorityGeneration；流式生成可与暂存翻页并存。
    func jumpToTurn(_ entry: TurnOutlineEntry, nextSeq: Int? = nil) async throws -> UUID {
        try Task.checkCancellation()
        let sid = sessionID
        guard isReady else {
            throw WebEngineError(message: "远程会话尚未加载完成，请稍后重试。")
        }
        let historyEpoch = history.authoritativeGeneration
        defer {
            // 取消/切会话/authority 变化离开时丢弃未发布暂存页，不把旧代次数据写回。
            if jumpBatchActive { finishOlderJumpBatch(publish: false) }
        }
        while true {
            try Task.checkCancellation()
            guard sessionID == sid else {
                throw WebEngineError(message: "会话已切换，已取消轮次跳转。")
            }
            guard history.authoritativeGeneration == historyEpoch else {
                throw WebEngineError(message: "远程历史已刷新，已取消轮次跳转，请重试。")
            }
            if let id = remoteMessageID(forTurn: entry, nextSeq: nextSeq) {
                if jumpBatchActive { finishOlderJumpBatch(publish: true) }
                return id
            }

            let items = history.jumpVisibleItems
            if let firstSeq = items.first?.seq, firstSeq <= entry.seq {
                if jumpBatchActive { finishOlderJumpBatch(publish: true) }
                throw WebEngineError(message: "该轮没有可定位的消息")
            }
            if let lastSeq = items.last?.seq, entry.seq > lastSeq {
                if jumpBatchActive { finishOlderJumpBatch(publish: true) }
                throw WebEngineError(message: "该轮尚无已加载的消息，请先刷新到最新后重试。")
            }
            guard history.jumpBatchHasMoreValue else {
                if jumpBatchActive { finishOlderJumpBatch(publish: true) }
                throw WebEngineError(message: "该轮没有可定位的消息")
            }
            if !jumpBatchActive,
               olderLoadInFlight || history.isLoadingOlder || history.isLoading || history.isRefreshing {
                throw WebEngineError(message: "正在加载远程历史，请稍后重试跳转。")
            }
            if !jumpBatchActive {
                history.beginOlderJumpBatch()
                jumpBatchActive = true
                olderLoadInFlight = true
                diagnosticFlag("jumpOlderBatch")
            }

            let beforeCount = items.count
            let beforeFirstSeq = items.first?.seq
            let beforeCursor = history.jumpBatchOlderPagingCursor
            let beforeOldestSeq = history.jumpBatchOldestSeqValue
            let beforeHasMore = history.jumpBatchHasMoreValue
            let loaded = await history.stageOlderJumpPage()
            try Task.checkCancellation()
            guard sessionID == sid else {
                throw WebEngineError(message: "会话已切换，已取消轮次跳转。")
            }
            guard history.authoritativeGeneration == historyEpoch else {
                throw WebEngineError(message: "远程历史已刷新，已取消轮次跳转，请重试。")
            }
            if let id = remoteMessageID(forTurn: entry, nextSeq: nextSeq) {
                // 历史命中时 remoteMessageID 已内部 commit；仅 live/草稿兜底命中时还需提交暂存页。
                if jumpBatchActive { finishOlderJumpBatch(publish: true) }
                return id
            }

            let afterItems = history.jumpVisibleItems
            let afterCount = afterItems.count
            let afterFirstSeq = afterItems.first?.seq
            let afterCursor = history.jumpBatchOlderPagingCursor
            let progressed = afterCount != beforeCount
                || afterFirstSeq != beforeFirstSeq
                || afterCursor != beforeCursor
                || history.jumpBatchOldestSeqValue != beforeOldestSeq
                || history.jumpBatchHasMoreValue != beforeHasMore
            if progressed { continue }
            if loaded {
                finishOlderJumpBatch(publish: true)
                throw WebEngineError(message: "加载更早的远程历史没有进展，无法定位该轮。")
            }
            if let error = history.jumpBatchErrorMessage, !error.isEmpty {
                finishOlderJumpBatch(publish: true)
                throw WebEngineError(message: error)
            }
            if !jumpBatchActive,
               olderLoadInFlight || history.isLoadingOlder || history.isLoading || history.isRefreshing {
                throw WebEngineError(message: "正在加载远程历史，请稍后重试跳转。")
            }
            if !history.jumpBatchHasMoreValue {
                finishOlderJumpBatch(publish: true)
                throw WebEngineError(message: "该轮没有可定位的消息")
            }
            finishOlderJumpBatch(publish: true)
            throw WebEngineError(message: "加载更早的远程历史没有进展，无法定位该轮。")
        }
    }

    var permissionOptions: [PermissionOption] { [] }
    var currentPermission: String { "readonly" }
    var currentPermissionDisplayName: String { capabilities.canSend ? "可输入" : "只读" }
    var agentPresets: [AgentPresetOption] { [] }
    var agentPresetError: String? { nil }
    var selectedPreset: String { "chat" }
    var slashCommands: [SlashCommandOption] { [] }
    var sessions: [SessionRow] { [] }
    var workspaces: [WorkspaceRow] { [] }
    var workspaceForNewSession: String? { nil }
    var goal: SessionGoal? { nil }
    var todos: [SessionTodoItem] { [] }

    // MARK: - 内存草稿（委托 App 根级存储，按 profile.id + sessionID 隔离）

    var currentDraftKey: String {
        RemoteChatDraftStore.key(profileID: profile.id, sessionID: history.sessionID)
    }

    func draftText(for key: String) -> String { draftStore.text(for: key) }
    func draftImages(for key: String) -> [PendingImageAttachment] { draftStore.images(for: key) }
    func draftFiles(for key: String) -> [PendingFileAttachment] { draftStore.files(for: key) }

    func setDraftText(_ text: String, for key: String?) {
        objectWillChange.send()
        draftStore.setText(text, for: key ?? currentDraftKey)
    }

    func appendDraftImages(_ images: [PendingImageAttachment], for key: String?) {
        guard !images.isEmpty else { return }
        objectWillChange.send()
        draftStore.appendImages(images, for: key ?? currentDraftKey)
    }

    func removeDraftImage(id: UUID, for key: String?) {
        objectWillChange.send()
        draftStore.removeImage(id: id, for: key ?? currentDraftKey)
    }

    func appendDraftFiles(_ files: [PendingFileAttachment], for key: String?) {
        guard !files.isEmpty else { return }
        objectWillChange.send()
        draftStore.appendFiles(files, for: key ?? currentDraftKey)
    }

    func removeDraftFile(id: UUID, for key: String?) {
        let resolvedKey = key ?? currentDraftKey
        objectWillChange.send()
        let removed = draftStore.files(for: resolvedKey).first { $0.id == id }
        draftStore.removeFile(id: id, for: resolvedKey)
        if let url = removed?.localFileURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func clearDraft(for key: String?) {
        let resolvedKey = key ?? currentDraftKey
        objectWillChange.send()
        let files = draftStore.files(for: resolvedKey)
        draftStore.clear(for: resolvedKey)
        cleanupStagedFiles(files)
    }

    /// 发送开始清空草稿时保留已快照的本地暂存副本；上传成功/失败恢复后再决定清理或回填。
    private func clearDraftKeepingStagedFiles(for key: String?) {
        objectWillChange.send()
        draftStore.clear(for: key ?? currentDraftKey)
    }

    func noteDraftFocus(for key: String) {
        draftStore.noteFocus(for: key)
    }

    func consumeDraftFocus(for key: String) -> Bool {
        draftStore.consumeFocus(for: key)
    }

    private func restoreDraftIfEmpty(_ text: String, images: [PendingImageAttachment] = []) {
        let files = activeRestoreFiles
        guard !text.isEmpty || !images.isEmpty || !files.isEmpty else { return }
        objectWillChange.send()
        draftStore.restoreIfEmpty(text: text, images: images, files: files, for: currentDraftKey)
        if !files.isEmpty {
            draftStore.appendFilesIfMissing(files, for: currentDraftKey)
        }
    }

    func dismissError() {
        transientErrorText = nil
        streamNoticeText = nil
        modelErrorText = nil
        dismissedErrorMessage = history.errorMessage
        objectWillChange.send()
    }

    // MARK: - 错误与降级辅助

    private func downgradeToReadOnly() {
        guard capabilities != .aiHubReadOnly else { return }
        capabilities = .aiHubReadOnly
    }

    private func setStreamNotice(_ message: String) {
        streamNoticeText = message
        transientErrorText = message
    }

    private func clearStreamNotice() {
        guard let notice = streamNoticeText else { return }
        if transientErrorText == notice { transientErrorText = nil }
        streamNoticeText = nil
    }

    private func errorMessage(of error: Error) -> String {
        if let hub = error as? AIHubDirectError { return hub.localizedDescription }
        return error.localizedDescription
    }

    private func isPendingSend(_ clientMessageId: String) -> Bool {
        optimisticSends.contains { $0.clientMessageId == clientMessageId }
            || activeSendClientMessageID == clientMessageId
    }

    // MARK: - 发送（build 92：文本/图片；乐观 + 幂等 clientMessageId + delivery 核对 + 草稿恢复）

    func send(_ rawText: String, images: [Data], busyMode: BusyEnterMode?) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard capabilities.canSend else {
            setActionError("当前为远程只读模式，无法发送消息。")
            return
        }
        guard images.count <= Self.maxOutboundImages else {
            setActionError("每条消息最多附带 \(Self.maxOutboundImages) 张图片，请先移除部分图片。")
            return
        }
        guard images.allSatisfy({ !$0.isEmpty }) else {
            setActionError("存在无法读取的空图片，请重新添加后再发送。")
            return
        }
        if busyMode != nil, !capabilities.supportsBusySend {
            setActionError("当前远程会话暂不支持排队或插话，请等待本轮回复完成。")
            return
        }
        let draftKey = currentDraftKey
        let draftFileSnapshot = draftStore.files(for: draftKey)
        guard !text.isEmpty || !images.isEmpty || !draftFileSnapshot.isEmpty else { return }
        guard isReady, currentSessionID != nil else {
            setActionError("远程会话尚未准备好，请稍后再试。")
            return
        }
        guard !isSending, activeSendClientMessageID == nil else { return }

        let clientMessageId: String
        if let retry = pendingRetry,
           retry.text == text,
           retry.images == images,
           retry.files == draftFileSnapshot {
            clientMessageId = retry.clientMessageId
        } else {
            clientMessageId = UUID().uuidString.lowercased()
        }
        pendingRetry = nil

        let draftTextSnapshot = draftStore.text(for: draftKey)
        let draftImageSnapshot = draftStore.images(for: draftKey)
        let hadDraft = !draftTextSnapshot.isEmpty
            || !draftImageSnapshot.isEmpty
            || !draftFileSnapshot.isEmpty
        let restoreText = draftTextSnapshot.isEmpty ? text : draftTextSnapshot
        let restoreImages = draftImageSnapshot.isEmpty
            ? images.enumerated().map { index, data in
                PendingImageAttachment(data: data,
                                       mediaType: "image/jpeg",
                                       name: "photo-\(index + 1).jpg")
            }
            : draftImageSnapshot
        let restoreFiles = draftFileSnapshot
        if hadDraft { clearDraftKeepingStagedFiles(for: draftKey) }

        let localImages = restoreImages.map {
            ChatImageAttachment.local(data: $0.data, name: $0.name, mediaType: $0.mediaType)
        }
        localSentImagesByClientID[clientMessageId] = localImages
        remapHistoryUserItems(clientMessageID: clientMessageId)
        let optimistic = OptimisticSend(clientMessageId: clientMessageId,
                                        text: text,
                                         message: ChatMessage(role: .user,
                                                              text: optimisticDisplayText(text, files: restoreFiles),
                                                              imageAttachments: localImages,
                                                              id: UUID(),
                                                              sourceSeq: nil),
                                        restoreImages: restoreImages)
        optimisticSends.append(optimistic)
        activeSendClientMessageID = clientMessageId
        activeRestoreSnapshot = (clientMessageId, restoreText, restoreImages)
        activeRestoreFiles = restoreFiles
        didHandOffActiveSend = false
        sendTask?.cancel()
        sendTask = Task { @MainActor [weak self] in
            await self?.performSend(text: text,
                                    images: images,
                                    files: restoreFiles,
                                    clientMessageId: clientMessageId,
                                    restoreText: restoreText,
                                    restoreImages: restoreImages)
            guard let self, self.activeSendClientMessageID == clientMessageId else { return }
            self.sendTask = nil
        }
        clearLiveActivityForNewSendIfNeeded()
        isSending = true
        lastTurnFailed = false
        turnStartedAt = nil
        turnEndedAt = nil
        activityItems = []
        resetStreamingDraftText()
        streamingDraftMessageID = UUID()
        streamingDraftTurn = nil
        hasFinalAssistantForCurrentTurn = false
        transientErrorText = nil
        streamNoticeText = nil
        modelErrorText = nil
        dismissedErrorMessage = history.errorMessage
    }

    private func setActionError(_ message: String) {
        streamNoticeText = nil
        transientErrorText = message
    }

    private func performSend(text: String,
                             images: [Data],
                             files: [PendingFileAttachment],
                             clientMessageId: String,
                             restoreText: String,
                             restoreImages: [PendingImageAttachment]) async {
        do {
            let client = try makeClient()
            let outboundImages = try await prepareOutboundImages(images,
                                                                 client: client,
                                                                 sessionID: sessionID,
                                                                 restoreImages: restoreImages)
            let uploadedFiles = try await prepareOutboundFiles(files,
                                                               client: client,
                                                               sessionID: sessionID)
            guard isPendingSend(clientMessageId) else { return }
            // 图片/文件已上传完成、即将投递 prompt：此后取消走 stopSession，而不是本地撤回。
            didHandOffActiveSend = true
            let sendText = composedRemotePromptText(text, files: uploadedFiles)
            let reply = try await client.sendMessage(sessionId: sessionID,
                                                     text: sendText,
                                                     mode: nil,
                                                     clientMessageId: clientMessageId,
                                                     images: outboundImages)
            if (reply["handledAs"] as? String) == "command" {
                cleanupStagedFiles(files)
                activeRestoreFiles = []
                handleCommandAccepted(clientMessageId: clientMessageId)
                return
            }
            guard (reply["accepted"] as? Bool) == true else { throw AIHubDirectError.invalidResponse }
            cleanupStagedFiles(files)
            activeRestoreFiles = []
            guard isPendingSend(clientMessageId) else { return }
            // 已受理：保留乐观行/保持 isSending，等待 user/message → assistant/chunk → turn/end。
            transientErrorText = nil
            streamNoticeText = nil
        } catch {
            guard isPendingSend(clientMessageId) else { return }
            if !didHandOffActiveSend && (!images.isEmpty || !files.isEmpty) {
                handleImageUploadFailure(error,
                                         clientMessageId: clientMessageId,
                                         restoreText: restoreText,
                                         restoreImages: restoreImages)
                return
            }
            await handleSendFailure(error,
                                    text: text,
                                    clientMessageId: clientMessageId,
                                    restoreText: restoreText,
                                    restoreImages: restoreImages)
        }
    }

    /// 总原始字节 ≤ 1.5MB 全部 inline；否则逐张走 upload/begin→chunk→finish，失败 abort。
    private func prepareOutboundImages(_ images: [Data],
                                       client: AIHubDirectClient,
                                       sessionID sid: String,
                                       restoreImages: [PendingImageAttachment]) async throws -> [AIHubOutboundImage] {
        guard !images.isEmpty else { return [] }
        let totalBytes = images.reduce(0) { $0 + $1.count }
        if totalBytes <= Self.inlineImageByteLimit {
            return images.map { AIHubOutboundImage(mediaType: "image/jpeg", name: nil, source: .inline($0)) }
        }
        var result: [AIHubOutboundImage] = []
        result.reserveCapacity(images.count)
        for (index, data) in images.enumerated() {
            try Task.checkCancellation()
            let name = index < restoreImages.count ? restoreImages[index].name : "photo-\(index + 1).jpg"
            let uploadID = try await client.uploadImage(sessionId: sid, data: data, mediaType: "image/jpeg", name: name)
            try Task.checkCancellation()
            result.append(AIHubOutboundImage(mediaType: "image/jpeg", name: name, source: .uploaded(uploadId: uploadID)))
        }
        return result
    }

    /// 远程文件附件：读取手机本地暂存副本，逐个上传到电脑端本会话收件箱，失败/取消走 abort。
    private func prepareOutboundFiles(_ files: [PendingFileAttachment],
                                      client: AIHubDirectClient,
                                      sessionID sid: String) async throws -> [AIHubUploadedFile] {
        guard !files.isEmpty else { return [] }
        var result: [AIHubUploadedFile] = []
        result.reserveCapacity(files.count)
        for file in files {
            try Task.checkCancellation()
            guard let url = file.localFileURL else {
                throw AIHubDirectError.invalidRequest("附件「\(file.name)」的本地副本不存在，请重新选择。")
            }
            let data = try await Task.detached(priority: .userInitiated) {
                try Data(contentsOf: url, options: .mappedIfSafe)
            }.value
            try Task.checkCancellation()
            guard !data.isEmpty else {
                throw AIHubDirectError.invalidRequest("附件「\(file.name)」为空，无法上传。")
            }
            let uploaded = try await client.uploadInboxFile(sessionId: sid, data: data, name: file.name)
            try Task.checkCancellation()
            result.append(uploaded)
        }
        return result
    }

    /// 插件约定：收件箱落盘文件的绝对路径写成 `@路径`（含空白时 `@"路径"`）随消息正文发给宿主。
    private func composedRemotePromptText(_ base: String, files: [AIHubUploadedFile]) -> String {
        guard !files.isEmpty else { return base }
        let header = "已上传文件（电脑端收件箱，可用文件工具读取）："
        let lines = files.map { file -> String in
            let mention = remoteFileMention(path: file.path)
            return "- \(mention) （\(file.name)，\(Self.fileSizeText(file.bytes))）"
        }
        let note = header + "\n" + lines.joined(separator: "\n")
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? note : trimmed + "\n\n" + note
    }

    private func remoteFileMention(path: String) -> String {
        let needsQuote = path.rangeOfCharacter(from: .whitespacesAndNewlines) != nil
        return needsQuote ? "@\"\(path)\"" : "@\(path)"
    }

    private static func fileSizeText(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024.0) }
        return String(format: "%.1f MB", Double(bytes) / (1024.0 * 1024.0))
    }

    private func optimisticDisplayText(_ text: String, files: [PendingFileAttachment]) -> String {
        guard !files.isEmpty else { return text }
        let note = "已附加文件：\n" + files.map { "- \($0.name)" }.joined(separator: "\n")
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? note : trimmed + "\n\n" + note
    }

    private func cleanupStagedFiles(_ files: [PendingFileAttachment]) {
        for file in files {
            guard let url = file.localFileURL else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// 上传发生在 prompt 投递之前：不清能力位，恢复文字+图片+文件草稿并报真实中文原因。
    private func handleImageUploadFailure(_ error: Error,
                                          clientMessageId: String,
                                          restoreText: String,
                                          restoreImages: [PendingImageAttachment]) {
        let isPermission = (error as? AIHubDirectError).map { hub in
            if case .permissionDenied = hub { return true }
            if case .http(let status, _, _, _) = hub { return status == 403 }
            return false
        } ?? false
        let attachmentLabel = activeRestoreFiles.isEmpty ? "图片" : "附件"
        let retained = activeRestoreFiles.isEmpty ? "文字和图片草稿已保留。" : "文字、图片和文件草稿已保留。"
        let message = isPermission
            ? "无法发送\(attachmentLabel)：当前电脑端未授予文件传输（transfer）权限，\(retained)"
            : "\(attachmentLabel)上传失败：\(Self.cleanDetail(errorMessage(of: error)))，草稿已保留。"
        appendDiagnostic("image upload failed \(diagnosticErrorSummary(error))")
        failPendingSend(clientMessageId: clientMessageId,
                        restoreText: restoreText,
                        restoreImages: restoreImages,
                        errorMessage: message,
                        keepRetryID: false)
    }

    /// 去掉错误文案尾部句号，避免与后续中文分句标点叠用。
    private static func cleanDetail(_ raw: String) -> String {
        let detail = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.hasSuffix("。") ? String(detail.dropLast()) : detail
    }

    private func handleCommandAccepted(clientMessageId: String) {
        guard let index = optimisticSends.firstIndex(where: { $0.clientMessageId == clientMessageId }) else { return }
        optimisticSends.remove(at: index)
        if activeSendClientMessageID == clientMessageId { activeSendClientMessageID = nil }
        if pendingRetry?.clientMessageId == clientMessageId { pendingRetry = nil }
        if activeRestoreSnapshot?.clientMessageId == clientMessageId { activeRestoreSnapshot = nil }
        activeRestoreFiles = []
        if sendTask != nil { sendTask = nil }
        didHandOffActiveSend = false
        isSending = false
        resetStreamingDraftText()
        streamingDraftMessageID = nil
        streamingDraftTurn = nil
        hasFinalAssistantForCurrentTurn = false
        setActionError("已作为电脑端命令处理（当前远程输入暂不显示命令输出）。")
    }

    private func handleSendFailure(_ error: Error,
                                   text: String,
                                   clientMessageId: String,
                                   restoreText: String,
                                   restoreImages: [PendingImageAttachment]) async {
        guard let hub = error as? AIHubDirectError else {
            await resolveUncertainSend(error: error,
                                       clientMessageId: clientMessageId,
                                       restoreText: restoreText,
                                       restoreImages: restoreImages)
            return
        }
        switch hub {
        case .http(let status, let code, _, _):
            if status == 403 {
                downgradeToReadOnly()
                failPendingSend(clientMessageId: clientMessageId,
                                restoreText: restoreText,
                                restoreImages: restoreImages,
                                errorMessage: "发送被拒绝：\(hub.localizedDescription)",
                                keepRetryID: false)
            } else if status == 404 || code == "session-not-found" {
                failPendingSend(clientMessageId: clientMessageId,
                                restoreText: restoreText,
                                restoreImages: restoreImages,
                                errorMessage: "会话不存在或已在电脑端删除，无法发送。",
                                keepRetryID: false)
            } else if status >= 500 {
                await resolveUncertainSend(error: hub,
                                           clientMessageId: clientMessageId,
                                           restoreText: restoreText,
                                           restoreImages: restoreImages)
            } else {
                failPendingSend(clientMessageId: clientMessageId,
                                restoreText: restoreText,
                                restoreImages: restoreImages,
                                errorMessage: "发送失败：\(hub.localizedDescription)",
                                keepRetryID: false)
            }
        case .permissionDenied:
            downgradeToReadOnly()
            failPendingSend(clientMessageId: clientMessageId,
                            restoreText: restoreText,
                            restoreImages: restoreImages,
                            errorMessage: "发送被拒绝：\(hub.localizedDescription)",
                            keepRetryID: false)
        case .outsideAllowed, .sessionActive:
            failPendingSend(clientMessageId: clientMessageId,
                            restoreText: restoreText,
                            restoreImages: restoreImages,
                            errorMessage: "发送失败：\(hub.localizedDescription)",
                            keepRetryID: false)
        case .network, .invalidResponse, .invalidTicket:
            await resolveUncertainSend(error: hub,
                                       clientMessageId: clientMessageId,
                                       restoreText: restoreText,
                                       restoreImages: restoreImages)
        case .decryptionFailed, .unsupportedCompression:
            // 服务端已响应但客户端无法解码：结果不明，先确认投递状态再决定恢复草稿/保留等待。
            await resolveUncertainSend(error: hub,
                                       clientMessageId: clientMessageId,
                                       restoreText: restoreText,
                                       restoreImages: restoreImages)
        case .rateLimited:
            failPendingSend(clientMessageId: clientMessageId,
                            restoreText: restoreText,
                            restoreImages: restoreImages,
                            errorMessage: hub.localizedDescription,
                            keepRetryID: true)
        case .unauthorized, .invalidCredentials, .invalidBaseURL, .invalidRequest:
            failPendingSend(clientMessageId: clientMessageId,
                            restoreText: restoreText,
                            restoreImages: restoreImages,
                            errorMessage: "发送失败：\(hub.localizedDescription)",
                            keepRetryID: false)
        }
    }

    private func resolveUncertainSend(error: Error,
                                      clientMessageId: String,
                                      restoreText: String,
                                      restoreImages: [PendingImageAttachment]) async {
        guard isPendingSend(clientMessageId) else { return }
        do {
            let client = try makeClient()
            let reply = try await client.getDelivery(sessionId: sessionID, clientMessageId: clientMessageId)
            guard isPendingSend(clientMessageId) else { return }
            if (reply["delivered"] as? Bool) == true {
                // 已送达：保留乐观行与 isSending，等待流/快照补齐真实消息与后续回复。
                cleanupStagedFiles(activeRestoreFiles)
                activeRestoreFiles = []
                streamNoticeText = nil
                if transientErrorText == Self.reconnectNotice { transientErrorText = nil }
                if streamTask == nil { startStreaming() }
                return
            }
            failPendingSend(clientMessageId: clientMessageId,
                            restoreText: restoreText,
                            restoreImages: restoreImages,
                            errorMessage: "消息未送达电脑端，已恢复草稿；重试将复用同一请求编号。",
                            keepRetryID: true)
        } catch let deliveryError as AIHubDirectError {
            guard isPendingSend(clientMessageId) else { return }
            switch deliveryError {
            case .http(let status, let code, _, _):
                if status == 404 || code == "session-not-found" {
                    failPendingSend(clientMessageId: clientMessageId,
                                    restoreText: restoreText,
                                    restoreImages: restoreImages,
                                    errorMessage: "会话不存在或已在电脑端删除，无法发送。",
                                    keepRetryID: false)
                } else if status == 403 {
                    downgradeToReadOnly()
                    failPendingSend(clientMessageId: clientMessageId,
                                    restoreText: restoreText,
                                    restoreImages: restoreImages,
                                    errorMessage: "无法确认发送结果：\(deliveryError.localizedDescription)",
                                    keepRetryID: true)
                } else {
                    failPendingSend(clientMessageId: clientMessageId,
                                    restoreText: restoreText,
                                    restoreImages: restoreImages,
                                    errorMessage: "发送结果尚未确认（\(errorMessage(of: deliveryError))），已恢复草稿；可直接重试，将复用同一请求编号。",
                                    keepRetryID: true)
                }
            case .permissionDenied:
                downgradeToReadOnly()
                failPendingSend(clientMessageId: clientMessageId,
                                restoreText: restoreText,
                                restoreImages: restoreImages,
                                errorMessage: "无法确认发送结果：\(deliveryError.localizedDescription)",
                                keepRetryID: true)
            case .unauthorized, .invalidCredentials, .invalidBaseURL:
                failPendingSend(clientMessageId: clientMessageId,
                                restoreText: restoreText,
                                restoreImages: restoreImages,
                                errorMessage: "无法确认发送结果：\(deliveryError.localizedDescription)",
                                keepRetryID: true)
            default:
                failPendingSend(clientMessageId: clientMessageId,
                                restoreText: restoreText,
                                restoreImages: restoreImages,
                                errorMessage: "发送结果尚未确认（\(errorMessage(of: deliveryError))），已恢复草稿；可直接重试，将复用同一请求编号。",
                                keepRetryID: true)
            }
        } catch {
            guard isPendingSend(clientMessageId) else { return }
            failPendingSend(clientMessageId: clientMessageId,
                            restoreText: restoreText,
                            restoreImages: restoreImages,
                            errorMessage: "发送结果尚未确认（\(error.localizedDescription)），已恢复草稿；可直接重试，将复用同一请求编号。",
                            keepRetryID: true)
        }
    }

    private func failPendingSend(clientMessageId: String,
                                 restoreText: String,
                                 restoreImages: [PendingImageAttachment],
                                 errorMessage: String,
                                 keepRetryID: Bool) {
        let wasPending = optimisticSends.contains { $0.clientMessageId == clientMessageId }
            || activeSendClientMessageID == clientMessageId
        optimisticSends.removeAll { $0.clientMessageId == clientMessageId }
        if activeSendClientMessageID == clientMessageId { activeSendClientMessageID = nil }
        if keepRetryID {
            pendingRetry = PendingRetry(text: restoreText.trimmingCharacters(in: .whitespacesAndNewlines),
                                        clientMessageId: clientMessageId,
                                        images: restoreImages.map(\.data),
                                        files: activeRestoreFiles)
        } else if pendingRetry?.clientMessageId == clientMessageId {
            pendingRetry = nil
        }
        localSentImagesByClientID.removeValue(forKey: clientMessageId)
        if activeRestoreSnapshot?.clientMessageId == clientMessageId { activeRestoreSnapshot = nil }
        didHandOffActiveSend = false
        if sendTask != nil { sendTask = nil }
        if wasPending {
            isSending = false
            resetStreamingDraftText()
            streamingDraftMessageID = nil
            streamingDraftTurn = nil
            hasFinalAssistantForCurrentTurn = false
            restoreDraftIfEmpty(restoreText, images: restoreImages)
        }
        setActionError(errorMessage)
    }

    // MARK: - 停止（仅请求取消；等 turn/end 决定状态）

    func cancelCurrentTurn() {
        guard isSending, capabilities.canStop, !stopRequestInFlight else { return }
        if let cid = activeSendClientMessageID, !didHandOffActiveSend {
            // 上传/等待受理阶段尚未把 prompt 交给电脑端：本地取消并恢复草稿，不发 stopSession。
            let snapshot = activeRestoreSnapshot
            sendTask?.cancel()
            sendTask = nil
            let restoreText = snapshot?.text ?? optimisticSends.first(where: { $0.clientMessageId == cid })?.text ?? ""
            let restoreImages = snapshot?.images ?? optimisticSends.first(where: { $0.clientMessageId == cid })?.restoreImages ?? []
            failPendingSend(clientMessageId: cid,
                            restoreText: restoreText,
                            restoreImages: restoreImages,
                            errorMessage: "已取消发送，草稿已恢复。",
                            keepRetryID: false)
            // 用户主动取消不是错误：草稿已恢复，不显示红色错误横幅。
            transientErrorText = nil
            streamNoticeText = nil
            return
        }
        stopRequestInFlight = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.stopRequestInFlight = false }
            do {
                let client = try self.makeClient()
                let reply = try await client.stopSession(sessionId: self.sessionID)
                guard (reply["accepted"] as? Bool) == true else { throw AIHubDirectError.invalidResponse }
                // 成功只表示取消已受理：保持 isSending，等待流中的 turn/end。
            } catch {
                self.handleStopFailure(error)
            }
        }
    }

    private func handleStopFailure(_ error: Error) {
        if let hub = error as? AIHubDirectError {
            if case .http(let status, _, _, _) = hub, status == 403 {
                downgradeToReadOnly()
            } else if case .permissionDenied = hub {
                downgradeToReadOnly()
            }
        }
        setActionError("停止请求失败：\(errorMessage(of: error))")
    }

    // MARK: - SSE 生命周期与重连

    private func runStreamLoop(token: UUID) async {
        var attempt = 0
        var serverRetryMs: Int?
        while !Task.isCancelled, streamTaskToken == token {
            var receivedAny = false
            var needsResync = false
            var severeFailure = false
            var endedCleanly = false
            do {
                let client = try makeClient()
                let cursor = streamCursor > 0 ? streamCursor : nil
                appendDiagnostic("stream connect cursor=\(cursor.map(String.init) ?? "0") attempt=\(attempt)")
                let stream = client.sessionStream(sessionId: sessionID, lastSeq: cursor)
                for try await event in stream {
                    if Task.isCancelled || streamTaskToken != token { return }
                    receivedAny = true
                    if let retry = event.retryMs, retry > 0 { serverRetryMs = retry }
                    if let seq = event.seq, seq > streamCursor { streamCursor = seq }
                    clearStreamNotice()
                    let result = applyStreamEvent(event)
                    if result == .resyncRequired {
                        needsResync = true
                        break
                    }
                    if result == .reconnectOnly {
                        endedCleanly = true
                        break
                    }
                }
                if Task.isCancelled || streamTaskToken != token { return }
                appendDiagnostic("stream EOF endedCleanly=\(endedCleanly ? 1 : 0) needsResync=\(needsResync ? 1 : 0) received=\(receivedAny ? 1 : 0) cursor=\(streamCursor)")
                if needsResync {
                    await recoverFromResync(token: token)
                    if Task.isCancelled || streamTaskToken != token { return }
                    attempt = 0
                    continue
                }
                // 正常 EOF：连接被服务端关闭/收尾，按退避重连。
                if !endedCleanly, transientErrorText == nil || streamNoticeText != nil {
                    setStreamNotice(Self.reconnectNotice)
                }
            } catch {
                if Task.isCancelled || streamTaskToken != token { return }
                if error is CancellationError { return }
                appendDiagnostic("stream error \(diagnosticErrorSummary(error)) cursor=\(streamCursor)")
                severeFailure = handleStreamFailure(error)
            }
            if Task.isCancelled || streamTaskToken != token { return }
            let retryAttempt = receivedAny ? 0 : attempt
            let delayMs = reconnectDelayMs(attempt: retryAttempt,
                                           serverRetryMs: serverRetryMs,
                                           severe: severeFailure)
            appendDiagnostic("stream reconnect delay=\(delayMs) attempt=\(retryAttempt) severe=\(severeFailure ? 1 : 0) cursor=\(streamCursor)")
            attempt = receivedAny ? 1 : attempt + 1
            try? await Task.sleep(nanoseconds: UInt64(delayMs) * 1_000_000)
        }
    }

    private func handleStreamFailure(_ error: Error) -> Bool {
        guard let hub = error as? AIHubDirectError else {
            setStreamNotice("实时连接异常：\(error.localizedDescription)")
            return false
        }
        switch hub {
        case .unauthorized, .invalidCredentials, .invalidBaseURL, .invalidTicket:
            setStreamNotice("实时连接鉴权失败：\(hub.localizedDescription)")
            return true
        case .http(let status, _, _, _) where status == 403:
            downgradeToReadOnly()
            setStreamNotice("实时连接被拒绝：\(hub.localizedDescription)")
            return true
        case .permissionDenied:
            downgradeToReadOnly()
            setStreamNotice("实时连接被拒绝：\(hub.localizedDescription)")
            return true
        case .network:
            setStreamNotice(Self.reconnectNotice)
            return false
        default:
            setStreamNotice("实时连接异常：\(hub.localizedDescription)")
            return false
        }
    }

    private func reconnectDelayMs(attempt: Int, serverRetryMs: Int?, severe: Bool) -> Int {
        let cap = severe ? 60_000 : 15_000
        let floor = severe ? 10_000 : 500
        var delay = min(max(serverRetryMs ?? 1_000, floor), cap)
        let doublings = min(max(attempt, 0), 5)
        for _ in 0..<doublings {
            delay = min(delay * 2, cap)
            if delay == cap { break }
        }
        return max(delay, 500)
    }

    /// resync-required：丢弃 live/draft overlay，回退权威快照并用最新 lastSeq 继续重连。
    private func recoverFromResync(token: UUID) async {
        let before = diagnosticSnapshot()
        appendDiagnostic("resync begin \(diagnosticSnapshot())")
        liveMessages.removeAll()
        rawLiveActivityGroup = nil
        officialLiveTimeline = nil
        resetReasoningDisplayRefresh()
        officialLivePendingStartIndex = nil
        officialLiveToolArgsByCallID.removeAll()
        officialLiveLastStepNumber = nil
        liveChunkToolCallIDByIndex.removeAll()
        liveChunkActiveToolCallID = nil
        // resync 会按最新游标重连，插件接入时会补发真正仍挂起的卡；本地悬挂的卡、错误与在途令牌一并清掉，避免重连后残留幽灵卡。
        pendingApproval = nil
        approvalErrorText = nil
        approvalRespondToken = nil
        isRespondingApproval = false
        pendingQuestion = nil
        questionErrorText = nil
        questionRespondToken = nil
        isRespondingQuestion = false
        bumpActivityRevision()
        resetStreamingDraftText()
        streamingDraftMessageID = nil
        streamingDraftTurn = nil
        hasFinalAssistantForCurrentTurn = false
        clearStreamNotice()
        await history.load()
        guard !Task.isCancelled, streamTaskToken == token else { return }
        appendDiagnostic("resync history loaded \(diagnosticHistorySummary())")
        streamCursor = max(streamCursor, history.lastSeq)
        reconcileOptimisticWithHistory()
        // 快照是权威：若没有仍在等确认的乐观发送，就把实时轮次状态交还给后续流事件重建，避免 resync 后卡在“生成中”。
        let awaitingOptimistic = !optimisticSends.isEmpty
        isSending = awaitingOptimistic
        if !awaitingOptimistic {
            turnStartedAt = nil
            turnEndedAt = nil
        }
        reconcileRuntimeStateWithAuthoritativeHistory("resync")
        appendDiagnostic("resync done \(diagnosticHistorySummary()) before[\(before)] after[\(diagnosticSnapshot())]")
    }

    // MARK: - SSE reducer（裸事件；仅消费正文/轮次相关类型，其余安全忽略）

    private func applyStreamEvent(_ event: AIHubSSEEvent) -> StreamApplyResult {
        diagnosticCurrentEventFlags.removeAll()
        let before = diagnosticSnapshot()
        let payload = event.payload
        let type = event.type ?? "-"
        let data = payload["data"] as? JSONObject ?? [:]
        let dataTurn = ConversationActivitySupport.intValue(data["turn"]).map(String.init) ?? "-"
        let payloadTurn = ConversationActivitySupport.intValue(payload["turn"]).map(String.init) ?? "-"
        let full = ConversationActivitySupport.boolValue(payload["full"]).map { $0 ? "1" : "0" } ?? "-"
        let chunkType = (data["chunk"] as? JSONObject).flatMap { $0["type"] as? String } ?? "-"
        let reasonKind = (data["reason"] as? JSONObject).flatMap { $0["kind"] as? String } ?? "-"
        let result = applyStreamEventBody(event)
        let after = diagnosticSnapshot()
        let flags = diagnosticCurrentEventFlags.isEmpty ? "-" : diagnosticCurrentEventFlags.joined(separator: ",")
        let resultName: String
        switch result {
        case .applied: resultName = "applied"
        case .reconnectOnly: resultName = "reconnectOnly"
        case .resyncRequired: resultName = "resyncRequired"
        }
        appendDiagnostic("ev type=\(type) chunk=\(chunkType) endKind=\(reasonKind) seq=\(event.seq.map(String.init) ?? "-") dataTurn=\(dataTurn) payloadTurn=\(payloadTurn) full=\(full) result=\(resultName) flags=\(flags) cursor=\(streamCursor) before[\(before)] after[\(after)]")
        return result
    }

    private func applyStreamEventBody(_ event: AIHubSSEEvent) -> StreamApplyResult {
        let payload = event.payload
        let type = event.type ?? ""
        let data = payload["data"] as? JSONObject ?? [:]
        let seq = event.seq
        let eventTime = normalizedDate(numberValue(payload["time"]))

        switch type {
        case "session/resync-required":
            // 三种语义：普通缺口（重建快照）、oldestSeq=0 译文更新（按缺口重建）、final=true 流正常收尾（只重连）。
            let rawFinal: Any?
            if let value = payload["final"] {
                rawFinal = value
            } else {
                rawFinal = data["final"]
            }
            let isFinal = (rawFinal as? Bool) ?? (((numberValue(rawFinal) ?? 0) != 0))
            return isFinal ? .reconnectOnly : .resyncRequired

        case "turn/start":
            let incomingTurn = intValue(data["turn"])
            if let incomingTurn, isFinishedTurnNumber(incomingTurn) {
                // 重放/迟到的旧轮 turn/start：turn/end 已权威收口，直接忽略。
                break
            }
            isSending = true
            lastTurnFailed = false
            turnStartedAt = eventTime ?? Date()
            turnEndedAt = nil
            activityItems = []
            resetStreamingDraftText()
            let turn = incomingTurn
            if streamingDraftMessageID == nil
                || (streamingDraftTurn != nil && turn != nil && streamingDraftTurn != turn)
                || hasFinalAssistantForCurrentTurn {
                streamingDraftMessageID = UUID()
            }
            streamingDraftTurn = turn ?? streamingDraftTurn
            hasFinalAssistantForCurrentTurn = false
            transientErrorText = nil
            streamNoticeText = nil
            beginLiveActivityTurn(turn: turn)
            officialLiveReset(turn: turn ?? streamingDraftTurn ?? rawLiveActivityGroup?.turn,
                              startedAt: turnStartedAt)

        case "assistant/chunk":
            guard let chunk = data["chunk"] as? JSONObject else { break }
            let chunkType = chunk["type"] as? String
            let chunkTurn = intValue(data["turn"])
            if chunkType == "tool-call-delta" {
                applyLiveToolCallDelta(chunk, turn: chunkTurn)
                officialLiveApplyToolDelta(chunk, turn: chunkTurn, at: eventTime)
                break
            }
            if chunkType == "reasoning-delta" {
                if !isFinishedLiveTurn(chunkTurn) {
                    officialLiveApplyReasoningDelta(chunk, turn: chunkTurn, at: eventTime)
                }
                break
            }
            guard chunkType == "text-delta",
                  let text = chunk["text"] as? String, !text.isEmpty else { break }
            let turn = intValue(data["turn"])
            if isFinishedLiveTurn(turn) {
                // 同一轮在 turn/end 之后迟到的正文增量：不复活 isSending / 草稿。
                break
            }
            if !isSending {
                clearLiveActivityForNewSendIfNeeded()
                isSending = true
                lastTurnFailed = false
                turnEndedAt = nil
                if turnStartedAt == nil { turnStartedAt = eventTime ?? Date() }
            }
            if hasFinalAssistantForCurrentTurn {
                // 同一轮里新的步骤开始重新流式输出：分配新的草稿 UUID，避免复用已落定的 assistant 消息。
                hasFinalAssistantForCurrentTurn = false
                resetStreamingDraftText()
                streamingDraftMessageID = UUID()
                streamingDraftTurn = turn
            } else if streamingDraftMessageID == nil {
                streamingDraftMessageID = UUID()
                streamingDraftTurn = turn
            } else if let turn, let current = streamingDraftTurn, turn != current {
                // 没收到 turn/start 的换轮兜底。
                resetStreamingDraftText()
                streamingDraftMessageID = UUID()
                streamingDraftTurn = turn
                turnStartedAt = eventTime ?? Date()
                turnEndedAt = nil
                lastTurnFailed = false
            } else if let turn, streamingDraftTurn == nil {
                streamingDraftTurn = turn
            }
            appendStreamingTextDelta(text)
            officialLiveApplyTextDelta(text, turn: turn, messageID: streamingDraftMessageID, at: eventTime)

        case "assistant/message":
            guard let messageObject = data["message"] as? JSONObject else { break }
            let text = textFromBlocks(messageObject["content"])
            let turn = intValue(data["turn"])
            if isFinishedLiveTurn(turn) {
                // 已终态轮的迟到/重放落定消息由权威历史负责展示，不重新打开本轮草稿/终态标记。
                break
            }
            hasFinalAssistantForCurrentTurn = true
            var finalizedMessageID: UUID?
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let rawID = stringValue(messageObject["id"]) ?? stringValue(data["id"])
                let id = finalMessageID(seq: seq, rawID: rawID, preferDraft: true)
                finalizedMessageID = id
                var message = ChatMessage(role: .assistant, text: text, id: id, sourceSeq: seq, turn: turn)
                if let eventTime {
                    let usageSource: Any? = data["usage"] ?? messageObject["usage"]
                    message.footer = TurnUsageFooter(totalTokens: usageTotal(usageSource), time: eventTime)
                }
                upsertLiveMessage(message, seq: seq)
            }
            officialLiveApplyAssistantMessage(data, messageObject: messageObject, turn: turn,
                                               at: eventTime, replyMessageID: finalizedMessageID)
            // 无论正文是否为空（纯工具步骤）：收口草稿；isSending 仍由 turn/end 决定。
            resetStreamingDraftText()
            streamingDraftMessageID = nil
            streamingDraftTurn = turn
            if isSending,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || data["usage"] != nil || messageObject["usage"] != nil {
                // turn/end 可能丢失/乱序/在收尾时断流：最终 assistant/message 后短延迟拉权威历史与终态对账。
                schedulePostTurnHistoryRefresh(delayMilliseconds: 400)
            }

        case "tool/call":
            officialLiveApplyToolCall(data, at: eventTime)

        case "llm/retry":
            officialLiveApplyRetry(data, started: false, at: eventTime)

        case "llm/retry-started":
            officialLiveApplyRetry(data, started: true, at: eventTime)

        case "step/start", "step/end":
            if let step = intValue(data["step"]) {
                officialLiveLastStepNumber = max(officialLiveLastStepNumber ?? step, step)
                if type == "step/end" { officialLiveCloseStep(step) }
            }

        case "user/message":
            if let role = stringValue(data["role"]), role != "user" { break }
            let messageObject: JSONObject
            if data["role"] != nil {
                messageObject = data
            } else if let nested = data["message"] as? JSONObject {
                messageObject = nested
            } else {
                messageObject = data
            }
            let source = (messageObject["source"] as? JSONObject) ?? (data["source"] as? JSONObject)
            if let kind = stringValue(source?["kind"]), !kind.isEmpty, kind != "user" {
                // 非用户来源（上下文注入/提醒/插件）不当作远程用户气泡。
                break
            }
            let text = userVisibleText(messageObject["content"])
            let turn = intValue(data["turn"])
            if !(officialLiveTimeline?.entries.isEmpty ?? true) {
                officialLiveTimeline?.hasInterleavedInput = true
            }
            let clientID = clientMessageIdentity(message: messageObject, source: source)
            if let cid = clientID,
               let normalizedCID = normalizedClientMessageID(cid),
               let index = optimisticSends.firstIndex(where: { $0.clientMessageId == normalizedCID }) {
                let optimistic = optimisticSends.remove(at: index)
                let id: UUID
                if let seq, let existing = seqMessageIDs[seq] {
                    id = existing
                } else {
                    id = optimistic.message.id
                    if let seq { seqMessageIDs[seq] = id }
                }
                if activeSendClientMessageID == optimistic.clientMessageId {
                    activeSendClientMessageID = nil
                }
                if pendingRetry?.clientMessageId == optimistic.clientMessageId { pendingRetry = nil }
                if activeRestoreSnapshot?.clientMessageId == optimistic.clientMessageId {
                    activeRestoreSnapshot = nil
                }
                didHandOffActiveSend = false
                if sendTask != nil { sendTask = nil }
                let finalText = text.isEmpty ? optimistic.text : text
                let localImages = localSentImagesByClientID[optimistic.clientMessageId]
                    ?? optimistic.message.images
                if !localImages.isEmpty, let seq {
                    localSentImagesBySeq[seq] = localImages
                    remapHistoryUserItems(seq: seq)
                }
                let live = ChatMessage(role: .user,
                                       text: finalText,
                                       imageAttachments: localImages,
                                       id: id,
                                       sourceSeq: seq,
                                       turn: turn)
                upsertLiveMessage(live, seq: seq)
            } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let rawID = stringValue(messageObject["id"]) ?? stringValue(data["id"])
                let id = finalMessageID(seq: seq, rawID: rawID, preferDraft: false)
                let localImages: [ChatImageAttachment]
                if let cid = clientID.flatMap({ normalizedClientMessageID($0) }),
                   let cached = localSentImagesByClientID[cid] {
                    localImages = cached
                } else if let seq, let cached = localSentImagesBySeq[seq] {
                    localImages = cached
                } else {
                    localImages = []
                }
                if !localImages.isEmpty, let seq {
                    localSentImagesBySeq[seq] = localImages
                    remapHistoryUserItems(seq: seq)
                }
                let live = ChatMessage(role: .user,
                                       text: text,
                                       imageAttachments: localImages,
                                       id: id,
                                       sourceSeq: seq,
                                       turn: turn)
                upsertLiveMessage(live, seq: seq)
            }

        case "turn/end":
            let reason = data["reason"] as? JSONObject
            let kind = stringValue(reason?["kind"]) ?? "completed"
            let endedTurn = intValue(data["turn"]) ?? rawLiveActivityGroup?.turn ?? streamingDraftTurn
            if let endedTurn {
                markTurnTerminal(turn: endedTurn, kind: kind, endedAt: eventTime)
                if var raw = rawLiveActivityGroup, raw.turn == nil {
                    raw.turn = endedTurn
                    rawLiveActivityGroup = raw
                }
            }
            isSending = false
            turnEndedAt = eventTime ?? Date()
            lastTurnFailed = kind != "completed"
            if kind == "error" {
                let err = reason?["error"] as? JSONObject
                let message = stringValue(err?["message"])
                // 持久错误横幅：不写 streamNoticeText，避免随后的心跳/重连提示把本轮错误清掉。
                if let message, !message.isEmpty {
                    setActionError(message)
                } else {
                    setActionError("本轮执行出错（error）。")
                }
            } else if kind == "max-tokens" {
                setActionError("本轮达到最大输出长度（max-tokens），未完整完成。")
            }
            // 若流式正文未被 assistant/message 收口，保留已显示的草稿正文为最终可见消息，避免回复消失。
            flushStreamingTextDelta()
            if !streamingDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let draftID = streamingDraftMessageID ?? UUID()
                let leftover = ChatMessage(role: .assistant,
                                           text: streamingDraftText,
                                           id: draftID,
                                           sourceSeq: nil,
                                           turn: streamingDraftTurn)
                upsertLiveMessage(leftover, seq: nil)
            }
            finishLiveActivityTurn(kind: kind)
            officialLiveClose(turn: endedTurn, kind: kind, reason: reason, at: eventTime)
            markLiveTurnTail(turn: endedTurn, at: eventTime ?? turnEndedAt ?? Date())
            if rawLiveActivityGroup != nil {
                // 历史刷新完成时 refreshRemote() 会拉取权威统计，无需再发一次。
                schedulePostTurnHistoryRefresh()
            } else {
                scheduleStatsRefresh(delayMilliseconds: 320)
            }
            resetStreamingDraftText()
            streamingDraftMessageID = nil
            streamingDraftTurn = nil
            hasFinalAssistantForCurrentTurn = false
            // 轮次已结束：不再等待发送请求的阶段标记；若有未对账的乐观行，保留到 user/message 或权威快照去重。
            if let active = activeSendClientMessageID,
               optimisticSends.contains(where: { $0.clientMessageId == active }) {
                // user/message 未到达（或 clientMessageId 未匹配上）：用权威历史快照对账，避免用户气泡停留在助手回复之后。
                Task { @MainActor [weak self] in
                    await self?.refreshRemote()
                }
            }
            activeSendClientMessageID = nil
            didHandOffActiveSend = false
            activeRestoreSnapshot = nil
            sendTask = nil

        case "session/live-steps":
            guard let sid = ConversationActivitySupport.stringValue(payload["sessionId"]),
                  sid == sessionID else { break }
            let full = ConversationActivitySupport.boolValue(payload["full"]) ?? false
            let turn = intValue(payload["turn"])
            let rawSteps = payload["steps"] as? [JSONObject] ?? []
            applyLiveStepsFrame(full: full, turn: turn, rawSteps: rawSteps)

        case "tool/result":
            applyLiveToolResult(data)

        case "permission/preset":
            if let value = RemotePermissionSupport.permissionValue(from: event) {
                remotePermissionValue = value
                remotePermissionErrorText = nil
                diagnosticFlag("permissionPreset")
            }

        case "approval/requested":
            // 插件 SSE 帧：payload 顶层即卡帧（无 data 包装）；只认本会话的卡。
            guard let sid = stringValue(payload["sessionId"]), sid == sessionID else { break }
            let approvalRPC = stringValue(payload["rpcId"]) ?? ""
            guard !approvalRPC.isEmpty else { break }
            let newApprovalID = stringValue(payload["approvalId"])
            // 换卡：若在途提交绑定的是另一张卡，作废旧令牌并复位提交态/错误，旧 Task 返回后不得影响新卡。
            if let current = approvalRespondToken,
               current.rpcID != approvalRPC || current.approvalID != (newApprovalID ?? "") {
                approvalRespondToken = nil
                isRespondingApproval = false
                approvalErrorText = nil
            }
            pendingApproval = ApprovalInfo(
                requestId: approvalRPC,
                toolName: stringValue(payload["toolName"]) ?? "tool",
                callId: nil,
                detail: nil,
                reason: stringValue(payload["reason"]),
                approvalId: newApprovalID,
                fact: stringValue(payload["fact"]),
                factHighlight: ConversationActivitySupport.boolValue(payload["factHighlight"]) ?? false,
                command: stringValue(payload["command"])
            )
            if approvalRespondToken == nil { isRespondingApproval = false }
            approvalErrorText = nil
            diagnosticFlag("approvalRequested")

        case "approval/resolved":
            guard let sid = stringValue(payload["sessionId"]), sid == sessionID else { break }
            // 结算：无论是否匹配，作废在途令牌并复位提交态，避免旧 Task 返回后误清/误写。
            if approvalRespondToken != nil {
                approvalRespondToken = nil
                isRespondingApproval = false
            }
            let resolvedApprovalID = stringValue(payload["approvalId"])
            let resolvedRequestID = stringValue(payload["rpcId"])
            if let current = pendingApproval {
                let approvalMatches = resolvedApprovalID.map { current.approvalId == $0 } ?? false
                let requestMatches = resolvedRequestID.map { $0 == current.requestId } ?? false
                if approvalMatches || requestMatches {
                    pendingApproval = nil
                    approvalErrorText = nil
                    diagnosticFlag("approvalResolved")
                }
            }

        case "question/requested":
            guard let sid = stringValue(payload["sessionId"]), sid == sessionID else { break }
            guard let questionRPC = stringValue(payload["rpcId"]), !questionRPC.isEmpty else { break }
            let items = parseQuestionItems(payload["questions"])
            guard !items.isEmpty else { break }
            // 换卡：在途提交绑定的是另一批题时作废旧令牌并复位提交态/错误。
            if let current = questionRespondToken, current.rpcID != questionRPC {
                questionRespondToken = nil
                isRespondingQuestion = false
                questionErrorText = nil
            }
            pendingQuestion = PendingQuestionRequest(rpcId: questionRPC, sessionId: sid, questions: items)
            if questionRespondToken == nil { isRespondingQuestion = false }
            questionErrorText = nil
            diagnosticFlag("questionRequested")

        case "question/resolved":
            guard let sid = stringValue(payload["sessionId"]), sid == sessionID else { break }
            if questionRespondToken != nil {
                questionRespondToken = nil
                isRespondingQuestion = false
            }
            guard let resolvedRPC = stringValue(payload["questionRpcId"]) else { break }
            if pendingQuestion?.rpcId == resolvedRPC {
                pendingQuestion = nil
                questionErrorText = nil
                diagnosticFlag("questionResolved")
            }

        default:
            // heartbeat / 工具调用/结果 / 投影/队列/工作流/未知事件：M2a 安全忽略。
            break
        }
        return .applied
    }

    // MARK: - 远程实时过程（session/live-steps → 当前轮过程组）

    private func resolvedLiveTurn(_ incoming: Int?) -> Int? {
        incoming ?? rawLiveActivityGroup?.turn ?? streamingDraftTurn
    }

    /// turn/end 已收口的轮（含更早轮）视为 finished；只有明确更大的新 turn 才重新进入 live。
    private func isFinishedLiveTurn(_ incoming: Int?) -> Bool {
        guard let turn = resolvedLiveTurn(incoming) else {
            return !terminalLiveTurns.isEmpty || lastEndedLiveTurn != nil
        }
        return isFinishedTurnNumber(turn)
    }

    private func lateTerminalState(group: ConversationActivityGroup, incoming: String?) -> String {
        if let normalized = ConversationActivitySupport.normalizedState(incoming),
           normalized == "error" || normalized == "stopped" || normalized == "max-tokens" {
            return normalized
        }
        return ConversationActivitySupport.normalizedState(group.lifecycleState) == "ok" ? "ok" : "stopped"
    }

    /// 已收口 turn 的迟到 full/增量帧：只补全步骤字段/追加缺失步骤，绝不改发送态、组 lifecycle/stayOpen 或把步骤写回 running。
    private func mergeLateLiveSteps(_ rawSteps: [JSONObject], into group: inout ConversationActivityGroup) {
        for entry in rawSteps {
            guard var incoming = makeLiveActivityStep(entry: entry, turn: group.turn) else { continue }
            if let existingIndex = group.steps.firstIndex(where: { $0.id == incoming.id }) {
                var step = group.steps[existingIndex]
                if (step.name ?? "").isEmpty { step.name = incoming.name }
                if (step.summary ?? "").isEmpty { step.summary = incoming.summary }
                if step.callID == nil { step.callID = incoming.callID }
                if step.index == nil { step.index = incoming.index }
                if step.seq == nil { step.seq = incoming.seq }
                if step.resultSeq == nil { step.resultSeq = incoming.resultSeq }
                if !step.canLoadDetail { step.canLoadDetail = incoming.canLoadDetail }
                let currentState = ConversationActivitySupport.normalizedState(step.state)
                if currentState == nil || currentState == "running" {
                    step.state = lateTerminalState(group: group, incoming: incoming.state)
                }
                group.steps[existingIndex] = step
            } else {
                incoming.state = lateTerminalState(group: group, incoming: incoming.state)
                group.steps.append(incoming)
            }
        }
        group.stepCount = max(group.stepCount, group.steps.count)
    }

    private func beginLiveActivityTurn(turn: Int?) {
        if let turn, isFinishedTurnNumber(turn) { return }
        liveChunkToolCallIDByIndex.removeAll()
        liveChunkActiveToolCallID = nil
        if var existing = rawLiveActivityGroup, turn != nil, existing.turn == turn {
            existing.lifecycleState = "running"
            existing.stayOpen = true
            rawLiveActivityGroup = existing
            bumpActivityRevision()
            return
        }
        // 新 turn 先清掉旧 live 组；没有实际步骤帧时不显示空的“0 步”块（纯文本轮无 live-steps）。
        rawLiveActivityGroup = nil
        bumpActivityRevision()
    }

    private func finishLiveActivityTurn(kind: String) {
        liveChunkToolCallIDByIndex.removeAll()
        liveChunkActiveToolCallID = nil
        guard var group = rawLiveActivityGroup else { return }
        if group.steps.isEmpty {
            rawLiveActivityGroup = nil
            bumpActivityRevision()
            return
        }
        let canonicalKind = canonicalTerminalKind(kind) ?? (kind == "completed" ? "completed" : "error")
        let completed = canonicalKind == "completed"
        for index in group.steps.indices {
            if ConversationActivitySupport.normalizedState(group.steps[index].state) == "running" {
                group.steps[index].state = completed ? "ok" : "stopped"
            }
        }
        group.lifecycleState = completed ? "completed" : mappedTerminalLifecycleState(canonicalKind)
        group.stayOpen = !completed
        group.stepsTruncated = false
        group.stepsLoadingMore = false
        group.stepsLoadError = nil
        rawLiveActivityGroup = group
        bumpActivityRevision()
    }

    /// live 轮结束后稍等落盘再拉一次权威历史，让过程组随后续历史行持久展示；
    /// 当前 live 组仍保留，期间由同一 ActivityBlock 显示，不切换、不抖动。
    private func schedulePostTurnHistoryRefresh(delayMilliseconds: Int = 350) {
        diagnosticFlag("refreshScheduled(\(delayMilliseconds)ms)")
        postTurnRefreshTask?.cancel()
        postTurnRefreshTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(delayMilliseconds))
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            await self.refreshRemote()
        }
    }

    private func clearLiveActivityForNewSendIfNeeded() {
        guard let group = rawLiveActivityGroup, !isSending else { return }
        _ = group
        rawLiveActivityGroup = nil
        liveChunkToolCallIDByIndex.removeAll()
        liveChunkActiveToolCallID = nil
        bumpActivityRevision()
    }

    private func applyLiveStepsFrame(full: Bool, turn: Int?, rawSteps: [JSONObject]) {
        let effectiveTurn = resolvedLiveTurn(turn)
        if isFinishedLiveTurn(turn) {
            guard var existing = rawLiveActivityGroup,
                  let effectiveTurn,
                  existing.turn == effectiveTurn else { return }
            mergeLateLiveSteps(rawSteps, into: &existing)
            rawLiveActivityGroup = existing
            bumpActivityRevision()
            return
        }
        if !isSending {
            // 重连时服务端先补一份 opening live-steps（不一定再发 turn/start）：仅当 turn 未被收口且确属新轮时进入“生成中”。
            isSending = true
            lastTurnFailed = false
            if turnStartedAt == nil { turnStartedAt = Date() }
            turnEndedAt = nil
        }
        var group: ConversationActivityGroup
        if full {
            group = ConversationActivityGroup(lifecycleState: "running",
                                              stayOpen: true,
                                              turn: effectiveTurn)
        } else if let current = rawLiveActivityGroup,
                  effectiveTurn == nil || current.turn == nil || current.turn == effectiveTurn {
            group = current
            if group.turn == nil { group.turn = effectiveTurn }
        } else {
            group = ConversationActivityGroup(lifecycleState: "running",
                                              stayOpen: true,
                                              turn: effectiveTurn)
        }
        for entry in rawSteps {
            guard let step = makeLiveActivityStep(entry: entry, turn: group.turn) else { continue }
            if let existingIndex = group.steps.firstIndex(where: { $0.id == step.id }) {
                let old = group.steps[existingIndex]
                var merged = step
                if merged.name == nil { merged.name = old.name }
                if merged.summary == nil { merged.summary = old.summary }
                if merged.callID == nil { merged.callID = old.callID }
                if merged.index == nil { merged.index = old.index }
                if merged.state == nil { merged.state = old.state }
                if merged.seq == nil { merged.seq = old.seq }
                if merged.resultSeq == nil { merged.resultSeq = old.resultSeq }
                group.steps[existingIndex] = merged
            } else {
                group.steps.append(step)
            }
        }
        group.stepCount = group.steps.count
        group.stepsTruncated = false
        group.stepsLoadingMore = false
        group.stepsLoadError = nil
        group.lifecycleState = "running"
        group.stayOpen = true
        rawLiveActivityGroup = group
        officialLiveMergeMissingSteps(group)
        bumpActivityRevision()
    }

    private func makeLiveActivityStep(entry: JSONObject, turn: Int?) -> ConversationActivityStep? {
        guard let raw = entry["step"] as? JSONObject else { return nil }
        let key = entry["key"] as? String
        let rawKind = stringValue(raw["kind"]) ?? "tool"
        let kind = rawKind == "think" ? "think" : (rawKind.isEmpty ? "tool" : rawKind)
        var callID = stringValue(raw["callId"])
        if kind == "tool", callID == nil, let key, key.hasPrefix("tool:") {
            let value = String(key.dropFirst(5))
            if !value.isEmpty { callID = value }
        }
        var index = intValue(raw["index"])
        if kind == "think", index == nil, let key, key.hasPrefix("think:") {
            index = Int(key.dropFirst(6))
        }
        let name = stringValue(raw["name"])
        let summary = stringValue(raw["summary"])
        let state = ConversationActivitySupport.normalizedState(stringValue(raw["state"]))
        let seq = intValue(raw["seq"])
        let resultSeq = intValue(raw["resultSeq"])
        let id = ConversationActivityStep.stableID(kind: kind,
                                                    callId: callID,
                                                    turn: turn,
                                                    seq: seq,
                                                    index: index)
        let canLoad: Bool
        if kind == "think" {
            canLoad = index != nil
        } else {
            canLoad = !(callID ?? "").isEmpty
        }
        return ConversationActivityStep(id: id,
                                        kind: kind,
                                        name: name,
                                        summary: summary,
                                        state: state,
                                        callID: callID,
                                        turn: turn,
                                        index: index,
                                        seq: seq,
                                        resultSeq: resultSeq,
                                        canLoadDetail: canLoad)
    }

    private func applyLiveToolCallDelta(_ chunk: JSONObject, turn: Int?) {
        let chunkIndex = intValue(chunk["index"])
        if let id = stringValue(chunk["id"]) {
            liveChunkActiveToolCallID = id
            if let chunkIndex { liveChunkToolCallIDByIndex[chunkIndex] = id }
        }
        let callID: String?
        if let id = stringValue(chunk["id"]) {
            callID = id
        } else if let chunkIndex, let mapped = liveChunkToolCallIDByIndex[chunkIndex] {
            callID = mapped
        } else {
            callID = liveChunkActiveToolCallID
        }
        guard let callID, !callID.isEmpty else { return }
        let name = stringValue(chunk["name"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = "tool:\(callID)"
        let effectiveTurn = turn ?? rawLiveActivityGroup?.turn ?? streamingDraftTurn
        if isFinishedLiveTurn(turn) {
            // 已收口 turn 的迟到工具身份帧：只补名字/摘要/新步骤，保持完成态，不置 isSending、不写 running。
            guard var group = rawLiveActivityGroup,
                  let effectiveTurn,
                  group.turn == effectiveTurn else { return }
            if let index = group.steps.firstIndex(where: { $0.id == id }) {
                var step = group.steps[index]
                if let name, !name.isEmpty {
                    step.name = name
                    if (step.summary ?? "").isEmpty {
                        let computed = ConversationActivitySupport.toolStepSummary(name: name, rawArgs: nil)
                        if !computed.isEmpty { step.summary = computed }
                    }
                }
                step.canLoadDetail = true
                let currentState = ConversationActivitySupport.normalizedState(step.state)
                if currentState == nil || currentState == "running" {
                    step.state = lateTerminalState(group: group, incoming: step.state)
                }
                group.steps[index] = step
            } else {
                let summary = name.map { ConversationActivitySupport.toolStepSummary(name: $0, rawArgs: nil) }
                group.steps.append(ConversationActivityStep(id: id,
                                                            kind: "tool",
                                                            name: name?.isEmpty == true ? nil : name,
                                                            summary: summary?.isEmpty == true ? nil : summary,
                                                            state: lateTerminalState(group: group, incoming: "running"),
                                                            callID: callID,
                                                            turn: group.turn,
                                                            canLoadDetail: true))
            }
            group.stepCount = max(group.stepCount, group.steps.count)
            rawLiveActivityGroup = group
            bumpActivityRevision()
            return
        }
        if !isSending {
            isSending = true
            lastTurnFailed = false
            if turnStartedAt == nil { turnStartedAt = Date() }
            turnEndedAt = nil
        }
        var group: ConversationActivityGroup
        if let current = rawLiveActivityGroup,
           effectiveTurn == nil || current.turn == nil || current.turn == effectiveTurn {
            group = current
        } else {
            group = ConversationActivityGroup(lifecycleState: "running",
                                              stayOpen: true,
                                              turn: effectiveTurn)
        }
        if group.turn == nil { group.turn = effectiveTurn }
        if let index = group.steps.firstIndex(where: { $0.id == id }) {
            if let name, !name.isEmpty {
                group.steps[index].name = name
                if group.steps[index].summary == nil {
                    let computed = ConversationActivitySupport.toolStepSummary(name: name, rawArgs: nil)
                    group.steps[index].summary = computed.isEmpty ? nil : computed
                }
                group.steps[index].canLoadDetail = true
            }
            let currentState = ConversationActivitySupport.normalizedState(group.steps[index].state)
            if currentState != "ok", !ConversationActivitySupport.isFailureState(currentState) {
                group.steps[index].state = "running"
            }
        } else {
            let summary = name.map { ConversationActivitySupport.toolStepSummary(name: $0, rawArgs: nil) }
            group.steps.append(ConversationActivityStep(id: id,
                                                        kind: "tool",
                                                        name: name?.isEmpty == true ? nil : name,
                                                        summary: summary?.isEmpty == true ? nil : summary,
                                                        state: "running",
                                                        callID: callID,
                                                        turn: group.turn,
                                                        canLoadDetail: true))
        }
        group.stepCount = group.steps.count
        group.lifecycleState = "running"
        group.stayOpen = true
        rawLiveActivityGroup = group
        bumpActivityRevision()
    }

    private func applyLiveToolResult(_ data: JSONObject) {
        officialLiveApplyToolResult(data)
        guard var group = rawLiveActivityGroup
                ?? (isSending ? ConversationActivityGroup(lifecycleState: "running",
                                                          stayOpen: true,
                                                          turn: streamingDraftTurn) : nil) else { return }
        let message = data["message"] as? JSONObject ?? [:]
        let source = message["source"] as? JSONObject ?? data["source"] as? JSONObject
        guard let callID = stringValue(data["callId"])
                ?? stringValue(data["toolCallId"])
                ?? stringValue(message["toolCallId"])
                ?? stringValue(source?["callId"]), !callID.isEmpty else { return }
        var state = "ok"
        if let rawError = data["error"], !(rawError is NSNull) {
            let code = (rawError as? JSONObject)?["code"] as? String
            state = (code == "stopped" || code == "aborted" || code == "cancelled") ? "stopped" : "error"
        } else if (message["isError"] as? Bool) == true {
            state = "error"
        }
        let id = "tool:\(callID)"
        let eventTurn = intValue(data["turn"])
        if let eventTurn, isFinishedTurnNumber(eventTurn) {
            // 已收口轮迟到的结果：只更新同轮已存在步骤的状态，不追加到新轮、不复活 running/isSending。
            guard var existing = rawLiveActivityGroup, existing.turn == eventTurn else { return }
            if let index = existing.steps.firstIndex(where: { $0.id == id }) {
                existing.steps[index].state = state
                rawLiveActivityGroup = existing
                bumpActivityRevision()
            }
            return
        }
        if let index = group.steps.firstIndex(where: { $0.id == id }) {
            group.steps[index].state = state
        } else if isSending || ConversationActivitySupport.normalizedState(group.lifecycleState) == "running" {
            group.steps.append(ConversationActivityStep(id: id,
                                                        kind: "tool",
                                                        state: state,
                                                        callID: callID,
                                                        turn: group.turn,
                                                        canLoadDetail: true))
            group.stepCount = group.steps.count
        } else {
            return
        }
        rawLiveActivityGroup = group
        bumpActivityRevision()
    }

    // MARK: - 事件字段解析与 overlay 合并辅助

    private func numberValue(_ value: Any?) -> Double? {
        if let number = value as? NSNumber {
            let double = number.doubleValue
            return double.isFinite ? double : nil
        }
        if let text = value as? String { return Double(text) }
        return nil
    }

    private func intValue(_ value: Any?) -> Int? {
        guard let number = numberValue(value), number.isFinite else { return nil }
        let rounded = number.rounded()
        guard abs(number - rounded) < 0.0001, rounded >= Double(Int.min), rounded < 9_223_372_036_854_775_808.0 else { return nil }
        return Int(rounded)
    }

    private func stringValue(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        return text
    }

    /// 从插件 `question/requested` 的 `questions` 数组解析提问卡；容错：`id`/`question` 必填，缺项整题丢弃。
    /// 只保留插件转发的作答/展示字段；`intent.display` 按 zh-Hans 优先取题面/说明。
    private func parseQuestionItems(_ raw: Any?) -> [UserQuestionItem] {
        guard let entries = raw as? [Any] else { return [] }
        var items: [UserQuestionItem] = []
        for entry in entries {
            guard let object = entry as? JSONObject,
                  let id = stringValue(object["id"]), !id.isEmpty,
                  let question = stringValue(object["question"]), !question.isEmpty else { continue }

            let rawOptions = object["options"] as? [Any] ?? []
            var options: [UserQuestionOption] = []
            for rawOption in rawOptions {
                guard let option = rawOption as? JSONObject,
                      let label = stringValue(option["label"]), !label.isEmpty else { continue }
                options.append(UserQuestionOption(label: label, description: stringValue(option["description"])))
            }

            var links: [String] = []
            if let rawLinks = object["links"] as? [Any] {
                for rawLink in rawLinks {
                    let text: String?
                    if let link = rawLink as? String {
                        text = stringValue(link)
                    } else if let link = rawLink as? JSONObject {
                        text = stringValue(link["displayText"])
                            ?? stringValue(link["text"])
                            ?? stringValue(link["label"])
                            ?? stringValue(link["url"])
                            ?? stringValue(link["href"])
                    } else {
                        text = nil
                    }
                    if let text, !text.isEmpty { links.append(text) }
                }
            }

            var intentKind: String?
            var approveLabel: String?
            var rejectLabel: String?
            var displayQuestion: String?
            var displayDetail: String?
            if let intent = object["intent"] as? JSONObject {
                intentKind = stringValue(intent["kind"])
                approveLabel = stringValue(intent["approve"])
                rejectLabel = stringValue(intent["reject"])
                if let display = intent["display"] as? JSONObject {
                    displayQuestion = pickDisplayText(display["question"])
                    displayDetail = pickDisplayText(display["detail"])
                }
            }

            items.append(UserQuestionItem(
                id: id,
                question: question,
                header: stringValue(object["header"]),
                detail: stringValue(object["detail"]),
                detailFormat: stringValue(object["detailFormat"]),
                links: links,
                options: options,
                multiSelect: ConversationActivitySupport.boolValue(object["multiSelect"]) ?? false,
                intentKind: intentKind,
                approveLabel: approveLabel,
                rejectLabel: rejectLabel,
                displayQuestion: displayQuestion,
                displayDetail: displayDetail
            ))
        }
        return items
    }

    /// 多语言文案表取值：zh-Hans 优先，其次 zh / en，再退到第一个非空字符串值。
    private func pickDisplayText(_ raw: Any?) -> String? {
        guard let table = raw as? JSONObject else { return stringValue(raw) }
        for key in ["zh-Hans", "zh-Hans-CN", "zh", "en"] {
            if let text = stringValue(table[key]), !text.isEmpty { return text }
        }
        for value in table.values {
            if let text = stringValue(value), !text.isEmpty { return text }
        }
        return nil
    }

    private func textFromBlocks(_ value: Any?) -> String {
        if let text = value as? String { return text }
        guard let blocks = value as? [Any] else { return "" }
        var parts: [String] = []
        for case let block as JSONObject in blocks {
            guard (block["type"] as? String) == "text",
                  let text = block["text"] as? String, !text.isEmpty else { continue }
            parts.append(text)
        }
        return parts.joined(separator: "\n")
    }

    private func userVisibleText(_ value: Any?) -> String {
        let text = textFromBlocks(value)
        guard text.contains("\u{2063}") else { return text }
        return text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !String($0).hasPrefix("\u{2063}") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .newlines)
    }

    private func usageTotal(_ value: Any?) -> Int {
        guard let usage = value as? JSONObject else { return 0 }
        let input = intValue(usage["inputTokens"]) ?? intValue(usage["uncachedInputTokens"]) ?? 0
        let output = intValue(usage["outputTokens"]) ?? 0
        let cacheRead = intValue(usage["cacheReadTokens"]) ?? 0
        let cacheWrite = intValue(usage["cacheWriteTokens"]) ?? 0
        return input + output + cacheRead + cacheWrite
    }

    private func normalizedClientMessageID(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if value.hasPrefix("mobile:") { value.removeFirst("mobile:".count) }
        return value.isEmpty ? nil : value
    }

    private func clientMessageIdentity(message: JSONObject, source: JSONObject?) -> String? {
        if let id = normalizedClientMessageID(stringValue(message["clientMessageId"])) { return id }
        if let id = normalizedClientMessageID(stringValue(source?["clientMessageId"])) { return id }
        if let rpc = stringValue(source?["rpcId"]), rpc.hasPrefix("mobile:") {
            return normalizedClientMessageID(rpc)
        }
        if let rpc = stringValue(message["rpcId"]), rpc.hasPrefix("mobile:") {
            return normalizedClientMessageID(rpc)
        }
        return nil
    }

    private func finalMessageID(seq: Int?, rawID: String?, preferDraft: Bool) -> UUID {
        if let seq, let existing = seqMessageIDs[seq] { return existing }
        var chosen: UUID?
        if preferDraft, let draft = streamingDraftMessageID {
            chosen = draft
        } else if let rawID, !rawID.isEmpty {
            chosen = stableMessageID(for: rawID)
        } else if let seq {
            chosen = stableMessageID(for: "remote-live-seq:\(seq)")
        }
        let id = chosen ?? UUID()
        if let seq { seqMessageIDs[seq] = id }
        return id
    }

    private func upsertLiveMessage(_ message: ChatMessage, seq: Int?) {
        if let seq {
            if let index = liveMessages.firstIndex(where: { $0.sourceSeq == seq }) {
                liveMessages[index] = message
            } else {
                liveMessages.append(message)
                liveMessages.sort { lhs, rhs in
                    switch (lhs.sourceSeq, rhs.sourceSeq) {
                    case let (left?, right?): return left < right
                    case (_?, nil): return true
                    case (nil, _?): return false
                    default: return false
                    }
                }
            }
        } else if let index = liveMessages.firstIndex(where: { $0.id == message.id }) {
            liveMessages[index] = message
        } else {
            liveMessages.append(message)
        }
    }

    /// 远程实时轮：只有 turn/end 收口后的最后一条助手消息是尾行；中间进度回复保持 false。
    private func markLiveTurnTail(turn: Int?, at time: Date) {
        let candidates = liveMessages.indices.filter { index in
            liveMessages[index].role == .assistant
                && (turn == nil || liveMessages[index].turn == turn)
        }
        guard let index = candidates.last else { return }
        liveMessages[index].isTurnTail = true
        if liveMessages[index].footer == nil {
            liveMessages[index].footer = TurnUsageFooter(totalTokens: 0, time: time)
        }
    }

    private func reconcileOptimisticWithHistory() {
        guard !optimisticSends.isEmpty else { return }
        var confirmed = Set<String>()
        for item in history.items where item.role == "user" {
            if let cid = normalizedClientMessageID(item.clientMessageId) {
                confirmed.insert(cid)
            }
        }
        guard !confirmed.isEmpty else { return }
        let before = optimisticSends.count
        optimisticSends.removeAll { confirmed.contains($0.clientMessageId) }
        guard optimisticSends.count != before else { return }
        if let active = activeSendClientMessageID,
           !optimisticSends.contains(where: { $0.clientMessageId == active }) {
            activeSendClientMessageID = nil
            didHandOffActiveSend = false
            activeRestoreSnapshot = nil
            sendTask = nil
        }
        if let retry = pendingRetry, confirmed.contains(retry.clientMessageId) {
            pendingRetry = nil
        }
    }

    // MARK: - 其余只读安全默认（不支持的命令）

    func executeSlashCommand(_ line: String, images: [Data]) async -> SlashCommandResult {
        SlashCommandResult(kind: .error, text: "远程会话当前仅支持文本消息，暂不支持执行斜杠命令。")
    }

    /// 提交远程审批结论（POST `approval/respond`）。仅 `accepted: true` 才清卡；
    /// 409 not-pending / 403 / 网络等错误保留卡片并写入真实错误，绝不静默清卡。
    /// 在途 Task 绑定本次令牌与卡身份：只有令牌仍当前、会话未切、当前卡与发起时一致，才清卡/写错误；
    /// defer 也只复位自己那次 busy，换卡/resync/结算后旧 Task 返回不得影响新卡。
    func respondApproval(allow: Bool) {
        guard !isRespondingApproval else { return }
        guard let approval = pendingApproval else { return }
        let approvalID = approval.approvalId ?? ""
        guard !approvalID.isEmpty else {
            approvalErrorText = "这张审批卡缺少审批编号，无法提交，请回桌面端处理。"
            return
        }
        let sid = sessionID
        guard !sid.isEmpty else {
            approvalErrorText = "会话尚未就绪，无法提交审批。"
            return
        }
        let rpcID = approval.requestId
        let outcome = allow ? "allowed-once" : "rejected"
        let token = ApprovalRespondToken(id: UUID(), sessionID: sid, rpcID: rpcID, approvalID: approvalID)
        approvalRespondToken = token
        isRespondingApproval = true
        approvalErrorText = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                // 只有令牌仍当前（未被换卡/结算/resync 作废）才复位本次 busy。
                if self.approvalRespondToken == token {
                    self.approvalRespondToken = nil
                    self.isRespondingApproval = false
                }
            }
            guard self.approvalRespondToken == token, self.sessionID == sid else { return }
            do {
                let client = try self.makeClient()
                let reply = try await client.respondApproval(sessionId: sid,
                                                             rpcId: rpcID,
                                                             approvalId: approvalID,
                                                             outcome: outcome)
                try Task.checkCancellation()
                guard self.approvalRespondToken == token, self.sessionID == sid else { return }
                guard (reply["ok"] as? Bool) != false,
                      (reply["accepted"] as? Bool) == true else {
                    throw AIHubDirectError.invalidResponse
                }
                // 只有令牌仍当前且当前卡与发起时一致，才清卡。
                guard self.pendingApproval?.requestId == rpcID,
                      self.pendingApproval?.approvalId == approvalID else { return }
                self.pendingApproval = nil
                self.approvalErrorText = nil
            } catch is CancellationError {
                // 取消：保留卡片，令牌与 busy 由 defer 复位。
            } catch {
                guard self.approvalRespondToken == token, self.sessionID == sid else { return }
                guard self.pendingApproval?.requestId == rpcID,
                      self.pendingApproval?.approvalId == approvalID else { return }
                self.approvalErrorText = "提交审批失败：\(self.errorMessage(of: error))"
                appendDiagnostic("approval respond failed \(diagnosticErrorSummary(error))")
            }
        }
    }

    /// 提交远程提问答案（POST `question/respond`）。校验答案数/题号与请求一一对应；
    /// 仅 `accepted: true` 才清卡；409/400/网络等错误保留卡片并写入真实错误。
    /// 在途 Task 绑定本次令牌与卡身份，换卡/resync/结算后旧 Task 返回不得影响新卡。
    func respondQuestion(_ answers: [UserQuestionAnswerItem]) {
        guard !isRespondingQuestion, let request = pendingQuestion else { return }
        let sid = sessionID
        guard !sid.isEmpty else {
            questionErrorText = "会话尚未就绪，无法提交回答。"
            return
        }
        let questionIDs = request.questions.map(\.id)
        guard answers.count == questionIDs.count else {
            questionErrorText = "回答数量与题目数量不一致，请重新提交。"
            return
        }
        guard Set(answers.map(\.id)) == Set(questionIDs) else {
            questionErrorText = "回答缺少题目或包含未知题目，请重新提交。"
            return
        }
        let payload: [[String: Any]] = answers.map { item in
            var entry: [String: Any] = ["id": item.id, "selected": item.selected]
            if let custom = item.custom, !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                entry["custom"] = custom
            }
            return entry
        }
        let rpcID = request.rpcId
        let token = QuestionRespondToken(id: UUID(), sessionID: sid, rpcID: rpcID)
        questionRespondToken = token
        isRespondingQuestion = true
        questionErrorText = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.questionRespondToken == token {
                    self.questionRespondToken = nil
                    self.isRespondingQuestion = false
                }
            }
            guard self.questionRespondToken == token, self.sessionID == sid else { return }
            do {
                let client = try self.makeClient()
                let reply = try await client.respondQuestion(sessionId: sid,
                                                             rpcId: rpcID,
                                                             answers: payload)
                try Task.checkCancellation()
                guard self.questionRespondToken == token, self.sessionID == sid else { return }
                guard (reply["ok"] as? Bool) != false,
                      (reply["accepted"] as? Bool) == true else {
                    throw AIHubDirectError.invalidResponse
                }
                guard self.pendingQuestion?.rpcId == rpcID else { return }
                self.pendingQuestion = nil
                self.questionErrorText = nil
            } catch is CancellationError {
                // 取消：保留卡片，令牌与 busy 由 defer 复位。
            } catch {
                guard self.questionRespondToken == token, self.sessionID == sid else { return }
                guard self.pendingQuestion?.rpcId == rpcID else { return }
                self.questionErrorText = "提交回答失败：\(self.errorMessage(of: error))"
                appendDiagnostic("question respond failed \(diagnosticErrorSummary(error))")
            }
        }
    }

    func setPermission(_ value: String) async {
        await setRemotePermission(value)
    }

    func refreshAgentPresets() async {
        // 远程不加载本机模式目录。
    }

    func refreshSlashCommands() async {
        // 远程不加载本机命令目录。
    }

    func switchPreset(_ preset: String) async {
        // 远程不切换本机模式。
    }

    /// 切换远程会话当前模型（POST session/select-model，input 权限）；成功后更新当前选择，失败保留原选择并暴露真实错误。
    func selectModel(_ choice: ModelChoice, effort: String?) async {
        guard !isSending else {
            modelErrorText = "正在生成，停止后可切换模型。"
            return
        }
        let sid = sessionID
        guard !sid.isEmpty else {
            modelErrorText = "会话尚未就绪，无法切换模型。"
            return
        }
        let previousModel = selectedModel
        let previousEffort = selectedEffort
        modelErrorText = nil
        do {
            let client = try makeClient()
            let reply = try await client.selectModel(sessionId: sid,
                                                     provider: choice.provider,
                                                     model: choice.model,
                                                     reasoningEffort: effort)
            guard sessionID == sid else { return }
            guard (reply["ok"] as? Bool) != false else { throw AIHubDirectError.invalidResponse }
            selectedModel = models.first(where: { $0.id == choice.id }) ?? choice
            let selected = reply["selected"] as? JSONObject
            let current = reply["current"] as? JSONObject
            let repliedEffort = (selected?["reasoningEffort"] as? String ?? current?["reasoningEffort"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !repliedEffort.isEmpty {
                selectedEffort = repliedEffort
            } else {
                selectedEffort = effort ?? selectedModel?.defaultEffort
            }
            modelErrorText = nil
            appendDiagnostic("model select ok provider=\(choice.provider)")
        } catch {
            guard sessionID == sid else { return }
            selectedModel = previousModel
            selectedEffort = previousEffort
            modelErrorText = "切换模型失败：\(errorMessage(of: error))"
            appendDiagnostic("model select failed \(diagnosticErrorSummary(error))")
        }
    }

    func setTeamEnabled(_ enabled: Bool) async {
        guard capabilities.canManageTeam else {
            transientErrorText = "当前电脑端不支持切换智能体团队协作。"
            return
        }
        if let blocked = remotePermissionGate?() {
            transientErrorText = blocked
            return
        }
        guard !isSending else {
            transientErrorText = "正在生成，停止后可切换智能体团队协作。"
            return
        }
        let sid = sessionID
        guard !sid.isEmpty else {
            transientErrorText = "远程会话尚未就绪，无法切换智能体团队协作。"
            return
        }
        let previous = teamEnabled
        do {
            let client = try makeClient()
            let reply = try await client.setTeamMode(sessionId: sid, enabled: enabled)
            try Task.checkCancellation()
            guard sessionID == sid else { return }
            guard (reply["ok"] as? Bool) != false else { throw AIHubDirectError.invalidResponse }
            teamEnabled = (reply["enabled"] as? Bool) ?? enabled
            transientErrorText = nil
            scheduleStatsRefresh()
        } catch is CancellationError {
            return
        } catch {
            guard sessionID == sid else { return }
            teamEnabled = previous
            transientErrorText = Self.teamModeErrorMessage(error, enabled: enabled)
            appendDiagnostic("team mode set failed \(diagnosticErrorSummary(error))")
        }
    }

    private static func teamModeErrorMessage(_ error: Error, enabled: Bool) -> String {
        let action = enabled ? "开启" : "关闭"
        if let hub = error as? AIHubDirectError {
            switch hub.failureCode {
            case "host-unavailable":
                return "电脑端未启用团队协作能力，无法\(action)智能体团队协作。"
            case "TEAM_LEAD_REQUIRED":
                return "只有根会话可以\(action)智能体团队协作，子会话无法修改。"
            default:
                break
            }
        }
        return "无法\(action)智能体团队协作：\(error.localizedDescription)"
    }

    func startNewSession(in workspace: WorkspaceRow?) async {
        // 远程不新建会话。
    }

    func createWorkspace(title: String) async throws -> WorkspaceRow {
        throw AIHubDirectError.invalidRequest("远程会话暂不支持新建工作区。")
    }

    func pauseGoal() async throws {
        throw AIHubDirectError.invalidRequest("远程会话暂不支持暂停目标。")
    }

    func resumeGoal() async throws {
        throw AIHubDirectError.invalidRequest("远程会话暂不支持恢复目标。")
    }

    func editGoal(objective: String) async throws {
        throw AIHubDirectError.invalidRequest("远程会话暂不支持编辑目标。")
    }

    func clearGoal() async throws {
        throw AIHubDirectError.invalidRequest("远程会话暂不支持清除目标。")
    }
}

/// 远程会话统一聊天页包装：复用同一个泛型 `ChatView`，仅负责导航壳与首屏 load + SSE 生命周期。
struct RemoteChatView: View {
    @StateObject private var store: RemoteConversationStore
    @StateObject private var turnLoader: RemoteTurnOutlineLoader
    private let session: RemoteSessionRow
    private let profile: ConnectionProfile
    private let profileID: UUID
    private let workspaceIDProvider: (() -> String?)?
    private let remoteStateProvider: (() -> RemoteConnectionState?)?
    private let workspaceLocationProvider: (() -> HMSessionInfoLocation?)?
    private let modelInputAllowedProvider: (() -> Bool)?
    private let onOpenRemoteSession: ((RemoteSessionRow) -> Void)?
    var onOpenDrawer: (() -> Void)? = nil
    @EnvironmentObject private var taskNotifications: TaskNotificationCoordinator
    @EnvironmentObject private var taskNotificationPreferences: TaskNotificationPreferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activeHeaderMenu: RemoteHeaderMenu?
    @State private var activeSheet: RemoteChatSheet?
    @State private var pendingInfoFollowUp: RemoteInfoFollowUp?
    @State private var infoFollowUpToken = 0
    @State private var pendingJumpMessageID: UUID?
    @State private var turnJumpTask: Task<Void, Never>?
    @State private var turnJumpError: String?
    @State private var showModelPanel = false
    @State private var composerPlaceholderNotice: String?
    @State private var composerPlaceholderToken = 0
    @State private var remoteStateRevision = 0
    @State private var didAttemptInitialPermissionLoad = false

    private enum RemoteHeaderMenu: Equatable {
        case more
    }

    private enum RemoteChatSheet: Identifiable, Equatable {
        case sessionInfo
        case turnNavigation

        var id: String {
            switch self {
            case .sessionInfo: return "sessionInfo"
            case .turnNavigation: return "turnNavigation"
            }
        }
    }

    private enum RemoteInfoFollowUp: Equatable {
        case model
    }

    init(profile: ConnectionProfile,
         session: RemoteSessionRow,
         drafts: RemoteChatDraftStore,
         onOpenDrawer: (() -> Void)? = nil,
         workspaceIDProvider: (() -> String?)? = nil,
         remoteStateProvider: (() -> RemoteConnectionState?)? = nil,
         workspaceLocationProvider: (() -> HMSessionInfoLocation?)? = nil,
         modelInputAllowedProvider: (() -> Bool)? = nil,
         onOpenRemoteSession: ((RemoteSessionRow) -> Void)? = nil) {
        let createdStore = RemoteConversationStore(profile: profile, session: session, drafts: drafts)
        // 与 store 共享 input/在线/归档门控，避免 setPermission 协议入口绕过 RemoteChatView 动作检查。
        createdStore.remotePermissionGate = {
            if let state = remoteStateProvider?(),
               state.archivedSessions.contains(where: { $0.id == session.id }) {
                return "已归档会话需先取消归档后再切换权限。"
            }
            if (modelInputAllowedProvider?() ?? true) == false {
                return "当前设备凭据缺少 input 权限，无法切换远程会话权限。"
            }
            guard let state = remoteStateProvider?() else {
                return "远程连接状态不可用，无法切换远程会话权限。"
            }
            if state.isLoading || state.status != .online || state.needsRepair {
                return "远程电脑当前离线或需重新配对，无法切换远程会话权限。"
            }
            return nil
        }
        _store = StateObject(wrappedValue: createdStore)
        _turnLoader = StateObject(wrappedValue: RemoteTurnOutlineLoader(profile: profile, sessionID: session.id))
        self.session = session
        self.profile = profile
        self.profileID = profile.id
        self.workspaceIDProvider = workspaceIDProvider
        self.remoteStateProvider = remoteStateProvider
        self.workspaceLocationProvider = workspaceLocationProvider
        self.modelInputAllowedProvider = modelInputAllowedProvider
        self.onOpenRemoteSession = onOpenRemoteSession
        self.onOpenDrawer = onOpenDrawer
    }

    private var remoteStatePublisher: AnyPublisher<Void, Never> {
        remoteStateProvider?()?.objectWillChange.eraseToAnyPublisher()
            ?? Empty<Void, Never>().eraseToAnyPublisher()
    }

    var body: some View {
        let _ = remoteStateRevision
        let _ = taskNotificationPreferences.masterEnabled
        ZStack(alignment: .top) {
            ChatView(store: store,
                     onOpenModelPanel: onOpenDrawer != nil ? openRemoteModelPanelFromComposer : nil,
                     topContentInset: onOpenDrawer != nil ? 56 : 0,
                     jumpMessageID: $pendingJumpMessageID,
                     externalPanelPresented: showModelPanel)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if onOpenDrawer != nil {
                HMChatHeaderBackdrop()
                remoteRootHeader
            }
            if let composerPlaceholderNotice {
                HMNotice(text: composerPlaceholderNotice, tone: .info, icon: "info.circle.fill")
                    .padding(.horizontal, 16)
                    .padding(.top, onOpenDrawer != nil ? 62 : 8)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .zIndex(9)
            }
            if let activeHeaderMenu {
                Color.black.opacity(0.07)
                    .contentShape(Rectangle())
                    .onTapGesture { closeRemoteMenu() }
                    .transition(.opacity)
                    .zIndex(10)
                VStack(spacing: 0) {
                    remoteMenuCard(activeHeaderMenu)
                }
                .frame(maxWidth: .infinity,
                       alignment: .trailing)
                .padding(.horizontal, 10)
                .padding(.top, onOpenDrawer != nil ? 62 : 6)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                .zIndex(11)
            }
        }
        .navigationTitle(store.currentTitle)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(onOpenDrawer != nil)
        .toolbar {
            if onOpenDrawer == nil {
                ToolbarItem(placement: .principal) {
                    sessionCapsule
                }
                ToolbarItem(placement: .topBarTrailing) {
                    moreActionsButton
                }
            }
        }
        .toolbar(onOpenDrawer != nil ? .hidden : .visible, for: .navigationBar)
        .sheet(item: $activeSheet, onDismiss: { handleRemoteSheetDismiss() }) { sheet in
            remoteSheetContent(sheet)
        }
        .sheet(isPresented: $showModelPanel) {
            ModelPanelView(store: store) {
                showModelPanel = false
            }
        }
        .alert("无法跳转到该轮", isPresented: Binding(get: { turnJumpError != nil }, set: { if !$0 { turnJumpError = nil } })) {
            Button("好", role: .cancel) { turnJumpError = nil }
        } message: {
            Text(turnJumpError ?? "")
        }
        .task(id: store.sessionID) {
            if !store.isReady {
                // 首次进入 / 重建：拉权威快照（也重置翻页游标）。
                await store.load()
            } else {
                // 切 Tab / 返回已 ready 的同一聊天页：afterSeq 增量刷新，保留已加载更早历史与翻页游标/位置。
                await store.refreshRemote()
            }
            guard !Task.isCancelled else { return }
            store.startStreaming()
            // 仅首次会话 load 后自动尝试一次；失败后不随状态层变化重发，等用户打开信息卡再按需重试。
            if !didAttemptInitialPermissionLoad {
                didAttemptInitialPermissionLoad = true
                loadRemotePermissionIfNeeded()
            }
        }
        .onChange(of: store.isSending) { oldValue, newValue in
            handleRemoteSendingChange(from: oldValue, to: newValue)
        }
        .onReceive(remoteStatePublisher) { _ in
            remoteStateRevision &+= 1
        }
        .onDisappear {
            activeHeaderMenu = nil
            showModelPanel = false
            pendingInfoFollowUp = nil
            infoFollowUpToken &+= 1
            composerPlaceholderNotice = nil
            composerPlaceholderToken &+= 1
            activeSheet = nil
            turnJumpTask?.cancel()
            turnJumpTask = nil
            pendingJumpMessageID = nil
            turnJumpError = nil
            turnLoader.cancel()
            store.stopStreaming()
            store.cancel()
        }
    }

    /// 根壳自定义 header：与本机 ChatDetailView.chatHeader / 抽屉胶囊同一水平线（safeTop+30）。
    private var remoteRootHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            HMGlassChromeButton(systemName: "line.3.horizontal", label: "打开会话抽屉") {
                HMHaptics.snap()
                onOpenDrawer?()
            }
            sessionCapsule
                .frame(maxWidth: 300)
                .frame(maxWidth: .infinity, alignment: .center)
            HMGlassChromeButton(systemName: "ellipsis", label: "更多远程操作") {
                HMHaptics.tap()
                toggleRemoteMenu(.more)
            }
            .accessibilityHint("轻点打开刷新等远程会话操作")
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    /// 会话胶囊：只显示标题与状态；点击打开统一会话信息 Sheet（远程只读）。
    private var sessionCapsule: some View {
        Button {
            HMHaptics.tap()
            closeRemoteMenu()
            presentRemoteSheet(.sessionInfo)
        } label: {
            capsuleLabel(showsChevron: false)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 300)
        .accessibilityLabel("\(store.currentTitle.isEmpty ? "远程会话" : store.currentTitle)，\(remoteStatusText)，轻点打开会话信息")
        .accessibilityHint("查看会话状态、模型、文件与本地提醒操作")
    }

    /// 第二行状态：生成中只显示「正在生成」；空闲时为「模式 · 模型」，当前会话选择优先、未加载目录时回退历史真实模型。
    private var remoteStatusText: String {
        if store.isSending { return "正在生成" }
        let preset = store.headerPresetDisplayName
        let model = store.headerModelDisplayName
        switch (preset, model) {
        case let (preset?, model?):
            return "\(preset) · \(model)"
        case let (preset?, nil):
            return preset
        case let (nil, model?):
            return model
        default:
            return "远程会话"
        }
    }

    private func capsuleLabel(showsChevron: Bool) -> some View {
        return VStack(spacing: 1) {
            HStack(spacing: 4) {
                Text(store.currentTitle.isEmpty ? "远程会话" : store.currentTitle)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if showsChevron {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                }
            }
            Text(remoteStatusText)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .modifier(HMGlassCapsuleModifier())
        .contentShape(Capsule())
    }

    private var moreActionsButton: some View {
        Button {
            HMHaptics.tap()
            toggleRemoteMenu(.more)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .semibold))
        }
        .accessibilityLabel("更多远程操作")
        .accessibilityHint("轻点打开刷新等远程会话操作")
    }

    @ViewBuilder
    private func remoteMenuCard(_ menu: RemoteHeaderMenu) -> some View {
        switch menu {
        case .more:
            HMChatMenuCard(width: 220) {
                HMChatMenuRow(icon: "list.bullet",
                              title: "轮次导航",
                              hint: "搜索并跳转到指定轮次") {
                    HMHaptics.tap()
                    closeRemoteMenu()
                    presentRemoteSheet(.turnNavigation)
                }
                HMDivider(leadingInset: 14)
                HMChatMenuRow(icon: "arrow.clockwise",
                              title: "刷新到最新",
                              hint: "重新拉取远程会话的最新内容，保留已加载的更早历史") {
                    HMHaptics.tap()
                    closeRemoteMenu()
                    Task { await store.refreshRemote() }
                }
                HMDivider(leadingInset: 14)
                HMChatMenuRow(icon: "doc.on.doc",
                              title: "复制远程诊断",
                              hint: "仅事件类型、序号、时序与运行态摘要，不含正文、路径或密钥") {
                    HMHaptics.tap()
                    UIPasteboard.general.string = store.diagnosticLogText
                    closeRemoteMenu()
                    UIAccessibility.post(notification: .announcement, argument: "已复制远程诊断日志")
                }
            }
        }
    }

    private func toggleRemoteMenu(_ menu: RemoteHeaderMenu) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            activeHeaderMenu = activeHeaderMenu == menu ? nil : menu
        }
    }

    private func closeRemoteMenu() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            activeHeaderMenu = nil
        }
    }

    // MARK: 会话信息 Sheet（标题胶囊点击；本地偏好/远程真实动作）

    @ViewBuilder
    private func remoteSheetContent(_ sheet: RemoteChatSheet) -> some View {
        switch sheet {
        case .sessionInfo:
            HMSessionInfoSheet(model: remoteSessionInfoModel, actions: remoteSessionInfoActions)
        case .turnNavigation:
            TurnNavigationSheet(source: .remote(turnLoader)) { entry, nextSeq in
                beginRemoteTurnJump(entry, nextSeq: nextSeq)
            }
        }
    }

    private func presentRemoteSheet(_ sheet: RemoteChatSheet) {
        infoFollowUpToken &+= 1
        pendingInfoFollowUp = nil
        activeSheet = sheet
        // 用户打开会话信息卡时按需重试一次（options 已加载则不再发命令）。
        if case .sessionInfo = sheet { loadRemotePermissionIfNeeded() }
    }

    private func handleRemoteSheetDismiss() {
        guard let followUp = pendingInfoFollowUp else { return }
        pendingInfoFollowUp = nil
        infoFollowUpToken &+= 1
        let token = infoFollowUpToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard token == infoFollowUpToken else { return }
            switch followUp {
            case .model:
                showModelPanel = true
            }
        }
    }

    private func closeRemoteModelPanel() {
        showModelPanel = false
    }

    private func openRemoteModelPanelFromComposer() {
        guard liveRemoteState?.status == .online, liveRemoteState?.needsRepair != true else {
            informComposerPlaceholder("当前未连接电脑，无法查看或切换远程模型。")
            return
        }
        if let reason = remoteModelBlockedReason() {
            informComposerPlaceholder(reason)
            return
        }
        showModelPanel = true
    }

    private func informComposerPlaceholder(_ text: String) {
        composerPlaceholderNotice = text
        composerPlaceholderToken &+= 1
        let token = composerPlaceholderToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) {
            guard token == composerPlaceholderToken else { return }
            composerPlaceholderNotice = nil
        }
    }

    private var liveRemoteState: RemoteConnectionState? {
        remoteStateProvider?()
    }

    private var liveRemoteRow: RemoteSessionRow {
        guard let state = liveRemoteState else { return session }
        return state.sessions.first(where: { $0.id == session.id }) ?? session
    }

    private var isRemoteArchived: Bool {
        liveRemoteState?.archivedSessions.contains(where: { $0.id == session.id }) ?? false
    }

    private var remoteNotificationScope: String {
        SessionLocalScope.remote(profileID: profile.id)
    }

    private var remoteSessionInfoActions: HMSessionInfoActions {
        var actions = HMSessionInfoActions()
        actions.openModel = { pendingInfoFollowUp = .model }
        actions.setPermission = { value in
            if let reason = remotePermissionBlockedReason() {
                return .failure(reason)
            }
            await store.setRemotePermission(value)
            if let error = store.remotePermissionErrorText, !error.isEmpty {
                return .failure(error)
            }
            guard store.remotePermissionValue == value else {
                return .failure("远程权限未切换到「\(value)」，请重试。")
            }
            return .success(notice: "已切换到「\(store.remotePermissionName)」", dismiss: false)
        }
        actions.togglePin = { await toggleRemotePin() }
        actions.fork = { await forkRemoteSession() }
        let sid = store.sessionID
        let scope = remoteNotificationScope
        actions.setMuted = { muted in
            guard !sid.isEmpty else { return }
            taskNotificationPreferences.setSessionMuted(muted, scope: scope, sessionID: sid)
        }
        actions.setAlwaysNotify = { enabled in
            guard !sid.isEmpty else { return }
            taskNotificationPreferences.setSessionAlwaysNotify(enabled, scope: scope, sessionID: sid)
        }
        actions.remoteArtifactInfoLoader = { path in
            try await store.fetchRemoteArtifactInfo(path: path)
        }
        actions.remoteArtifactDownloader = { path in
            try await store.downloadRemoteArtifact(path: path)
        }
        return actions
    }

    /// 远程权限切换门控：仅 input 权限、在线、非归档、非发送中可切换，失败给出真实中文原因。
    private func remotePermissionBlockedReason() -> String? {
        if let blocked = store.remotePermissionGate?() { return blocked }
        if store.isSending { return "正在生成，停止后可切换权限。" }
        if store.remotePermissionBusy { return "正在切换远程权限，请稍候。" }
        return nil
    }

    /// 仅 options 为空且门控满足时异步发一次 `/permission`；已加载后不重复发命令，
    /// 后续由 SSE `permission/preset` 更新当前值；失败后只在用户打开信息卡时显式重试。
    private func loadRemotePermissionIfNeeded() {
        guard store.remotePermissionOptions.isEmpty else { return }
        guard store.remotePermissionGate?() == nil else { return }
        guard !store.isSending, !store.remotePermissionBusy else { return }
        Task { @MainActor in
            await store.loadRemotePermission()
        }
    }

    /// 远程工作区 title/path 优先；没有真实工作区归属时回退会话真实 cwd + 末级目录名，不猜。
    private var remoteSessionLocation: HMSessionInfoLocation {
        let cwd = store.currentDirectory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let workspace = workspaceLocationProvider?(),
           !workspace.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let workspacePath = workspace.detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let detail = workspacePath.isEmpty ? (cwd.isEmpty ? nil : cwd) : workspacePath
            return HMSessionInfoLocation(title: workspace.title, detail: detail)
        }
        if !cwd.isEmpty {
            let name = URL(fileURLWithPath: cwd).lastPathComponent
            return HMSessionInfoLocation(title: name.isEmpty ? "远程会话" : name, detail: cwd)
        }
        return HMSessionInfoLocation(title: "远程会话", detail: nil)
    }

    private func remoteModelBlockedReason() -> String? {
        let inputAllowed = modelInputAllowedProvider?() ?? true
        if !inputAllowed {
            return "当前设备凭据缺少 input 权限，无法切换远程模型。"
        }
        if store.models.isEmpty {
            switch store.modelCatalogState {
            case .idle, .loading:
                return "正在读取远程模型目录…"
            case .ready:
                return "远程电脑没有返回可切换的模型。"
            case .unavailable(let message):
                return "远程模型目录不可用：\(message)"
            }
        }
        if !store.isReady { return "远程会话尚未就绪，暂时无法切换模型。" }
        return nil
    }

    private var remoteSessionInfoModel: HMSessionInfoModel {
        let _ = remoteStateRevision
        let live = liveRemoteRow
        let state = liveRemoteState
        let status: HMSessionInfoStatus
        if let pending = live.pendingInteraction, !pending.isEmpty {
            status = .attention
        } else if store.isSending || live.running {
            status = .running
        } else {
            status = .idle
        }

        let trimmedTitle = store.currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelTitle: String
        if let selected = store.selectedModel?.name.trimmingCharacters(in: .whitespacesAndNewlines), !selected.isEmpty {
            modelTitle = selected
        } else if let latest = store.latestModelDisplayName, !latest.isEmpty {
            modelTitle = latest
        } else if let preset = store.headerPresetDisplayName, !preset.isEmpty {
            modelTitle = preset
        } else {
            modelTitle = "暂无模型信息"
        }
        let modelBlocked = remoteModelBlockedReason()

        let filesWriteAllowed = state?.permissionGranted("files.write") != false
        let dispatchAllowed = state?.permissionGranted("dispatch") != false
        let connectionBlocked: Bool = {
            guard let state else { return true }
            return state.isLoading || state.status != .online || state.needsRepair
        }()
        let sessionPending = state?.isWritePending(sessionID: session.id) ?? false
        let archived = isRemoteArchived

        let pinBlockedReason: String?
        if archived {
            pinBlockedReason = "已归档会话需先取消归档后再置顶。"
        } else if !filesWriteAllowed {
            pinBlockedReason = "当前设备凭据缺少 files.write 权限，无法置顶远程会话。"
        } else if connectionBlocked {
            pinBlockedReason = "远程电脑当前离线或需重新配对，无法置顶远程会话。"
        } else if sessionPending {
            pinBlockedReason = "正在处理该会话的远程操作，请稍候。"
        } else if state == nil {
            pinBlockedReason = "远程连接状态不可用，无法置顶远程会话。"
        } else {
            pinBlockedReason = nil
        }
        let canPin = pinBlockedReason == nil

        let forkBlockedReason: String?
        if archived {
            forkBlockedReason = "已归档会话需先取消归档后再分叉。"
        } else if !dispatchAllowed {
            forkBlockedReason = "当前设备凭据缺少 dispatch 权限，无法分叉远程会话。"
        } else if connectionBlocked {
            forkBlockedReason = "远程电脑当前离线或需重新配对，无法分叉远程会话。"
        } else if sessionPending {
            forkBlockedReason = "正在处理该会话的远程操作，请稍候。"
        } else if store.isSending || live.running {
            forkBlockedReason = "正在生成，停止后可分叉并打开新会话。"
        } else if state == nil {
            forkBlockedReason = "远程连接状态不可用，无法分叉远程会话。"
        } else {
            forkBlockedReason = nil
        }
        let canFork = forkBlockedReason == nil

        let sid = store.sessionID
        let scope = remoteNotificationScope
        let hasSessionID = !sid.isEmpty
        let isMuted = hasSessionID ? taskNotificationPreferences.isSessionMuted(scope: scope, sessionID: sid) : false
        let alwaysNotify = hasSessionID ? taskNotificationPreferences.isSessionAlwaysNotify(scope: scope, sessionID: sid) : false

        return HMSessionInfoModel(
            title: trimmedTitle.isEmpty ? "远程会话" : trimmedTitle,
            status: status,
            location: remoteSessionLocation,
            isRemote: true,
            modelTitle: modelTitle,
            modelBlockedReason: modelBlocked,
            canOpenModel: modelBlocked == nil,
            isPinned: !archived && live.pinned,
            canPin: canPin,
            pinBlockedReason: pinBlockedReason,
            canFork: canFork,
            forkBlockedReason: forkBlockedReason,
            isMuted: isMuted,
            alwaysNotify: alwaysNotify,
            canChangeNotification: hasSessionID,
            notificationMasterEnabled: taskNotificationPreferences.masterEnabled,
            canTrash: false,
            trashBlockedReason: nil,
            media: store.remoteMediaSnapshot,
            permissionValue: store.remotePermissionValue,
            permissionName: store.remotePermissionName,
            permissionOptions: store.remotePermissionOptions,
            permissionError: store.remotePermissionErrorText
        )
    }

    @MainActor
    private func toggleRemotePin() async -> HMSessionInfoActionOutcome {
        guard let state = liveRemoteState else { return .failure("远程连接状态不可用，无法置顶远程会话。") }
        let live = liveRemoteRow
        if isRemoteArchived { return .failure("已归档会话需先取消归档后再置顶。") }
        if state.permissionGranted("files.write") == false {
            return .failure("当前设备凭据缺少 files.write 权限，无法置顶远程会话。")
        }
        if state.isLoading || state.status != .online || state.needsRepair {
            return .failure("远程电脑当前离线或需重新配对，无法置顶远程会话。")
        }
        guard !state.isWritePending(sessionID: session.id) else {
            return .failure("正在处理该会话的远程操作，请稍候。")
        }
        let target = !live.pinned
        let ok = await state.setSessionPinned(target, sessionID: session.id, profile: profile)
        if ok {
            return .success(notice: target ? "已置顶该会话" : "已取消置顶", dismiss: false)
        }
        let message = state.archivedActionError?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return .failure(message.isEmpty ? "置顶操作失败" : message)
    }

    @MainActor
    private func forkRemoteSession() async -> HMSessionInfoActionOutcome {
        guard let state = liveRemoteState else { return .failure("远程连接状态不可用，无法分叉远程会话。") }
        let live = liveRemoteRow
        if isRemoteArchived { return .failure("已归档会话需先取消归档后再分叉。") }
        if state.permissionGranted("dispatch") == false {
            return .failure("当前设备凭据缺少 dispatch 权限，无法分叉远程会话。")
        }
        if state.isLoading || state.status != .online || state.needsRepair {
            return .failure("远程电脑当前离线或需重新配对，无法分叉远程会话。")
        }
        guard !state.isWritePending(sessionID: session.id) else {
            return .failure("正在处理该会话的远程操作，请稍候。")
        }
        if store.isSending || live.running {
            return .failure("正在生成，请先停止后再分叉。")
        }
        guard let childID = await state.forkSession(sessionID: session.id, profile: profile) else {
            let message = state.archivedActionError?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .failure(message.isEmpty ? "分叉远程会话失败。" : message)
        }
        guard let child = state.sessions.first(where: { $0.id == childID }) else {
            return .failure("已分叉远程会话，但未在最新列表中找到新会话，请刷新列表。")
        }
        onOpenRemoteSession?(child)
        return .success(notice: "已分叉并打开新会话", dismiss: true)
    }

    private func handleRemoteSendingChange(from oldValue: Bool, to newValue: Bool) {
        guard oldValue, !newValue else { return }
        let sessionID = session.id
        let remoteProfileID = profileID
        let workspaceID = workspaceIDProvider?()
        Task { @MainActor in
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            // 只有收到真实 turn/end（turnEndedAt 已落定）才提醒；发送未被受理 / 命令受理等空结束不误报「已完成」。
            guard let endedDate = store.turnEndedAt else { return }
            let category: TaskNotificationCategory = store.lastTurnFailed ? .failure : .completion
            let title = store.currentTitle
            let endedAt = endedDate.timeIntervalSince1970
            let eventKey = "remote|\(remoteProfileID.uuidString)|\(sessionID)|\(category.rawValue)|\(endedAt)"
            taskNotifications.notify(category: category,
                                     destination: .remote(profileID: remoteProfileID, sessionID: sessionID),
                                     title: title,
                                     workspaceID: workspaceID,
                                     eventKey: eventKey)
        }
    }

    private func beginRemoteTurnJump(_ entry: TurnOutlineEntry, nextSeq: Int?) {
        turnJumpTask?.cancel()
        pendingJumpMessageID = nil
        turnJumpError = nil
        turnJumpTask = Task { @MainActor in
            do {
                let id = try await store.jumpToTurn(entry, nextSeq: nextSeq)
                guard !Task.isCancelled else { return }
                pendingJumpMessageID = id
            } catch is CancellationError {
                return
            } catch let jumpError {
                guard !Task.isCancelled else { return }
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                guard !Task.isCancelled else { return }
                turnJumpError = jumpError.localizedDescription
            }
        }
    }
}
