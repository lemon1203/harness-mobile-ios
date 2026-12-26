import Combine
import Foundation
import SwiftUI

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

        var id: String { clientMessageId }
    }

    private struct PendingRetry: Equatable {
        let text: String
        let clientMessageId: String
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
    @Published private(set) var isSending = false
    @Published private(set) var optimisticSends: [OptimisticSend] = []
    @Published private(set) var liveMessages: [ChatMessage] = []
    @Published private(set) var streamingDraftText = ""
    @Published private(set) var turnStartedAt: Date?
    @Published private(set) var turnEndedAt: Date?
    @Published private(set) var lastTurnFailed = false
    @Published private(set) var activityItems: [ActivityItem] = []
    @Published private(set) var transientErrorText: String?
    /// 底部用量统计条/明细弹层：官方 session/stats projections（与 ConversationStore 同解析口径）。
    @Published private(set) var sessionStats = SessionStatsSummary()
    /// 默认乐观：尝试发送/停止；遇 403 permission-denied 降级 `.aiHubReadOnly`（不自动重试，保留草稿）。
    @Published private(set) var capabilities: AgentCapabilities = .aiHubWritable

    // MARK: 内部状态

    private var fallbackMessageIDs: [String: UUID] = [:]
    private var seqMessageIDs: [Int: UUID] = [:]
    /// 记录 `seqMessageIDs[seq]` 归属的历史项 id：同一 seq 出现多条历史行（消息 + 结构化行）时避免 UUID 冲突。
    private var seqMessageIDOwners: [Int: String] = [:]
    /// `messages` 重建基线时维护的只读索引：UUID → 历史项，以及本帧应显示元数据的行 id。
    /// 普通 private var，不发布、不触发视图刷新；供 `conversationRow(for:)` O(1) 查找，避免每行 O(N²) 扫描。
    private var historyItemByMessageID: [UUID: RemoteHistoryItem] = [:]
    private var metadataRowIDsCache: Set<String> = []
    private var dismissedErrorMessage: String?
    private var streamNoticeText: String?
    private var activeSendClientMessageID: String?
    private var pendingRetry: PendingRetry?
    private var stopRequestInFlight = false
    /// 远程历史翻页请求在途（同一时间只允许一个历史请求；与 `history.isLoadingOlder` 一起驱动顶部“加载中”）。
    @Published private var olderLoadInFlight = false
    /// 过程块详情/补页缓存变更信号（只用于驱动 SwiftUI 重算；数据在下方的私有字典/集合）。
    @Published private(set) var activityRevision = 0
    private var rawLiveActivityGroup: ConversationActivityGroup?
    /// `turn/end` 权威收口过的最大 turn；之后迟到/重放的同 turn live 帧只可补全步骤，不得复活发送态或 running。
    private var lastEndedLiveTurn: Int?
    private var stepDetailCache: [String: ActivityStepDetailOverlay] = [:]
    private var stepDetailLoadingKeys: Set<String> = []
    private var stepDetailErrors: [String: String] = [:]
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

    private var streamTask: Task<Void, Never>?
    private var streamTaskToken = UUID()
    private var streamCursor = 0
    private var streamingDraftMessageID: UUID?
    private var streamingDraftTurn: Int?
    private var hasFinalAssistantForCurrentTurn = false

    private static let reconnectNotice = "实时连接中断，正在重连…"

    init(profile: ConnectionProfile, session: RemoteSessionRow, drafts: RemoteChatDraftStore) {
        self.profile = profile
        self.draftStore = drafts
        let history = RemoteHistoryStore(profile: profile, session: session)
        self.history = history
        history.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
    }

    var sessionID: String { history.sessionID }

    // MARK: - 生命周期（由 RemoteChatView 调用）

    func load() async {
        dismissedErrorMessage = nil
        await history.load()
        guard !Task.isCancelled else { return }
        streamCursor = max(streamCursor, history.lastSeq)
        reconcileOptimisticWithHistory()
        if !isReady { isReady = true }
        scheduleStatsRefresh()
    }

    func refreshRemote() async {
        // 同一时间只允许一个历史请求：翻页在途时不并发刷新（避免 beginOperation 取消在途翻页）。
        guard !olderLoadInFlight else {
            scheduleStatsRefresh()
            return
        }
        dismissedErrorMessage = nil
        await history.refresh()
        guard !Task.isCancelled else { return }
        streamCursor = max(streamCursor, history.lastSeq)
        reconcileOptimisticWithHistory()
        if !isReady { isReady = true }
        scheduleStatsRefresh()
    }

    /// 统计只随首屏/权威刷新/生成收口拉取，不跟每个 token 走；迟到响应按 sessionID + 代次丢弃，失败保留旧值或空态。
    private func scheduleStatsRefresh(delayMilliseconds: Int = 0) {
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
                self.statsSessionID = sid
            } catch is CancellationError {
                // 被更新的请求或取消取代。
            } catch {
                // 统计是辅助信息：保留已有值（或空态），不打断聊天、不写错误横幅。
            }
        }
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
        streamTaskToken = UUID()
        streamTask?.cancel()
        streamTask = nil
    }

    func cancel() {
        postTurnRefreshTask?.cancel()
        postTurnRefreshTask = nil
        statsTask?.cancel()
        statsTask = nil
        statsGeneration = UUID()
        statsSessionID = nil
        sessionStats = SessionStatsSummary()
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
        guard let message = history.errorMessage else { return nil }
        return message == dismissedErrorMessage ? nil : message
    }

    var messages: [ChatMessage] {
        var result: [ChatMessage] = []
        var baselineSeqs = Set<Int>()
        var baselineClientIDs = Set<String>()
        var itemIndex: [UUID: RemoteHistoryItem] = [:]
        itemIndex.reserveCapacity(history.items.count)
        for item in history.items {
            if item.role == "user", let cid = normalizedClientMessageID(item.clientMessageId) {
                baselineClientIDs.insert(cid)
            }
            // 全部历史项（普通正文、工具/思考/图片、结构化系统行、未知项兜底）都进入统一时间线；
            // 渲染时再由 conversationRow(for:) 决定走共享富行还是现有 MessageBubble。
            let mapped = mapTimelineMessage(item)
            itemIndex[mapped.id] = item
            result.append(mapped)
            baselineSeqs.insert(item.seq)
        }
        // 每次重建基线时整体替换（同时清掉已不存在/旧代次的条目）；live/乐观/流式草稿不在索引中，仍走 MessageBubble。
        historyItemByMessageID = itemIndex
        metadataRowIDsCache = RemoteHistoryPresentation.metadataRowIDs(in: history.items)
        let orderedLive = liveMessages.sorted { lhs, rhs in
            switch (lhs.sourceSeq, rhs.sourceSeq) {
            case let (left?, right?): return left < right
            case (_?, nil): return true
            case (nil, _?): return false
            default: return false
            }
        }
        for live in orderedLive {
            if let seq = live.sourceSeq, baselineSeqs.contains(seq) { continue }
            if let seq = live.sourceSeq, result.contains(where: { $0.sourceSeq == seq }) { continue }
            if result.contains(where: { $0.id == live.id }) { continue }
            result.append(live)
        }
        for optimistic in optimisticSends where !baselineClientIDs.contains(optimistic.clientMessageId) {
            result.append(optimistic.message)
        }
        if isSending, !hasFinalAssistantForCurrentTurn {
            let draftID: UUID
            if let existing = streamingDraftMessageID {
                draftID = existing
            } else {
                // 不在 getter 里写 @Published 状态（避免视图求值期间触发变更）；用本 store 内稳定回退。
                draftID = stableMessageID(for: "remote-draft-\(history.sessionID)")
            }
            result.append(ChatMessage(role: .assistant,
                                      text: streamingDraftText,
                                      id: draftID,
                                      sourceSeq: nil,
                                      turn: streamingDraftTurn ?? rawLiveActivityGroup?.turn))
        }
        return result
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

    /// 历史项 → 时间线占位 ChatMessage：保留稳定 UUID、seq、角色与纯正文 footer；富行内容由 conversationRow 提供。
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
            if let time = normalizedDate(item.time) {
                message.footer = TurnUsageFooter(totalTokens: totalTokens(item.usage), time: time)
            }
            if !item.fileChanges.isEmpty {
                message.changedFiles = item.fileChanges.map { change in
                    TurnChangedFile(path: change.path, added: change.added, removed: change.removed)
                }
            }
        }
        return message
    }

    // MARK: - 统一富行映射（复用 RemoteHistoryUIMapper / ConversationRowView）

    func conversationRow(for message: ChatMessage) -> ConversationRow? {
        guard let item = historyItemByMessageID[message.id] else { return nil }
        let showMetadata = metadataRowIDsCache.contains(item.id)
        var row = RemoteHistoryUIMapper.row(for: item, showMetadata: showMetadata)
        if case .message(var messageRow) = row {
            if let activity = messageRow.activity {
                let turn = item.turn ?? activity.turn
                if let liveTurn = rawLiveActivityGroup?.turn, let turn, turn == liveTurn {
                    // 当前实时轮优先由 ChatView 的 live ActivityBlock（backend=.remote）展示；历史行同轮不再重复。
                    messageRow.activity = nil
                } else {
                    messageRow.activity = decoratedActivityGroup(activity, fallbackTurn: item.turn)
                }
                row = .message(messageRow)
            }
        }
        switch row {
        case .system:
            return row
        case .message(let messageRow):
            // 工具调用/思考步骤/图片/未知块/无正文占位：走共享 ConversationRowView。
            if messageRow.activity != nil
                || !messageRow.images.isEmpty
                || !messageRow.unsupportedBlocks.isEmpty
                || !(messageRow.metadata?.files.isEmpty ?? true)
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

    // MARK: - 轮次 / 审批 / 活动过程 / 历史分页 / 本机专属默认

    var pendingApproval: ApprovalInfo? { nil }
    var isRespondingApproval: Bool { false }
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
        let beforeIDs = Set(history.items.map(\.id))
        let beforeCount = history.items.count
        let beforeFirstID = history.items.first?.id
        olderLoadInFlight = true
        defer { olderLoadInFlight = false }
        await history.loadOlder()
        guard !Task.isCancelled else { return false }
        let addedRows = history.items.count != beforeCount
            || history.items.contains(where: { !beforeIDs.contains($0.id) })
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
            stepDetailCache[key] = parseStepDetail(raw, keyPrefix: key)
            stepDetailErrors.removeValue(forKey: key)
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
        for item in history.items where item.turn == turn {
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
        case .invalidBaseURL, .invalidCredentials, .invalidTicket, .unauthorized(_), .rateLimited(_):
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

    /// 在本机已加载的远程历史项中定位目标轮（turn == wire 轮号，或 seq 落在该轮事件区间内），返回稳定 ChatMessage UUID。
    private func remoteMessageID(forTurn entry: TurnOutlineEntry, nextSeq: Int?) -> UUID? {
        let upper = nextSeq ?? Int.max
        // 以当前统一时间线（history.items + liveMessages + optimistic）为准，先取一次快照再做稳定 ID 校验。
        let snapshot = messages
        let matches = history.items.filter { item in
            if item.turn == entry.turn { return true }
            return item.seq >= entry.seq && item.seq < upper
        }
        if !matches.isEmpty {
            let ordered = matches.sorted { lhs, rhs in
                lhs.seq == rhs.seq ? lhs.id < rhs.id : lhs.seq < rhs.seq
            }
            if let target = ordered.first(where: { $0.role == "user" || $0.role == "assistant" }) ?? ordered.first {
                let id = baselineMessageID(for: target)
                if snapshot.contains(where: { $0.id == id }) { return id }
            }
        }

        // 新收到/已完成但尚未进入 history.items 的轮次只存在于 liveMessages：从统一 messages 按 turn 字段或 seq 区间定位。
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

    /// 轮次导航跳转（远程）：不用 beforeSeq=entry.seq+1 拿孤页、不拼窗口、不动 streamCursor；
    /// 仅按现有单页 loadOlderHistory 连续翻页（每页一个请求）直到目标出现或翻过目标 seq / 无可加载。
    /// 外部刷新/resync 会改变 `history.authoritativeGeneration`，立即停止并报错；流式生成可与 loadOlder 并存。
    func jumpToTurn(_ entry: TurnOutlineEntry, nextSeq: Int? = nil) async throws -> UUID {
        try Task.checkCancellation()
        let sid = sessionID
        guard isReady else {
            throw WebEngineError(message: "远程会话尚未加载完成，请稍后重试。")
        }
        let historyEpoch = history.authoritativeGeneration
        while true {
            try Task.checkCancellation()
            guard sessionID == sid else {
                throw WebEngineError(message: "会话已切换，已取消轮次跳转。")
            }
            guard history.authoritativeGeneration == historyEpoch else {
                throw WebEngineError(message: "远程历史已刷新，已取消轮次跳转，请重试。")
            }
            if let id = remoteMessageID(forTurn: entry, nextSeq: nextSeq) { return id }

            let items = history.items
            if let firstSeq = items.first?.seq, firstSeq <= entry.seq {
                throw WebEngineError(message: "该轮没有可定位的消息")
            }
            if let lastSeq = items.last?.seq, entry.seq > lastSeq {
                throw WebEngineError(message: "该轮尚无已加载的消息，请先刷新到最新后重试。")
            }
            guard hasMoreHistory else {
                throw WebEngineError(message: "该轮没有可定位的消息")
            }
            if olderLoadInFlight || history.isLoadingOlder || history.isLoading || history.isRefreshing {
                throw WebEngineError(message: "正在加载远程历史，请稍后重试跳转。")
            }

            let beforeCount = items.count
            let beforeFirstSeq = items.first?.seq
            let beforeCursor = history.olderPagingCursor
            let beforeOldestSeq = history.oldestSeq
            let beforeHasMore = history.hasMore
            let loaded = await loadOlderHistory()
            try Task.checkCancellation()
            guard sessionID == sid else {
                throw WebEngineError(message: "会话已切换，已取消轮次跳转。")
            }
            guard history.authoritativeGeneration == historyEpoch else {
                throw WebEngineError(message: "远程历史已刷新，已取消轮次跳转，请重试。")
            }
            if let id = remoteMessageID(forTurn: entry, nextSeq: nextSeq) { return id }

            let afterCount = history.items.count
            let afterFirstSeq = history.items.first?.seq
            let afterCursor = history.olderPagingCursor
            let progressed = afterCount != beforeCount
                || afterFirstSeq != beforeFirstSeq
                || afterCursor != beforeCursor
                || history.oldestSeq != beforeOldestSeq
                || history.hasMore != beforeHasMore
            if progressed { continue }
            if loaded {
                throw WebEngineError(message: "加载更早的远程历史没有进展，无法定位该轮。")
            }
            if !progressed {
                if let error = history.olderErrorMessage, !error.isEmpty {
                    throw WebEngineError(message: error)
                }
                if olderLoadInFlight || history.isLoadingOlder || history.isLoading || history.isRefreshing {
                    throw WebEngineError(message: "正在加载远程历史，请稍后重试跳转。")
                }
                if !hasMoreHistory {
                    throw WebEngineError(message: "该轮没有可定位的消息")
                }
                throw WebEngineError(message: "加载更早的远程历史没有进展，无法定位该轮。")
            }
        }
    }

    var permissionOptions: [PermissionOption] { [] }
    var currentPermission: String { "readonly" }
    var currentPermissionDisplayName: String { capabilities.canSend ? "可输入" : "只读" }
    var models: [ModelChoice] { [] }
    var selectedModel: ModelChoice? { nil }
    var selectedEffort: String? { nil }
    var agentPresets: [AgentPresetOption] { [] }
    var agentPresetError: String? { nil }
    var selectedPreset: String { "chat" }
    var slashCommands: [SlashCommandOption] { [] }
    var teamEnabled: Bool { false }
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
        objectWillChange.send()
        draftStore.removeFile(id: id, for: key ?? currentDraftKey)
    }

    func clearDraft(for key: String?) {
        objectWillChange.send()
        draftStore.clear(for: key ?? currentDraftKey)
    }

    func noteDraftFocus(for key: String) {
        draftStore.noteFocus(for: key)
    }

    func consumeDraftFocus(for key: String) -> Bool {
        draftStore.consumeFocus(for: key)
    }

    private func restoreDraftIfEmpty(_ text: String) {
        guard !text.isEmpty else { return }
        objectWillChange.send()
        draftStore.restoreTextIfEmpty(text, for: currentDraftKey)
    }

    func dismissError() {
        transientErrorText = nil
        streamNoticeText = nil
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

    // MARK: - 发送（M2a：仅文本；乐观 + 幂等 clientMessageId + delivery 核对 + 草稿恢复）

    func send(_ rawText: String, images: [Data], busyMode: BusyEnterMode?) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard capabilities.canSend else {
            setActionError("当前为远程只读模式，无法发送消息。")
            return
        }
        guard images.isEmpty else {
            setActionError("当前远程会话暂不支持发送图片附件，文字草稿已保留。")
            return
        }
        if busyMode != nil, !capabilities.supportsBusySend {
            setActionError("当前远程会话暂不支持排队或插话，请等待本轮回复完成。")
            return
        }
        guard !text.isEmpty else { return }
        guard isReady, currentSessionID != nil else {
            setActionError("远程会话尚未准备好，请稍后再试。")
            return
        }
        guard !isSending, activeSendClientMessageID == nil else { return }

        let clientMessageId: String
        if let retry = pendingRetry, retry.text == text {
            clientMessageId = retry.clientMessageId
        } else {
            clientMessageId = UUID().uuidString.lowercased()
        }
        pendingRetry = nil

        let draftKey = currentDraftKey
        let draftTextSnapshot = draftStore.text(for: draftKey)
        let hadDraft = !draftTextSnapshot.isEmpty
            || !draftStore.images(for: draftKey).isEmpty
            || !draftStore.files(for: draftKey).isEmpty
        let restoreText = draftTextSnapshot.isEmpty ? text : draftTextSnapshot
        if hadDraft { clearDraft(for: draftKey) }

        let optimistic = OptimisticSend(clientMessageId: clientMessageId,
                                        text: text,
                                        message: ChatMessage(role: .user, text: text, id: UUID(), sourceSeq: nil))
        optimisticSends.append(optimistic)
        activeSendClientMessageID = clientMessageId
        clearLiveActivityForNewSendIfNeeded()
        isSending = true
        lastTurnFailed = false
        turnStartedAt = nil
        turnEndedAt = nil
        activityItems = []
        streamingDraftText = ""
        streamingDraftMessageID = UUID()
        streamingDraftTurn = nil
        hasFinalAssistantForCurrentTurn = false
        transientErrorText = nil
        streamNoticeText = nil
        dismissedErrorMessage = history.errorMessage

        Task { @MainActor [weak self] in
            await self?.performSend(text: text, clientMessageId: clientMessageId, restoreText: restoreText)
        }
    }

    private func setActionError(_ message: String) {
        streamNoticeText = nil
        transientErrorText = message
    }

    private func performSend(text: String, clientMessageId: String, restoreText: String) async {
        do {
            let client = try makeClient()
            let reply = try await client.sendMessage(sessionId: sessionID,
                                                     text: text,
                                                     mode: nil,
                                                     clientMessageId: clientMessageId)
            guard isPendingSend(clientMessageId) else { return }
            if (reply["handledAs"] as? String) == "command" {
                handleCommandAccepted(clientMessageId: clientMessageId)
                return
            }
            guard (reply["accepted"] as? Bool) == true else { throw AIHubDirectError.invalidResponse }
            // 已受理：保留乐观行/保持 isSending，等待 user/message → assistant/chunk → turn/end。
            transientErrorText = nil
            streamNoticeText = nil
        } catch {
            guard isPendingSend(clientMessageId) else { return }
            await handleSendFailure(error, text: text, clientMessageId: clientMessageId, restoreText: restoreText)
        }
    }

    private func handleCommandAccepted(clientMessageId: String) {
        guard let index = optimisticSends.firstIndex(where: { $0.clientMessageId == clientMessageId }) else { return }
        optimisticSends.remove(at: index)
        if activeSendClientMessageID == clientMessageId { activeSendClientMessageID = nil }
        if pendingRetry?.clientMessageId == clientMessageId { pendingRetry = nil }
        isSending = false
        streamingDraftText = ""
        streamingDraftMessageID = nil
        streamingDraftTurn = nil
        hasFinalAssistantForCurrentTurn = false
        setActionError("已作为电脑端命令处理（当前远程输入暂不显示命令输出）。")
    }

    private func handleSendFailure(_ error: Error,
                                   text: String,
                                   clientMessageId: String,
                                   restoreText: String) async {
        guard let hub = error as? AIHubDirectError else {
            await resolveUncertainSend(error: error,
                                       clientMessageId: clientMessageId,
                                       restoreText: restoreText)
            return
        }
        switch hub {
        case .http(let status, let code, _, _):
            if status == 403 {
                downgradeToReadOnly()
                failPendingSend(clientMessageId: clientMessageId,
                                restoreText: restoreText,
                                errorMessage: "发送被拒绝：\(hub.localizedDescription)",
                                keepRetryID: false)
            } else if status == 404 || code == "session-not-found" {
                failPendingSend(clientMessageId: clientMessageId,
                                restoreText: restoreText,
                                errorMessage: "会话不存在或已在电脑端删除，无法发送。",
                                keepRetryID: false)
            } else if status >= 500 {
                await resolveUncertainSend(error: hub,
                                           clientMessageId: clientMessageId,
                                           restoreText: restoreText)
            } else {
                failPendingSend(clientMessageId: clientMessageId,
                                restoreText: restoreText,
                                errorMessage: "发送失败：\(hub.localizedDescription)",
                                keepRetryID: false)
            }
        case .network, .invalidResponse, .invalidTicket:
            await resolveUncertainSend(error: hub,
                                       clientMessageId: clientMessageId,
                                       restoreText: restoreText)
        case .decryptionFailed, .unsupportedCompression:
            // 服务端已响应但客户端无法解码：结果不明，先确认投递状态再决定恢复草稿/保留等待。
            await resolveUncertainSend(error: hub,
                                       clientMessageId: clientMessageId,
                                       restoreText: restoreText)
        case .rateLimited:
            failPendingSend(clientMessageId: clientMessageId,
                            restoreText: restoreText,
                            errorMessage: hub.localizedDescription,
                            keepRetryID: true)
        case .unauthorized, .invalidCredentials, .invalidBaseURL, .invalidRequest:
            failPendingSend(clientMessageId: clientMessageId,
                            restoreText: restoreText,
                            errorMessage: "发送失败：\(hub.localizedDescription)",
                            keepRetryID: false)
        }
    }

    private func resolveUncertainSend(error: Error, clientMessageId: String, restoreText: String) async {
        guard isPendingSend(clientMessageId) else { return }
        do {
            let client = try makeClient()
            let reply = try await client.getDelivery(sessionId: sessionID, clientMessageId: clientMessageId)
            guard isPendingSend(clientMessageId) else { return }
            if (reply["delivered"] as? Bool) == true {
                // 已送达：保留乐观行与 isSending，等待流/快照补齐真实消息与后续回复。
                streamNoticeText = nil
                if transientErrorText == Self.reconnectNotice { transientErrorText = nil }
                if streamTask == nil { startStreaming() }
                return
            }
            failPendingSend(clientMessageId: clientMessageId,
                            restoreText: restoreText,
                            errorMessage: "消息未送达电脑端，已恢复草稿；重试将复用同一请求编号。",
                            keepRetryID: true)
        } catch let deliveryError as AIHubDirectError {
            guard isPendingSend(clientMessageId) else { return }
            switch deliveryError {
            case .http(let status, let code, _, _):
                if status == 404 || code == "session-not-found" {
                    failPendingSend(clientMessageId: clientMessageId,
                                    restoreText: restoreText,
                                    errorMessage: "会话不存在或已在电脑端删除，无法发送。",
                                    keepRetryID: false)
                } else if status == 403 {
                    downgradeToReadOnly()
                    failPendingSend(clientMessageId: clientMessageId,
                                    restoreText: restoreText,
                                    errorMessage: "无法确认发送结果：\(deliveryError.localizedDescription)",
                                    keepRetryID: true)
                } else {
                    failPendingSend(clientMessageId: clientMessageId,
                                    restoreText: restoreText,
                                    errorMessage: "发送结果尚未确认（\(errorMessage(of: deliveryError))），已恢复草稿；可直接重试，将复用同一请求编号。",
                                    keepRetryID: true)
                }
            case .unauthorized, .invalidCredentials, .invalidBaseURL:
                failPendingSend(clientMessageId: clientMessageId,
                                restoreText: restoreText,
                                errorMessage: "无法确认发送结果：\(deliveryError.localizedDescription)",
                                keepRetryID: true)
            default:
                failPendingSend(clientMessageId: clientMessageId,
                                restoreText: restoreText,
                                errorMessage: "发送结果尚未确认（\(errorMessage(of: deliveryError))），已恢复草稿；可直接重试，将复用同一请求编号。",
                                keepRetryID: true)
            }
        } catch {
            guard isPendingSend(clientMessageId) else { return }
            failPendingSend(clientMessageId: clientMessageId,
                            restoreText: restoreText,
                            errorMessage: "发送结果尚未确认（\(error.localizedDescription)），已恢复草稿；可直接重试，将复用同一请求编号。",
                            keepRetryID: true)
        }
    }

    private func failPendingSend(clientMessageId: String,
                                 restoreText: String,
                                 errorMessage: String,
                                 keepRetryID: Bool) {
        let wasPending = optimisticSends.contains { $0.clientMessageId == clientMessageId }
            || activeSendClientMessageID == clientMessageId
        optimisticSends.removeAll { $0.clientMessageId == clientMessageId }
        if activeSendClientMessageID == clientMessageId { activeSendClientMessageID = nil }
        if keepRetryID {
            pendingRetry = PendingRetry(text: restoreText.trimmingCharacters(in: .whitespacesAndNewlines),
                                        clientMessageId: clientMessageId)
        } else if pendingRetry?.clientMessageId == clientMessageId {
            pendingRetry = nil
        }
        if wasPending {
            isSending = false
            streamingDraftText = ""
            streamingDraftMessageID = nil
            streamingDraftTurn = nil
            hasFinalAssistantForCurrentTurn = false
            restoreDraftIfEmpty(restoreText)
        }
        setActionError(errorMessage)
    }

    // MARK: - 停止（仅请求取消；等 turn/end 决定状态）

    func cancelCurrentTurn() {
        guard isSending, capabilities.canStop, !stopRequestInFlight else { return }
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
                severeFailure = handleStreamFailure(error)
            }
            if Task.isCancelled || streamTaskToken != token { return }
            let retryAttempt = receivedAny ? 0 : attempt
            let delayMs = reconnectDelayMs(attempt: retryAttempt,
                                           serverRetryMs: serverRetryMs,
                                           severe: severeFailure)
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
        liveMessages.removeAll()
        rawLiveActivityGroup = nil
        liveChunkToolCallIDByIndex.removeAll()
        liveChunkActiveToolCallID = nil
        bumpActivityRevision()
        streamingDraftText = ""
        streamingDraftMessageID = nil
        streamingDraftTurn = nil
        hasFinalAssistantForCurrentTurn = false
        clearStreamNotice()
        await history.load()
        guard !Task.isCancelled, streamTaskToken == token else { return }
        streamCursor = max(streamCursor, history.lastSeq)
        reconcileOptimisticWithHistory()
        // 快照是权威：若没有仍在等确认的乐观发送，就把实时轮次状态交还给后续流事件重建，避免 resync 后卡在“生成中”。
        let awaitingOptimistic = !optimisticSends.isEmpty
        isSending = awaitingOptimistic
        if !awaitingOptimistic {
            turnStartedAt = nil
            turnEndedAt = nil
        }
    }

    // MARK: - SSE reducer（裸事件；仅消费正文/轮次相关类型，其余安全忽略）

    private func applyStreamEvent(_ event: AIHubSSEEvent) -> StreamApplyResult {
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
            if let incomingTurn, let ended = lastEndedLiveTurn, incomingTurn <= ended {
                // 重放/迟到的旧轮 turn/start：turn/end 已权威收口，直接忽略。
                break
            }
            isSending = true
            lastTurnFailed = false
            turnStartedAt = eventTime ?? Date()
            turnEndedAt = nil
            activityItems = []
            streamingDraftText = ""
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

        case "assistant/chunk":
            guard let chunk = data["chunk"] as? JSONObject else { break }
            let chunkType = chunk["type"] as? String
            if chunkType == "tool-call-delta" {
                applyLiveToolCallDelta(chunk, turn: intValue(data["turn"]))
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
                streamingDraftText = ""
                streamingDraftMessageID = UUID()
                streamingDraftTurn = turn
            } else if streamingDraftMessageID == nil {
                streamingDraftMessageID = UUID()
                streamingDraftTurn = turn
            } else if let turn, let current = streamingDraftTurn, turn != current {
                // 没收到 turn/start 的换轮兜底。
                streamingDraftText = ""
                streamingDraftMessageID = UUID()
                streamingDraftTurn = turn
                turnStartedAt = eventTime ?? Date()
                turnEndedAt = nil
                lastTurnFailed = false
            } else if let turn, streamingDraftTurn == nil {
                streamingDraftTurn = turn
            }
            streamingDraftText.append(text)

        case "assistant/message":
            guard let messageObject = data["message"] as? JSONObject else { break }
            let text = textFromBlocks(messageObject["content"])
            let turn = intValue(data["turn"])
            hasFinalAssistantForCurrentTurn = true
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let rawID = stringValue(messageObject["id"]) ?? stringValue(data["id"])
                let id = finalMessageID(seq: seq, rawID: rawID, preferDraft: true)
                var message = ChatMessage(role: .assistant, text: text, id: id, sourceSeq: seq, turn: turn)
                if let eventTime {
                    let usageSource: Any? = data["usage"] ?? messageObject["usage"]
                    message.footer = TurnUsageFooter(totalTokens: usageTotal(usageSource), time: eventTime)
                }
                upsertLiveMessage(message, seq: seq)
            }
            // 无论正文是否为空（纯工具步骤）：收口草稿；isSending 仍由 turn/end 决定。
            streamingDraftText = ""
            streamingDraftMessageID = nil
            streamingDraftTurn = turn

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
                let finalText = text.isEmpty ? optimistic.text : text
                let live = ChatMessage(role: .user, text: finalText, id: id, sourceSeq: seq, turn: turn)
                upsertLiveMessage(live, seq: seq)
            } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let rawID = stringValue(messageObject["id"]) ?? stringValue(data["id"])
                let id = finalMessageID(seq: seq, rawID: rawID, preferDraft: false)
                let live = ChatMessage(role: .user, text: text, id: id, sourceSeq: seq, turn: turn)
                upsertLiveMessage(live, seq: seq)
            }

        case "turn/end":
            let reason = data["reason"] as? JSONObject
            let kind = stringValue(reason?["kind"]) ?? "completed"
            let endedTurn = intValue(data["turn"]) ?? rawLiveActivityGroup?.turn ?? streamingDraftTurn
            if let endedTurn {
                lastEndedLiveTurn = max(lastEndedLiveTurn ?? endedTurn, endedTurn)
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
            if rawLiveActivityGroup != nil {
                // 历史刷新完成时 refreshRemote() 会拉取权威统计，无需再发一次。
                schedulePostTurnHistoryRefresh()
            } else {
                scheduleStatsRefresh(delayMilliseconds: 320)
            }
            streamingDraftText = ""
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

        case "session/live-steps":
            guard let sid = ConversationActivitySupport.stringValue(payload["sessionId"]),
                  sid == sessionID else { break }
            let full = ConversationActivitySupport.boolValue(payload["full"]) ?? false
            let turn = intValue(payload["turn"])
            let rawSteps = payload["steps"] as? [JSONObject] ?? []
            applyLiveStepsFrame(full: full, turn: turn, rawSteps: rawSteps)

        case "tool/result":
            applyLiveToolResult(data)

        default:
            // heartbeat / 工具调用/结果 / 审批/提问/投影/队列/工作流/未知事件：M2a 安全忽略。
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
        guard let ended = lastEndedLiveTurn else { return false }
        guard let turn = resolvedLiveTurn(incoming) else { return true }
        return turn <= ended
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
        if let turn, let ended = lastEndedLiveTurn, turn <= ended { return }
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
        let completed = kind == "completed"
        for index in group.steps.indices {
            if ConversationActivitySupport.normalizedState(group.steps[index].state) == "running" {
                group.steps[index].state = completed ? "ok" : "stopped"
            }
        }
        group.lifecycleState = completed ? "completed"
            : (ConversationActivitySupport.isFailureState(kind) ? kind : "error")
        group.stayOpen = !completed
        group.stepsTruncated = false
        group.stepsLoadingMore = false
        group.stepsLoadError = nil
        rawLiveActivityGroup = group
        bumpActivityRevision()
    }

    /// live 轮结束后稍等落盘再拉一次权威历史，让过程组随后续历史行持久展示；
    /// 当前 live 组仍保留，期间由同一 ActivityBlock 显示，不切换、不抖动。
    private func schedulePostTurnHistoryRefresh() {
        postTurnRefreshTask?.cancel()
        postTurnRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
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
        if let eventTurn, let ended = lastEndedLiveTurn, eventTurn <= ended {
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
        }
        if let retry = pendingRetry, confirmed.contains(retry.clientMessageId) {
            pendingRetry = nil
        }
    }

    // MARK: - 其余只读安全默认（不支持的命令）

    func executeSlashCommand(_ line: String, images: [Data]) async -> SlashCommandResult {
        SlashCommandResult(kind: .error, text: "远程会话当前仅支持文本消息，暂不支持执行斜杠命令。")
    }

    func respondApproval(allow: Bool) {
        // M2a：不接收/回应远程审批。
    }

    func setPermission(_ value: String) async {
        // 只读能力默认：不改远程权限。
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

    func selectModel(_ choice: ModelChoice, effort: String?) async {
        // 远程不修改模型。
    }

    func setTeamEnabled(_ enabled: Bool) async {
        // 远程不修改团队开关。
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
    /// 会话菜单里的「切换到手机」入口：只切到本机 Tab，保留两边 NavigationStack 原路径。
    private let onSwitchToLocal: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activeHeaderMenu: RemoteHeaderMenu?
    @State private var showTurnNavigation = false
    @State private var pendingJumpMessageID: UUID?
    @State private var turnJumpTask: Task<Void, Never>?
    @State private var turnJumpError: String?

    private enum RemoteHeaderMenu: Equatable {
        case session
        case more
    }

    init(profile: ConnectionProfile,
         session: RemoteSessionRow,
         drafts: RemoteChatDraftStore,
         onSwitchToLocal: (() -> Void)? = nil) {
        _store = StateObject(wrappedValue: RemoteConversationStore(profile: profile, session: session, drafts: drafts))
        _turnLoader = StateObject(wrappedValue: RemoteTurnOutlineLoader(profile: profile, sessionID: session.id))
        self.onSwitchToLocal = onSwitchToLocal
    }

    var body: some View {
        ZStack(alignment: .top) {
            ChatView(store: store, jumpMessageID: $pendingJumpMessageID)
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
                       alignment: activeHeaderMenu == .session ? .center : .trailing)
                .padding(.horizontal, activeHeaderMenu == .more ? 10 : 12)
                .padding(.top, 6)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                .zIndex(11)
            }
        }
        .navigationTitle(store.currentTitle)
        .navigationBarTitleDisplayMode(.inline)
        .hmEnableInteractivePop()
        // 远程聊天页隐藏底部 Tab；返回远程列表/侧栏时系统自动恢复。
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                sessionCapsule
            }
            ToolbarItem(placement: .topBarTrailing) {
                moreActionsButton
            }
        }
        .sheet(isPresented: $showTurnNavigation) {
            TurnNavigationSheet(source: .remote(turnLoader)) { entry, nextSeq in
                beginRemoteTurnJump(entry, nextSeq: nextSeq)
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
        }
        .onDisappear {
            activeHeaderMenu = nil
            turnJumpTask?.cancel()
            turnJumpTask = nil
            pendingJumpMessageID = nil
            turnJumpError = nil
            turnLoader.cancel()
            store.stopStreaming()
            store.cancel()
        }
    }

    /// 会话胶囊：菜单仅放「切换到手机」；无切换回调时不伪装成可点菜单。
    @ViewBuilder
    private var sessionCapsule: some View {
        if let onSwitchToLocal {
            Button {
                HMHaptics.tap()
                toggleRemoteMenu(.session)
            } label: {
                capsuleLabel(showsChevron: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(store.currentTitle)，\(remoteStatusText)，会话菜单")
            .accessibilityHint("轻点打开远程会话菜单")
            .accessibilityAddTraits(.isButton)
            .frame(maxWidth: 300)
        } else {
            capsuleLabel(showsChevron: false)
                .frame(maxWidth: 300)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(store.currentTitle)，\(remoteStatusText)")
        }
    }

    /// 第二行状态：生成中只显示「正在生成」；空闲时为「模式 · 模型」，缺失项自然省略。
    private var remoteStatusText: String {
        if store.isSending { return "正在生成" }
        let preset = store.headerPresetDisplayName
        let model = store.latestModelDisplayName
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
        case .session:
            HMChatMenuCard(width: 236) {
                if let onSwitchToLocal {
                    HMChatMenuRow(icon: "iphone",
                                  title: "切换到手机",
                                  hint: "只切换底部标签，保留两边页面的当前位置") {
                        HMHaptics.tap()
                        closeRemoteMenu()
                        onSwitchToLocal()
                    }
                }
            }
        case .more:
            HMChatMenuCard(width: 220) {
                HMChatMenuRow(icon: "list.bullet",
                              title: "轮次导航",
                              hint: "搜索并跳转到指定轮次") {
                    HMHaptics.tap()
                    closeRemoteMenu()
                    showTurnNavigation = true
                }
                HMDivider(leadingInset: 14)
                HMChatMenuRow(icon: "arrow.clockwise",
                              title: "刷新到最新",
                              hint: "重新拉取远程会话的最新内容，保留已加载的更早历史") {
                    HMHaptics.tap()
                    closeRemoteMenu()
                    Task { await store.refreshRemote() }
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
