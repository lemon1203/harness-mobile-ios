import Combine
import Foundation
import SwiftUI

/// 远程只读会话的统一 store：把 `RemoteHistoryStore` 的状态适配成 `ConversationStoreProtocol`，
/// 让远程会话复用同一个泛型 `ChatView`。本类只读；所有写命令均为安全 no-op / 抛出只读错误，
/// 不访问本机 DSH，也不发送任何远程写请求。
@MainActor
final class RemoteConversationStore: ObservableObject, ConversationStoreProtocol {

    private struct RemoteDraft {
        var text: String = ""
        var images: [PendingImageAttachment] = []
        var files: [PendingFileAttachment] = []

        var isEmpty: Bool {
            text.isEmpty && images.isEmpty && files.isEmpty
        }
    }

    private let history: RemoteHistoryStore
    private var cancellables = Set<AnyCancellable>()

    /// 首屏 load 完成（无论成功或失败）后置 true；用于区分「正在加载」与「已加载但为空/出错」。
    @Published private(set) var isReady = false

    private var fallbackMessageIDs: [String: UUID] = [:]
    /// 只隐藏被用户点 × 关闭的那条瞬时错误；下一次 load/refresh 会重新允许显示新错误。
    private var dismissedErrorMessage: String?
    private var drafts: [String: RemoteDraft] = [:]
    private var draftFocusKey: String?

    init(profile: ConnectionProfile, session: RemoteSessionRow) {
        let history = RemoteHistoryStore(profile: profile, session: session)
        self.history = history
        history.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
    }

    var sessionID: String { history.sessionID }

    // MARK: - 生命周期转发（由 RemoteChatView 调用）

    func load() async {
        dismissedErrorMessage = nil
        await history.load()
        guard !Task.isCancelled else { return }
        if !isReady { isReady = true }
    }

    func refreshRemote() async {
        dismissedErrorMessage = nil
        await history.refresh()
        guard !Task.isCancelled else { return }
        if !isReady { isReady = true }
    }

    func startPolling() { history.startPolling() }
    func stopPolling() { history.stopPolling() }
    func cancel() { history.cancel() }

    // MARK: - 会话状态

    var capabilities: AgentCapabilities { .aiHubReadOnly }

    var currentSessionID: String? { history.sessionID }
    var currentTitle: String { history.title }

    var isSending: Bool { false }

    var errorText: String? {
        guard let message = history.errorMessage else { return nil }
        return message == dismissedErrorMessage ? nil : message
    }

    var messages: [ChatMessage] {
        history.items.compactMap { mapMessage($0) }
    }

    // MARK: - 远程结构映射

    private func stableMessageID(for rawID: String) -> UUID {
        if let uuid = UUID(uuidString: rawID) { return uuid }
        if let existing = fallbackMessageIDs[rawID] { return existing }
        let generated = UUID()
        fallbackMessageIDs[rawID] = generated
        return generated
    }

    private func normalizedDate(_ raw: Double?) -> Date? {
        guard let raw, raw.isFinite, raw > 0 else { return nil }
        // 与现有 RemoteSessionRowView 的时间戳口径一致：大于 1e11 视为毫秒，否则视为秒。
        let seconds = raw > 100_000_000_000 ? raw / 1000 : raw
        guard seconds.isFinite, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    private func totalTokens(_ usage: RemoteTokenUsage?) -> Int {
        guard let usage else { return 0 }
        return usage.uncachedInputTokens + usage.outputTokens + usage.cacheReadTokens + usage.cacheWriteTokens
    }

    /// 只映射普通用户/助手正文消息；结构化行、工具行、无正文的元数据行本轮跳过（留待 M2a 统一活动组）。
    private func mapMessage(_ item: RemoteHistoryItem) -> ChatMessage? {
        guard let rawRole = item.role else { return nil }
        let role: ChatMessage.Role
        switch rawRole {
        case "user": role = .user
        case "assistant": role = .assistant
        default: return nil
        }
        let text = item.text
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        var message = ChatMessage(role: role,
                                  text: text,
                                  id: stableMessageID(for: item.id),
                                  sourceSeq: item.seq)
        if let time = normalizedDate(item.time) {
            message.footer = TurnUsageFooter(totalTokens: totalTokens(item.usage), time: time)
        }
        if !item.fileChanges.isEmpty {
            message.changedFiles = item.fileChanges.map { change in
                TurnChangedFile(path: change.path, added: change.added, removed: change.removed)
            }
        }
        return message
    }

    // MARK: - 轮次 / 审批 / 活动过程（远程只读首版无可交互状态）

    var pendingApproval: ApprovalInfo? { nil }
    var isRespondingApproval: Bool { false }
    var lastTurnFailed: Bool { false }
    var turnStartedAt: Date? { nil }
    var turnEndedAt: Date? { nil }
    var activityItems: [ActivityItem] { [] }

    // MARK: - 历史分页状态与命令

    var hasMoreHistory: Bool { history.hasMore }
    var isLoadingOlderHistory: Bool { history.isLoadingOlder }
    var olderHistoryError: String? { history.olderErrorMessage }
    var pendingBusySends: [PendingBusySend] { [] }
    var busySendInFlight: Bool { false }
    var busyEnterMode: BusyEnterMode { .queue }

    func loadOlderHistory() async -> Bool {
        let initialMessages = messages
        let initialCount = initialMessages.count
        let initialOldestID = initialMessages.first?.id
        var previousRawCount = history.items.count
        // 历史页里既有正文行也有大量工具/结构化行；当前统一只读视图只展示正文。
        // 一页 50 条可能全部是本视图跳过的行，若只拉一页就停，外层的“首条可见消息 id”
        // 不变、ChatLoadOlderTrigger 不会再次触发，会卡在“正在加载更早的消息…”。
        // 这里在用户请求更早历史时连续向后翻，直到出现新的可见正文或历史真正取完/出错。
        while history.hasMore && !Task.isCancelled {
            await history.loadOlder()
            if Task.isCancelled || history.olderErrorMessage != nil { break }
            let current = messages
            if current.count > initialCount || current.first?.id != initialOldestID { return true }
            if !history.hasMore { break }
            let currentRawCount = history.items.count
            // 页没有带来任何原始行增量（防御）：停止，避免同游标忙循环。
            if currentRawCount <= previousRawCount { break }
            previousRawCount = currentRawCount
        }
        let current = messages
        return current.count > initialCount || current.first?.id != initialOldestID
    }

    // MARK: - 权限 / 模型 / 预设 / 团队（全部只读默认，不暴露本机入口）

    var permissionOptions: [PermissionOption] { [] }
    var currentPermission: String { "readonly" }
    var currentPermissionDisplayName: String { "只读" }
    var models: [ModelChoice] { [] }
    var selectedModel: ModelChoice? { nil }
    var selectedEffort: String? { nil }
    var agentPresets: [AgentPresetOption] { [] }
    var agentPresetError: String? { nil }
    var selectedPreset: String { "chat" }
    var slashCommands: [SlashCommandOption] { [] }
    var teamEnabled: Bool { false }

    // MARK: - 会话列表 / 统计 / 目标待办（远程由电脑端管理）

    var sessions: [SessionRow] { [] }
    var workspaces: [WorkspaceRow] { [] }
    var workspaceForNewSession: String? { nil }
    var sessionStats: SessionStatsSummary { SessionStatsSummary() }
    var goal: SessionGoal? { nil }
    var todos: [SessionTodoItem] { [] }

    // MARK: - 内存草稿（只读视图不会展示输入框；保持方法可用、绝不写远程）

    var currentDraftKey: String { "remote-\(history.sessionID)" }

    func draftText(for key: String) -> String { drafts[key]?.text ?? "" }
    func draftImages(for key: String) -> [PendingImageAttachment] { drafts[key]?.images ?? [] }
    func draftFiles(for key: String) -> [PendingFileAttachment] { drafts[key]?.files ?? [] }

    func setDraftText(_ text: String, for key: String?) {
        let target = key ?? currentDraftKey
        var draft = drafts[target] ?? RemoteDraft()
        draft.text = text
        storeDraft(draft, for: target)
    }

    func appendDraftImages(_ images: [PendingImageAttachment], for key: String?) {
        guard !images.isEmpty else { return }
        let target = key ?? currentDraftKey
        var draft = drafts[target] ?? RemoteDraft()
        draft.images.append(contentsOf: images)
        storeDraft(draft, for: target)
    }

    func removeDraftImage(id: UUID, for key: String?) {
        let target = key ?? currentDraftKey
        guard var draft = drafts[target] else { return }
        draft.images.removeAll { $0.id == id }
        storeDraft(draft, for: target)
    }

    func appendDraftFiles(_ files: [PendingFileAttachment], for key: String?) {
        guard !files.isEmpty else { return }
        let target = key ?? currentDraftKey
        var draft = drafts[target] ?? RemoteDraft()
        draft.files.append(contentsOf: files)
        storeDraft(draft, for: target)
    }

    func removeDraftFile(id: UUID, for key: String?) {
        let target = key ?? currentDraftKey
        guard var draft = drafts[target] else { return }
        draft.files.removeAll { $0.id == id }
        storeDraft(draft, for: target)
    }

    func clearDraft(for key: String?) {
        let target = key ?? currentDraftKey
        let removed = drafts.removeValue(forKey: target) != nil
        if draftFocusKey == target { draftFocusKey = nil }
        if removed { objectWillChange.send() }
    }

    func noteDraftFocus(for key: String) {
        draftFocusKey = key
    }

    func consumeDraftFocus(for key: String) -> Bool {
        guard draftFocusKey == key else { return false }
        draftFocusKey = nil
        return true
    }

    private func storeDraft(_ draft: RemoteDraft, for key: String) {
        if draft.isEmpty {
            drafts.removeValue(forKey: key)
        } else {
            drafts[key] = draft
        }
        objectWillChange.send()
    }

    // MARK: - 只读安全默认（不支持任何写入/审批/本机 DSH 命令）

    func dismissError() {
        dismissedErrorMessage = history.errorMessage
        objectWillChange.send()
    }

    func send(_ rawText: String, images: [Data], busyMode: BusyEnterMode?) {
        // 只读：不发送、不排队、不改写本地草稿。
    }

    func cancelCurrentTurn() {
        // 只读：远程生成由电脑端控制，这里不调用停止接口。
    }

    func executeSlashCommand(_ line: String, images: [Data]) async -> SlashCommandResult {
        SlashCommandResult(kind: .error, text: "远程只读会话暂不支持执行斜杠命令。")
    }

    func respondApproval(allow: Bool) {
        // 只读：当前不接收/回应远程审批。
    }

    func setPermission(_ value: String) async {
        // 只读：不修改远程权限。
    }

    func refreshAgentPresets() async {
        // 远程只读首版不加载本机模式目录。
    }

    func refreshSlashCommands() async {
        // 远程只读首版不加载本机命令目录。
    }

    func switchPreset(_ preset: String) async {
        // 只读：不切换远程模式。
    }

    func selectModel(_ choice: ModelChoice, effort: String?) async {
        // 只读：不修改远程模型。
    }

    func setTeamEnabled(_ enabled: Bool) async {
        // 只读：不修改远程团队开关。
    }

    func startNewSession(in workspace: WorkspaceRow?) async {
        // 只读：不新建远程会话。
    }

    func createWorkspace(title: String) async throws -> WorkspaceRow {
        throw AIHubDirectError.invalidRequest("远程只读会话暂不支持新建工作区。")
    }

    func pauseGoal() async throws {
        throw AIHubDirectError.invalidRequest("远程只读会话暂不支持暂停目标。")
    }

    func resumeGoal() async throws {
        throw AIHubDirectError.invalidRequest("远程只读会话暂不支持恢复目标。")
    }

    func editGoal(objective: String) async throws {
        throw AIHubDirectError.invalidRequest("远程只读会话暂不支持编辑目标。")
    }

    func clearGoal() async throws {
        throw AIHubDirectError.invalidRequest("远程只读会话暂不支持清除目标。")
    }
}

/// 远程会话统一聊天页包装：复用同一个泛型 `ChatView`，仅负责导航壳、首屏 load + 轮询生命周期。
struct RemoteChatView: View {
    @StateObject private var store: RemoteConversationStore

    init(profile: ConnectionProfile, session: RemoteSessionRow) {
        _store = StateObject(wrappedValue: RemoteConversationStore(profile: profile, session: session))
    }

    var body: some View {
        ChatView(store: store)
            .navigationTitle(store.currentTitle)
            .navigationBarTitleDisplayMode(.inline)
            .hmEnableInteractivePop()
            .refreshable { await store.refreshRemote() }
            .task(id: store.sessionID) {
                await store.load()
                guard !Task.isCancelled else { return }
                store.startPolling()
            }
            .onDisappear {
                store.stopPolling()
                store.cancel()
            }
    }
}
