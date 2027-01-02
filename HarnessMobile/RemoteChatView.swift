import Combine
import Foundation
import SwiftUI
import UIKit

/// 保持 StateObject 的惰性与会话身份，只把导航壳确实使用的变化转发给它。
/// 正文、过程、草稿和统计仍由 ChatView 自身观察；信息页打开后另由局部 reader 获取完整数据。
@MainActor
private final class HMRemoteChatShell: ObservableObject {
    let store: RemoteConversationStore
    let turnLoader: RemoteTurnOutlineLoader
    let objectWillChange: AnyPublisher<Void, Never>

    init(store: RemoteConversationStore) {
        self.store = store
        turnLoader = RemoteTurnOutlineLoader(profile: store.profile, sessionID: store.sessionID)
        objectWillChange = Publishers.MergeMany([
            store.history.$title.shellChanges(),
            store.history.$isLoading.shellChanges(),
            store.history.$isRefreshing.shellChanges(),
            store.$isReady.shellChanges(),
            store.$isSending.shellChanges(),
            store.$capabilities.map(\.canSend).shellChanges(),
            store.$pendingApproval.map { $0 != nil }.shellChanges(),
            store.$pendingQuestion.map { $0 != nil }.shellChanges(),
            store.$remotePermissionOptions.map(\.isEmpty).shellChanges()
        ]).eraseToAnyPublisher()
    }
}

/// 远程会话统一聊天页包装：复用同一个泛型 `ChatView`，仅负责导航壳与首屏 load + SSE 生命周期。
struct RemoteChatView: View {
    @StateObject private var shell: HMRemoteChatShell
    private var store: RemoteConversationStore { shell.store }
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
    /// 本页真实生成态（store.isSending）上报给根页 live 运行覆盖；默认 nil 兼容旧调用（build 135）。
    var onRunningChange: ((Bool) -> Void)? = nil
    @EnvironmentObject private var taskNotifications: TaskNotificationCoordinator
    @EnvironmentObject private var taskNotificationPreferences: TaskNotificationPreferences
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var activeSheet: RemoteChatSheet?
    @State private var infoSheetFocus: HMSessionInfoFocus? = nil
    @State private var subagentDirectory: AIHubSubagentDirectory? = nil
    /// 当前会话本身是子代理（目录 `rootSessionId` 与当前会话 ID 不一致）；与目录同时写入/清空。
    @State private var subagentParentIsSubagent = false
    /// 只读子会话页目标（父会话 ID 在打开瞬间快照，不随后续 `store.sessionID` 变化）；切父会话/离页清空。
    @State private var selectedSubagent: SubagentConversationTarget?
    @State private var pendingJumpMessageID: UUID?
    @State private var turnJump = HMTurnJumpCoordinator()
    @State private var turnJumpError: String?
    @State private var manualRefresh: Task<Void, Never>?
    @State private var showModelPanel = false
    @StateObject private var notice = HMChatNoticeController()
    @State private var remoteStateRevision = ""
    @State private var didAttemptInitialPermissionLoad = false
    /// 权限恢复（build 135）：gate 阻塞不再静默；退避重试 + 状态恢复/生成结束/打开面板触发，成功后停。
    @State private var permissionLoadInFlight = false
    @State private var permissionLoadAttempts = 0
    @State private var permissionGateBlocked = false
    @State private var permissionGateReason: String?
    @State private var permissionRetryIndex = 0
    @State private var permissionRetryPending = false
    @State private var permissionRetryExhausted = false
    @State private var permissionRetryTask: Task<Void, Never>?
    @State private var permissionLoadTask: Task<Void, Never>?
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

    init(profile: ConnectionProfile,
         session: RemoteSessionRow,
         drafts: RemoteChatDraftStore,
         onOpenDrawer: (() -> Void)? = nil,
         workspaceIDProvider: (() -> String?)? = nil,
         remoteStateProvider: (() -> RemoteConnectionState?)? = nil,
         workspaceLocationProvider: (() -> HMSessionInfoLocation?)? = nil,
         modelInputAllowedProvider: (() -> Bool)? = nil,
         onOpenRemoteSession: ((RemoteSessionRow) -> Void)? = nil,
         onFirstContentReady: (() -> Void)? = nil,
         onRunningChange: ((Bool) -> Void)? = nil) {
        // @StateObject 惰性创建；与 store 共享 input/在线/归档门控，避免 setPermission 协议入口绕过 RemoteChatView 动作检查。
        _shell = StateObject(wrappedValue: {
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
            return HMRemoteChatShell(store: createdStore)
        }())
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
        self.onRunningChange = onRunningChange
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
                     turnJump: turnJump,
                     emptyHistoryStatus: {
                         if store.history.isLoading { return .loading }
                         if store.isReady, store.history.errorMessage != nil { return .placeholder }
                         return .ready
                     },
                     externalPanelPresented: showModelPanel || selectedSubagent != nil,
                     headerSheetPresented: activeSheet != nil || turnJumpError != nil,
                     headerReveal: headerReveal,
                     onPermissionPanelOpened: { self.handleRemotePermissionPanelOpened() },
                     subagentDirectoryLoader: { await fetchSubagentDirectoryForCollaboration() },
                     onOpenSubagent: { entry in self.openSubagentConversation(entry) })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HMChatHeaderBackdrop(reveal: headerReveal)
            remoteRootHeader
            HMChatNoticeOverlay(notice: notice.notice, topInset: 58)
        }
        .allowsHitTesting(selectedSubagent == nil)
        .accessibilityHidden(selectedSubagent != nil)
        // build 152 只读子会话整页层：不用 fullScreenCover，避免盖住父页时触发本页 onDisappear 的
        // store.cancel()/stopStreaming() 而打断父会话；父聊天页的 store、草稿、滚动位置保持不销毁。
        // 子页不透明铺满并隐去父页无障碍树；仅在远程会话打开（本机/草稿的 ChatView 不传 onOpenSubagent）。
        .overlay {
            if let target = selectedSubagent, !parentNeedsPresentation,
               target.parentSessionID == store.sessionID {
                subagentPage(target)
            }
        }
        .navigationTitle(store.currentTitle)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $activeSheet, onDismiss: { turnJump.sheetDidDismiss() }) { sheet in
            remoteSheetContent(sheet)
                // 交互下滑判定关闭后 activeSheet 先变 nil：信息页据此冻结 detent 回写/暂停运行中环。
                .environment(\.hmSheetDismissing, activeSheet == nil)
        }
        .sheet(isPresented: $showModelPanel) {
            ModelPanelView(store: store, modelBlockedReason: remoteModelBlockedReason()) {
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
            // 进入/加载完成即上报真实生成态（根页运行环 live 覆盖；离开时若仍在跑保留，由 state.load 权威校正）。
            onRunningChange?(store.isSending)
            // 首次会话 load 后自动尝试一次；之后由状态恢复/生成结束/打开面板/短退避重试接管（build 135）。
            if !didAttemptInitialPermissionLoad {
                didAttemptInitialPermissionLoad = true
                requestRemotePermissionLoad(trigger: "initial")
            }
        }
        .onChange(of: store.sessionID) { _, _ in
            // 父会话切换：子会话目标快照属于旧父会话，关闭只读子页（子页 onDisappear 取消其历史/SSE 任务）。
            selectedSubagent = nil
        }
        .onChange(of: parentNeedsPresentation) { _, presented in
            // 父会话流仍在运行。真实的审批/提问到达时先还原父页，不消费请求、不代替用户回答。
            if presented { selectedSubagent = nil }
        }
        .onChange(of: store.isSending) { oldValue, newValue in
            onRunningChange?(newValue)
            handleRemoteSendingChange(from: oldValue, to: newValue)
            handleRemotePermissionSendingChange(from: oldValue, to: newValue)
        }
        .onChange(of: store.remotePermissionOptions.isEmpty) { _, isEmpty in
            // 权限选项到达即停退避/清阻塞态；之后不再自动重发。
            if !isEmpty { clearRemotePermissionRetryState() }
        }
        .onAppear {
            // 远程默认生成中发送方式跟随本机 App 偏好（统一作用域下由本机引擎值镜像而来；不改电脑端 DSH 设置）。
            store.setRemoteBusyEnterMode(settings.effectiveRemoteBusyEnterMode)
            // 仅已就绪的 store 才上报：首次挂载时 isSending 尚未由 load 校准，若此刻上报 false 会误清
            // 刚离开仍在跑的 live 覆盖（根页行环闪烁）；首次值由 .task 载入完成后上报。
            if store.isReady { onRunningChange?(store.isSending) }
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
                // 远程状态恢复（online/!isLoading/!needsRepair）时自动补试权限加载；gate 仍阻塞则记原因并退避。
                self.handleRemotePermissionStateChange()
                // 权威列表刷新可能校准 live 运行覆盖：本页仍在显示时以 store.isSending 再对齐（值未变不发布）。
                self.onRunningChange?(self.store.isSending)
            }
        }
        .onDisappear {
            showModelPanel = false
            manualRefresh?.cancel()
            manualRefresh = nil
            notice.clear()
            infoSheetFocus = nil
            activeSheet = nil
            subagentDirectory = nil
            subagentParentIsSubagent = false
            selectedSubagent = nil
            turnJump.cancel()
            pendingJumpMessageID = nil
            turnJumpError = nil
            cancelRemotePermissionRecovery()
            // 离开时以 store.isSending 最新值同步：仍在生成则保留 running（远程还在跑），已结束则清掉。
            onRunningChange?(store.isSending)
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
                    guard canRefreshRemote else { return }
                    manualRefresh = Task { @MainActor in
                        guard !Task.isCancelled else { return }
                        await store.refreshRemote()
                        if !Task.isCancelled { manualRefresh = nil }
                    }
                }
                .disabled(!canRefreshRemote)
                Button("复制远程诊断", systemImage: "terminal") {
                    UIPasteboard.general.string = store.diagnosticLogText
                    notice.show("已复制远程诊断日志", tone: .success)
                }
            }
        }
    }

    private var canRefreshRemote: Bool {
        store.isReady && manualRefresh == nil && !store.history.isLoading && !store.history.isRefreshing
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
    /// build 135：另带读取进行态与真实失败/门控原因，面板空态据此显示加载态/真实原因（不再误导死文本）。
    private var remotePermissionPanelInfo: HMPermissionPanelInfo {
        let value = store.remotePermissionValue
        let name = store.remotePermissionName
        var rawLoadError = store.remotePermissionLoadErrorText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        rawLoadError = remotePermissionReadLoadErrorReason(rawLoadError)
        return HMPermissionPanelInfo(
            value: value,
            name: name.isEmpty ? store.currentPermissionDisplayName : name,
            options: store.remotePermissionOptions,
            loaded: !value.isEmpty,
            errorMessage: store.remotePermissionErrorText,
            isLoading: permissionLoadInFlight,
            loadErrorMessage: rawLoadError.isEmpty ? nil : rawLoadError
        )
    }

    /// 权限读取空态原因与「切换权限」门控文案区分：仅把门控跳过原因换成面向读取的真实状态说明，
    /// 真实 RPC 失败原因原样保留；切换动作的 `remotePermissionGate` 限制本身保持不变。
    private func remotePermissionReadLoadErrorReason(_ raw: String) -> String {
        guard !raw.isEmpty, raw.contains("切换权限") || raw == permissionGateReason else { return raw }
        guard let state = remoteStateProvider?() else {
            return raw.contains("远程连接状态不可用") ? "远程连接状态暂不可用，稍后自动重试。" : raw
        }
        if state.needsRepair { return "当前授权需重新配对。" }
        if state.isLoading || state.status == .connecting { return "正在连接/读取权限，稍后自动重试。" }
        if state.status != .online { return "远程电脑离线，连上后自动重试。" }
        return raw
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
            HMChatSheetReader(store: store) {
                HMSessionInfoSheet(model: remoteSessionInfoModel,
                                   actions: remoteSessionInfoActions,
                                   focus: infoSheetFocus,
                                   modelPanel: { AnyView(ModelPanelView(store: store, modelBlockedReason: remoteModelBlockedReason()) { }) })
                    .task(id: store.sessionID) {
                        await loadSubagentDirectoryForSessionInfo()
                    }
            }
        case .turnNavigation:
            TurnNavigationSheet(source: .remote(shell.turnLoader)) { entry, nextSeq in
                beginRemoteTurnJump(entry, nextSeq: nextSeq)
            }
        }
    }

    private func presentRemoteSheet(_ sheet: RemoteChatSheet, focus: HMSessionInfoFocus? = nil) {
        guard activeSheet == nil, !showModelPanel else { return }
        turnJump.cancel()
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        if case .turnNavigation = sheet {
            let canReuse = store.isReady && !store.isSending && !store.isOlderHistoryStoreBusy
            shell.turnLoader.prepareForPresentation(revision: canReuse ? store.history.itemsVersion : nil)
        }
        infoSheetFocus = focus
        activeSheet = sheet
        // 用户打开会话信息卡时按需重试一次（options 已加载则不再发命令）；门控/在途同样记录原因。
        if case .sessionInfo = sheet { requestRemotePermissionLoad(trigger: "info-sheet", force: true) }
    }

    private func openRemoteModelPanelFromComposer() {
        guard liveRemoteState?.status == .online, liveRemoteState?.needsRepair != true else {
            informComposerPlaceholder("当前未连接电脑，无法查看或切换远程模型。")
            return
        }
        if !canOpenRemoteModelPanel, let reason = remoteModelBlockedReason() {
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
        actions.mediaSource = { .remote(store.history.items, store.remoteAttachmentCache) }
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

    // MARK: - 远程权限加载恢复（build 135：不再在 gate 处静默；自动重试成功后停）

    /// 权限加载唯一入口：options 已加载则不再发命令；门控阻塞时记录真实原因并按退避重试；
    /// 门控满足才真正发 `/permission`（诊断 start/loaded/failed/empty 由 store 扩展写入）。
    /// 触发点：首次进入、远程状态恢复、生成结束、打开权限面板/信息卡、gate blocked 短退避。
    private func requestRemotePermissionLoad(trigger: String, force: Bool = false) {
        guard store.remotePermissionOptions.isEmpty else {
            clearRemotePermissionRetryState()
            return
        }
        guard !permissionLoadInFlight, !store.remotePermissionBusy else { return }
        if let blocked = store.remotePermissionGate?() {
            handleRemotePermissionGateBlocked(reason: blocked, trigger: trigger, force: force)
            return
        }
        permissionGateBlocked = false
        permissionGateReason = nil
        cancelRemotePermissionRetryTask()
        permissionLoadAttempts += 1
        let attempt = permissionLoadAttempts
        permissionLoadInFlight = true
        permissionLoadTask = Task { @MainActor in
            await store.loadRemotePermissionWithDiagnostics(trigger: trigger, attempt: attempt)
            guard !Task.isCancelled else { return }
            permissionLoadInFlight = false
            if !store.remotePermissionOptions.isEmpty {
                clearRemotePermissionRetryState()
            } else if let blocked = store.remotePermissionGate?() {
                // 发起后门控被短暂挡住（如 autoSelect 的 load 置 isLoading）：记原因并按 gate blocked 退避。
                handleRemotePermissionGateBlocked(reason: blocked, trigger: trigger, force: true)
            }
        }
    }

    /// gate 阻塞：首次/原因变化/强制触发时写诊断与真实错误；同一原因的状态抖动不刷屏；安排短退避。
    private func handleRemotePermissionGateBlocked(reason: String, trigger: String, force: Bool) {
        let reasonChanged = permissionGateReason != reason
        if force || reasonChanged || !permissionGateBlocked {
            store.recordRemotePermissionLoadSkipped(reason: reason, trigger: trigger)
        }
        permissionGateBlocked = true
        permissionGateReason = reason
        scheduleRemotePermissionRetryIfNeeded()
    }

    /// 仅在 gate blocked 时按 0.5s/1.5s/3s 退避重试；退避用尽后记录一次诊断，等显式触发点。
    private func scheduleRemotePermissionRetryIfNeeded() {
        let optionsEmpty = store.remotePermissionOptions.isEmpty
        guard RemotePermissionRecoveryPolicy.shouldScheduleGateRetry(optionsEmpty: optionsEmpty,
                                                                      loadInFlight: permissionLoadInFlight,
                                                                      busy: store.remotePermissionBusy,
                                                                      alreadyPending: permissionRetryPending,
                                                                      retriesUsed: permissionRetryIndex) else {
            if optionsEmpty, !permissionLoadInFlight, !store.remotePermissionBusy, !permissionRetryPending,
               RemotePermissionRecoveryPolicy.nextGateRetryDelayMilliseconds(retriesUsed: permissionRetryIndex) == nil,
               !permissionRetryExhausted {
                permissionRetryExhausted = true
                store.recordRemotePermissionRetryExhausted(retries: permissionRetryIndex)
            }
            return
        }
        guard let delay = RemotePermissionRecoveryPolicy.nextGateRetryDelayMilliseconds(retriesUsed: permissionRetryIndex) else { return }
        permissionRetryIndex += 1
        let retryNumber = permissionRetryIndex
        permissionRetryPending = true
        permissionRetryTask?.cancel()
        store.recordRemotePermissionRetryScheduled(delayMilliseconds: delay, retryNumber: retryNumber)
        permissionRetryTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled else { return }
            permissionRetryPending = false
            requestRemotePermissionLoad(trigger: "retry-\(retryNumber)", force: true)
        }
    }

    /// 远程状态变化（online/!isLoading/!needsRepair）：gate 仍阻塞则记录原因（同一原因只记一次）并退避；
    /// 从阻塞转为放行才立即加载，/health 探测等无关变化不重复触发已失败的加载。
    private func handleRemotePermissionStateChange() {
        guard store.remotePermissionOptions.isEmpty else { return }
        guard !permissionLoadInFlight, !store.remotePermissionBusy else { return }
        if let blocked = store.remotePermissionGate?() {
            handleRemotePermissionGateBlocked(reason: blocked, trigger: "state", force: false)
            return
        }
        guard RemotePermissionRecoveryPolicy.shouldLoadAfterStateChange(optionsEmpty: true,
                                                                          loadInFlight: permissionLoadInFlight,
                                                                          busy: store.remotePermissionBusy,
                                                                          gateBlockedNow: false,
                                                                          previouslyGateBlocked: permissionGateBlocked) else { return }
        requestRemotePermissionLoad(trigger: "state-online")
    }

    /// 生成结束（isSending true→false）且 options 仍空时再试一次（冷启动期间可能在生成中，gate 被状态挡住）。
    private func handleRemotePermissionSendingChange(from oldValue: Bool, to newValue: Bool) {
        guard oldValue, !newValue else { return }
        requestRemotePermissionLoad(trigger: "sending-ended", force: true)
    }

    /// 打开权限面板（composer chip）时按需重试；加载态/真实原因由面板展示。
    private func handleRemotePermissionPanelOpened() {
        requestRemotePermissionLoad(trigger: "panel-opened", force: true)
    }

    /// 成功后停：清退避计数/阻塞态并取消待触发重试。
    private func clearRemotePermissionRetryState() {
        cancelRemotePermissionRetryTask()
        permissionRetryIndex = 0
        permissionRetryExhausted = false
        permissionGateBlocked = false
        permissionGateReason = nil
    }

    private func cancelRemotePermissionRetryTask() {
        permissionRetryTask?.cancel()
        permissionRetryTask = nil
        permissionRetryPending = false
    }

    private func cancelRemotePermissionRecovery() {
        cancelRemotePermissionRetryTask()
        permissionLoadTask?.cancel()
        permissionLoadTask = nil
        permissionLoadInFlight = false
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

    /// 模型/团队写操作仍按原阻断原因门控；仅在共享任务或目标历史只读入口可用时放宽面板打开。
    private var canOpenRemoteModelPanel: Bool {
        remoteModelBlockedReason() == nil || store.canOpenSharedTasks || store.hasObservedGoalHistory
    }

    /// SessionInfo 打开/会话切换时重拉只读子代理目录；关闭 sheet 由 SwiftUI `.task` 自动取消。
    /// 旧响应不写入新会话；404（旧宿主）、权限或网络失败一律静默清空，不写全局错误。
    @MainActor
    private func loadSubagentDirectoryForSessionInfo() async {
        let sid = store.sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        subagentDirectory = nil
        subagentParentIsSubagent = false
        guard !sid.isEmpty, !Task.isCancelled else { return }
        do {
            let client = try store.makeClient()
            let reply = try await client.listSubagents(sessionId: sid)
            guard !Task.isCancelled, store.sessionID == sid else { return }
            let directory = AIHubSubagentDirectory.parse(reply)
            subagentDirectory = directory
            subagentParentIsSubagent = isSubagentParent(directory: directory, sessionID: sid)
        } catch {
            guard !Task.isCancelled, store.sessionID == sid else { return }
            subagentDirectory = nil
            subagentParentIsSubagent = false
        }
    }

    /// 当前会话本身是否为子代理：远程会话列表在解析时已过滤 `origin == "subagent"` 与带
    /// `parentSessionId` 的行，`RemoteSessionRow` 不携带这些字段，因此以 `/subagents` 返回的
    /// `rootSessionId` 是否等于当前会话 ID 为准。目录缺失/旧宿主/未返回 rootSessionId 时无法确认，
    /// 沿用 helper 默认 false（服务端对子代理父级返回空 entries，仍由真实 entries 门控）。
    private func isSubagentParent(directory: AIHubSubagentDirectory?, sessionID: String) -> Bool {
        let sid = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty,
              let root = directory?.rootSessionId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !root.isEmpty else { return false }
        return root != sid
    }

    /// 协作悬浮球打开面板时按需读取子智能体目录；不写 SessionInfo 的 `subagentDirectory`，
    /// 失败/旧宿主 404/权限受限一律返回 nil 由面板静默隐藏该节，切会话或取消后丢弃旧响应。
    @MainActor
    private func fetchSubagentDirectoryForCollaboration() async -> AIHubSubagentDirectory? {
        let sid = store.sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty, !Task.isCancelled else { return nil }
        do {
            let client = try store.makeClient()
            let reply = try await client.listSubagents(sessionId: sid)
            guard !Task.isCancelled, store.sessionID == sid else { return nil }
            return AIHubSubagentDirectory.parse(reply)
        } catch {
            return nil
        }
    }

    private var parentNeedsPresentation: Bool {
        store.pendingApproval != nil || store.pendingQuestion != nil
            || activeSheet != nil || showModelPanel || turnJumpError != nil
    }

    private func subagentPage(_ target: SubagentConversationTarget) -> some View {
        return SubagentConversationView(target: target, makeClient: {
            guard selectedSubagent == target, store.sessionID == target.parentSessionID,
                  !parentNeedsPresentation else { throw CancellationError() }
            return try store.makeClient()
        }, onClose: {
            if selectedSubagent == target { selectedSubagent = nil }
        })
        .id(target.id)
        .environmentObject(settings)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .zIndex(10)
    }

    /// 协作面板回调：把当前父会话 ID 作为快照（不是稍后动态读取 store.sessionID）构造只读子会话目标。
    /// 只有有效 parentSessionID、非空子 ID、mode 为 `.oneShot`/`.continuable` 才打开；
    /// `.external`/`.unknown` 与无效地址只给提示，绝不打开、绝不以错误 mode 发请求。
    @MainActor
    private func openSubagentConversation(_ entry: AIHubSubagentEntry) {
        guard selectedSubagent == nil, !parentNeedsPresentation, session.id == store.sessionID,
              profileID == store.profile.id else { return }
        guard let target = SubagentConversationRules.makeTarget(parentSessionID: session.id, entry: entry) else {
            if !SubagentConversationRules.isOpenable(entry.mode) {
                notice.show("该子智能体为「\(entry.mode.displayName)」，暂不支持只读查看。", tone: .warning)
            } else if store.sessionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                notice.show("当前父会话尚未就绪，无法打开子会话。", tone: .warning)
            } else {
                notice.show("该子智能体缺少有效的子会话标识，无法打开。", tone: .warning)
            }
            return
        }
        // 仅当打开瞬间父会话仍是该快照时展示；避免切换窗口内的迟到回调串到新父会话。
        guard store.sessionID == target.parentSessionID else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        selectedSubagent = target
    }

    private var remoteSessionInfoModel: HMSessionInfoModel {
        let _ = remoteStateRevision
        let live = liveRemoteRow
        let state = liveRemoteState
        let status: HMSessionInfoStatus
        if store.pendingApproval != nil || store.pendingQuestion != nil || live.pendingInteraction?.isEmpty == false {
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
        let parentIsSubagent = subagentParentIsSubagent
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
            canOpenModel: canOpenRemoteModelPanel,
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
            mediaRevision: HMSessionMediaRevision(sessionID: sid, content: store.history.itemsVersion,
                                                  attachments: store.attachmentRevision),
            permissionValue: store.remotePermissionValue,
            permissionName: store.remotePermissionName,
            permissionOptions: store.remotePermissionOptions,
            permissionError: store.remotePermissionErrorText,
            parentIsSubagent: parentIsSubagent,
            subagentEntries: AIHubSubagentDirectory.displayEntries(from: subagentDirectory,
                                                                    parentIsSubagent: parentIsSubagent)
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
        pendingJumpMessageID = nil
        let history = store.history.authoritativeGeneration
        turnJumpError = nil
        turnJump.stage(isCurrent: {
            store.sessionID == session.id && store.history.authoritativeGeneration == history
                && activeSheet == nil && !showModelPanel
        }, resolve: { try await store.jumpToTurn(entry, nextSeq: nextSeq) },
           onTarget: { pendingJumpMessageID = $0 },
           onError: { turnJumpError = $0 })
    }
}
