import Combine
import Foundation
import SwiftUI
import UIKit

/// 远程会话统一聊天页包装：复用同一个泛型 `ChatView`，仅负责导航壳与首屏 load + SSE 生命周期。
struct RemoteChatView: View {
    @StateObject private var store: RemoteConversationStore
    @StateObject private var turnLoader: RemoteTurnOutlineLoader
    internal let session: RemoteSessionRow
    internal let profile: ConnectionProfile
    internal let profileID: UUID
    private let workspaceIDProvider: (() -> String?)?
    private let remoteStateProvider: (() -> RemoteConnectionState?)?
    private let workspaceLocationProvider: (() -> HMSessionInfoLocation?)?
    private let modelInputAllowedProvider: (() -> Bool)?
    private let onOpenRemoteSession: ((RemoteSessionRow) -> Void)?
    var onOpenDrawer: (() -> Void)? = nil
    /// 首屏历史 load/refresh 返回并启动 SSE 之前回调一次（P0-A 内容就绪门控；默认 nil 兼容旧调用）。
    var onFirstContentReady: (() -> Void)? = nil
    @EnvironmentObject private var taskNotifications: TaskNotificationCoordinator
    @EnvironmentObject private var taskNotificationPreferences: TaskNotificationPreferences
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var activeSheet: RemoteChatSheet?
    @State private var infoSheetFocus: HMSessionInfoFocus? = nil
    @State private var pendingInfoFollowUp: RemoteInfoFollowUp?
    @State private var infoFollowUpToken = 0
    @State private var pendingJumpMessageID: UUID?
    @State private var turnJumpTask: Task<Void, Never>?
    @State private var turnJumpError: String?
    @State private var showModelPanel = false
    @StateObject private var notice = HMChatNoticeController()
    @State private var remoteStateRevision = ""
    @State private var didAttemptInitialPermissionLoad = false
    /// 顶部渐进模糊滚动揭示单源：同时传给 ChatView 内的滚动桥与顶部背板（只有背板订阅）。
    @State private var headerReveal = HMChatHeaderReveal()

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
         onOpenRemoteSession: ((RemoteSessionRow) -> Void)? = nil,
         onFirstContentReady: (() -> Void)? = nil) {
        // @StateObject 惰性创建；与 store 共享 input/在线/归档门控，避免 setPermission 协议入口绕过 RemoteChatView 动作检查。
        _store = StateObject(wrappedValue: {
            let createdStore = RemoteConversationStore(profile: profile, session: session, drafts: drafts)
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
            return createdStore
        }())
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
        self.onFirstContentReady = onFirstContentReady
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
                     permissionInfoProvider: { Optional(self.remotePermissionPanelInfo) },
                     onShowNotice: { notice.show($0, tone: $1) },
                     topContentInset: 56,
                     jumpMessageID: $pendingJumpMessageID,
                     externalPanelPresented: showModelPanel,
                     headerReveal: headerReveal)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HMChatHeaderBackdrop(reveal: headerReveal)
            remoteRootHeader
            HMChatNoticeOverlay(notice: notice.notice, topInset: 58)
        }
        .navigationTitle(store.currentTitle)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $activeSheet, onDismiss: { handleRemoteSheetDismiss() }) { sheet in
            remoteSheetContent(sheet)
                // 交互下滑判定关闭后 activeSheet 先变 nil：信息页据此冻结 detent 回写/暂停运行中环。
                .environment(\.hmSheetDismissing, activeSheet == nil)
        }
        .sheet(isPresented: $showModelPanel) {
            ModelPanelView(store: store) {
                showModelPanel = false
            }
            .environment(\.hmSheetDismissing, !showModelPanel)
        }
        .alert("无法跳转到该轮", isPresented: Binding(get: { turnJumpError != nil }, set: { if !$0 { turnJumpError = nil } })) {
            Button("好", role: .cancel) { turnJumpError = nil }
        } message: {
            Text(turnJumpError ?? "")
        }
        .task(id: store.sessionID) {
            var didSignalReady = false
            if !store.isReady {
                // 首次进入 / 重建：拉权威快照（也重置翻页游标）。
                await store.load()
            } else {
                // 切 Tab / 返回已 ready 的同一聊天页：afterSeq 增量刷新，保留已加载更早历史与翻页游标/位置。
                await store.refreshRemote()
            }
            guard !Task.isCancelled else { return }
            if !didSignalReady {
                didSignalReady = true
                onFirstContentReady?()
            }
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
        .onAppear {
            // 远程默认生成中发送方式跟随本机 App 偏好（统一作用域下由本机引擎值镜像而来；不改电脑端 DSH 设置）。
            store.setRemoteBusyEnterMode(settings.effectiveRemoteBusyEnterMode)
        }
        .onChange(of: settings.effectiveRemoteBusyEnterMode) { _, newValue in
            store.setRemoteBusyEnterMode(newValue)
        }
        .onReceive(remoteStatePublisher) { _ in
            // objectWillChange 在 @Published willSet 发出；异步读变更后的派生摘要，仅影响本页的字段变化才重算 body。
            DispatchQueue.main.async {
                guard let state = self.remoteStateProvider?() else { return }
                let row = self.liveRemoteRow
                let location = self.remoteSessionLocation
                let signature = [
                    "\(state.status)", "\(state.needsRepair)", "\(state.isLoading)",
                    "\(state.permissionGranted("input") != false)",
                    "\(state.permissionGranted("files.write") != false)",
                    "\(state.permissionGranted("dispatch") != false)",
                    "\(state.isWritePending(sessionID: session.id))",
                    "\(self.isRemoteArchived)",
                    row.pendingInteraction ?? "", "\(row.running)", "\(row.pinned)",
                    location.title, location.detail ?? ""
                ].joined(separator: "|")
                if self.remoteStateRevision != signature {
                    self.remoteStateRevision = signature
                }
            }
        }
        .onDisappear {
            showModelPanel = false
            pendingInfoFollowUp = nil
            infoFollowUpToken &+= 1
            notice.clear()
            infoSheetFocus = nil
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

    /// 统一三列 header（规范 3.1 / 3.1.1），与本机 ChatDetailView.chatHeader 同构。
    private var remoteRootHeader: some View {
        HMChatHeader(store: store,
                     onOpenDrawer: onOpenDrawer,
                     onDismiss: { dismiss() },
                     onOpenSessionInfo: { presentRemoteSheet(.sessionInfo) },
                     restrictedStatus: restrictedStatusText,
                     workspaceNameProvider: { remoteWorkspaceTitle },
                     idleFallbackName: "当前会话") {
            Section {
                Button("会话信息", systemImage: "info.circle") { presentRemoteSheet(.sessionInfo) }
                Button("轮次导航", systemImage: "list.bullet") { presentRemoteSheet(.turnNavigation) }
            }
            Section {
                Button("复制会话 ID", systemImage: "square.on.square") { copyRemoteSessionID() }
            }
            Section {
                Button("刷新到最新", systemImage: "arrow.clockwise") {
                    Task { await store.refreshRemote() }
                }
                Button("复制远程诊断", systemImage: "terminal") {
                    UIPasteboard.general.string = store.diagnosticLogText
                    notice.show("已复制远程诊断日志", tone: .success)
                }
            }
        }
    }

    /// 连接/权限受限真实状态（规范 3.1.1 第三优先级）。
    private var restrictedStatusText: String? {
        guard let state = liveRemoteState else { return "已离线" }
        if state.needsRepair { return "需重新配对" }
        if state.isLoading || state.status == .connecting { return "重连中…" }
        if state.status != .online { return state.status == .offline ? "已离线" : "未连接" }
        if !store.capabilities.canSend { return "只读历史" }
        return nil
    }

    /// 权限 chip / 选择 sheet 的真实数据：未加载时 value 为空串、loaded=false，不让「只读」回退伪装成已加载档位。
    private var remotePermissionPanelInfo: HMPermissionPanelInfo {
        let value = store.remotePermissionValue
        let name = store.remotePermissionName
        return HMPermissionPanelInfo(
            value: value,
            name: name.isEmpty ? store.currentPermissionDisplayName : name,
            options: store.remotePermissionOptions,
            loaded: !value.isEmpty,
            errorMessage: store.remotePermissionErrorText
        )
    }

    /// 空闲副行：只显示 provider 返回的真实已登记远程工作区名；无归属时用「当前会话」，不用 cwd 目录名。
    private var remoteWorkspaceTitle: String? {
        guard let location = workspaceLocationProvider?() else { return nil }
        let title = location.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty || title == "远程会话" ? nil : title
    }

    private func copyRemoteSessionID() {
        guard !store.sessionID.isEmpty else {
            notice.show("当前会话尚未保存，暂无会话 ID", tone: .warning)
            return
        }
        UIPasteboard.general.string = store.sessionID
        notice.show("已复制会话 ID", tone: .success)
    }

    // MARK: 会话信息 Sheet（标题胶囊点击；本地偏好/远程真实动作）

    @ViewBuilder
    private func remoteSheetContent(_ sheet: RemoteChatSheet) -> some View {
        switch sheet {
        case .sessionInfo:
            HMSessionInfoSheet(model: remoteSessionInfoModel,
                               actions: remoteSessionInfoActions,
                               focus: infoSheetFocus,
                               modelPanel: AnyView(ModelPanelView(store: store) { }))
        case .turnNavigation:
            TurnNavigationSheet(source: .remote(turnLoader)) { entry, nextSeq in
                beginRemoteTurnJump(entry, nextSeq: nextSeq)
            }
        }
    }

    private func presentRemoteSheet(_ sheet: RemoteChatSheet, focus: HMSessionInfoFocus? = nil) {
        infoFollowUpToken &+= 1
        pendingInfoFollowUp = nil
        infoSheetFocus = focus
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
        notice.show(text, tone: .warning)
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

    /// 远程权限切换门控：仅 input 权限、在线、非归档可切换，失败给出真实中文原因。
    private func remotePermissionBlockedReason() -> String? {
        if let blocked = store.remotePermissionGate?() { return blocked }
        if store.remotePermissionBusy { return "正在切换远程权限，请稍候。" }
        return nil
    }

    /// 仅 options 为空且门控满足时异步发一次 `/permission`；已加载后不重复发命令，
    /// 后续由 SSE `permission/preset` 更新当前值；失败后只在用户打开信息卡时显式重试。
    private func loadRemotePermissionIfNeeded() {
        guard store.remotePermissionOptions.isEmpty else { return }
        guard store.remotePermissionGate?() == nil else { return }
        guard !store.remotePermissionBusy else { return }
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
