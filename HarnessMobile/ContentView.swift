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
    @State private var selectedSource: HMRootSource = .local
    @State private var drawerPresented = true
    @State private var activeChat: HMActiveChat?
    @State private var activeRemoteRow: RemoteSessionRow?
    @State private var showPairing = false
    @State private var showAddWorkspace = false
    @State private var linesProfileID: UUID?
    @State private var repairProfileID: UUID?
    @State private var utilitySheet: HMRootUtilitySheet?
    @State private var didAttemptRestore = false
    @State private var localRestoreInFlight = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var engineReady: Bool {
        if case .running(let record) = node.phase, record.engine?.state == "ready", node.launchURL != nil {
            return true
        }
        return false
    }

    private func handleScenePhaseChange(_ phase: ScenePhase) {
        guard phase == .active, engineReady else { return }
        node.requestListenerCheck()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            await chat.reconnectAfterForeground()
            await refreshSelectedRemoteAfterForeground()
        }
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
                                         onOpenAddWorkspace: { showAddWorkspace = true },
                                         onOpenPairing: { showPairing = true },
                                         onOpenLines: { linesProfileID = $0 })
                        Divider().background(HMColor.hairline)
                        HMRootContentView(chat: chat,
                                          registry: registry,
                                          source: selectedSource,
                                          onSelectLocalSession: { selectLocalSession($0) },
                                          onOpenExtensions: { utilitySheet = .extensions },
                                          onOpenSettings: { utilitySheet = .settings },
                                          onOpenRowRemote: { profile, row in selectRemoteSession(profile: profile, row: row) },
                                          onOpenRepair: { repairProfileID = $0 },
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
            prepareRestoreIfNeeded()
        }
        .onChange(of: node.launchURL) { value in
            if let value { chat.configure(launchURL: value) }
        }
        .onChange(of: chat.isReady) { _, ready in
            if ready { prepareRestoreIfNeeded() }
        }
        .onChange(of: chat.sessions) { _, _ in
            if !didAttemptRestore { prepareRestoreIfNeeded() }
        }
        .onChange(of: scenePhase) { phase in
            handleScenePhaseChange(phase)
        }
        .onChange(of: selectedSource) { _, source in
            handleSelectedSourceChange(source)
        }
        .onChange(of: registry.profiles.map(\.id)) { _, ids in
            handleProfileIDsChange(ids)
        }
        .sheet(isPresented: $showPairing) {
            AIHubPairingSheet(registry: registry)
        }
        .sheet(isPresented: Binding(get: { repairProfileID != nil },
                                   set: { if !$0 { repairProfileID = nil } })) {
            if let repairProfileID {
                AIHubPairingSheet(registry: registry, repairProfileID: repairProfileID)
            }
        }
        .sheet(isPresented: $showAddWorkspace) {
            AddWorkspaceView(chat: chat)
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
        .fullScreenCover(item: $utilitySheet) { item in
            item.page(chat: chat)
        }
    }

    @ViewBuilder
    private var baseSessionPage: some View {
        if let activeChat {
            switch activeChat {
            case .local:
                ChatDetailView(chat: chat, onOpenDrawer: { drawerPresented = true })
            case .remote(let profileID, let sessionID):
                if let profile = registry.profiles.first(where: { $0.id == profileID }),
                   let row = activeRemoteRow, row.id == sessionID {
                    NavigationStack {
                        RemoteChatView(profile: profile,
                                       session: row,
                                       drafts: remoteDrafts,
                                       onOpenDrawer: { drawerPresented = true })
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
        activeChat = .local(sessionID: sessionID)
        selectedSource = .local
        drawerPresented = false
    }

    @MainActor
    private func restoreRemote(profile: ConnectionProfile, sessionID: String) async {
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
        activeRemoteRow = row
        activeChat = .remote(profileID: profile.id, sessionID: sessionID)
        drawerPresented = false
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

    private func selectLocalSession(_ id: String) {
        guard !id.isEmpty else { return }
        didAttemptRestore = true
        Task { @MainActor in
            await chat.switchSession(id)
            guard !Task.isCancelled, chat.currentSessionID == id else {
                drawerPresented = true
                return
            }
            activeChat = .local(sessionID: id)
            selectedSource = .local
            HMRootLastChatStore.save(.local(sessionID: id))
            drawerPresented = false
        }
    }

    private func selectRemoteSession(profile: ConnectionProfile, row: RemoteSessionRow) {
        didAttemptRestore = true
        activeRemoteRow = row
        activeChat = .remote(profileID: profile.id, sessionID: row.id)
        selectedSource = .remote(profileID: profile.id)
        HMRootLastChatStore.save(.remote(profileID: profile.id, sessionID: row.id))
        drawerPresented = false
    }
}

enum HMRootUtilitySheet: Identifiable {
    case extensions
    case settings

    var id: Int {
        switch self {
        case .extensions: return 1
        case .settings: return 2
        }
    }

    @ViewBuilder
    func page(chat: ConversationStore) -> some View {
        switch self {
        case .extensions: ExtensionsView(chat: chat)
        case .settings: SettingsView(chat: chat)
        }
    }
}
struct ChatDetailView: View {
    @ObservedObject var chat: ConversationStore
    var onOpenDrawer: (() -> Void)? = nil
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @State private var showWorkbench = false
    @State private var headerPanel: HMChatHeaderPanel?
    @State private var pendingPermissionChoice: PermissionOption?
    @State private var permissionActionToken = 0
    @State private var pendingPermission: PermissionOption?
    @State private var showTurnNavigation = false
    @State private var pendingJumpMessageID: UUID?
    @State private var localTurnJumpTask: Task<Void, Never>?
    @State private var turnJumpError: String?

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
        ZStack(alignment: .top) {
            HMBackdrop()
            VStack(spacing: 0) {
                chatHeader
                ChatView(
                    store: chat,
                    onOpenModePanel: { openHeaderPanel(.mode) },
                    onOpenPermissionPanel: { openHeaderPanel(.permission) },
                    jumpMessageID: $pendingJumpMessageID
                )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            localTurnJumpTask?.cancel()
            localTurnJumpTask = nil
            pendingJumpMessageID = nil
            turnJumpError = nil
        }
        .sheet(isPresented: $showWorkbench) { WorkbenchView(store: chat) }
        .sheet(isPresented: $showTurnNavigation) {
            TurnNavigationSheet(source: .local(chat.turnOutline)) { entry, _ in
                beginLocalTurnJump(entry)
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
        case .model:
            ModelPanelView(store: chat) {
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
                toggleHeaderMenu()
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
            .accessibilityLabel("\(chat.currentTitle)，\(statusText)，轻点打开会话选项")
            .frame(maxWidth: 300)
            .frame(maxWidth: .infinity, alignment: .center)

            if chat.isReady && chat.capabilities.canOpenWorkbench {
                HMGlassChromeButton(systemName: "rectangle.3.group", label: "控制台/工作台") {
                    HMHaptics.tap()
                    showWorkbench = true
                }
            } else {
                Color.clear
                    .frame(width: 44, height: 44)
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
                openHeaderPanel(.model)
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
                showTurnNavigation = true
            }
        }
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

struct LocalSidebarPage: View {
    @ObservedObject var chat: ConversationStore
    let onOpenChat: (String) -> Void
    @Binding var query: String
    @Binding var searchIDs: Set<String>?
    let archivedFilter: HMRootArchivedFilter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var renameTarget: SessionRow?
    @State private var renameText = ""
    @State private var archiveConfirmTarget: SessionRow?
    @State private var deletePrompt: SidebarDeletePrompt?
    @State private var deleteNotice: SidebarNotice?
    @State private var deleteInProgressID: String?
    @State private var deleteNoticeToken = 0
    @State private var pendingSessionMenuAction: PendingSessionMenuAction?
    @State private var sessionMenuActionToken = 0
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
        chat.sessions.filter { row in
            let archived = chat.archivedSessionIDs.contains(row.id)
            switch archivedFilter {
            case .hidden:
                if archived { return false }
            case .showAll:
                break
            case .onlyArchived:
                if !archived { return false }
            }
            if let searchIDs { return searchIDs.contains(row.id) }
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return q.isEmpty || row.title.localizedCaseInsensitiveContains(q)
        }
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

    /// 仅显示已归档：只保留含归档行的工作区组，避免空壳文件夹。
    private var displayedWorkspaces: [WorkspaceRow] {
        guard archivedFilter == .onlyArchived else { return chat.workspaces }
        return chat.workspaces.filter { !sessions(in: $0).isEmpty }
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
        .alert("重命名会话", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("会话标题", text: $renameText)
            Button("取消", role: .cancel) { renameTarget = nil }
            Button("保存") {
                if let target = renameTarget { Task { await chat.renameSession(id: target.id, title: renameText) } }
                renameTarget = nil
            }
        }
        .alert("停止并归档此会话？",
               isPresented: Binding(get: { archiveConfirmTarget != nil }, set: { if !$0 { archiveConfirmTarget = nil } }),
               presenting: archiveConfirmTarget) { row in
            Button("取消", role: .cancel) { archiveConfirmTarget = nil }
            Button("停止并归档", role: .destructive) {
                archiveConfirmTarget = nil
                archiveSession(row, stopActivity: true)
            }
        } message: { row in
            Text("「\(row.title)」仍有正在进行的工作。归档会先停止这些工作；之后可在「全部对话（显示已归档）」或「仅显示已归档」中取消归档，被停止的工作不会自动继续。")
        }
    }

    // MARK: 工作区与会话

    @ViewBuilder
    private func workspaceSection(_ workspace: WorkspaceRow) -> some View {
        let rows = sessions(in: workspace)
        let collapsed = isWorkspaceCollapsed(workspace.id)
        VStack(alignment: .leading, spacing: 6) {
            HMSidebarWorkspaceHeader(
                title: workspace.title,
                count: rows.count,
                collapsed: collapsed,
                accessibilityText: "\(workspace.title)，共 \(rows.count) 个会话，\(collapsed ? "已折叠，轻点展开" : "已展开，轻点折叠")",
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
                        .foregroundStyle(HMColor.accent)
                        .frame(width: 30, height: 30)
                        .background(HMColor.accentSoft, in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("在 \(workspace.title) 新建会话")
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

    private var pinnedSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                Text("已置顶")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                Text("\(pinnedRows.count)")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(HMColor.textTertiary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            .padding(.top, 2)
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
                            onAction: { action, _ in queueDrawerAction(action, row: row) })
            if deleteInProgressID == row.id {
                ProgressView()
                    .controlSize(.mini)
                    .tint(HMColor.warning)
                    .padding(.trailing, 14)
                    .accessibilityHidden(true)
            }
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

    /// 动作菜单完全收起后再执行所选动作，避免 renameTarget 的 alert / deletePrompt 的确认 sheet 与菜单收起冲突。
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
            renameTarget = row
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
                archiveConfirmTarget = row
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
