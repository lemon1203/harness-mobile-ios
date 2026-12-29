import SwiftUI
import UIKit
import Combine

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
