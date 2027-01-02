import Combine
import Foundation
import SwiftUI

/// 远程「新建会话」轻量草稿 store（不铸空白会话）。
/// 复用 `ChatView` 的共享欢迎页 + 共享 composer；首次发送时才调用 `session/new(workspaceId, agentPreset)`
/// 并立即发送首条消息，成功后交给 `ContentView` 进入真实 `RemoteChatView`。
@MainActor
final class RemoteDraftConversationStore: ObservableObject, ConversationStoreProtocol {

    let profile: ConnectionProfile
    let state: RemoteConnectionState
    let drafts: RemoteChatDraftStore
    let currentDraftKey: String
    var onCreated: ((RemoteSessionRow) -> Void)?
    var onOpenAddWorkspace: (() -> Void)?

    @Published internal(set) var isReady = false
    @Published internal(set) var isSending = false
    @Published internal(set) var errorText: String?
    @Published internal(set) var selectedWorkspaceID: String?
    @Published internal(set) var remoteAgentPresets: [AgentPresetOption] = []
    @Published internal(set) var remoteSelectedPreset: String = ""
    @Published internal(set) var remoteAgentPresetError: String?
    @Published internal(set) var isLoadingPresets = false
    /// 首次 `session/new` 已返回的会话 id：后续重试（图片/文件上传或首条发送失败）只重发，不再建第二个会话。
    @Published private(set) var createdSessionID: String?

    /// 同一草稿 key 的首次创建状态（仅内存）：视图销毁重建后仍复用固定 requestId / 已创建会话，避免重复建会话。
    /// TTL 与插件 `idempotency.js` 的 `WRITE_IDEMPOTENCY_TTL_MS`（5 分钟）对齐：超过后宿主已遗忘该 requestId，复用也无意义。
    private struct PendingCreation: Equatable {
        var requestID: String
        var workspaceID: String
        var preset: String?
        var sessionID: String?
        var updatedAt: Date
    }
    private static var pendingCreations: [String: PendingCreation] = [:]
    private static let pendingCreationTTL: TimeInterval = 300

    /// 首次发送内容对应的固定 clientMessageId（同内容重试复用，幂等）。
    private struct PendingFirstSend: Equatable {
        var clientMessageID: String
        var text: String
        var imageIDs: [UUID]
        var fileIDs: [UUID]
    }

    private var client: AIHubDirectClient?
    private var loadTask: Task<Void, Never>?
    private var sendTask: Task<Void, Never>?
    private var draftChanges: AnyCancellable?
    private var activeSendToken = UUID()
    private var sessionCreateRequestID: String?
    private var lockedWorkspaceID: String?
    private var lockedPreset: String?
    private var pendingFirstSend: PendingFirstSend?

    init(profile: ConnectionProfile,
         state: RemoteConnectionState,
         drafts: RemoteChatDraftStore,
         initialWorkspaceID: String?) {
        self.profile = profile
        self.state = state
        self.drafts = drafts
        let workspaceScope = initialWorkspaceID ?? "auto"
        let key = RemoteChatDraftStore.key(profileID: profile.id, sessionID: "__new__|\(workspaceScope)")
        self.currentDraftKey = key
        var restored: PendingCreation?
        if let pending = Self.pendingCreations[key],
           Date().timeIntervalSince(pending.updatedAt) < Self.pendingCreationTTL {
            restored = pending
            self.sessionCreateRequestID = pending.requestID
            self.lockedWorkspaceID = pending.workspaceID
            self.lockedPreset = pending.preset
            self.createdSessionID = pending.sessionID
        } else {
            Self.pendingCreations.removeValue(forKey: key)
        }
        // 预选：已创建的会话锁定其工作区；否则用入口指定的真实工作区（列表未到时先保留，异步到达后同步）；再否则取第一项。
        if let restoredWorkspace = restored?.workspaceID, !restoredWorkspace.isEmpty {
            self.selectedWorkspaceID = restoredWorkspace
        } else if let initialWorkspaceID, !initialWorkspaceID.isEmpty {
            self.selectedWorkspaceID = initialWorkspaceID
        } else {
            self.selectedWorkspaceID = state.workspaceItems.first?.id
        }
        draftChanges = drafts.settled.filter { $0 == key }.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    func loadIfNeeded() {
        guard !isReady, loadTask == nil else { return }
        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.refreshAgentPresets()
            self.loadTask = nil
            if Task.isCancelled {
                // 页面离场导致首次读取被取消：保持未就绪，下次进入重新读取，避免把“空目录”误报成宿主无预设。
                self.isReady = false
                return
            }
            self.isReady = true
        }
    }

    func makeClient() throws -> AIHubDirectClient {
        if let client { return client }
        guard let baseURL = profile.resolvedBaseURL else { throw AIHubDirectError.invalidBaseURL }
        guard let credentials = AIHubPairedCredentials.load(profileID: profile.id.uuidString) else {
            throw AIHubDirectError.invalidCredentials
        }
        let created = AIHubDirectClient(baseURL: baseURL, credentials: credentials)
        client = created
        return created
    }

    // MARK: - 能力 / 诚实禁用原因

    /// 仅按真实权限位判定 composer 是否可写：离线/重连/正在读取预设等瞬时状态不卸载输入框，避免焦点与输入丢失。
    private var hasSendPermissions: Bool {
        guard !state.needsRepair, state.status != .unpaired else { return false }
        guard let granted = state.grantedPermissions else { return false }
        return granted.contains("dispatch") && granted.contains("input")
    }

    /// 首次发送门控：`session/new` 需 dispatch，`session/send` 需 input；仅当本次发送会走 `/upload/*`（任意文件、超过内联上限的大图）时才需 transfer，
    /// 纯内联小图随 `session/send` 的 data 直传，只需 input（与插件 0.5.233 口径一致）。
    /// 所有原因均来自真实状态/权限位，不放假可用态。
    private func firstSendDisabledReason(needsUpload: Bool) -> String? {
        if state.needsRepair || state.status == .unpaired { return "凭据已失效，请重新配对" }
        if state.isLoading || state.status == .connecting { return "正在连接远程电脑，请稍候…" }
        if state.status == .offline { return "远程电脑当前离线，无法新建会话" }
        if state.status == .disconnected { return "尚未连接远程电脑，请稍候…" }
        guard let granted = state.grantedPermissions else {
            return "当前配对未提供权限信息，无法新建会话"
        }
        if !granted.contains("dispatch") {
            return "当前电脑未授予新建会话权限（dispatch），无法新建"
        }
        if !granted.contains("input") {
            return "当前电脑未授予输入权限（input），无法发送消息"
        }
        if needsUpload, !granted.contains("transfer") {
            return "当前电脑未授予文件传输权限（transfer），无法上传文件或超过内联上限的大图"
        }
        // 已发起创建（requestId 已固定/会话已返回）：重试只需网络与权限，不再受预设/工作区目录刷新影响。
        if welcomeSelectionLocked { return nil }
        if !isReady || isLoadingPresets { return "正在读取电脑端预设…" }
        if let error = remoteAgentPresetError, !error.isEmpty { return error }
        if remoteAgentPresets.isEmpty { return "当前电脑未返回可用预设，无法新建会话" }
        if workspaces.isEmpty { return "电脑端暂无工作区，请先添加工作区" }
        guard let selected = selectedWorkspaceID,
              workspaces.contains(where: { $0.id == selected }) else {
            return "请选择工作区"
        }
        if remoteSelectedPreset.isEmpty { return "请选择 Agent 模式" }
        return nil
    }

    /// 与 `RemoteConversationStore.prepareDraftOutboundImages` / `prepareDraftOutboundFiles` 同一口径：
    /// 任意文件附件都走收件箱上传；图片总字节（内联上限取同一常量）超过上限时逐张走 `/upload/*`；两者都需 transfer。
    /// 纯内联小图不走上传，不需要 transfer。
    static func firstSendRequiresTransfer(images: [Data], files: [PendingFileAttachment]) -> Bool {
        if !files.isEmpty { return true }
        let totalBytes = images.reduce(0) { $0 + $1.count }
        return totalBytes > RemoteConversationStore.inlineImageByteLimit
    }

    /// 欢迎页/只读栏共用：不带附件时的首个禁用原因（附件相关的 transfer 校验在真实发送时按草稿附件判定）。
    var welcomeDisabledReason: String? { firstSendDisabledReason(needsUpload: false) }

    var welcomeControlsDisabled: Bool { isSending || welcomeDisabledReason != nil }

    /// 首次创建已发起（requestId 已固定）或已返回会话 id：锁定工作区/预设选择，防止与已创建会话不匹配。
    var welcomeSelectionLocked: Bool { sessionCreateRequestID != nil || createdSessionID != nil }

    /// 草稿尚未落地 sessionID 时 composer 仍可发送（首次发送才创建会话）。
    var canSendWithoutSessionID: Bool { true }

    /// 草稿页无真实权限切换入口，隐藏权限胶囊，不放假按钮。
    var hidesPermissionChip: Bool { true }

    var capabilities: AgentCapabilities {
        guard hasSendPermissions else { return .aiHubReadOnly }
        return AgentCapabilities(canSend: true,
                                 canStop: true,
                                 supportsComposerAttachments: true,
                                 supportsFileAttachments: true)
    }

    var currentPermission: String { "readonly" }
    var currentPermissionDisplayName: String { capabilities.canSend ? "可输入" : "只读" }

    // MARK: - 只读协议成员

    var currentSessionID: String? { nil }
    var currentTitle: String { "新会话" }
    var messages: [ChatMessage] { [] }
    var pendingApproval: ApprovalInfo? { nil }
    var isRespondingApproval: Bool { false }
    var lastTurnFailed: Bool { false }
    var turnStartedAt: Date? { nil }
    var turnEndedAt: Date? { nil }
    var activityItems: [ActivityItem] { [] }
    var hasMoreHistory: Bool { false }
    var isLoadingOlderHistory: Bool { false }
    var olderHistoryError: String? { nil }
    var pendingBusySends: [PendingBusySend] { [] }
    var busySendInFlight: Bool { false }
    var busyEnterMode: BusyEnterMode { .queue }
    var permissionOptions: [PermissionOption] { [] }
    var models: [ModelChoice] { [] }
    var selectedModel: ModelChoice? { nil }
    var selectedEffort: String? { nil }
    var agentPresets: [AgentPresetOption] { remoteAgentPresets }
    var agentPresetError: String? { remoteAgentPresetError }
    var selectedPreset: String { remoteSelectedPreset }
    var slashCommands: [SlashCommandOption] { [] }
    var teamEnabled: Bool { false }
    var sessions: [SessionRow] { [] }
    var workspaces: [WorkspaceRow] {
        state.workspaceItems.map {
            WorkspaceRow(id: $0.id, title: $0.title, path: $0.path, sessionIds: $0.sessionIds)
        }
    }
    var workspaceForNewSession: String? { selectedWorkspaceID }
    var sessionStats: SessionStatsSummary { SessionStatsSummary() }
    var goal: SessionGoal? { nil }
    var todos: [SessionTodoItem] { [] }
    var showsNewSessionWelcome: Bool { true }
    var hidesModelChip: Bool { true }
    var usesExplicitOlderHistoryLoading: Bool { true }
    var showsLiveActivityBlock: Bool { false }
    var activityDisplayBackend: ActivityDisplayBackend { .remote }
    var liveActivityGroup: ConversationActivityGroup? { nil }
    var officialLiveTurnFlow: OfficialTurnFlow? { nil }

    func officialTurnFlow(forTurn turn: Int) -> OfficialTurnFlow? { nil }
    func conversationRow(for message: ChatMessage) -> ConversationRow? { nil }
    func activityGroup(for message: ChatMessage) -> ConversationActivityGroup? { nil }
    func loadMoreActivitySteps(for group: ConversationActivityGroup) async {}
    func loadActivityStepDetail(_ step: ConversationActivityStep, turn: Int?) async {}
    func fetchRemoteArtifactInfo(path: String) async throws -> AIHubRemoteArtifactInfo {
        throw ArtifactRemoteFileError.serviceUnavailable
    }
    func downloadRemoteArtifact(path: String) async throws -> URL {
        throw ArtifactRemoteFileError.serviceUnavailable
    }

    // MARK: - 草稿命令（委托 App 根级 RemoteChatDraftStore）

    func draftText(for key: String) -> String { drafts.text(for: key) }
    func draftInputGeneration(for key: String) -> UInt64 { drafts.inputGeneration(for: key) }
    func draftImages(for key: String) -> [PendingImageAttachment] { drafts.images(for: key) }
    func draftFiles(for key: String) -> [PendingFileAttachment] { drafts.files(for: key) }

    func setDraftText(_ text: String, for key: String?) {
        drafts.setText(text, for: key ?? currentDraftKey)
    }

    func editDraftText(_ text: String, for key: String) {
        objectWillChange.send()
        drafts.setText(text, for: key, userEdit: true)
    }

    func appendDraftImages(_ images: [PendingImageAttachment], for key: String?) {
        guard !images.isEmpty else { return }
        objectWillChange.send()
        drafts.appendImages(images, for: key ?? currentDraftKey)
    }

    func removeDraftImage(id: UUID, for key: String?) {
        objectWillChange.send()
        drafts.removeImage(id: id, for: key ?? currentDraftKey)
    }

    func appendDraftFiles(_ files: [PendingFileAttachment], for key: String?) {
        guard !files.isEmpty else { return }
        objectWillChange.send()
        drafts.appendFiles(files, for: key ?? currentDraftKey)
    }

    func removeDraftFile(id: UUID, for key: String?) {
        let resolvedKey = key ?? currentDraftKey
        objectWillChange.send()
        let removed = drafts.files(for: resolvedKey).first { $0.id == id }
        drafts.removeFile(id: id, for: resolvedKey)
        if let url = removed?.localFileURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func clearDraft(for key: String?) {
        drafts.clear(for: key ?? currentDraftKey)
    }

    func noteDraftFocus(for key: String) { drafts.noteFocus(for: key) }
    func consumeDraftFocus(for key: String) -> Bool { drafts.consumeFocus(for: key) }

    // MARK: - 预设 / 工作区选择（只改草稿，不建会话）

    func refreshAgentPresets() async {
        if remoteAgentPresets.isEmpty { isLoadingPresets = true }
        defer { isLoadingPresets = false }
        remoteAgentPresetError = nil
        do {
            let client = try makeClient()
            let reply = try await client.agentPresets()
            guard (reply["ok"] as? Bool) != false else { throw AIHubDirectError.invalidResponse }
            let raw = reply["presets"] as? [JSONObject] ?? []
            let parsed: [AgentPresetOption] = raw.compactMap { item in
                guard let id = (item["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !id.isEmpty else { return nil }
                let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let description = (item["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return AgentPresetOption(id: id,
                                         name: name ?? "",
                                         description: description?.isEmpty == true ? nil : description,
                                         isDefault: (item["isDefault"] as? Bool) ?? false,
                                         broken: RemoteConversationStore.parsePresetBroken(item["broken"]))
            }
            remoteAgentPresets = parsed
            if let lockedPreset {
                // 已发起创建：保持锁定的 preset，不被重新拉取改写。
                remoteSelectedPreset = lockedPreset
            } else if remoteSelectedPreset.isEmpty
                        || !parsed.contains(where: { $0.id == remoteSelectedPreset && $0.broken == nil }) {
                remoteSelectedPreset = parsed.first(where: { $0.isDefault && $0.broken == nil })?.id
                    ?? parsed.first(where: { $0.broken == nil })?.id ?? ""
            }
            // 空目录与拉取失败保持一致的可见错误；成功且非空则清掉旧错误。
            remoteAgentPresetError = parsed.isEmpty ? "当前电脑未返回可用预设（旧宿主或预设目录为空）" : nil
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            remoteAgentPresets = []
            remoteSelectedPreset = ""
            remoteAgentPresetError = "读取远程 Agent 预设失败：\(error.localizedDescription)"
        }
    }

    func switchPreset(_ preset: String) async {
        guard remoteAgentPresets.contains(where: { $0.id == preset && $0.broken == nil }) else { return }
        guard !welcomeSelectionLocked else {
            errorText = "远程会话已开始创建，模式已锁定；请发送首条消息或返回后重新新建。"
            return
        }
        remoteSelectedPreset = preset
        errorText = nil
    }

    @discardableResult
    func startNewSession(in workspace: WorkspaceRow?) async -> Bool {
        guard let workspace else { return false }
        guard workspaces.contains(where: { $0.id == workspace.id }) else { return false }
        guard !welcomeSelectionLocked else {
            errorText = "远程会话已开始创建，工作区已锁定；请发送首条消息或返回后重新新建。"
            return false
        }
        selectedWorkspaceID = workspace.id
        errorText = nil
        return true
    }

    /// 工作区列表异步到达/新增后补默认：已锁定则跟随锁定值；否则当前选择失效时选第一个真实工作区。
    func syncWorkspaceSelection(with items: [RemoteWorkspaceItem]) {
        if let lockedWorkspaceID, !lockedWorkspaceID.isEmpty {
            if selectedWorkspaceID != lockedWorkspaceID { selectedWorkspaceID = lockedWorkspaceID }
            return
        }
        guard !items.isEmpty else { return }
        if let current = selectedWorkspaceID, items.contains(where: { $0.id == current }) { return }
        selectedWorkspaceID = items.first?.id
    }

    // MARK: - 首次发送落地远程会话（session/new 只建一次，重试复用）

    func send(_ rawText: String, images: [Data], busyMode: BusyEnterMode?) {
        guard !isSending else { return }
        let draftImageSnapshot = draftImages(for: currentDraftKey)
        let draftFileSnapshot = draftFiles(for: currentDraftKey)
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty || !draftImageSnapshot.isEmpty || !draftFileSnapshot.isEmpty else {
            return
        }
        let needsUpload = Self.firstSendRequiresTransfer(images: images, files: draftFileSnapshot)
        if let reason = firstSendDisabledReason(needsUpload: needsUpload) {
            errorText = reason
            return
        }
        isSending = true
        errorText = nil
        let token = UUID()
        activeSendToken = token
        sendTask?.cancel()
        sendTask = Task { @MainActor [weak self] in
            await self?.performFirstSend(text: rawText, images: images, token: token)
        }
    }

    private func isActive(_ token: UUID) -> Bool {
        !Task.isCancelled && activeSendToken == token
    }

    private func performFirstSend(text: String, images: [Data], token: UUID) async {
        defer {
            if activeSendToken == token {
                isSending = false
                sendTask = nil
            }
        }
        guard isActive(token) else { return }

        let draftImageSnapshot = draftImages(for: currentDraftKey)
        let draftFileSnapshot = draftFiles(for: currentDraftKey)
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty || !images.isEmpty
                || !draftImageSnapshot.isEmpty || !draftFileSnapshot.isEmpty else { return }

        let restoreImages = draftImageSnapshot.isEmpty
            ? images.enumerated().map { index, data in
                PendingImageAttachment(data: data,
                                       mediaType: "image/jpeg",
                                       name: "photo-\(index + 1).jpg")
            }
            : draftImageSnapshot

        // 首次真正发起创建时固定 requestId 并锁定工作区/预设；之后任何重试都复用同一组值。
        if sessionCreateRequestID == nil {
            sessionCreateRequestID = UUID().uuidString.lowercased()
        }
        if lockedWorkspaceID == nil { lockedWorkspaceID = selectedWorkspaceID }
        if lockedPreset == nil, !remoteSelectedPreset.isEmpty { lockedPreset = remoteSelectedPreset }
        guard let workspaceID = lockedWorkspaceID, !workspaceID.isEmpty else {
            errorText = "请选择工作区"
            return
        }
        guard let requestID = sessionCreateRequestID else { return }
        persistPendingCreation(requestID: requestID, workspaceID: workspaceID)

        // 同一内容重试复用固定 clientMessageId；用户改了内容才换新编号。
        let imageIDs = restoreImages.map(\.id)
        let fileIDs = draftFileSnapshot.map(\.id)
        let clientMessageID: String
        if let pending = pendingFirstSend,
           pending.text == trimmedText,
           pending.imageIDs == imageIDs,
           pending.fileIDs == fileIDs {
            clientMessageID = pending.clientMessageID
        } else {
            clientMessageID = UUID().uuidString.lowercased()
            pendingFirstSend = PendingFirstSend(clientMessageID: clientMessageID,
                                                text: trimmedText,
                                                imageIDs: imageIDs,
                                                fileIDs: fileIDs)
        }

        do {
            let client = try makeClient()
            let sessionID: String
            if let created = createdSessionID, !created.isEmpty {
                // 已创建过：跳过 session/new，仅重发首条消息（上传/发送失败后的重试走这里）。
                sessionID = created
            } else {
                let reply = try await client.newSession(workspaceId: workspaceID,
                                                        agentPreset: lockedPreset,
                                                        requestId: requestID)
                if let sid = Self.sessionID(from: reply) {
                    recordCreatedSession(sid, requestID: requestID, workspaceID: workspaceID)
                }
                guard isActive(token) else {
                    // 创建已成功但用户取消/离场：保留 createdSessionID/草稿以便同草稿重试复用，不导航。
                    return
                }
                guard let sid = Self.sessionID(from: reply) else {
                    throw AIHubDirectError.invalidResponse
                }
                sessionID = sid
            }
            guard isActive(token) else { return }

            let outboundImages = try await RemoteConversationStore.prepareDraftOutboundImages(
                images,
                client: client,
                sessionID: sessionID,
                restoreImages: restoreImages,
                inlineLimit: RemoteConversationStore.inlineImageByteLimit)
            guard isActive(token) else { return }

            let uploadedFiles = try await RemoteConversationStore.prepareDraftOutboundFiles(
                draftFileSnapshot,
                client: client,
                sessionID: sessionID)
            guard isActive(token) else { return }

            let sendText = RemoteConversationStore.composedDraftPromptText(text, files: uploadedFiles)
            let sendReply: JSONObject
            do {
                sendReply = try await client.sendMessage(sessionId: sessionID,
                                                         text: sendText,
                                                         clientMessageId: clientMessageID,
                                                         images: outboundImages)
            } catch {
                if Task.isCancelled || !isActive(token) { return }
                // 结果不明：按同一 clientMessageId 核对投递；已送达则按成功收口，避免重试重复发送。
                if await firstSendWasDelivered(client: client,
                                               sessionID: sessionID,
                                               clientMessageID: clientMessageID) {
                    finishFirstSend(text: text, files: draftFileSnapshot, sessionID: sessionID, token: token)
                    return
                }
                throw error
            }
            guard (sendReply["accepted"] as? Bool) == true
                    || (sendReply["handledAs"] as? String) == "command" else {
                if await firstSendWasDelivered(client: client,
                                               sessionID: sessionID,
                                               clientMessageID: clientMessageID) {
                    finishFirstSend(text: text, files: draftFileSnapshot, sessionID: sessionID, token: token)
                    return
                }
                throw AIHubDirectError.invalidResponse
            }
            finishFirstSend(text: text, files: draftFileSnapshot, sessionID: sessionID, token: token)
        } catch {
            guard isActive(token) else { return }
            if createdSessionID != nil, Self.isMissingSessionError(error) {
                // 已创建的草稿会话被电脑端删除/失效：重置后允许重试新建，草稿保留。
                resetCreationState()
                errorText = "远程草稿会话已在电脑端删除或失效，已重置；重试会新建会话。草稿已保留。"
                return
            }
            if createdSessionID == nil, Self.isDefiniteCreationRejection(error) {
                // 电脑端明确拒绝（未创建会话）：释放锁定，允许改工作区/预设后重新发起。
                resetCreationState()
                errorText = "新建远程会话失败：\(error.localizedDescription)"
                return
            }
            errorText = "新建远程会话或发送失败：\(error.localizedDescription)。草稿已保留，可直接重试，不会重复新建会话。"
        }
    }

    private static func isMissingSessionError(_ error: Error) -> Bool {
        guard let hub = error as? AIHubDirectError else { return false }
        if case .http(let status, let code, _, _) = hub {
            return status == 404 || code == "session-not-found"
        }
        return false
    }

    /// 投递已确认（accepted 或 delivery 核对为已送达）：先清暂存副本，再清草稿与创建状态；仅当前请求才导航。
    private func finishFirstSend(text: String, files: [PendingFileAttachment], sessionID: String, token: UUID) {
        RemoteConversationStore.cleanupDraftStagedFiles(files)
        clearDraft(for: currentDraftKey)
        let isCurrent = activeSendToken == token
        resetCreationState()
        errorText = nil
        guard isCurrent else { return }
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isNewline }).first.map(String.init)
        let row = RemoteSessionRow(id: sessionID,
                                   title: title.map { String($0.prefix(80)) } ?? "新会话",
                                   running: true,
                                   updatedAt: nil,
                                   preview: nil,
                                   pinned: false,
                                   pendingInteraction: nil)
        onCreated?(row)
    }

    private func firstSendWasDelivered(client: AIHubDirectClient,
                                       sessionID: String,
                                       clientMessageID: String) async -> Bool {
        do {
            let reply = try await client.getDelivery(sessionId: sessionID, clientMessageId: clientMessageID)
            return (reply["delivered"] as? Bool) == true
        } catch {
            return false
        }
    }

    private static func sessionID(from reply: JSONObject) -> String? {
        guard (reply["ok"] as? Bool) != false,
              let raw = reply["sessionId"] as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 明确的“未创建会话”拒绝：释放锁定与 requestId，用户可修改选择后重新发起。
    private static func isDefiniteCreationRejection(_ error: Error) -> Bool {
        guard let hub = error as? AIHubDirectError else { return false }
        switch hub {
        case .http(let status, _, _, _):
            return status >= 400 && status < 500 && status != 408 && status != 429
        case .permissionDenied, .invalidRequest, .invalidCredentials, .invalidBaseURL,
             .invalidTicket, .unauthorized, .outsideAllowed:
            return true
        default:
            return false
        }
    }

    private func recordCreatedSession(_ sid: String, requestID: String, workspaceID: String) {
        createdSessionID = sid
        persistPendingCreation(requestID: requestID, workspaceID: workspaceID)
    }

    private func persistPendingCreation(requestID: String, workspaceID: String) {
        Self.pendingCreations[currentDraftKey] = PendingCreation(requestID: requestID,
                                                                 workspaceID: workspaceID,
                                                                 preset: lockedPreset,
                                                                 sessionID: createdSessionID,
                                                                 updatedAt: Date())
    }

    private func resetCreationState() {
        sessionCreateRequestID = nil
        lockedWorkspaceID = nil
        lockedPreset = nil
        createdSessionID = nil
        pendingFirstSend = nil
        Self.pendingCreations.removeValue(forKey: currentDraftKey)
    }

    /// 用户点按停止：取消在途首发送；已创建会话/草稿保留，重试复用同一 requestId 与 clientMessageId。
    func cancelCurrentTurn() {
        guard isSending else { return }
        sendTask?.cancel()
        errorText = "已取消首次发送；草稿已保留，重试不会重复新建会话。"
    }

    /// 页面离开/切源：静默取消在途请求，不清草稿、不导航。
    func cancelFirstSendOnDisappear() {
        guard isSending else { return }
        sendTask?.cancel()
    }

    // MARK: - 其余协议成员（草稿页无对应后台能力，诚实空实现/明确报错）

    func executeSlashCommand(_ line: String, images: [Data]) async -> SlashCommandResult {
        SlashCommandResult(kind: .unknown, text: "远程新建会话暂不支持斜杠命令。")
    }
    func respondApproval(allow: Bool) {}
    func setPermission(_ value: String) async {}
    func dismissError() { errorText = nil }
    func loadOlderHistory() async -> Bool { false }
    func refreshSlashCommands() async {}
    func selectModel(_ choice: ModelChoice, effort: String?) async {}
    func setTeamEnabled(_ enabled: Bool) async {}
    func createWorkspace(title: String) async throws -> WorkspaceRow {
        throw AIHubDirectError.invalidRequest("请使用「新建远程工作区」在电脑端创建。")
    }
    func pauseGoal() async throws {
        throw AIHubDirectError.invalidRequest("远程草稿不支持目标操作。")
    }
    func resumeGoal() async throws {
        throw AIHubDirectError.invalidRequest("远程草稿不支持目标操作。")
    }
    func editGoal(objective: String) async throws {
        throw AIHubDirectError.invalidRequest("远程草稿不支持目标操作。")
    }
    func clearGoal() async throws {
        throw AIHubDirectError.invalidRequest("远程草稿不支持目标操作。")
    }
}

/// 远程新建会话宿主：与本机 `ChatDetailView` 一样复用 `ChatView`（同一欢迎页 + 同一 composer），
/// 只替换 header 胶囊副行与受限状态；左侧打开抽屉切源/选会话，右侧只放真实可用的工作区动作。
struct RemoteNewSessionDraftView: View {
    let profile: ConnectionProfile
    @ObservedObject var state: RemoteConnectionState
    let drafts: RemoteChatDraftStore
    let initialWorkspaceID: String?
    let onOpenDrawer: () -> Void
    let onCreated: (RemoteSessionRow) -> Void
    let onOpenAddWorkspace: () -> Void

    @StateObject private var store: RemoteDraftConversationStore
    @StateObject private var notice = HMChatNoticeController()
    @State private var stateRevision = 0
    /// 顶部渐进模糊滚动揭示单源：同时传给 ChatView 内的滚动桥与顶部背板（只有背板订阅）。
    @State private var headerReveal = HMChatHeaderReveal()

    init(profile: ConnectionProfile,
         state: RemoteConnectionState,
         drafts: RemoteChatDraftStore,
         initialWorkspaceID: String?,
         onOpenDrawer: @escaping () -> Void,
         onCreated: @escaping (RemoteSessionRow) -> Void,
         onOpenAddWorkspace: @escaping () -> Void) {
        self.profile = profile
        self.state = state
        self.drafts = drafts
        self.initialWorkspaceID = initialWorkspaceID
        self.onOpenDrawer = onOpenDrawer
        self.onCreated = onCreated
        self.onOpenAddWorkspace = onOpenAddWorkspace
        let created = RemoteDraftConversationStore(profile: profile,
                                                   state: state,
                                                   drafts: drafts,
                                                   initialWorkspaceID: initialWorkspaceID)
        created.onCreated = onCreated
        created.onOpenAddWorkspace = onOpenAddWorkspace
        _store = StateObject(wrappedValue: created)
    }

    private var restrictedStatus: String? {
        if state.needsRepair || state.status == .unpaired { return "需重新配对" }
        if state.isLoading || state.status == .connecting { return "重连中…" }
        if state.status != .online { return state.status == .offline ? "已离线" : "未连接" }
        if store.isSending {
            return store.createdSessionID == nil ? "正在创建会话并发送…" : "正在发送…"
        }
        if store.isLoadingPresets { return "读取预设中…" }
        if !store.capabilities.canSend { return "只读" }
        return nil
    }

    private var workspaceSubtitle: String {
        if let restrictedStatus { return restrictedStatus }
        if let id = store.selectedWorkspaceID,
           let matched = store.workspaces.first(where: { $0.id == id })?.title,
           !matched.isEmpty { return matched }
        return "选择工作区"
    }

    var body: some View {
        let _ = stateRevision
        ZStack(alignment: .top) {
            ChatView(store: store,
                     onOpenAddWorkspace: onOpenAddWorkspace,
                     onShowNotice: { notice.show($0, tone: $1) },
                     topContentInset: 56,
                     headerReveal: headerReveal)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HMChatHeaderBackdrop(reveal: headerReveal)
            draftHeader
            HMChatNoticeOverlay(notice: notice.notice, topInset: 58)
        }
        .task {
            store.loadIfNeeded()
        }
        .onChange(of: state.workspaceItems.map(\.id)) { _, _ in
            store.syncWorkspaceSelection(with: state.workspaceItems)
        }
        .onReceive(state.objectWillChange) { _ in
            stateRevision &+= 1
        }
        .onDisappear {
            store.cancelFirstSendOnDisappear()
        }
    }

    /// 规范 3.1.1 两行胶囊 + 左抽屉按钮；草稿无会话动作（不可点因此不带 chevron），右侧仅放真实「新建远程工作区」入口。
    private var draftHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            HMGlassChromeButton(systemName: "line.3.horizontal", label: "打开抽屉") {
                HMHaptics.tap()
                onOpenDrawer()
            }

            VStack(spacing: 1) {
                Text("新会话")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                Text(workspaceSubtitle)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(restrictedStatus == nil ? HMColor.textSecondary : HMColor.warning)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .modifier(HMGlassCapsuleModifier())
            .frame(maxWidth: 300)
            .frame(maxWidth: .infinity, alignment: .center)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("新会话，\(workspaceSubtitle)")

            Menu {
                Section {
                    Button("新建远程工作区", systemImage: "folder.badge.plus") {
                        onOpenAddWorkspace()
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                    .modifier(HMGlassCapsuleModifier())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .contentShape(.rect)
            .accessibilityLabel("更多操作")
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .frame(maxWidth: 900)
        .frame(maxWidth: .infinity)
    }
}
