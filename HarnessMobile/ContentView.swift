import SwiftUI
import UIKit
import Combine

private struct SidebarDeletePrompt: Identifiable {
    let id = UUID()
    let session: SessionRow
}

private struct SidebarNotice: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let isError: Bool
}

private struct PendingSessionMenuAction {
    let session: SessionRow
    let action: String
}

struct ContentView: View {
    @StateObject private var node = NodeHost.shared
    @StateObject private var chat = ConversationStore()
    @StateObject private var registry = ConnectionRegistry()
    @StateObject private var remoteDrafts = RemoteChatDraftStore()
    @StateObject private var rootSearch = HMRootSearchState()
    @StateObject private var metadata = SessionLocalMetadataStore()
    @State private var selectedSource: HMRootSource = .local
    @State private var drawerPresented = true
    @State private var activeChat: HMActiveChat?
    @State private var activeRemoteRow: RemoteSessionRow?
    @State private var addWorkspacePresentation: HMRootAddWorkspacePresentation?
    @State private var linesProfileID: UUID?
    @State private var utilitySheet: HMRootUtilitySheet?
    @State private var didAttemptRestore = false
    @State private var localRestoreInFlight = false
    @State private var drawerCloseToken = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var taskNotifications: TaskNotificationCoordinator

    private var engineReady: Bool {
        if case .running(let record) = node.phase, record.engine?.state == "ready", node.launchURL != nil {
            return true
        }
        return false
    }

    private func handleScenePhaseChange(_ phase: ScenePhase) {
        if phase == .active {
            Task { @MainActor in await taskNotifications.refreshPermission() }
        }
        guard phase == .active, engineReady else { return }
        node.requestListenerCheck()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            await chat.reconnectAfterForeground()
            await refreshSelectedRemoteAfterForeground()
        }
    }

    /// 仅 App 在前台、无抽屉/全屏工具页/配对等覆盖层、且真正显示的就是该会话时抑制本地通知；
    /// 后台、锁屏、抽屉打开、其他会话/其他远程档案都照常提醒。
    private var visibleNotificationDestination: TaskNotificationDestination? {
        guard scenePhase == .active,
              !drawerPresented,
              utilitySheet == nil,
              addWorkspacePresentation == nil,
              linesProfileID == nil else { return nil }
        switch activeChat {
        case .local(let sessionID):
            guard chat.currentSessionID == sessionID else { return nil }
            return .local(sessionID: sessionID)
        case .remote(let profileID, let sessionID):
            guard registry.profiles.contains(where: { $0.id == profileID }),
                  activeRemoteRow?.id == sessionID else { return nil }
            return .remote(profileID: profileID, sessionID: sessionID)
        case nil:
            return nil
        }
    }

    private func syncVisibleNotificationDestination() {
        taskNotifications.updateVisibleDestination(visibleNotificationDestination)
    }

    @discardableResult
    @MainActor
    private func handlePendingNotificationTapIfNeeded() -> Bool {
        guard engineReady, let request = taskNotifications.consumePendingTapRequest() else { return false }
        didAttemptRestore = true
        switch request.destination {
        case .local(let sessionID):
            openLocalNotificationDestination(sessionID)
        case .remote(let profileID, let sessionID):
            openRemoteNotificationDestination(profileID: profileID, sessionID: sessionID)
        }
        return true
    }

    @MainActor
    private func openLocalNotificationDestination(_ sessionID: String) {
        didAttemptRestore = true
        cancelScheduledDrawerClose()
        selectedSource = .local
        Task { @MainActor in
            if !chat.isReady {
                for _ in 0..<50 {
                    try? await Task.sleep(for: .milliseconds(100))
                    if Task.isCancelled { return }
                    if chat.isReady { break }
                }
            }
            guard chat.isReady else {
                drawerPresented = true
                return
            }
            await chat.loadSessions()
            guard !Task.isCancelled else { return }
            guard chat.sessions.contains(where: { $0.id == sessionID && !chat.archivedSessionIDs.contains($0.id) }) else {
                drawerPresented = true
                return
            }
            selectLocalSession(sessionID)
        }
    }

    @MainActor
    private func openRemoteNotificationDestination(profileID: UUID, sessionID: String) {
        didAttemptRestore = true
        cancelScheduledDrawerClose()
        guard let profile = registry.profiles.first(where: { $0.id == profileID }) else {
            selectedSource = .local
            drawerPresented = true
            return
        }
        selectedSource = .remote(profileID: profileID)
        let state = registry.state(for: profileID)
        Task { @MainActor in
            await ensureLoaded(profile: profile)
            guard !Task.isCancelled else { return }
            guard state.status == .online, !state.needsRepair,
                  let row = state.sessions.first(where: { $0.id == sessionID }) else {
                drawerPresented = true
                return
            }
            selectRemoteSession(profile: profile, row: row)
        }
    }

    private func handleLocalSendingChange(from oldValue: Bool, to newValue: Bool) {
        guard oldValue, !newValue, let sessionID = chat.currentSessionID else { return }
        let title = chat.currentTitle
        let workspaceID = chat.workspaces.first(where: { $0.sessionIds.contains(sessionID) })?.id
        Task { @MainActor in
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, chat.currentSessionID == sessionID else { return }
            // 只有真正落定的一轮（turnEndedAt 已写入）才提醒；切换/重置导致的空结束不补发。
            guard let endedDate = chat.turnEndedAt else { return }
            let category: TaskNotificationCategory = chat.lastTurnFailed ? .failure : .completion
            let endedAt = endedDate.timeIntervalSince1970
            let eventKey = "local|\(sessionID)|\(category.rawValue)|\(endedAt)"
            taskNotifications.notify(category: category,
                                     destination: .local(sessionID: sessionID),
                                     title: title,
                                     workspaceID: workspaceID,
                                     eventKey: eventKey)
        }
    }

    private func handleLocalApprovalChange(from oldValue: String?, to newValue: String?) {
        guard oldValue == nil, let requestID = newValue, !requestID.isEmpty else { return }
        guard let sessionID = chat.currentSessionID else { return }
        let title = chat.currentTitle
        let workspaceID = chat.workspaces.first(where: { $0.sessionIds.contains(sessionID) })?.id
        taskNotifications.notify(category: .attention,
                                 destination: .local(sessionID: sessionID),
                                 title: title,
                                 workspaceID: workspaceID,
                                 eventKey: "local|\(sessionID)|attention|\(requestID)")
    }

    private func remoteWorkspaceID(profileID: UUID, sessionID: String) -> String? {
        let state = registry.state(for: profileID)
        let groups = state.combinedWorkspaceGroups.isEmpty ? state.workspaceGroups : state.combinedWorkspaceGroups
        return groups.first(where: { !$0.isUngrouped && $0.sessions.contains(where: { $0.id == sessionID }) })?.id
    }

    /// 远程会话信息头部用真实工作区 title/path；找不到真实工作区时返回 nil（由 RemoteChatView 回退真实 cwd）。
    private func remoteWorkspaceLocation(profileID: UUID, sessionID: String) -> HMSessionInfoLocation? {
        let state = registry.state(for: profileID)
        let groups = state.combinedWorkspaceGroups.isEmpty ? state.workspaceGroups : state.combinedWorkspaceGroups
        guard let group = groups.first(where: { !$0.isUngrouped && $0.sessions.contains(where: { $0.id == sessionID }) }) else {
            return nil
        }
        let item = state.workspaceItems.first(where: { $0.id == group.id })
        let title = (item?.title ?? group.title).trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPath = (item?.path ?? group.path).trimmingCharacters(in: .whitespacesAndNewlines)
        return HMSessionInfoLocation(title: title.isEmpty ? group.title : title,
                                     detail: rawPath.isEmpty ? nil : rawPath)
    }

    private func retryLocalConnection() {
        guard let launchURL = node.launchURL else { return }
        chat.retryConfigure(launchURL: launchURL)
    }

    private func refreshSelectedRemoteAfterForeground() async {
        guard case .remote(let id) = selectedSource,
              let profile = registry.profiles.first(where: { $0.id == id }) else { return }
        await loadAndProbe(profile: profile)
    }

    private func handleSelectedSourceChange(_ source: HMRootSource) {
        HMRootSourcePersistence.save(source)
        guard case .remote(let id) = source,
              let profile = registry.profiles.first(where: { $0.id == id }) else { return }
        Task { await loadAndProbe(profile: profile) }
    }

    private func handleProfileIDsChange(_ ids: [UUID]) {
        if case .remote(let id) = selectedSource, !ids.contains(id) {
            selectedSource = .local
        }
        if case .remote(let profileID, _) = activeChat, !ids.contains(profileID) {
            activeChat = nil
            activeRemoteRow = nil
            HMRootLastChatStore.save(nil)
            drawerPresented = true
        }
        if case .some(.remote(let profileID)) = addWorkspacePresentation, !ids.contains(profileID) {
            addWorkspacePresentation = nil
        }
    }

    var body: some View {
        Group {
            if engineReady {
                HMHalfDrawerContainer(isPresented: $drawerPresented, reducedMotion: reduceMotion) {
                    baseSessionPage
                } drawer: {
                    VStack(spacing: 0) {
                        HMRootHeaderView(chat: chat,
                                         registry: registry,
                                         selectedSource: $selectedSource,
                                         search: rootSearch,
                                         onOpenLines: { linesProfileID = $0 },
                                         onRetryLocal: { retryLocalConnection() })
                        Divider().background(HMColor.hairline)
                        HMRootContentView(chat: chat,
                                          registry: registry,
                                          source: selectedSource,
                                          search: rootSearch,
                                          metadata: metadata,
                                          onSelectLocalSession: { selectLocalSession($0) },
                                          onOpenAddWorkspace: { openAddWorkspaceForSelectedSource() },
                                          onOpenProviders: { utilitySheet = .providers },
                                          onOpenPairing: { utilitySheet = .pairing },
                                          onOpenExtensions: { utilitySheet = .extensions },
                                          onOpenSettings: { utilitySheet = .settings },
                                          onOpenRowRemote: { profile, row in selectRemoteSession(profile: profile, row: row) },
                                          onOpenRepair: { utilitySheet = .repairPairing($0) },
                                          onRetryRemote: { retrySelectedRemote() })
                    }
                }
            } else {
                LaunchStatusView(phase: node.phase)
            }
        }
        .onAppear {
            node.start()
            selectedSource = HMRootSourcePersistence.load(validProfileIDs: Set(registry.profiles.map(\.id)))
            Task { @MainActor in await taskNotifications.refreshPermission() }
            syncVisibleNotificationDestination()
            if taskNotifications.hasPendingTapRequest {
                didAttemptRestore = true
                _ = handlePendingNotificationTapIfNeeded()
            } else {
                prepareRestoreIfNeeded()
            }
        }
        .onChange(of: node.launchURL) { value in
            if let value { chat.configure(launchURL: value) }
        }
        .onChange(of: chat.isReady) { _, ready in
            if ready {
                if !handlePendingNotificationTapIfNeeded() {
                    prepareRestoreIfNeeded()
                }
            }
        }
        .onChange(of: engineReady) { _, ready in
            if ready {
                if taskNotifications.hasPendingTapRequest {
                    didAttemptRestore = true
                    _ = handlePendingNotificationTapIfNeeded()
                } else if !didAttemptRestore {
                    prepareRestoreIfNeeded()
                }
            }
        }
        .onChange(of: chat.sessions) { _, _ in
            if !didAttemptRestore { prepareRestoreIfNeeded() }
        }
        .onChange(of: chat.isSending) { oldValue, newValue in
            handleLocalSendingChange(from: oldValue, to: newValue)
        }
        .onChange(of: chat.pendingApproval?.requestId) { oldValue, newValue in
            handleLocalApprovalChange(from: oldValue, to: newValue)
        }
        .onChange(of: scenePhase) { phase in
            handleScenePhaseChange(phase)
        }
        .onChange(of: visibleNotificationDestination) { _, destination in
            taskNotifications.updateVisibleDestination(destination)
        }
        .onChange(of: taskNotifications.pendingTapRequest) { _, request in
            guard request != nil else { return }
            didAttemptRestore = true
            _ = handlePendingNotificationTapIfNeeded()
        }
        .onChange(of: selectedSource) { _, source in
            handleSelectedSourceChange(source)
        }
        .onChange(of: registry.profiles.map(\.id)) { _, ids in
            handleProfileIDsChange(ids)
        }
        .sheet(item: $addWorkspacePresentation) { presentation in
            addWorkspaceSheetContent(presentation)
        }
        .sheet(isPresented: Binding(get: { linesProfileID != nil },
                                   set: { if !$0 { linesProfileID = nil } })) {
            if let id = linesProfileID,
               let profile = registry.profiles.first(where: { $0.id == id }) {
                RemoteNetworkLinesSheet(profile: profile,
                                        registry: registry,
                                        state: registry.state(for: profile.id))
            }
        }
        .overlay {
            HMRootUtilityOverlay(selection: $utilitySheet, chat: chat, registry: registry)
        }
    }

    @ViewBuilder
    private var baseSessionPage: some View {
        if let activeChat {
            switch activeChat {
            case .local:
                ChatDetailView(chat: chat,
                               onOpenDrawer: { drawerPresented = true },
                               onSelectSession: { selectLocalSession($0) })
            case .remote(let profileID, let sessionID):
                if let profile = registry.profiles.first(where: { $0.id == profileID }),
                   let row = activeRemoteRow, row.id == sessionID {
                    NavigationStack {
                        RemoteChatView(profile: profile,
                                       session: row,
                                       drafts: remoteDrafts,
                                       onOpenDrawer: { drawerPresented = true },
                                       workspaceIDProvider: {
                                           remoteWorkspaceID(profileID: profile.id, sessionID: row.id)
                                       },
                                       remoteStateProvider: {
                                           registry.state(for: profile.id)
                                       },
                                       workspaceLocationProvider: {
                                           remoteWorkspaceLocation(profileID: profile.id, sessionID: row.id)
                                       },
                                       modelInputAllowedProvider: {
                                           registry.state(for: profile.id).permissionGranted("input") != false
                                       },
                                       onOpenRemoteSession: { child in
                                           selectRemoteSession(profile: profile, row: child)
                                       })
                            .id("\(profile.id.uuidString)|\(sessionID)")
                    }
                } else {
                    neutralBase
                }
            }
        } else {
            neutralBase
        }
    }

    private var neutralBase: some View {
        ZStack(alignment: .topLeading) {
            HMBackdrop()
            Button {
                HMHaptics.snap()
                drawerPresented = true
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .modifier(HMGlassCapsuleModifier())
            .buttonStyle(.plain)
            .padding(.top, 8)
            .padding(.leading, 12)
            .accessibilityLabel("打开会话抽屉")
        }
    }

    @MainActor
    private func prepareRestoreIfNeeded() {
        guard !didAttemptRestore else { return }
        if taskNotifications.hasPendingTapRequest {
            didAttemptRestore = true
            return
        }
        guard let record = HMRootLastChatStore.load() else {
            didAttemptRestore = true
            drawerPresented = true
            return
        }
        switch record {
        case .local(let sessionID):
            guard chat.isReady, !localRestoreInFlight else { return }
            localRestoreInFlight = true
            Task { @MainActor in
                defer { localRestoreInFlight = false }
                await finishLocalRestore(sessionID: sessionID)
            }
        case .remote(let profileID, let sessionID):
            didAttemptRestore = true
            guard let profile = registry.profiles.first(where: { $0.id == profileID }) else {
                drawerPresented = true
                return
            }
            selectedSource = .remote(profileID: profileID)
            Task { await restoreRemote(profile: profile, sessionID: sessionID) }
        }
    }

    @MainActor
    private func finishLocalRestore(sessionID: String) async {
        guard !didAttemptRestore else { return }
        guard chat.isReady else { return }
        cancelScheduledDrawerClose()
        await chat.loadSessions()
        guard !Task.isCancelled,
              chat.sessions.contains(where: { $0.id == sessionID && !chat.archivedSessionIDs.contains($0.id) }) else {
            didAttemptRestore = true
            HMRootLastChatStore.save(nil)
            drawerPresented = true
            return
        }
        await chat.switchSession(sessionID)
        guard !Task.isCancelled, chat.currentSessionID == sessionID else {
            didAttemptRestore = true
            drawerPresented = true
            return
        }
        didAttemptRestore = true
        let target = HMActiveChat.local(sessionID: sessionID)
        activeChat = target
        selectedSource = .local
        HMRootLastChatStore.save(target)
        // 恢复/通知回跳与手动选会话一致：先挂载新页完成首帧，再关闭抽屉弹簧。
        await closeDrawerAfterMountedPage(expected: target)
    }

    @MainActor
    private func restoreRemote(profile: ConnectionProfile, sessionID: String) async {
        cancelScheduledDrawerClose()
        await ensureLoaded(profile: profile)
        let state = registry.state(for: profile.id)
        guard !Task.isCancelled else { return }
        if state.status == .online, !state.needsRepair,
           !state.sessions.contains(where: { $0.id == sessionID }) {
            HMRootLastChatStore.save(nil)
        }
        guard !Task.isCancelled, state.status == .online, !state.needsRepair,
              let row = state.sessions.first(where: { $0.id == sessionID }) else {
            drawerPresented = true
            return
        }
        let target = HMActiveChat.remote(profileID: profile.id, sessionID: sessionID)
        activeRemoteRow = row
        activeChat = target
        selectedSource = .remote(profileID: profile.id)
        HMRootLastChatStore.save(target)
        await closeDrawerAfterMountedPage(expected: target)
    }

    /// 单一等待入口：若已有 load 在途则等待结束，避免 guard !isLoading 静默丢弃导致误判离线。
    @MainActor
    private func ensureLoaded(profile: ConnectionProfile) async {
        let state = registry.state(for: profile.id)
        if !state.isLoading && state.status != .connecting {
            await state.load(profile: profile)
        }
        if state.isLoading || state.status == .connecting {
            for _ in 0..<120 {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                if !state.isLoading && state.status != .connecting { break }
            }
        }
    }

    @MainActor
    private func loadAndProbe(profile: ConnectionProfile) async {
        await ensureLoaded(profile: profile)
        let state = registry.state(for: profile.id)
        guard state.status == .online else { return }
        await state.probeCurrentLine(profile: profile)
    }

    private func retrySelectedRemote() {
        guard case .remote(let id) = selectedSource,
              let profile = registry.profiles.first(where: { $0.id == id }) else { return }
        Task { await loadAndProbe(profile: profile) }
    }

    /// 根页左下「新建工作区」按当前来源分流：本机走本地 AddWorkspaceView，远程只走远程专用 Sheet，绝不回落本机。
    private func openAddWorkspaceForSelectedSource() {
        switch selectedSource {
        case .local:
            addWorkspacePresentation = .local
        case .remote(let profileID):
            guard registry.profiles.contains(where: { $0.id == profileID }) else { return }
            addWorkspacePresentation = .remote(profileID: profileID)
        }
    }

    @ViewBuilder
    private func addWorkspaceSheetContent(_ presentation: HMRootAddWorkspacePresentation) -> some View {
        switch presentation {
        case .local:
            AddWorkspaceView(chat: chat)
        case .remote(let profileID):
            if let profile = registry.profiles.first(where: { $0.id == profileID }) {
                RemoteAddWorkspaceSheet(profile: profile,
                                        state: registry.state(for: profile.id))
            } else {
                Color.clear
            }
        }
    }

    @MainActor
    private func cancelScheduledDrawerClose() {
        drawerCloseToken &+= 1
    }

    /// 新聊天页先在抽屉仍打开时挂载并完成首帧布局，再启动抽屉关闭弹簧；
    /// 避免 activeChat 切换 / RemoteChatView 首次重建与 spring 同帧争主线程。
    @MainActor
    private func closeDrawerAfterMountedPage(expected: HMActiveChat) async {
        drawerCloseToken &+= 1
        let token = drawerCloseToken
        guard drawerPresented else { return }
        // 两次 yield + 主队列下一轮 + 约两帧，只做极短调度，不等待网络结果。
        await Task.yield()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        await Task.yield()
        do {
            try await Task.sleep(for: .milliseconds(32))
        } catch {
            return
        }
        guard !Task.isCancelled, token == drawerCloseToken,
              activeChat == expected, drawerPresented else { return }
        drawerPresented = false
    }

    private func selectLocalSession(_ id: String) {
        guard !id.isEmpty else { return }
        didAttemptRestore = true
        cancelScheduledDrawerClose()
        Task { @MainActor in
            await chat.switchSession(id)
            guard !Task.isCancelled, chat.currentSessionID == id else {
                drawerPresented = true
                return
            }
            let target = HMActiveChat.local(sessionID: id)
            activeChat = target
            selectedSource = .local
            HMRootLastChatStore.save(target)
            await closeDrawerAfterMountedPage(expected: target)
        }
    }

    private func selectRemoteSession(profile: ConnectionProfile, row: RemoteSessionRow) {
        didAttemptRestore = true
        cancelScheduledDrawerClose()
        let target = HMActiveChat.remote(profileID: profile.id, sessionID: row.id)
        activeRemoteRow = row
        activeChat = target
        selectedSource = .remote(profileID: profile.id)
        HMRootLastChatStore.save(target)
        Task { @MainActor in
            await closeDrawerAfterMountedPage(expected: target)
        }
    }
}

private enum HMRootAddWorkspacePresentation: Identifiable {
    case local
    case remote(profileID: UUID)

    var id: String {
        switch self {
        case .local: return "local"
        case .remote(let profileID): return "remote-\(profileID.uuidString)"
        }
    }
}

enum HMRootUtilitySheet: Identifiable, Equatable {
    case pairing
    case repairPairing(UUID)
    case extensions
    case settings
    case providers

    var id: String {
        switch self {
        case .pairing: return "pairing"
        case .repairPairing(let id): return "repair-\(id.uuidString)"
        case .extensions: return "extensions"
        case .settings: return "settings"
        case .providers: return "providers"
        }
    }

    @ViewBuilder
    func page(chat: ConversationStore, registry: ConnectionRegistry) -> some View {
        switch self {
        case .pairing: AIHubPairingSheet(registry: registry)
        case .repairPairing(let id): AIHubPairingSheet(registry: registry, repairProfileID: id)
        case .extensions: ExtensionsView(chat: chat)
        case .settings: SettingsView(chat: chat)
        case .providers: RootProvidersPage(chat: chat)
        }
    }
}

/// 从无模型提示卡直达「模型与供应商」：复用设置详情页内容，带左侧返回按钮，不需要先进入设置中心。
struct RootProvidersPage: View {
    @ObservedObject var chat: ConversationStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hmDismissScreenAction) private var dismissScreen

    var body: some View {
        NavigationStack {
            SettingsModelProvidersPage(chat: chat)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("返回", systemImage: "chevron.backward") {
                            HMHaptics.tap()
                            if let dismissScreen { dismissScreen() } else { dismiss() }
                        }
                        .accessibilityLabel("关闭模型与供应商")
                    }
                }
                .hmEnableInteractivePop()
        }
        .tint(HMColor.accent)
        .hmInteractiveDismissOnSwipe()
    }
}

/// 扩展 / 设置 / 供应商页的自管全屏右侧推入覆盖层（参考 OpenCode `SettingsPresentation`）：
/// 从右侧滑入、向右滑出，背景压暗且拦截底层点击；底层根/会话始终挂载。
/// Reduce Motion 用淡入淡出；`hmDismissScreenAction` 与右滑手势、返回按钮共用同一次退出动画。
private struct HMRootUtilityOverlay: View {
    @Binding var selection: HMRootUtilitySheet?
    let chat: ConversationStore
    let registry: ConnectionRegistry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var mounted: HMRootUtilitySheet?
    @State private var progress: CGFloat = 0
    @State private var unmountToken = UUID()

    var body: some View {
        GeometryReader { geo in
            if mounted != nil {
                ZStack {
                    // 压暗 + 拦截底层触摸；底层根与会话不卸载。
                    Color.black
                        .opacity(reduceMotion ? 0 : 0.12 * progress)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { }
                    if let mounted {
                        mounted.page(chat: chat, registry: registry)
                            .environment(\.hmDismissScreenAction, dismissOverlay)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .offset(x: reduceMotion ? 0 : geo.size.width * (1 - progress))
                            .opacity(reduceMotion ? progress : 1)
                            .accessibilityAddTraits(.isModal)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .onChange(of: selection, initial: true) { _, next in
            handleSelection(next)
        }
    }

    private func handleSelection(_ next: HMRootUtilitySheet?) {
        if let next {
            unmountToken = UUID()
            // 先挂载在屏幕右侧外（progress = 0），下一拍再推进，避免首帧闪在左侧或原位。
            progress = 0
            mounted = next
            Task { @MainActor in
                await Task.yield()
                self.open()
            }
        } else {
            close()
        }
    }

    private func open() {
        guard mounted != nil, selection != nil else { return }
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.32, dampingFraction: 0.92)) {
            progress = 1
        }
    }

    /// 返回按钮与右滑手势共用的退出入口：先向右滑出，再清 selection 并卸载。
    private func dismissOverlay() {
        guard selection != nil else { return }
        selection = nil
    }

    private func close() {
        guard mounted != nil else { return }
        let token = UUID()
        unmountToken = token
        withAnimation(reduceMotion ? .easeOut(duration: 0.18) : .easeOut(duration: 0.22)) {
            progress = 0
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 200 : 240))
            guard unmountToken == token, selection == nil else { return }
            mounted = nil
        }
    }
}
struct ChatDetailView: View {
    @ObservedObject var chat: ConversationStore
    var onOpenDrawer: (() -> Void)? = nil
    var onSelectSession: ((String) -> Void)? = nil
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var taskNotificationPreferences: TaskNotificationPreferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @State private var activeSheet: ChatDetailSheet?
    @State private var headerPanel: HMChatHeaderPanel?
    @State private var showModelSheet = false
    @State private var pendingPermissionChoice: PermissionOption?
    @State private var permissionActionToken = 0
    @State private var pendingPermission: PermissionOption?
    @State private var pendingInfoFollowUp: LocalSessionInfoFollowUp?
    @State private var infoFollowUpToken = 0
    @State private var infoNotice: String?
    @State private var infoNoticeToken = 0
    @State private var pendingJumpMessageID: UUID?
    @State private var localTurnJumpTask: Task<Void, Never>?
    @State private var turnJumpError: String?

    private enum ChatDetailSheet: Identifiable, Equatable {
        case workbench
        case turnNavigation
        case sessionInfo

        var id: String {
            switch self {
            case .workbench: return "workbench"
            case .turnNavigation: return "turnNavigation"
            case .sessionInfo: return "sessionInfo"
            }
        }
    }

    private enum LocalSessionInfoFollowUp: Equatable {
        case model
    }

    private var presetTitle: String {
        HMPresetDisplay.name(for: chat.selectedPreset,
                             officialName: chat.agentPresets.first(where: { $0.id == chat.selectedPreset })?.name)
    }

    private var identitySymbol: String {
        switch chat.selectedPreset {
        case "standard": return "sparkles"
        case "chat": return "bubble.left.fill"
        default: return "square.stack"
        }
    }

    private var statusText: String {
        if chat.isSending {
            return chat.pendingApproval != nil ? "等待你的批准" : "正在生成"
        }
        if let model = chat.selectedModel { return "\(presetTitle) · \(model.name)" }
        return presetTitle
    }

    var body: some View {
        let _ = taskNotificationPreferences.masterEnabled
        ZStack(alignment: .top) {
            HMBackdrop()
            ChatView(
                store: chat,
                onOpenModePanel: { openHeaderPanel(.mode) },
                onOpenPermissionPanel: { openHeaderPanel(.permission) },
                onOpenModelPanel: { showModelSheet = true },
                topContentInset: 56,
                jumpMessageID: $pendingJumpMessageID,
                externalPanelPresented: showModelSheet
            )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HMChatHeaderBackdrop()
            chatHeader
            if let infoNotice {
                HMNotice(text: infoNotice, tone: .success, icon: "checkmark.circle.fill")
                    .padding(.horizontal, 16)
                    .padding(.top, 58)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .zIndex(9)
            }
            if let panel = headerPanel {
                Color.black.opacity(0.07)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { closeHeaderPanel() }
                    .transition(.opacity)
                    .zIndex(10)

                VStack(spacing: 0) {
                    headerPanelView(panel)
                }
                .contentShape(Rectangle())
                .padding(.top, 56)
                .frame(maxWidth: .infinity, alignment: .top)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                .zIndex(11)
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .onDisappear {
            headerPanel = nil
            showModelSheet = false
            pendingInfoFollowUp = nil
            infoFollowUpToken &+= 1
            activeSheet = nil
            infoNotice = nil
            localTurnJumpTask?.cancel()
            localTurnJumpTask = nil
            pendingJumpMessageID = nil
            turnJumpError = nil
        }
        .sheet(item: $activeSheet, onDismiss: { handleSheetDismiss() }) { sheet in
            chatDetailSheetContent(sheet)
        }
        .sheet(isPresented: $showModelSheet) {
            ModelPanelView(store: chat) {
                showModelSheet = false
            }
        }
        .alert("无法跳转到该轮", isPresented: Binding(get: { turnJumpError != nil }, set: { if !$0 { turnJumpError = nil } })) {
            Button("好", role: .cancel) { turnJumpError = nil }
        } message: {
            Text(turnJumpError ?? "")
        }
        .confirmationDialog("切换权限模式？", isPresented: Binding(get: { pendingPermission != nil }, set: { if !$0 { pendingPermission = nil } }), titleVisibility: .visible) {
            if let option = pendingPermission {
                Button("确认切换到「\(option.name)」") {
                    let value = option.value
                    pendingPermission = nil
                    Task { await chat.setPermission(value) }
                }
                Button("取消", role: .cancel) { pendingPermission = nil }
            }
        } message: {
            Text("更高权限可能允许模型修改工作区之外的文件或执行更多操作，请确认。")
        }
    }

    // MARK: 标题胶囊锚定浮层（不参与页面 VStack 高度）

    @ViewBuilder
    private func headerPanelView(_ panel: HMChatHeaderPanel) -> some View {
        switch panel {
        case .menu:
            headerMenuCard
        case .mode:
            HMChatModePanel(store: chat) {
                closeHeaderPanel()
            }
        case .permission:
            HMChatPermissionPanel(
                options: chat.permissionOptions,
                selectedValue: chat.currentPermission,
                currentName: chat.currentPermissionDisplayName,
                onSelect: { option in
                    chooseHeaderPermission(option)
                },
                onClose: {
                    closeHeaderPanel()
                }
            )
        }
    }

    private func openHeaderPanel(_ panel: HMChatHeaderPanel) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            headerPanel = panel
        }
    }

    private func closeHeaderPanel() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            headerPanel = nil
        }
    }

    private func toggleHeaderMenu() {
        if headerPanel == .menu {
            closeHeaderPanel()
        } else {
            openHeaderPanel(.menu)
        }
    }

    /// 权限浮层先收起，再把选项交给原 pendingPermissionChoice → handlePendingPermissionChoice 链路。
    /// 稍作延迟让 confirmationDialog 在浮层退场后呈现；token 丢弃过期回调，避免连点重入。
    private func chooseHeaderPermission(_ option: PermissionOption) {
        pendingPermissionChoice = option
        permissionActionToken &+= 1
        let token = permissionActionToken
        closeHeaderPanel()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            guard token == permissionActionToken else { return }
            handlePendingPermissionChoice()
        }
    }

    private func handlePendingPermissionChoice() {
        guard let option = pendingPermissionChoice else { return }
        pendingPermissionChoice = nil
        if option.value == "danger-full-access" || option.value == "auto" {
            pendingPermission = option
        } else {
            Task { await chat.setPermission(option.value) }
        }
    }

    /// 三列对称：左圆形返回 / 中真正居中玻璃胶囊 / 右圆形工作台；点胶囊弹单层玻璃操作卡片。
    private var chatHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            HMGlassChromeButton(systemName: "line.3.horizontal",
                                label: onOpenDrawer != nil ? "打开会话抽屉" : "返回侧边栏") {
                if let onOpenDrawer {
                    HMHaptics.snap()
                    onOpenDrawer()
                } else {
                    HMHaptics.tap()
                    dismiss()
                }
            }

            Button {
                HMHaptics.tap()
                presentSheet(.sessionInfo)
            } label: {
                VStack(spacing: 1) {
                    HStack(spacing: 4) {
                        Text(chat.currentTitle)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(HMColor.textTertiary)
                    }
                    Text(statusText)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .frame(height: 44)
                .modifier(HMGlassCapsuleModifier())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(chat.currentTitle)，\(statusText)，轻点打开会话信息")
            .accessibilityHint("查看状态、模型、文件与会话操作")
            .frame(maxWidth: 300)
            .frame(maxWidth: .infinity, alignment: .center)

            if chat.isReady && chat.capabilities.canOpenWorkbench {
                HMGlassChromeButton(systemName: "rectangle.3.group", label: "控制台/工作台") {
                    HMHaptics.tap()
                    presentSheet(.workbench)
                }
            } else {
                Color.clear
                    .frame(width: 44, height: 44)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .frame(maxWidth: 900)
        .frame(maxWidth: .infinity)
    }

    private var headerMenuCard: some View {
        HMChatMenuCard {
            HMChatMenuRow(icon: "cpu", title: "选择模型", value: chat.selectedModel?.name ?? "选择模型") {
                showModelSheet = true
            }
            if chat.selectedPreset != "chat" {
                HMDivider(leadingInset: 14)
                HMChatMenuRow(icon: "checkmark.shield", title: "Agent 权限", value: chat.currentPermissionDisplayName) {
                    openHeaderPanel(.permission)
                }
            }
            HMDivider(leadingInset: 14)
            HMChatMenuRow(icon: "list.bullet",
                          title: "轮次导航",
                          hint: "搜索并跳转到指定轮次") {
                HMHaptics.tap()
                closeHeaderPanel()
                presentSheet(.turnNavigation)
            }
        }
    }

    // MARK: 会话信息 Sheet（标题胶囊点击）

    @ViewBuilder
    private func chatDetailSheetContent(_ sheet: ChatDetailSheet) -> some View {
        switch sheet {
        case .workbench:
            WorkbenchView(store: chat)
        case .turnNavigation:
            TurnNavigationSheet(source: .local(chat.turnOutline)) { entry, _ in
                beginLocalTurnJump(entry)
            }
        case .sessionInfo:
            HMSessionInfoSheet(model: localSessionInfoModel, actions: localSessionInfoActions)
        }
    }

    private func presentSheet(_ sheet: ChatDetailSheet) {
        infoFollowUpToken &+= 1
        pendingInfoFollowUp = nil
        headerPanel = nil
        activeSheet = sheet
    }

    private func handleSheetDismiss() {
        guard let followUp = pendingInfoFollowUp else { return }
        pendingInfoFollowUp = nil
        infoFollowUpToken &+= 1
        let token = infoFollowUpToken
        switch followUp {
        case .model:
            // 等会话信息 Sheet 完全收起后再打开模型 sheet，避免 presenting-while-dismissing。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                guard token == infoFollowUpToken else { return }
                showModelSheet = true
            }
        }
    }

    private func showInfoNotice(_ text: String) {
        infoNoticeToken &+= 1
        let token = infoNoticeToken
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            infoNotice = text
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            guard token == infoNoticeToken else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { infoNotice = nil }
        }
    }

    private var currentLocalSessionRow: SessionRow? {
        guard let id = chat.currentSessionID else { return nil }
        return chat.sessions.first(where: { $0.id == id })
    }

    private func localSessionLocation(row: SessionRow?, sessionID: String?) -> HMSessionInfoLocation {
        if let sessionID,
           let workspace = chat.workspaces.first(where: { $0.sessionIds.contains(sessionID) }) {
            let workspacePath = workspace.path.trimmingCharacters(in: .whitespacesAndNewlines)
            let cwd = row?.cwd?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let detail = workspacePath.isEmpty ? (cwd.isEmpty ? nil : cwd) : workspacePath
            return HMSessionInfoLocation(title: workspace.title, detail: detail)
        }
        if let raw = row?.cwd?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let name = URL(fileURLWithPath: raw).lastPathComponent
            return HMSessionInfoLocation(title: name.isEmpty ? "本机" : name, detail: raw)
        }
        if let defaultID = chat.workspaceForNewSession,
           let workspace = chat.workspaces.first(where: { $0.id == defaultID }) {
            return HMSessionInfoLocation(title: workspace.title,
                                         detail: workspace.path.isEmpty ? nil : workspace.path)
        }
        return HMSessionInfoLocation(title: "本机", detail: nil)
    }

    private var localSessionInfoModel: HMSessionInfoModel {
        let sessionID = chat.currentSessionID
        let row = currentLocalSessionRow
        let status: HMSessionInfoStatus
        if chat.pendingApproval != nil {
            status = .attention
        } else if chat.isSending || row?.running == true {
            status = .running
        } else {
            status = .idle
        }

        let hasSessionID = sessionID != nil
        let running = chat.isSending || row?.running == true
        let scope = SessionLocalScope.local
        let isPinned = sessionID.map { chat.pinnedSessionIDs.contains($0) } ?? false
        let isMuted = sessionID.map { taskNotificationPreferences.isSessionMuted(scope: scope, sessionID: $0) } ?? false
        let alwaysNotify = sessionID.map { taskNotificationPreferences.isSessionAlwaysNotify(scope: scope, sessionID: $0) } ?? false

        let canFork = hasSessionID && chat.capabilities.supportsSessionFork && !running
        let forkBlockedReason: String?
        if !hasSessionID {
            forkBlockedReason = "新会话保存后可分叉"
        } else if !chat.capabilities.supportsSessionFork {
            forkBlockedReason = "当前引擎不支持分叉会话"
        } else if running {
            forkBlockedReason = "正在生成，停止后可分叉并打开新会话"
        } else {
            forkBlockedReason = nil
        }

        let modelBlockedReason: String?
        if !chat.capabilities.canSelectModel {
            modelBlockedReason = "当前引擎不支持切换模型"
        } else if !chat.isReady {
            modelBlockedReason = "本机引擎尚未就绪，暂时无法切换模型"
        } else {
            modelBlockedReason = nil
        }

        let canTrash = hasSessionID && chat.capabilities.supportsSessionDelete
        let trashBlockedReason: String? = running ? "该会话正在运行，请先停止后再删除。" : nil
        let trimmedTitle = chat.currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        return HMSessionInfoModel(
            title: trimmedTitle.isEmpty ? "未命名会话" : trimmedTitle,
            status: status,
            location: localSessionLocation(row: row, sessionID: sessionID),
            isRemote: false,
            modelTitle: chat.selectedModel?.name ?? "尚未选择模型",
            modelBlockedReason: modelBlockedReason,
            canOpenModel: modelBlockedReason == nil,
            isPinned: isPinned,
            canPin: hasSessionID,
            pinBlockedReason: hasSessionID ? nil : "新会话保存后可置顶",
            canFork: canFork,
            forkBlockedReason: canFork ? nil : forkBlockedReason,
            isMuted: isMuted,
            alwaysNotify: alwaysNotify,
            canChangeNotification: hasSessionID,
            notificationMasterEnabled: taskNotificationPreferences.masterEnabled,
            canTrash: canTrash,
            trashBlockedReason: canTrash ? trashBlockedReason : nil,
            media: SessionMediaSnapshot(messages: chat.messages, isRemote: false),
            permissionValue: chat.currentPermission,
            permissionName: chat.currentPermissionDisplayName,
            permissionOptions: chat.permissionOptions
        )
    }

    private var localSessionInfoActions: HMSessionInfoActions {
        let sessionID = chat.currentSessionID
        let scope = SessionLocalScope.local
        var actions = HMSessionInfoActions()
        actions.openModel = { pendingInfoFollowUp = .model }
        if let sessionID {
            actions.togglePin = {
                let target = !chat.pinnedSessionIDs.contains(sessionID)
                await chat.setPinned(id: sessionID, pinned: target)
                let achieved = chat.pinnedSessionIDs.contains(sessionID)
                if achieved == target {
                    return .success(notice: target ? "已置顶该会话" : "已取消置顶", dismiss: false)
                }
                let message = chat.errorText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return .failure(message.isEmpty ? "置顶操作失败" : message)
            }
            actions.fork = {
                let row = chat.sessions.first(where: { $0.id == sessionID })
                if chat.isSending || row?.running == true {
                    return .failure("正在生成，请先停止后再分叉。")
                }
                guard let child = await chat.forkSession(id: sessionID) else {
                    let message = chat.errorText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    return .failure(message.isEmpty ? "分叉失败" : message)
                }
                await chat.switchSession(child)
                guard chat.currentSessionID == child else {
                    let message = chat.errorText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    return .failure(message.isEmpty ? "分叉已创建，但切换新会话失败" : message)
                }
                onSelectSession?(child)
                showInfoNotice("已分叉并打开新会话")
                return .success(notice: nil, dismiss: true)
            }
            actions.setMuted = { muted in
                taskNotificationPreferences.setSessionMuted(muted, scope: scope, sessionID: sessionID)
            }
            actions.setAlwaysNotify = { enabled in
                taskNotificationPreferences.setSessionAlwaysNotify(enabled, scope: scope, sessionID: sessionID)
            }
            actions.trash = {
                let row = chat.sessions.first(where: { $0.id == sessionID })
                if chat.isSending || row?.running == true {
                    return .failure("该会话正在运行，请先停止后再删除。")
                }
                let fallbackTitle = row?.title ?? chat.currentTitle
                do {
                    let outcome = try await chat.moveSessionToTrash(id: sessionID)
                    let resolvedTitle = outcome.title ?? fallbackTitle
                    showInfoNotice("已将「\(resolvedTitle)」移入回收站（可恢复）。")
                    return .success(notice: nil, dismiss: true)
                } catch {
                    return .failure(error.localizedDescription)
                }
            }
        }
        actions.setPermission = { value in
            guard chat.isReady else { return .failure("本机引擎尚未就绪，暂时无法切换权限。") }
            await chat.setPermission(value)
            if chat.currentPermission == value {
                let name = chat.permissionOptions.first(where: { $0.value == value })?.name ?? value
                return .success(notice: "已切换到「\(name)」", dismiss: false)
            }
            let message = chat.errorText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .failure(message.isEmpty ? "切换权限失败，请重试" : message)
        }
        return actions
    }

    private func beginLocalTurnJump(_ entry: TurnOutlineEntry) {
        localTurnJumpTask?.cancel()
        pendingJumpMessageID = nil
        turnJumpError = nil
        localTurnJumpTask = Task { @MainActor in
            do {
                let id = try await chat.jumpToTurn(entry)
                guard !Task.isCancelled else { return }
                pendingJumpMessageID = id
            } catch is CancellationError {
                return
            } catch let jumpError {
                guard !Task.isCancelled else { return }
                // 行点击先收起 sheet；等 dismiss 动画退出后再弹系统 alert，避免“presenting while dismissing”。
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                guard !Task.isCancelled else { return }
                turnJumpError = jumpError.localizedDescription
            }
        }
    }
}

// MARK: - 本机侧边栏（整页）

private enum LocalWorkspacePrompt: Identifiable {
    case rename(workspaceID: String, title: String)
    case addDirectoryUnsupported
    case delete(workspaceID: String, title: String)

    var id: String {
        switch self {
        case .rename(let id, _): return "workspace-rename-\(id)"
        case .addDirectoryUnsupported: return "workspace-add-directory-unsupported"
        case .delete(let id, _): return "workspace-delete-\(id)"
        }
    }
}

/// LocalSidebarPage 单一 alert 调度：会话重命名 / 运行中归档确认 / 工作区重命名、添加目录、删除共用同一 alert。
private enum LocalSidebarAlert: Identifiable {
    case renameSession(SessionRow)
    case archiveRunningSession(SessionRow)
    case workspace(LocalWorkspacePrompt)

    var id: String {
        switch self {
        case .renameSession(let row): return "rename-session-\(row.id)"
        case .archiveRunningSession(let row): return "archive-session-\(row.id)"
        case .workspace(let prompt): return "workspace-\(prompt.id)"
        }
    }
}

struct LocalSidebarPage: View {
    @ObservedObject var chat: ConversationStore
    let onOpenChat: (String) -> Void
    @Binding var query: String
    @Binding var searchIDs: Set<String>?
    @ObservedObject var metadata: SessionLocalMetadataStore
    let metadataScope: String
    let archivedFilter: HMRootArchivedFilter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var taskNotificationPreferences: TaskNotificationPreferences
    @State private var activeAlert: LocalSidebarAlert?
    @State private var renameText = ""
    @State private var deletePrompt: SidebarDeletePrompt?
    @State private var deleteNotice: SidebarNotice?
    @State private var deleteInProgressID: String?
    @State private var deleteNoticeToken = 0
    @State private var pendingSessionMenuAction: PendingSessionMenuAction?
    @State private var sessionMenuActionToken = 0
    @State private var tagEditorTarget: SessionTagEditorTarget?
    @State private var taskNotificationTarget: TaskNotificationTargetContext?
    @State private var taskNotificationRequestToken = 0
    @State private var pendingWorkspacePrompt: LocalWorkspacePrompt?
    @State private var workspacePromptToken = 0
    @State private var workspacePromptText = ""
    @State private var collapsedWorkspaceIDs: Set<String> = Set(
        UserDefaults.standard.stringArray(forKey: "harness-mobile.sidebar.collapsed-workspaces.v1") ?? []
    )

    private var isSearching: Bool {
        searchIDs != nil || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func isWorkspaceCollapsed(_ id: String) -> Bool {
        if isSearching { return false }
        return collapsedWorkspaceIDs.contains(id)
    }

    private func toggleWorkspaceCollapsed(_ id: String) {
        HMHaptics.select()
        if collapsedWorkspaceIDs.contains(id) { collapsedWorkspaceIDs.remove(id) }
        else { collapsedWorkspaceIDs.insert(id) }
        UserDefaults.standard.set(Array(collapsedWorkspaceIDs).sorted(), forKey: "harness-mobile.sidebar.collapsed-workspaces.v1")
    }

    private var visibleSessions: [SessionRow] {
        let parsed = SessionSearchQuery(rawQuery: query)
        let hasSearch = !parsed.isEmpty || searchIDs != nil
        let workspaceTitles = hasSearch ? workspaceTitleBySessionID : [:]
        return chat.sessions.filter { row in
            let archived = chat.archivedSessionIDs.contains(row.id)
            switch archivedFilter {
            case .hidden:
                if archived { return false }
            case .showAll:
                break
            case .onlyArchived:
                if !archived { return false }
            }
            guard hasSearch else { return true }
            // # 标签筛选只走本地精确标签 + 普通词匹配，不叠加/不等价于服务端 searchIDs。
            if parsed.hasTagFilter {
                let tags = metadata.tags(scope: metadataScope, sessionID: row.id)
                return parsed.matches(title: row.title,
                                      workspaceTitle: workspaceTitles[row.id],
                                      tags: tags)
            }
            if parsed.isEmpty {
                guard let searchIDs else { return true }
                return searchIDs.contains(row.id)
            }
            let tags = metadata.tags(scope: metadataScope, sessionID: row.id)
            let localMatch = parsed.matches(title: row.title,
                                            workspaceTitle: workspaceTitles[row.id],
                                            tags: tags)
            // 服务端全文命中只作并集补充，不能隐藏标题/工作区/标签本地命中。
            if let searchIDs {
                return searchIDs.contains(row.id) || localMatch
            }
            return localMatch
        }
    }

    /// 搜索时把每个会话的真实工作区标题纳入普通词匹配（置顶/归档行仍按归属工作区）。
    private var workspaceTitleBySessionID: [String: String] {
        var titles: [String: String] = [:]
        for workspace in chat.workspaces {
            for sessionID in workspace.sessionIds where titles[sessionID] == nil {
                titles[sessionID] = workspace.title
            }
        }
        return titles
    }

    private func sessions(in workspace: WorkspaceRow) -> [SessionRow] {
        let ids = Set(workspace.sessionIds)
        let pinned = Set(pinnedRows.map(\.id))
        return visibleSessions.filter { ids.contains($0.id) && !pinned.contains($0.id) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private var orphanSessions: [SessionRow] {
        let known = Set(chat.workspaces.flatMap { $0.sessionIds })
        let pinned = Set(pinnedRows.map(\.id))
        return visibleSessions.filter { !known.contains($0.id) && !pinned.contains($0.id) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// 仅显示已归档：只保留含归档行的工作区组，避免空壳文件夹；置顶工作区按置顶顺序排前，其余保持原顺序。
    private var displayedWorkspaces: [WorkspaceRow] {
        let filtered: [WorkspaceRow]
        if archivedFilter == .onlyArchived {
            filtered = chat.workspaces.filter { !sessions(in: $0).isEmpty }
        } else {
            filtered = chat.workspaces
        }
        let pinnedIDs = metadata.pinnedWorkspaceIDs(scope: metadataScope)
        guard !pinnedIDs.isEmpty else { return filtered }
        let byID = Dictionary(filtered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var ordered: [WorkspaceRow] = []
        var used = Set<String>()
        for workspaceID in pinnedIDs where SessionLocalScope.isPinnableWorkspaceID(workspaceID) {
            guard let workspace = byID[workspaceID], used.insert(workspaceID).inserted else { continue }
            ordered.append(workspace)
        }
        for workspace in filtered where used.insert(workspace.id).inserted {
            ordered.append(workspace)
        }
        return ordered
    }

    private func isWorkspacePinned(_ id: String) -> Bool {
        metadata.isPinned(workspaceID: id, scope: metadataScope)
    }

    private var showsOrphanSection: Bool {
        switch archivedFilter {
        case .onlyArchived:
            return !orphanSessions.isEmpty
        case .hidden, .showAll:
            return !orphanSessions.isEmpty || chat.workspaces.isEmpty
        }
    }

    /// 全局「已置顶」：沿用 chat.pinnedSessionIDs 顺序；归档行不参与置顶，工作区组不重复。
    private var pinnedRows: [SessionRow] {
        let byID = Dictionary(visibleSessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        return chat.pinnedSessionIDs.compactMap { id in
            guard seen.insert(id).inserted,
                  !chat.archivedSessionIDs.contains(id) else { return nil }
            return byID[id]
        }
    }

    var body: some View {
        ZStack {
            HMBackdrop()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let deleteNotice {
                        deleteNoticeBanner(deleteNotice)
                    }

                    if !pinnedRows.isEmpty {
                        pinnedSection
                    }

                    ForEach(displayedWorkspaces) { workspace in
                        workspaceSection(workspace)
                    }

                    if showsOrphanSection {
                        orphanSection
                    }

                    if archivedFilter == .onlyArchived && visibleSessions.isEmpty {
                        emptyHint(isSearching ? "没有匹配的已归档会话" : "暂无已归档会话")
                    }
                }
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.top, 6)
                .padding(.bottom, 28)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onAppear { Task { await chat.loadSessions() } }
        .sheet(item: $deletePrompt) { prompt in
            SessionDeleteConfirmSheet(title: prompt.session.title,
                                      isCurrent: prompt.session.id == chat.currentSessionID,
                                      onConfirm: {
                                          deletePrompt = nil
                                          Task { await performDelete(prompt.session, permanent: true) }
                                      })
        }
        .alert(sidebarAlertTitle(activeAlert),
               isPresented: Binding(get: { activeAlert != nil },
                                    set: { if !$0 { activeAlert = nil } }),
               presenting: activeAlert) { alert in
            sidebarAlertActions(alert)
        } message: { alert in
            Text(sidebarAlertMessage(alert))
        }
        .sheet(item: $tagEditorTarget) { target in
            SessionTagEditorSheet(target: target,
                                  initialTags: metadata.tags(scope: target.scope, sessionID: target.sessionID),
                                  onSave: { tags in
                metadata.setTags(tags, scope: target.scope, sessionID: target.sessionID)
            })
        }
        .sheet(item: $taskNotificationTarget) { context in
            TaskNotificationSettingsSheet(context: context,
                                          preferences: taskNotificationPreferences,
                                          initialValues: taskNotificationPreferences.resolvedValues(for: context))
        }
    }

    // MARK: 工作区与会话

    @ViewBuilder
    private func workspaceSection(_ workspace: WorkspaceRow) -> some View {
        let rows = sessions(in: workspace)
        let collapsed = isWorkspaceCollapsed(workspace.id)
        let isPinned = isWorkspacePinned(workspace.id)
        VStack(alignment: .leading, spacing: 6) {
            HMSidebarWorkspaceHeader(
                title: workspace.title,
                count: rows.count,
                collapsed: collapsed,
                iconName: "folder",
                isPinned: isPinned,
                accessibilityText: "\(workspace.title)，\(isPinned ? "已置顶，" : "")共 \(rows.count) 个会话，\(collapsed ? "已折叠，轻点展开" : "已展开，轻点折叠")",
                onToggle: { toggleWorkspaceCollapsed(workspace.id) }
            ) {
                Button {
                    HMHaptics.tap()
                    Task {
                        await chat.startNewSession(in: workspace)
                        if let id = chat.currentSessionID { onOpenChat(id) }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(HMColor.textSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("在 \(workspace.title) 新建会话")
            }
            .contextMenu {
                Button {
                    HMHaptics.tap()
                    metadata.togglePinned(workspaceID: workspace.id, scope: metadataScope)
                } label: {
                    Label(isPinned ? "取消置顶" : "置顶项目",
                          systemImage: isPinned ? "pin.slash" : "pin")
                }
                Divider()
                Button {
                    HMHaptics.tap()
                    queueTaskNotificationSheet(taskNotificationWorkspaceContext(for: workspace))
                } label: {
                    Label("任务提醒", systemImage: "bell")
                }
                Divider()
                Button {
                    HMHaptics.tap()
                    queueWorkspacePrompt(.rename(workspaceID: workspace.id, title: workspace.title))
                } label: {
                    Label("重命名工作区", systemImage: "pencil")
                }
                Button {
                    HMHaptics.tap()
                    queueWorkspacePrompt(.addDirectoryUnsupported)
                } label: {
                    Label("添加目录", systemImage: "folder.badge.plus")
                }
                Divider()
                Button(role: .destructive) {
                    HMHaptics.tap()
                    queueWorkspacePrompt(.delete(workspaceID: workspace.id, title: workspace.title))
                } label: {
                    Label("删除工作区", systemImage: "trash")
                }
            }

            if collapsed {
                EmptyView()
            } else if rows.isEmpty {
                emptyHint("这个工作区还没有会话")
            } else {
                sessionGroup(rows)
            }
        }
    }

    private var orphanSection: some View {
        let rows = orphanSessions
        let collapsed = isWorkspaceCollapsed(Self.orphanGroupID)
        let title = chat.workspaces.isEmpty ? "默认工作区" : "其他会话"
        return VStack(alignment: .leading, spacing: 6) {
            HMSidebarWorkspaceHeader(
                title: title,
                count: rows.count,
                collapsed: collapsed,
                iconName: "tray",
                accessibilityText: "\(title)，共 \(rows.count) 个会话，\(collapsed ? "已折叠，轻点展开" : "已展开，轻点折叠")",
                onToggle: { toggleWorkspaceCollapsed(Self.orphanGroupID) }
            ) {
                EmptyView()
            }

            if !collapsed {
                if rows.isEmpty {
                    emptyHint("暂无会话")
                } else {
                    sessionGroup(rows)
                }
            }
        }
    }

    /// 「未分组 / 其他会话」组的本地折叠键；与工作区 id 同存 collapsedWorkspaces。
    private static let orphanGroupID = "__orphan__"

    /// 安静轻列表：行独立 44pt，无外框/无图标块，当前行浅灰底，运行中 18pt 开口环/等待橙点。
    private func sessionGroup(_ rows: [SessionRow]) -> some View {
        return VStack(spacing: 2) {
            ForEach(rows) { row in sessionRow(row) }
        }
    }

    /// 「已置顶」不是文件夹：无折叠箭头，pin 图标 14pt 在 12pt 处、文字从 34pt 起，与组内行对齐。
    private var pinnedSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                    .frame(width: 14, height: 14)
                Text("已置顶")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                Text("\(pinnedRows.count)")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(HMColor.textTertiary)
                Spacer(minLength: 0)
            }
            .padding(.leading, 12)
            .padding(.trailing, 12)
            .padding(.top, 12)
            .padding(.bottom, 4)
            sessionGroup(pinnedRows)
        }
    }

    private func emptyHint(_ text: String) -> some View {
        return HMSidebarEmptyHint(text: text)
    }

    @ViewBuilder
    private func sessionRow(_ row: SessionRow) -> some View {
        let archived = chat.archivedSessionIDs.contains(row.id)
        let pinned = !archived && chat.pinnedSessionIDs.contains(row.id)
        let deleteBlocked = deleteInProgressID != nil || row.running
            || (row.id == chat.currentSessionID && chat.isSending)
        let status: HMDrawerStatus = archived ? .none : HMDrawerStatus.resolved(
            row.id == chat.currentSessionID && chat.pendingApproval != nil ? .attention : .none,
            row.running ? .running : .none
        )
        let drawerRow = HMDrawerRow(id: row.id,
                                    title: row.title,
                                    status: status,
                                    updatedAt: row.updatedAt,
                                    pinned: pinned,
                                    isCurrent: !archived && row.id == chat.currentSessionID,
                                    hasContextMenu: true,
                                    canPin: !archived,
                                    canRename: !archived,
                                    canFork: !archived,
                                    canArchive: !archived,
                                    canTrash: !archived,
                                    canPermanentDelete: !archived,
                                    deleteDisabled: deleteBlocked || archived,
                                    isArchived: archived,
                                    canUnarchive: archived)
        return ZStack(alignment: .trailing) {
            HMDrawerRowView(row: drawerRow,
                            onSelect: {
                                guard deleteInProgressID == nil else { return }
                                HMHaptics.select()
                                if archived {
                                    showDeleteNotice("已归档，取消归档后可查看", isError: true)
                                    return
                                }
                                Task {
                                    await chat.switchSession(row.id)
                                    onOpenChat(row.id)
                                }
                            },
                            onAction: { action, _ in queueDrawerAction(action, row: row) },
                            titleLeadingInset: 34)
            if deleteInProgressID == row.id {
                ProgressView()
                    .controlSize(.mini)
                    .tint(HMColor.warning)
                    .padding(.trailing, 14)
                    .accessibilityHidden(true)
            }
        }
    }

    private func taskNotificationSessionContext(for row: SessionRow) -> TaskNotificationTargetContext {
        let workspaceID = chat.workspaces.first(where: { $0.sessionIds.contains(row.id) })?.id
        return TaskNotificationTargetContext(scope: metadataScope,
                                             target: .session(row.id),
                                             title: row.title,
                                             workspaceID: workspaceID)
    }

    private func taskNotificationWorkspaceContext(for workspace: WorkspaceRow) -> TaskNotificationTargetContext {
        return TaskNotificationTargetContext(scope: metadataScope,
                                             target: .workspace(workspace.id),
                                             title: workspace.title,
                                             workspaceID: nil)
    }

    private func queueTaskNotificationSheet(_ context: TaskNotificationTargetContext) {
        taskNotificationRequestToken &+= 1
        let token = taskNotificationRequestToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard token == taskNotificationRequestToken else { return }
            taskNotificationTarget = context
        }
    }

    private func queueWorkspacePrompt(_ prompt: LocalWorkspacePrompt) {
        workspacePromptToken &+= 1
        let token = workspacePromptToken
        pendingWorkspacePrompt = prompt
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard token == workspacePromptToken,
                  let pending = pendingWorkspacePrompt else { return }
            pendingWorkspacePrompt = nil
            switch pending {
            case .rename(_, let title):
                workspacePromptText = title
            case .addDirectoryUnsupported, .delete:
                workspacePromptText = ""
            }
            activeAlert = .workspace(pending)
        }
    }

    private func sidebarAlertTitle(_ alert: LocalSidebarAlert?) -> String {
        switch alert {
        case .renameSession: return "重命名会话"
        case .archiveRunningSession: return "停止并归档此会话？"
        case .workspace(let prompt): return workspacePromptTitle(prompt)
        case .none: return ""
        }
    }

    private func sidebarAlertMessage(_ alert: LocalSidebarAlert) -> String {
        switch alert {
        case .renameSession:
            return ""
        case .archiveRunningSession(let row):
            return "「\(row.title)」仍有正在进行的工作。归档会先停止这些工作；之后可在「全部对话（显示已归档）」或「仅显示已归档」中取消归档，被停止的工作不会自动继续。"
        case .workspace(let prompt):
            return workspacePromptMessage(prompt)
        }
    }

    @ViewBuilder
    private func sidebarAlertActions(_ alert: LocalSidebarAlert) -> some View {
        switch alert {
        case .renameSession(let row):
            TextField("会话标题", text: $renameText)
            Button("取消", role: .cancel) { activeAlert = nil }
            Button("保存") {
                let title = renameText
                activeAlert = nil
                Task { await chat.renameSession(id: row.id, title: title) }
            }
        case .archiveRunningSession(let row):
            Button("取消", role: .cancel) { activeAlert = nil }
            Button("停止并归档", role: .destructive) {
                activeAlert = nil
                archiveSession(row, stopActivity: true)
            }
        case .workspace(let prompt):
            workspacePromptActions(prompt)
        }
    }

    private func workspacePromptTitle(_ prompt: LocalWorkspacePrompt) -> String {
        switch prompt {
        case .rename: return "重命名工作区"
        case .addDirectoryUnsupported: return "当前本机引擎不支持多目录工作区"
        case .delete: return "删除工作区"
        }
    }

    private func workspacePromptMessage(_ prompt: LocalWorkspacePrompt) -> String {
        switch prompt {
        case .rename:
            return "输入新的工作区名称；只修改本机工作区登记，不改目录与会话。"
        case .addDirectoryUnsupported:
            return "当前本机 DSH 0.3 引擎没有多目录工作区 API，工作区路径保持不变。"
        case .delete(_, let title):
            return "将删除工作区「\(title)」的登记；目录和会话记录都会保留，相关会话会显示在「其他会话」中。"
        }
    }

    @ViewBuilder
    private func workspacePromptActions(_ prompt: LocalWorkspacePrompt) -> some View {
        switch prompt {
        case .rename(let workspaceID, _):
            TextField("工作区名称", text: $workspacePromptText)
            Button("取消", role: .cancel) { activeAlert = nil }
            Button("保存") {
                let title = workspacePromptText
                activeAlert = nil
                Task { @MainActor in await renameWorkspace(id: workspaceID, title: title) }
            }
        case .addDirectoryUnsupported:
            Button("好", role: .cancel) { activeAlert = nil }
        case .delete(let workspaceID, let title):
            Button("取消", role: .cancel) { activeAlert = nil }
            Button("删除工作区", role: .destructive) {
                activeAlert = nil
                Task { @MainActor in await deleteWorkspace(id: workspaceID, title: title) }
            }
        }
    }

    @MainActor
    private func renameWorkspace(id: String, title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            HMHaptics.warning()
            showDeleteNotice("工作区名称不能为空。", isError: true)
            return
        }
        do {
            try await chat.renameWorkspace(id: id, title: trimmed)
            HMHaptics.success()
            showDeleteNotice("已重命名工作区为「\(trimmed)」。", isError: false)
        } catch {
            HMHaptics.error()
            showDeleteNotice("重命名工作区失败：\(error.localizedDescription)", isError: true)
        }
    }

    @MainActor
    private func deleteWorkspace(id: String, title: String) async {
        do {
            try await chat.deleteWorkspace(id: id)
            HMHaptics.success()
            showDeleteNotice("已删除工作区「\(title)」的登记，目录和会话仍保留。", isError: false)
        } catch {
            HMHaptics.error()
            showDeleteNotice("删除工作区失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func archiveSession(_ row: SessionRow, stopActivity: Bool) {
        HMHaptics.tap()
        Task {
            await chat.archiveSession(id: row.id, stopActivity: stopActivity)
            if chat.archivedSessionIDs.contains(row.id) {
                showDeleteNotice("已归档「\(row.title)」，可在筛选菜单中查看并取消归档。", isError: false)
            } else if let message = chat.errorText, !message.isEmpty {
                showDeleteNotice("归档失败：\(message)", isError: true)
            }
        }
    }

    private func queueDrawerAction(_ action: HMDrawerAction, row: SessionRow) {
        let key: String
        switch action {
        case .pin: key = "pin"
        case .rename: key = "rename"
        case .tags: key = "tags"
        case .alerts: key = "alerts"
        case .fork: key = "fork"
        case .copyID: key = "copyID"
        case .exportLog: key = "exportLog"
        case .archive: key = "archive"
        case .unarchive: key = "unarchive"
        case .refresh: key = "refresh"
        case .trash: key = "trash"
        case .permanentDelete: key = "permanent"
        }
        queueSessionMenuAction(key, row: row)
    }

    // MARK: 会话删除（移入回收站 / 彻底删除）

    /// 原生 contextMenu 选择后先等菜单收起，再执行动作；alert / confirmation sheet 不会与菜单消失动画冲突。
    private func queueSessionMenuAction(_ action: String, row: SessionRow) {
        guard deleteInProgressID == nil else { return }
        sessionMenuActionToken &+= 1
        let token = sessionMenuActionToken
        pendingSessionMenuAction = PendingSessionMenuAction(session: row, action: action)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard token == sessionMenuActionToken else { return }
            executePendingSessionMenuAction()
        }
    }

    /// 动作菜单完全收起后再执行所选动作，避免 activeAlert 的 alert / deletePrompt 的确认 sheet 与菜单收起冲突。
    private func executePendingSessionMenuAction() {
        guard let pending = pendingSessionMenuAction else { return }
        pendingSessionMenuAction = nil
        let row = pending.session
        switch pending.action {
        case "pin":
            let target = !chat.pinnedSessionIDs.contains(row.id)
            Task { await chat.setPinned(id: row.id, pinned: target) }
        case "rename":
            renameText = row.title
            activeAlert = .renameSession(row)
        case "tags":
            tagEditorTarget = SessionTagEditorTarget(sessionID: row.id,
                                                     title: row.title,
                                                     scope: metadataScope)
        case "alerts":
            taskNotificationTarget = taskNotificationSessionContext(for: row)
        case "fork":
            HMHaptics.tap()
            Task {
                if let child = await chat.forkSession(id: row.id) {
                    await chat.switchSession(child)
                    onOpenChat(child)
                }
            }
        case "copyID":
            UIPasteboard.general.string = row.id
            HMHaptics.success()
        case "exportLog":
            Diagnostics.copyToPasteboard()
            HMHaptics.success()
        case "archive":
            if row.running || (row.id == chat.currentSessionID && chat.isSending) {
                HMHaptics.tap()
                activeAlert = .archiveRunningSession(row)
            } else {
                archiveSession(row, stopActivity: false)
            }
        case "unarchive":
            HMHaptics.tap()
            Task {
                do {
                    _ = try await chat.unarchiveSession(sessionId: row.id)
                    HMHaptics.success()
                    showDeleteNotice("已取消归档「\(row.title)」。", isError: false)
                } catch {
                    HMHaptics.error()
                    showDeleteNotice("取消归档失败：\(error.localizedDescription)", isError: true)
                }
            }
        case "refresh":
            Task { await chat.loadSessions() }
        case "trash":
            requestTrash(row)
        case "permanent":
            requestPermanentDelete(row)
        default:
            break
        }
    }

    private func requestTrash(_ row: SessionRow) {
        guard deleteInProgressID == nil else { return }
        if row.running || (row.id == chat.currentSessionID && chat.isSending) {
            HMHaptics.warning()
            showDeleteNotice("该会话正在运行，请先停止后再删除。", isError: true)
            return
        }
        HMHaptics.tap()
        Task { await performDelete(row, permanent: false) }
    }

    private func requestPermanentDelete(_ row: SessionRow) {
        guard deleteInProgressID == nil else { return }
        if row.running || (row.id == chat.currentSessionID && chat.isSending) {
            HMHaptics.warning()
            showDeleteNotice("该会话正在运行，请先停止后再删除。", isError: true)
            return
        }
        HMHaptics.tap()
        deletePrompt = SidebarDeletePrompt(session: row)
    }

    private func performDelete(_ row: SessionRow, permanent: Bool) async {
        guard deleteInProgressID == nil else { return }
        deleteInProgressID = row.id
        defer { deleteInProgressID = nil }
        if permanent {
            do {
                let outcome = try await chat.deleteSessionPermanently(id: row.id)
                if outcome.purged {
                    HMHaptics.success()
                    showDeleteNotice("已彻底删除「\(row.title)」，无法恢复。", isError: false)
                } else {
                    HMHaptics.warning()
                    let reason = outcome.purgeErrorMessage ?? "未知错误"
                    showDeleteNotice("已移入回收站，但彻底清除失败：\(reason)。条目仍在回收站中，可稍后重试。", isError: true)
                }
            } catch {
                HMHaptics.error()
                showDeleteNotice(error.localizedDescription, isError: true)
            }
        } else {
            do {
                let outcome = try await chat.moveSessionToTrash(id: row.id)
                HMHaptics.success()
                showDeleteNotice("已将「\(outcome.title ?? row.title)」移入回收站（可恢复）。", isError: false)
            } catch {
                HMHaptics.error()
                showDeleteNotice(error.localizedDescription, isError: true)
            }
        }
    }

    private func showDeleteNotice(_ text: String, isError: Bool) {
        deleteNoticeToken &+= 1
        let token = deleteNoticeToken
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            deleteNotice = SidebarNotice(text: text, isError: isError)
        }
        if !isError {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                guard deleteNoticeToken == token else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { deleteNotice = nil }
            }
        }
    }

    @ViewBuilder
    private func deleteNoticeBanner(_ notice: SidebarNotice) -> some View {
        let tint = notice.isError ? HMColor.warning : HMColor.success
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "trash.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(notice.text)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(HMColor.textPrimary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                HMHaptics.tap()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { deleteNotice = nil }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(HMColor.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(HMColor.fillSoft, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(tint.opacity(0.25), lineWidth: 0.9)
        )
        .transition(.opacity.combined(with: .move(edge: .top)))
        .accessibilityElement(children: .contain)
    }
}
