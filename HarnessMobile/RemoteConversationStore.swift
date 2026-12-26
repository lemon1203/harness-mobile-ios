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
    }

    func refreshRemote() async {
        // 同一时间只允许一个历史请求：翻页在途时不并发刷新（避免 beginOperation 取消在途翻页）。
        guard !olderLoadInFlight else { return }
        dismissedErrorMessage = nil
        await history.refresh()
        guard !Task.isCancelled else { return }
        streamCursor = max(streamCursor, history.lastSeq)
        reconcileOptimisticWithHistory()
        if !isReady { isReady = true }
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
        stopStreaming()
        history.cancel()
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
                                      sourceSeq: nil))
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
                                  sourceSeq: item.seq)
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
        let row = RemoteHistoryUIMapper.row(for: item, showMetadata: showMetadata)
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
    var showsLiveActivityBlock: Bool { false }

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
    var sessionStats: SessionStatsSummary { SessionStatsSummary() }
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
            isSending = true
            lastTurnFailed = false
            turnStartedAt = eventTime ?? Date()
            turnEndedAt = nil
            activityItems = []
            streamingDraftText = ""
            let turn = intValue(data["turn"])
            if streamingDraftMessageID == nil
                || (streamingDraftTurn != nil && turn != nil && streamingDraftTurn != turn)
                || hasFinalAssistantForCurrentTurn {
                streamingDraftMessageID = UUID()
            }
            streamingDraftTurn = turn ?? streamingDraftTurn
            hasFinalAssistantForCurrentTurn = false
            transientErrorText = nil
            streamNoticeText = nil

        case "assistant/chunk":
            guard let chunk = data["chunk"] as? JSONObject,
                  (chunk["type"] as? String) == "text-delta",
                  let text = chunk["text"] as? String, !text.isEmpty else { break }
            let turn = intValue(data["turn"])
            if !isSending {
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
                var message = ChatMessage(role: .assistant, text: text, id: id, sourceSeq: seq)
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
                let live = ChatMessage(role: .user, text: finalText, id: id, sourceSeq: seq)
                upsertLiveMessage(live, seq: seq)
            } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let rawID = stringValue(messageObject["id"]) ?? stringValue(data["id"])
                let id = finalMessageID(seq: seq, rawID: rawID, preferDraft: false)
                let live = ChatMessage(role: .user, text: text, id: id, sourceSeq: seq)
                upsertLiveMessage(live, seq: seq)
            }

        case "turn/end":
            let reason = data["reason"] as? JSONObject
            let kind = stringValue(reason?["kind"]) ?? "completed"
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
                let leftover = ChatMessage(role: .assistant, text: streamingDraftText, id: draftID, sourceSeq: nil)
                upsertLiveMessage(leftover, seq: nil)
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

        default:
            // heartbeat / 工具调用/结果 / 审批/提问/投影/队列/工作流/未知事件：M2a 安全忽略。
            break
        }
        return .applied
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
    /// 顶部「本机」快捷入口：只切到本机 Tab，保留两边 NavigationStack 原路径。
    private let onSwitchToLocal: (() -> Void)?

    init(profile: ConnectionProfile,
         session: RemoteSessionRow,
         drafts: RemoteChatDraftStore,
         onSwitchToLocal: (() -> Void)? = nil) {
        _store = StateObject(wrappedValue: RemoteConversationStore(profile: profile, session: session, drafts: drafts))
        self.onSwitchToLocal = onSwitchToLocal
    }

    var body: some View {
        ChatView(store: store)
            .navigationTitle(store.currentTitle)
            .navigationBarTitleDisplayMode(.inline)
            .hmEnableInteractivePop()
            // 远程聊天页隐藏底部 Tab；返回远程列表/侧栏时系统自动恢复。
            .toolbar(.hidden, for: .tabBar)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let onSwitchToLocal {
                        Button {
                            HMHaptics.tap()
                            onSwitchToLocal()
                        } label: {
                            Text("本机")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .accessibilityLabel("切换到本机聊天")
                        .accessibilityHint("只切换底部标签，保留两边页面的当前位置")
                    }
                    // 顶部下拉专用于「加载更早一页」；最新增量刷新用这里的明确入口（不叠加 .refreshable）。
                    Button {
                        HMHaptics.tap()
                        Task { await store.refreshRemote() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("刷新远程会话，拉取最新内容")
                }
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
                store.stopStreaming()
                store.cancel()
            }
    }
}
