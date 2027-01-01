import SwiftUI
import UIKit
import Combine

struct ContentView: View {
    private struct RemoteNewSessionDraftRequest: Equatable {
        let profileID: UUID
        let workspaceID: String
        /// 每次打开草稿页生成：用于视图身份（重建 store）与回调时校验请求仍是最新。
        let generation: UUID
    }

    /// Task 是值类型，用类包装持有身份以便并发触发按 profile 合并同一个选线 Task。
    private final class AutoSelectRun {
        let task: Task<Void, Never>
        init(task: Task<Void, Never>) { self.task = task }
    }

    /// 根页运行期句柄：周期 /health 探测 Task + 按 profile 合并的自动选线 Task 表。
    /// 由不被观察的引用盒持有，取消/重建/合并只改盒内属性，不写任何 @State →
    /// 根页 Sheet 下滑关闭判定帧与 onDismiss（停探测 / 重启探测 / 补自动选线）都不会触发 ContentView body 重算
    /// （否则会连带重设抽屉/会话两个 hosting rootView，关闭动画期间整树重排）。
    private final class RootRuntimeHandle {
        var healthProbeTask: Task<Void, Never>?
        var autoSelectTasks: [UUID: AutoSelectRun] = [:]
    }

    /// 仅被根页子视图消费的共享 store 盒（搜索 / 标签与置顶元数据 / 远程草稿）。
    /// 本类不发布变化、也不被 ContentView 观察：搜索敲字与标签/置顶编辑只重算真正订阅它们的子视图，
    /// 不再连带重算整棵根页（抽屉宿主 + 会话页都跟着重排）。子视图仍各自 @ObservedObject / @Binding 订阅，行为不变。
    @MainActor
    private final class RootSharedStores {
        // lazy：ContentView 被父级重建时只构造空盒，首次由 body 取用时才真正创建 store（与 @StateObject 的惰性一致）。
        lazy var remoteDrafts = RemoteChatDraftStore()
        lazy var rootSearch = HMRootSearchState()
        lazy var metadata = SessionLocalMetadataStore()
    }

    @StateObject private var node = NodeHost.shared
    @StateObject private var chat = ConversationStore()
    @StateObject private var registry = ConnectionRegistry()
    @State private var rootStores = RootSharedStores()
    @State private var selectedSource: HMRootSource = .local
    @State private var drawerPresented = false
    @State private var activeChat: HMActiveChat?
    @State private var activeRemoteRow: RemoteSessionRow?
    /// 远程新建会话草稿展示态：打开共享欢迎页，首次发送成功再转真实 remoteChat。
    @State private var remoteDraftRequest: RemoteNewSessionDraftRequest?
    /// 根页两个原生 Sheet 的呈现状态独立持有（ContentView 不观察它）：开合/下滑关闭只重算轻量宿主，
    /// 不连带重排抽屉与会话页两个 UIHostingController 的整棵 rootView。
    @State private var rootSheets = HMRootSheetState()
    @State private var utilitySheet: HMRootUtilitySheet?
    @State private var didAttemptRestore = false
    @State private var localRestoreInFlight = false
    @State private var remoteRestoreInFlight = false
    /// 通知点击直达会话（冷启动/前台）的在途导航：恢复完成前同样不先画欢迎草稿页。
    @State private var destinationRestoreInFlight = false
    /// 深链（Bark 通知点击 harnessmobile://session?id=…）解析出的待跳转会话：冷启动 URL 可能先于
    /// 引擎/档案就绪到达，先挂起，待 engineReady 后消费（与 pendingNotificationTap 同拍）。
    @State private var pendingDeepLinkSessionID: String?
    @State private var localNavigationInFlight = false
    @State private var localNavigationToken = 0
    @State private var localDraftInFlight = false
    @State private var drawerCloseToken = 0
    /// 远程会话首屏内容就绪信号（P0-A）：RemoteChatView 完成 load/refresh 后写入当前 sessionID，
    /// 抽屉关闭门控据此等待首帧内容，而非固定等待。
    @State private var remoteReadySessionID: String?
    /// 根页静默刷新令牌（build 135）：抽屉每打开一次只排一次 `refreshListQuietly`，关闭/切源即作废，
    /// 避免开合抖动或快速进入会话后回写列表；不参与拖动帧。
    @State private var rootQuietRefreshToken = 0
    /// 根页运行期句柄（非观察引用盒）：自动选线按 profile 合并的 Task 表 + 周期 /health 探测 Task；
    /// 读写只改盒内属性，不触发 body 重算（切后台/切源/退出取消探测）。
    @State private var rootRuntime = RootRuntimeHandle()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var taskNotifications: TaskNotificationCoordinator

    private var engineReady: Bool {
        if case .running(let record) = node.phase, record.engine?.state == "ready", node.launchURL != nil {
            return true
        }
        return false
    }

    /// 上次会话恢复判定完成前（等本机 store 就绪、恢复本机/远程会话、通知目的地导航在途）保持启动页，
    /// 绝不先渲染新建会话欢迎页再被真实会话替换造成闪屏；判定完成（恢复成功或无上次会话/失败落草稿）后为 false。
    private var isRestoringLastChat: Bool {
        guard activeChat == nil else { return false }
        if !didAttemptRestore { return true }
        return localRestoreInFlight || remoteRestoreInFlight || destinationRestoreInFlight
    }

    /// 当前抽屉应高亮的远程会话：仅当活动会话与所选远程档案一致时返回其 sessionID，
    /// 本机聊天或选择了别的远程电脑时不返回，避免把同名 id 误高亮。
    private var activeRemoteSessionID: String? {
        guard case .remote(let profileID, let sessionID) = activeChat,
              case .remote(let selectedProfileID) = selectedSource,
              selectedProfileID == profileID else { return nil }
        return sessionID
    }

    private func handleScenePhaseChange(_ phase: ScenePhase) {
        if phase == .active {
            Task { @MainActor in await taskNotifications.refreshPermission() }
            startHealthProbeIfNeeded(source: selectedSource, phase: phase)
        } else {
            stopHealthProbe()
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
              !rootSheets.hasPresentedSheet,
              // 草稿页铺在原会话之上：原会话并不可见，不抑制它的通知。
              remoteDraftRequest == nil else { return nil }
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
        destinationRestoreInFlight = true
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
        let navToken = beginLocalNavigation()
        cancelScheduledDrawerClose()
        selectedSource = .local
        Task { @MainActor in
            if !chat.isReady {
                for _ in 0..<50 {
                    try? await Task.sleep(for: .milliseconds(100))
                    if Task.isCancelled {
                        endLocalNavigation(navToken)
                        destinationRestoreInFlight = false
                        return
                    }
                    if chat.isReady { break }
                }
            }
            guard chat.isReady else {
                HMRootLastChatStore.save(nil)
                showLocalDraft(navigationToken: navToken)
                destinationRestoreInFlight = false
                return
            }
            await chat.loadSessions()
            guard !Task.isCancelled else {
                endLocalNavigation(navToken)
                destinationRestoreInFlight = false
                return
            }
            guard chat.sessions.contains(where: { $0.id == sessionID && !chat.archivedSessionIDs.contains($0.id) }) else {
                HMRootLastChatStore.save(nil)
                showLocalDraft(navigationToken: navToken)
                destinationRestoreInFlight = false
                return
            }
            // 交棒给 selectLocalSession：恢复门控由它的 Task 结束时一并清除（activeChat 已落定）。
            selectLocalSession(sessionID)
        }
    }

    @MainActor
    private func openRemoteNotificationDestination(profileID: UUID, sessionID: String) {
        didAttemptRestore = true
        let navToken = beginLocalNavigation()
        cancelScheduledDrawerClose()
        guard let profile = registry.profiles.first(where: { $0.id == profileID }) else {
            selectedSource = .local
            HMRootLastChatStore.save(nil)
            showLocalDraft(navigationToken: navToken)
            destinationRestoreInFlight = false
            return
        }
        selectedSource = .remote(profileID: profileID)
        let state = registry.state(for: profileID)
        Task { @MainActor in
            // 只有最新导航能清在途标记：被更新导航（深链/另一次点击）取代的旧任务不得提前放开启动门控。
            defer { if navToken == localNavigationToken { destinationRestoreInFlight = false } }
            await ensureLoaded(profile: profile)
            await autoSelectHandled(profileID: profile.id)
            guard !Task.isCancelled else { endLocalNavigation(navToken); return }
            guard state.status == .online, !state.needsRepair,
                  let row = state.sessions.first(where: { $0.id == sessionID }) else {
                if state.status == .online, !state.needsRepair { HMRootLastChatStore.save(nil) }
                showLocalDraft(navigationToken: navToken)
                return
            }
            guard navToken == localNavigationToken else { return }
            endLocalNavigation(navToken)
            selectRemoteSession(profile: profile, row: row)
        }
    }

    // MARK: - 会话深链（Bark 通知点击 harnessmobile://session?id=…）

    /// 收到外部 URL（`.onOpenURL`）：仅认 `harnessmobile://session?id=<sessionID>`，其余 URL 直接忽略（App 照常打开）。
    /// 引擎/档案未就绪时先挂起 sessionID，待 `engineReady` 后消费；已就绪则立即定位并跳转。
    @MainActor
    private func handleIncomingDeepLink(_ url: URL) {
        guard let sessionID = HMSessionDeepLink.sessionID(from: url) else { return }
        // 深链是此刻最新的显式导航意图：清掉可能挂起的通知点击，避免稍后反向覆盖（engineReady 后以深链为准）。
        if taskNotifications.hasPendingTapRequest { _ = taskNotifications.consumePendingTapRequest() }
        didAttemptRestore = true
        destinationRestoreInFlight = true
        guard engineReady else {
            pendingDeepLinkSessionID = sessionID
            return
        }
        pendingDeepLinkSessionID = nil
        openSessionDeepLinkDestination(sessionID: sessionID)
    }

    /// 消费挂起的深链（与 pendingNotificationTap 同拍：onAppear / engineReady / chat.isReady 都会尝试）。
    @discardableResult
    @MainActor
    private func handlePendingDeepLinkIfNeeded() -> Bool {
        guard engineReady, let sessionID = pendingDeepLinkSessionID else { return false }
        pendingDeepLinkSessionID = nil
        // 与深链同时挂起的通知点击不再重复导航：本次以深链为准，避免两个导航任务互相覆盖。
        if taskNotifications.hasPendingTapRequest { _ = taskNotifications.consumePendingTapRequest() }
        openSessionDeepLinkDestination(sessionID: sessionID)
        return true
    }

    /// 深链导航：先按 sessionID 在远程档案中定位归属，再复用通知点击的直达路由（openRemoteNotificationDestination）。
    /// 找不到匹配档案/会话时安全降级：冷启动落本地草稿页退出启动态；前台已有会话/草稿则保持原页面，不弹错误。
    @MainActor
    private func openSessionDeepLinkDestination(sessionID: String) {
        didAttemptRestore = true
        destinationRestoreInFlight = true
        let navToken = beginLocalNavigation()
        cancelScheduledDrawerClose()
        Task { @MainActor in
            defer { if navToken == localNavigationToken { destinationRestoreInFlight = false } }
            let profileID = await resolveDeepLinkProfileID(sessionID: sessionID)
            guard !Task.isCancelled, navToken == localNavigationToken else { return }
            guard let profileID else {
                if activeChat == nil, remoteDraftRequest == nil {
                    showLocalDraft(navigationToken: navToken)
                } else {
                    endLocalNavigation(navToken)
                }
                return
            }
            openRemoteNotificationDestination(profileID: profileID, sessionID: sessionID)
        }
    }

    /// 深链定位顺序：当前选中的远程电脑优先（用户最可能在那台电脑上），其余按档案顺序。
    private func orderedDeepLinkProfiles() -> [ConnectionProfile] {
        let profiles = registry.profiles
        guard case .remote(let selectedID) = selectedSource,
              let selected = profiles.first(where: { $0.id == selectedID }) else { return profiles }
        return [selected] + profiles.filter { $0.id != selectedID }
    }

    /// 深链只带 sessionID（不带 profileID）：在已配对远程电脑中定位会话归属。
    /// 先查已加载列表（零网络）；未命中再逐台 `ensureLoaded`（跳过未配对/需修复，命中即停，避免无谓加载）。
    /// 找不到返回 nil，由调用方降级；多台电脑同 id 时取优先级最高者。
    /// 本批 Bark 桥只推远程会话（sessionID 属于远程电脑 DSH），本机会话不走深链，未匹配按降级处理。
    @MainActor
    private func resolveDeepLinkProfileID(sessionID: String) async -> UUID? {
        let profiles = orderedDeepLinkProfiles()
        for profile in profiles {
            let state = registry.state(for: profile.id)
            guard state.status == .online, !state.needsRepair,
                  state.sessions.contains(where: { $0.id == sessionID }) else { continue }
            return profile.id
        }
        for profile in profiles {
            let state = registry.state(for: profile.id)
            guard !state.needsRepair, state.status != .unpaired else { continue }
            await ensureLoaded(profile: profile)
            guard !Task.isCancelled else { return nil }
            guard state.status == .online, !state.needsRepair,
                  state.sessions.contains(where: { $0.id == sessionID }) else { continue }
            return profile.id
        }
        return nil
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

    /// 根页重新露出（抽屉打开，含会话页滑开根页）：等开合弹簧落定后做一次静默权威刷新——
    /// 校准远程列表 `running`（由 `reconcileLiveRunningAfterAuthoritativeLoad` 一并清理已结束/归档会话的 live 覆盖），
    /// 不切 `.connecting`、不覆盖现有错误提示，也不与在途 load/写后刷新并发（`refreshListQuietly` 自带门控 + 串行队列）。
    /// 回前台时 `refreshSelectedRemoteAfterForeground()` 已走 `state.load` 权威刷新，这里不重复触发。
    @MainActor
    private func scheduleRootQuietRefresh() {
        rootQuietRefreshToken &+= 1
        let token = rootQuietRefreshToken
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled, token == rootQuietRefreshToken, drawerPresented,
                  case .remote(let profileID) = selectedSource,
                  let profile = registry.profiles.first(where: { $0.id == profileID }) else { return }
            await registry.state(for: profileID).refreshListQuietly(profile: profile)
        }
    }

    private func handleSelectedSourceChange(_ source: HMRootSource) {
        remoteDraftRequest = nil
        HMRootSourcePersistence.save(source)
        startHealthProbeIfNeeded(source: source, phase: scenePhase)
        guard case .remote(let id) = source,
              let profile = registry.profiles.first(where: { $0.id == id }) else { return }
        Task { @MainActor in await loadAndProbe(profile: profile) }
    }

    private func handleProfileIDsChange(_ oldIDs: [UUID], _ ids: [UUID]) {
        // 删除远程电脑档案时清掉该档案下所有会话草稿（RemoteChatDraftStore 仅内存、按 profile 隔离）。
        for removedID in oldIDs where !ids.contains(removedID) {
            rootStores.remoteDrafts.removeProfileDrafts(removedID)
        }
        if let draft = remoteDraftRequest, !ids.contains(draft.profileID) {
            remoteDraftRequest = nil
        }
        if case .remote(let id) = selectedSource, !ids.contains(id) {
            selectedSource = .local
        }
        if case .remote(let profileID, _) = activeChat, !ids.contains(profileID) {
            activeChat = nil
            activeRemoteRow = nil
            HMRootLastChatStore.save(nil)
            showLocalDraft()
        }
        if case .some(.remote(let profileID)) = rootSheets.addWorkspacePresentation, !ids.contains(profileID) {
            rootSheets.addWorkspacePresentation = nil
        }
        if let lineProfileID = rootSheets.linesProfileID, !ids.contains(lineProfileID) {
            rootSheets.linesProfileID = nil
        }
    }

    var body: some View {
        Group {
            if engineReady && !isRestoringLastChat {
                HMHalfDrawerContainer(isPresented: $drawerPresented, reducedMotion: reduceMotion) {
                    baseSessionPage
                } drawer: {
                    VStack(spacing: 0) {
                        HMRootHeaderView(chat: chat,
                                         registry: registry,
                                         selectedSource: $selectedSource,
                                         search: rootStores.rootSearch,
                                         onOpenLines: { rootSheets.linesProfileID = $0 },
                                         onRetryLocal: { retryLocalConnection() })
                        HMRootContentView(chat: chat,
                                          registry: registry,
                                          source: selectedSource,
                                          search: rootStores.rootSearch,
                                           metadata: rootStores.metadata,
                                           activeRemoteSessionID: activeRemoteSessionID,
                                           onSelectLocalSession: { selectLocalSession($0) },
                                           onOpenAddWorkspace: { openAddWorkspaceForSelectedSource() },
                                           onOpenRemoteNewSession: { workspaceID in
                                               openRemoteNewSession(workspaceID: workspaceID)
                                           },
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
                LaunchStatusView(phase: node.phase,
                                 restoringLastSession: engineReady && isRestoringLastChat)
            }
        }
        .onAppear {
            node.start()
            selectedSource = HMRootSourcePersistence.load(validProfileIDs: Set(registry.profiles.map(\.id)))
            Task { @MainActor in await taskNotifications.refreshPermission() }
            syncVisibleNotificationDestination()
            // 深链（onOpenURL 早于 onAppear 到达）优先：engineReady 未就绪时保留 pending，不先恢复上次会话。
            if !handlePendingDeepLinkIfNeeded() {
                if taskNotifications.hasPendingTapRequest {
                    didAttemptRestore = true
                    // 与恢复门控同拍：引擎未就绪时 handlePending... 会直接返回，先置在途标记，
                    // 避免 engineReady 变 true 前的那一帧被判定为「无恢复」而先挂容器/草稿页。
                    destinationRestoreInFlight = true
                    _ = handlePendingNotificationTapIfNeeded()
                } else {
                    prepareRestoreIfNeeded()
                }
            }
        }
        .onChange(of: node.launchURL) { value in
            if let value { chat.configure(launchURL: value) }
        }
        .onChange(of: chat.isReady) { _, ready in
            if ready {
                if !handlePendingDeepLinkIfNeeded(), !handlePendingNotificationTapIfNeeded() {
                    prepareRestoreIfNeeded()
                    ensureLocalDraftSession()
                }
            }
        }
        .onChange(of: engineReady) { _, ready in
            guard ready, !handlePendingDeepLinkIfNeeded() else { return }
            if taskNotifications.hasPendingTapRequest {
                didAttemptRestore = true
                _ = handlePendingNotificationTapIfNeeded()
            } else if !didAttemptRestore {
                prepareRestoreIfNeeded()
            }
        }
        .onChange(of: chat.sessions) { _, _ in
            if !didAttemptRestore { prepareRestoreIfNeeded() }
            ensureLocalDraftSession()
        }
        .onChange(of: chat.selectedModel) { _, _ in
            ensureLocalDraftSession()
        }
        .onChange(of: chat.localNavigationCommitVersion) { _, _ in
            reconcileLocalNavigationCommit()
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
            // 同上：先置在途标记再交给 handlePendingNotificationTapIfNeeded（engineReady 未就绪时保留到就绪后消费）。
            destinationRestoreInFlight = true
            _ = handlePendingNotificationTapIfNeeded()
        }
        .onOpenURL { url in
            handleIncomingDeepLink(url)
        }
        .onChange(of: selectedSource) { _, source in
            handleSelectedSourceChange(source)
        }
        .onChange(of: drawerPresented) { _, open in
            if open {
                scheduleRootQuietRefresh()
            } else {
                // 抽屉关闭（含选会话后自动收起）：作废尚未落定的静默刷新，不在会话页里回写列表。
                rootQuietRefreshToken &+= 1
            }
        }
        .onChange(of: registry.profiles.map(\.id)) { oldIDs, ids in
            handleProfileIDsChange(oldIDs, ids)
        }
        .onDisappear {
            stopHealthProbe()
        }
        .overlay {
            HMRootUtilityOverlay(selection: $utilitySheet, chat: chat, registry: registry)
        }
        .overlay {
            HMRootSheetHost(sheets: rootSheets,
                            registry: registry,
                            chat: chat,
                            onPresenceChanged: { presented in
                                handleRootSheetPresenceChange(presented: presented)
                            },
                            onDismissed: { linesProfileID in
                                handleRootSheetDismissed(linesProfileID: linesProfileID)
                            })
        }
    }

    /// 根页 Sheet 开合：打开即停止可见通知抑制，并停掉 2s /health 探测——
    /// Sheet 内容（新建工作区/网络线路）`@ObservedObject state`，探测样本若落在打开或下滑关闭的拖动帧，
    /// 会触发 sheet 整页重算；关闭动画结束由 `handleRootSheetDismissed` 重启探测（线路页再补自动选线）。
    @MainActor
    private func handleRootSheetPresenceChange(presented: Bool) {
        stopHealthProbe()
        if presented {
            taskNotifications.updateVisibleDestination(nil)
        }
    }

    /// Sheet 完全关闭（动画结束）后再恢复：重启根页探测；线路页补一次自动选线（手动固定会被协调器直接忽略）。
    @MainActor
    private func handleRootSheetDismissed(linesProfileID: UUID?) {
        syncVisibleNotificationDestination()
        startHealthProbeIfNeeded(source: selectedSource, phase: scenePhase)
        if let linesProfileID {
            Task { @MainActor in await autoSelectHandled(profileID: linesProfileID) }
        }
    }

    @ViewBuilder
    private var baseSessionPage: some View {
        if let draft = remoteDraftRequest,
           let profile = registry.profiles.first(where: { $0.id == draft.profileID }) {
            RemoteNewSessionDraftView(profile: profile,
                                      state: registry.state(for: profile.id),
                                      drafts: rootStores.remoteDrafts,
                                      initialWorkspaceID: draft.workspaceID,
                                      onOpenDrawer: { drawerPresented = true },
                                      onCreated: { row in
                                          // 仅当草稿请求仍是最新（未切源/切工作区/打开其它会话）才导航，避免强行拉走用户。
                                          guard remoteDraftRequest?.generation == draft.generation else { return }
                                          remoteDraftRequest = nil
                                          selectRemoteSession(profile: profile, row: row)
                                      },
                                      onOpenAddWorkspace: {
                                          rootSheets.addWorkspacePresentation = .remote(profileID: profile.id)
                                      })
                .id("\(profile.id.uuidString)|\(draft.workspaceID)|\(draft.generation.uuidString)")
        } else if case .some(.remote(let profileID, let sessionID)) = activeChat {
            if let profile = registry.profiles.first(where: { $0.id == profileID }),
               let row = activeRemoteRow, row.id == sessionID {
                NavigationStack {
                    RemoteChatView(profile: profile,
                                   session: row,
                                   drafts: rootStores.remoteDrafts,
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
                                   },
                                   onFirstContentReady: {
                                       if case .some(.remote(let readyProfileID, let readySessionID)) = activeChat,
                                          readyProfileID == profileID, readySessionID == sessionID {
                                           remoteReadySessionID = sessionID
                                       }
                                   },
                                   onRunningChange: { running in
                                       // build 135：聊天页真实生成态 → 根页行运行环 live 覆盖；离开会话时仍在跑则保留，由权威刷新清理。
                                       registry.state(for: profile.id).setLiveRunning(running, sessionID: sessionID)
                                   })
                        .id("\(profile.id.uuidString)|\(sessionID)")
                }
            } else {
                localDraftPage
            }
        } else {
            localDraftPage
        }
    }

    /// 新建会话草稿页（本地空态欢迎页）：与会话页同一实体，抽屉关闭时即首屏。
    private var localDraftPage: some View {
        ChatDetailView(chat: chat,
                       onOpenDrawer: { drawerPresented = true },
                       onSelectSession: { selectLocalSession($0) })
    }

    /// 首屏/恢复失败统一落到本地新建会话草稿页，恢复期间抽屉始终关闭，绝不先露根页。
    @MainActor
    private func showLocalDraft(persistDraft: Bool = true, navigationToken: Int? = nil) {
        if let navigationToken {
            // 旧导航已不是最新归属：安静退出，不覆盖新导航的 flag/状态。
            guard navigationToken == localNavigationToken else { return }
            endLocalNavigation(navigationToken)
        } else {
            localNavigationToken += 1
            localNavigationInFlight = false
        }
        if !localDraftInFlight { cancelScheduledDrawerClose() }
        activeChat = nil
        activeRemoteRow = nil
        remoteReadySessionID = nil
        drawerPresented = false
        // token 已递增，单调的在途恢复标记，避免阻塞草稿会话补建。
        localRestoreInFlight = false
        remoteRestoreInFlight = false
        destinationRestoreInFlight = false
        ensureLocalDraftSession(forceFresh: chat.sessionId != nil, persistDraft: persistDraft)
    }

    /// 开启带归属 token 的本地导航阻断；只有最新 token 能清零，避免旧任务提前放闸。
    @MainActor
    private func beginLocalNavigation() -> Int {
        localNavigationToken += 1
        localNavigationInFlight = true
        return localNavigationToken
    }

    @MainActor
    private func endLocalNavigation(_ token: Int) {
        guard token == localNavigationToken else { return }
        localNavigationInFlight = false
    }

    /// 欢迎页/侧栏直接调用 store.startNewSession 完成后同步 activeChat 与 last-chat。
    @MainActor
    private func reconcileLocalNavigationCommit() {
        guard !localNavigationInFlight, !localDraftInFlight,
              !localRestoreInFlight, !remoteRestoreInFlight,
              chat.isReady, let id = chat.currentSessionID,
              chat.activeFollowSessionID == id else { return }
        if case .local(let current) = activeChat {
            if current == id { return }
        } else if activeChat != nil {
            return  // 远程会话不受本机直接导航影响
        }
        let target = HMActiveChat.local(sessionID: id)
        activeChat = target
        HMRootLastChatStore.save(target)
    }

    /// 草稿页需要真实 sessionId 才能发送；引擎就绪且有模型时创建/复用空白会话并写 last-chat。
    /// forceFresh：本地 store 仍停留在旧会话时强制切到空白，避免复用旧历史。
    @MainActor
    private func ensureLocalDraftSession(forceFresh: Bool = false, persistDraft: Bool = true) {
        guard didAttemptRestore, activeChat == nil, chat.isReady,
              !localDraftInFlight, !localRestoreInFlight, !remoteRestoreInFlight,
              !localNavigationInFlight, !destinationRestoreInFlight, pendingDeepLinkSessionID == nil else { return }
        if !forceFresh, chat.sessionId != nil { return }
        let previousSessionID = chat.currentSessionID
        let previousWasBlank = chat.messages.isEmpty
        let previousGeneration = chat.localNavigationGeneration
        localDraftInFlight = true
        let token = drawerCloseToken
        Task { @MainActor in
            defer { localDraftInFlight = false }
            let succeeded = await chat.startNewSession()
            guard !Task.isCancelled, token == drawerCloseToken, didAttemptRestore,
                  activeChat == nil, !localRestoreInFlight, !remoteRestoreInFlight,
                  !localNavigationInFlight,
                  succeeded,
                  chat.localNavigationGeneration <= previousGeneration + 1,
                  let id = chat.currentSessionID,
                  chat.activeFollowSessionID == id,
                  id != previousSessionID || (previousWasBlank && chat.messages.isEmpty) else { return }
            let target = HMActiveChat.local(sessionID: id)
            activeChat = target
            if persistDraft { HMRootLastChatStore.save(target) }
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
            HMRootLastChatStore.save(nil)
            showLocalDraft()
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
                HMRootLastChatStore.save(nil)
                showLocalDraft()
                return
            }
            selectedSource = .remote(profileID: profileID)
            remoteRestoreInFlight = true
            Task { @MainActor in
                defer { remoteRestoreInFlight = false }
                await restoreRemote(profile: profile, sessionID: sessionID)
            }
        }
    }

    @MainActor
    private func finishLocalRestore(sessionID: String) async {
        guard !didAttemptRestore else { return }
        guard chat.isReady else { return }
        cancelScheduledDrawerClose()
        let token = drawerCloseToken
        let loaded = await chat.reloadSessionsForDrawer()
        // 被通知/手动选择抢占时安静退出，不写 last-chat、不动 activeChat。
        guard !Task.isCancelled, token == drawerCloseToken, !didAttemptRestore else { return }
        guard loaded else {
            // session/list 瞬时失败：保留 last-chat 记录，草稿页仅作占位，下次冷启动再恢复。
            didAttemptRestore = true
            showLocalDraft(persistDraft: false)
            return
        }
        guard chat.sessions.contains(where: { $0.id == sessionID && !chat.archivedSessionIDs.contains($0.id) }) else {
            didAttemptRestore = true
            HMRootLastChatStore.save(nil)
            showLocalDraft()
            return
        }
        let result = await chat.switchSession(sessionID)
        guard !Task.isCancelled, token == drawerCloseToken, !didAttemptRestore else { return }
        switch result {
        case .completed:
            guard chat.currentSessionID == sessionID, chat.activeFollowSessionID == sessionID else {
                didAttemptRestore = true
                HMRootLastChatStore.save(nil)
                showLocalDraft()
                return
            }
            didAttemptRestore = true
            let target = HMActiveChat.local(sessionID: sessionID)
            activeChat = target
            selectedSource = .local
            HMRootLastChatStore.save(target)
        case .superseded:
            // 被更新的本地导航抢占：安静退出，不写 last-chat、不弹抽屉。
            return
        case .failed:
            didAttemptRestore = true
            HMRootLastChatStore.save(nil)
            showLocalDraft()
            return
        }
    }

    @MainActor
    private func restoreRemote(profile: ConnectionProfile, sessionID: String) async {
        cancelScheduledDrawerClose()
        let token = drawerCloseToken
        await ensureLoaded(profile: profile)
        await autoSelectHandled(profileID: profile.id)
        let state = registry.state(for: profile.id)
        guard !Task.isCancelled, token == drawerCloseToken else { return }
        if state.status == .online, !state.needsRepair,
           !state.sessions.contains(where: { $0.id == sessionID }) {
            HMRootLastChatStore.save(nil)
        }
        guard !Task.isCancelled, token == drawerCloseToken,
              state.status == .online, !state.needsRepair,
              let row = state.sessions.first(where: { $0.id == sessionID }) else {
            showLocalDraft()
            return
        }
        let target = HMActiveChat.remote(profileID: profile.id, sessionID: sessionID)
        activeRemoteRow = row
        remoteReadySessionID = nil
        activeChat = target
        selectedSource = .remote(profileID: profile.id)
        HMRootLastChatStore.save(target)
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

    /// 自动选线统一协调入口：仅 automatic 模式触发；手动固定绝不探测候选/不切换。
    /// 同一 profile 的并发触发共享同一 Task，且只由显式时机调用，不在 load 完成回调里递归。
    @MainActor
    @discardableResult
    private func autoSelectHandled(profileID: UUID) async -> Bool {
        guard let latest = registry.profiles.first(where: { $0.id == profileID }),
              latest.lineMode == .automatic else { return false }
        if let existing = rootRuntime.autoSelectTasks[profileID] {
            await existing.task.value
            return true
        }
        let state = registry.state(for: profileID)
        if state.isAutoSelecting { return true }
        // 并发 load 在途时短暂等待其收尾，避免吞掉一次自动选线（有界最多 4s）。
        for _ in 0..<40 where state.isLoading {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return true }
            if state.isAutoSelecting { return true }
        }
        guard !state.isLoading, !state.isAutoSelecting,
              let current = registry.profiles.first(where: { $0.id == profileID }),
              current.lineMode == .automatic else { return true }
        if let existing = rootRuntime.autoSelectTasks[profileID] {
            await existing.task.value
            return true
        }
        let registryRef = registry
        let task = Task { @MainActor in
            await state.autoSelectBestLine(profile: current, registry: registryRef)
        }
        let run = AutoSelectRun(task: task)
        rootRuntime.autoSelectTasks[profileID] = run
        await task.value
        if rootRuntime.autoSelectTasks[profileID] === run { rootRuntime.autoSelectTasks[profileID] = nil }
        return true
    }

    @MainActor
    private func stopHealthProbe() {
        // 只改引用盒（非 @State），关闭判定帧取消探测不会让 ContentView 重算。
        rootRuntime.healthProbeTask?.cancel()
        rootRuntime.healthProbeTask = nil
    }

    /// 前台选中的远程电脑每 ~2s 轻量 /health 探测：仅更新 currentLineProbe / recentLatencies，
    /// 不触发整包 load 或自动选线；切后台/切本机/换电脑/退出均取消旧 Task。
    @MainActor
    private func startHealthProbeIfNeeded(source: HMRootSource, phase: ScenePhase) {
        stopHealthProbe()
        guard phase == .active,
              case .remote(let profileID) = source,
              registry.profiles.contains(where: { $0.id == profileID }) else { return }
        let registryRef = registry
        let state = registryRef.state(for: profileID)
        guard !state.needsRepair else { return }
        let task = Task { @MainActor [weak state, weak registryRef] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let state, let registryRef,
                      let latest = registryRef.profiles.first(where: { $0.id == profileID }),
                      registryRef.state(for: profileID) === state,
                      !state.needsRepair else { return }
                if state.isLoading || state.isAutoSelecting { continue }
                await state.probeCurrentLine(profile: latest)
            }
        }
        rootRuntime.healthProbeTask = task
    }

    @MainActor
    private func loadAndProbe(profile: ConnectionProfile) async {
        await ensureLoaded(profile: profile)
        guard !Task.isCancelled else { return }
        // 自动模式先按实时候选选线（含 load 离线/当前线失败时尝试其它线）；手动模式照旧探测当前线。
        if await autoSelectHandled(profileID: profile.id) { return }
        let state = registry.state(for: profile.id)
        guard state.status == .online,
              let latest = registry.profiles.first(where: { $0.id == profile.id }) else { return }
        await state.probeCurrentLine(profile: latest)
    }

    private func retrySelectedRemote() {
        guard case .remote(let id) = selectedSource,
              let profile = registry.profiles.first(where: { $0.id == id }) else { return }
        Task { @MainActor in await loadAndProbe(profile: profile) }
    }

    /// 根页左下「新建工作区」按当前来源分流：本机走本地 AddWorkspaceView，远程只走远程专用 Sheet，绝不回落本机。
    private func openAddWorkspaceForSelectedSource() {
        switch selectedSource {
        case .local:
            rootSheets.addWorkspacePresentation = .local
        case .remote(let profileID):
            guard registry.profiles.contains(where: { $0.id == profileID }) else { return }
            rootSheets.addWorkspacePresentation = .remote(profileID: profileID)
        }
    }

    @MainActor
    private func cancelScheduledDrawerClose() {
        drawerCloseToken &+= 1
    }

    /// 新聊天页先在抽屉仍打开时挂载并完成首帧布局，再启动抽屉关闭弹簧；
    /// 避免 activeChat 切换 / RemoteChatView 首次重建与 spring 同帧争主线程。
    /// 等待 isReady()（本机 follow snapshot 已应用 / 远程首屏 load/refresh 已返回）再放两帧；
    /// 超时仍关抽屉（离线/报错不卡死）；token / activeChat / 抽屉态任一变化立即放弃。
    @MainActor
    private func closeDrawerAfterMountedPage(expected: HMActiveChat,
                                             timeout: Duration,
                                             isReady: @escaping @MainActor () -> Bool) async {
        drawerCloseToken &+= 1
        let token = drawerCloseToken
        guard drawerPresented else { return }
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if Task.isCancelled || token != drawerCloseToken
                || activeChat != expected || !drawerPresented { return }
            if isReady() { break }
            try? await Task.sleep(for: .milliseconds(16))
        }
        guard !Task.isCancelled, token == drawerCloseToken,
              activeChat == expected, drawerPresented else { return }
        // 内容就绪后让首帧布局先完成，再起抽屉关闭弹簧。
        await Task.yield()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        try? await Task.sleep(for: .milliseconds(16))
        guard !Task.isCancelled, token == drawerCloseToken,
              activeChat == expected, drawerPresented else { return }
        drawerPresented = false
    }

    private func selectLocalSession(_ id: String) {
        guard !id.isEmpty else {
            destinationRestoreInFlight = false
            return
        }
        remoteDraftRequest = nil
        didAttemptRestore = true
        let navToken = beginLocalNavigation()
        cancelScheduledDrawerClose()
        Task { @MainActor in
            defer {
                endLocalNavigation(navToken)
                destinationRestoreInFlight = false
            }
            let result = await chat.switchSession(id)
            guard !Task.isCancelled, chat.currentSessionID == id else {
                // 取消或被更新导航取代：安静退出，不弹抽屉。
                return
            }
            switch result {
            case .completed:
                guard chat.activeFollowSessionID == id else {
                    drawerPresented = true
                    return
                }
                let target = HMActiveChat.local(sessionID: id)
                activeChat = target
                selectedSource = .local
                HMRootLastChatStore.save(target)
                await closeDrawerAfterMountedPage(
                    expected: target,
                    timeout: .milliseconds(450),
                    isReady: {
                        chat.activeFollowSessionID == id
                            && chat.lastSnapshotAppliedSessionID == id
                    }
                )
            case .superseded:
                // 被更新的导航抢占：安静退出，不弹抽屉。
                return
            case .failed:
                drawerPresented = true
            }
        }
    }

    private func selectRemoteSession(profile: ConnectionProfile, row: RemoteSessionRow) {
        remoteDraftRequest = nil
        didAttemptRestore = true
        cancelScheduledDrawerClose()
        let target = HMActiveChat.remote(profileID: profile.id, sessionID: row.id)
        if activeChat != target { remoteReadySessionID = nil }
        activeRemoteRow = row
        activeChat = target
        selectedSource = .remote(profileID: profile.id)
        HMRootLastChatStore.save(target)
        Task { @MainActor in
            await closeDrawerAfterMountedPage(
                expected: target,
                timeout: .milliseconds(600),
                isReady: { remoteReadySessionID == row.id }
            )
        }
    }

    /// 远程根页工作区 `+`：展示共享欢迎页并预选该工作区，草稿阶段不在电脑端铸空白会话。
    @MainActor
    private func openRemoteNewSession(workspaceID: String) {
        guard case .remote(let profileID) = selectedSource,
              registry.profiles.contains(where: { $0.id == profileID }) else { return }
        HMHaptics.select()
        remoteDraftRequest = RemoteNewSessionDraftRequest(profileID: profileID,
                                                          workspaceID: workspaceID,
                                                          generation: UUID())
        // 草稿页替换当前聊天页：旧的首屏就绪信号失效，返回会话时须等新挂载页 load 完成。
        remoteReadySessionID = nil
        drawerPresented = false
    }
}
