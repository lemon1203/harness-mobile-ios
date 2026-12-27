import SwiftUI
import UIKit
import Combine

private enum ChatRoute: Hashable {
    case conversation
}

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
    @StateObject private var chat: ConversationStore
    @StateObject private var registry = ConnectionRegistry()
    @StateObject private var drawerActions: HMDrawerLocalActionCoordinator
    /// 远程会话草稿由 App 根级持有（仅内存）：返回远程列表、切 Tab、重进会话都按 profile.id + sessionID 恢复。
    @StateObject private var remoteDrafts = RemoteChatDraftStore()
    @State private var tab = 0
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let store = ConversationStore()
        _chat = StateObject(wrappedValue: store)
        _drawerActions = StateObject(wrappedValue: HMDrawerLocalActionCoordinator(chat: store))
    }

    private var engineReady: Bool {
        if case .running(let record) = node.phase, record.engine?.state == "ready", node.launchURL != nil {
            return true
        }
        return false
    }

    var body: some View {
        Group {
            // 封面/启动占位：官方 web 引擎就绪前不展示底部 Tab，避免切到尚未可用的页面。
            if engineReady {
                MainTabView(node: node,
                            chat: chat,
                            registry: registry,
                            drawerActions: drawerActions,
                            remoteDrafts: remoteDrafts,
                            tab: $tab)
            } else {
                LaunchStatusView(phase: node.phase)
            }
        }
        .onAppear { node.start() }
        .onChange(of: node.launchURL) { value in
            if let value { chat.configure(launchURL: value) }
        }
        .onChange(of: scenePhase) { phase in
            guard phase == .active, engineReady else { return }
            // iOS 可能收回监听 socket：先让 Node 插件探测/原端口重听，再重建 Swift 侧 WebSocket 流。
            node.requestListenerCheck()
            Task {
                try? await Task.sleep(for: .milliseconds(700))
                await chat.reconnectAfterForeground()
            }
        }
    }
}

struct MainTabView: View {
    @ObservedObject var node: NodeHost
    @ObservedObject var chat: ConversationStore
    @ObservedObject var registry: ConnectionRegistry
    @ObservedObject var drawerActions: HMDrawerLocalActionCoordinator
    let remoteDrafts: RemoteChatDraftStore
    @Binding var tab: Int
    @State private var hidesSolidTabBar = false  // 兼容 LocalRootView 绑定；始终原生 Tab
    @State private var localPath: [ChatRoute] = []
    @State private var remotePath: [RemoteRootRoute] = []
    @State private var drawerPresented = false
    @State private var drawerBackend: HMDrawerBackend = .local
    @State private var drawerRefreshToken = 0
    @State private var activeRemoteProfileID: UUID?
    @State private var activeRemoteSessionID: String?
    @State private var activeRemoteRow: RemoteSessionRow?
    @State private var showLocalArchive = false
    @State private var showRemoteProfiles = false
    @State private var showRemoteArchive = false

    var body: some View {
        TabView(selection: $tab) {
            LocalRootView(node: node,
                          chat: chat,
                          hidesSolidTabBar: $hidesSolidTabBar,
                          path: $localPath,
                          onSwitchToRemote: { selectTab(1) },
                          onOpenDrawer: { openDrawer(.local) },
                          onNewSession: { startNewLocalSession() })
                .tabItem { Label("本机", systemImage: "iphone") }
                .tag(0)
            RemoteRootView(registry: registry,
                           remoteDrafts: remoteDrafts,
                           path: $remotePath,
                           activeProfileID: $activeRemoteProfileID,
                           activeSessionID: $activeRemoteSessionID,
                           activeSessionRow: $activeRemoteRow,
                           onSwitchToLocal: { selectTab(0) },
                           onOpenDrawer: { openRemoteDrawer() },
                           onOpenProfiles: { showRemoteProfiles = true })
                .tabItem { Label("远程", systemImage: "desktopcomputer") }
                .tag(1)
            ExtensionsView(chat: chat)
                .tabItem { Label("扩展", systemImage: "puzzlepiece.extension") }
                .tag(2)
            SettingsView(chat: chat)
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(3)
        }
        .tint(HMColor.accent)
        .onAppear {
            drawerActions.onOpenChat = { _ in
                tab = 0
                localPath = [.conversation]
            }
            if activeRemoteProfileID == nil { activeRemoteProfileID = registry.profiles.first?.id }
        }
        .onChange(of: tab) { _, next in
            if next == 0 { drawerBackend = .local }
            if next == 1 {
                if let id = activeRemoteProfileID ?? registry.profiles.first?.id {
                    activeRemoteProfileID = id
                    drawerBackend = .remote(profileID: id)
                }
            }
            drawerRefreshToken &+= 1
        }
        .onChange(of: chat.currentSessionID) { _, sessionID in
            if sessionID != nil && localPath.isEmpty { localPath = [.conversation] }
        }
        .onChange(of: registry.profiles.map(\.id)) { _, ids in
            if let active = activeRemoteProfileID, !ids.contains(active) {
                activeRemoteProfileID = ids.first
                activeRemoteSessionID = nil
                activeRemoteRow = nil
                remotePath = []
                if case .remote = drawerBackend {
                    if let first = ids.first { drawerBackend = .remote(profileID: first) }
                    else { drawerBackend = .local }
                }
            }
        }
        .overlay {
            HMDrawerOverlay(chat: chat,
                            registry: registry,
                            actionCoordinator: drawerActions,
                            isPresented: $drawerPresented,
                            backend: $drawerBackend,
                            refreshToken: $drawerRefreshToken,
                            activeRemoteProfileID: $activeRemoteProfileID,
                            activeRemoteSessionID: $activeRemoteSessionID,
                            onSelectLocal: { id in
                                selectLocalSession(id)
                            },
                            onSelectRemote: { profileID, sessionID in
                                selectRemoteSession(profileID: profileID, sessionID: sessionID)
                            },
                            onNewLocalSession: { startNewLocalSession() },
                            onOpenSettings: { tab = 3 },
                            onOpenExtensions: { tab = 2 },
                            onOpenLocalArchive: { showLocalArchive = true },
                            onOpenRemoteArchive: { profileID in
                                activeRemoteProfileID = profileID
                                showRemoteArchive = true
                            },
                            onOpenRemoteProfiles: { showRemoteProfiles = true })
        }
        .sheet(isPresented: $showLocalArchive) { SessionManagementView(chat: chat) }
        .sheet(isPresented: $showRemoteProfiles) {
            RemoteConnectionsView(registry: registry,
                                  remoteDrafts: remoteDrafts,
                                  onSwitchToLocal: { showRemoteProfiles = false; selectTab(0) },
                                  managementOnly: true)
        }
        .sheet(isPresented: $showRemoteArchive) {
            if let profileID = activeRemoteProfileID ?? registry.profiles.first?.id,
               let profile = registry.profiles.first(where: { $0.id == profileID }) {
                NavigationStack {
                    RemoteConnectionDetailView(profile: profile,
                                               state: registry.state(for: profile.id),
                                               registry: registry,
                                               remoteDrafts: remoteDrafts,
                                               onSwitchToLocal: { showRemoteArchive = false; selectTab(0) },
                                               showsActiveSessions: false,
                                               initialContentMode: .archived)
                }
            }
        }
    }

    /// 纯 Tab 切换：只改选中标签，不触碰两边 NavigationStack 的路径（对方在聊天就回聊天，在列表就回列表）。
    private func selectTab(_ target: Int) {
        guard tab != target else { return }
        tab = target
    }

    private func openDrawer(_ backend: HMDrawerBackend) {
        drawerBackend = backend
        drawerPresented = true
        drawerRefreshToken &+= 1
    }

    private func openRemoteDrawer() {
        guard let id = activeRemoteProfileID ?? registry.profiles.first?.id else {
            showRemoteProfiles = true
            return
        }
        activeRemoteProfileID = id
        openDrawer(.remote(profileID: id))
    }

    private func startNewLocalSession() {
        tab = 0
        Task {
            await chat.startNewSession()
            if chat.currentSessionID != nil { localPath = [.conversation] }
        }
    }

    private func selectLocalSession(_ id: String) {
        tab = 0
        Task {
            await chat.switchSession(id)
            if chat.currentSessionID == id { localPath = [.conversation] }
        }
    }

    private func selectRemoteSession(profileID: UUID, sessionID: String) {
        guard let profile = registry.profiles.first(where: { $0.id == profileID }) else { return }
        let state = registry.state(for: profile.id)
        guard let row = state.sessions.first(where: { $0.id == sessionID })
                ?? state.archivedSessions.first(where: { $0.id == sessionID }) else { return }
        activeRemoteProfileID = profileID
        activeRemoteSessionID = sessionID
        activeRemoteRow = row
        remotePath = [.chat]
        tab = 1
    }
}

/// 本机 Tab 的根就是整页侧边栏（工作区/会话/新建/搜索/回收站入口）；设置由底部原生 Tab 提供，选中会话后 push 到聊天详情。
struct LocalRootView: View {
    @ObservedObject var node: NodeHost
    @ObservedObject var chat: ConversationStore
    @Binding var hidesSolidTabBar: Bool
    @Binding var path: [ChatRoute]
    var onSwitchToRemote: (() -> Void)? = nil
    var onOpenDrawer: (() -> Void)? = nil
    var onNewSession: (() -> Void)? = nil

    var body: some View {
        NavigationStack(path: $path) {
            localHomeCard
                .navigationDestination(for: ChatRoute.self) { _ in
                    ChatDetailView(chat: chat,
                                   hidesSolidTabBar: $hidesSolidTabBar,
                                   onSwitchToRemote: onSwitchToRemote,
                                   onOpenDrawer: onOpenDrawer)
                }
        }
    }

    /// M2 过渡期：本机 Tab 只展示当前会话卡，唯一会话列表在全局抽屉。
    private var localHomeCard: some View {
        ZStack {
            HMBackdrop()
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(chat.isReady ? HMColor.success : HMColor.warning)
                        .frame(width: 8, height: 8)
                    Text(chat.isReady ? "本机引擎已就绪" : "正在连接本机引擎")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(HMColor.textSecondary)
                    Spacer(minLength: 0)
                }
                Text("本机会话")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(HMColor.textPrimary)
                Text("打开抽屉选择已有会话，或新建会话后继续与本机 Agent 对话。")
                    .font(.footnote)
                    .foregroundStyle(HMColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button {
                        HMHaptics.tap()
                        onOpenDrawer?()
                    } label: {
                        Label("打开会话抽屉", systemImage: "line.3.horizontal")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(HMColor.textPrimary)
                            .padding(.horizontal, 16)
                            .frame(height: 44)
                            .contentShape(Capsule())
                    }
                    .modifier(HMGlassCapsuleModifier())
                    .buttonStyle(.plain)
                    .accessibilityLabel("打开会话抽屉")

                    Button {
                        HMHaptics.tap()
                        onNewSession?()
                    } label: {
                        Label("新建会话", systemImage: "square.and.pencil")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(HMColor.textPrimary)
                            .padding(.horizontal, 16)
                            .frame(height: 44)
                            .contentShape(Capsule())
                    }
                    .modifier(HMGlassCapsuleModifier())
                    .buttonStyle(.plain)
                    .accessibilityLabel("新建会话")
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, HMMetrics.pagePadding)
            .padding(.top, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("本机")
        .navigationBarTitleDisplayMode(.inline)
    }
}

enum RemoteRootRoute: Hashable {
    case chat
}

/// 远程 Tab 过渡期：只展示当前远程会话卡或设备卡，唯一会话列表在全局抽屉。
struct RemoteRootView: View {
    @ObservedObject var registry: ConnectionRegistry
    let remoteDrafts: RemoteChatDraftStore
    @Binding var path: [RemoteRootRoute]
    @Binding var activeProfileID: UUID?
    @Binding var activeSessionID: String?
    @Binding var activeSessionRow: RemoteSessionRow?
    var onSwitchToLocal: (() -> Void)? = nil
    var onOpenDrawer: (() -> Void)? = nil
    var onOpenProfiles: (() -> Void)? = nil

    private var profile: ConnectionProfile? {
        guard let activeProfileID else { return registry.profiles.first }
        return registry.profiles.first(where: { $0.id == activeProfileID }) ?? registry.profiles.first
    }

    private var profileStatus: RemoteConnectionStatus? {
        guard let profile else { return nil }
        return registry.state(for: profile.id).status
    }

    var body: some View {
        NavigationStack(path: $path) {
            remoteHomeCard
                .navigationDestination(for: RemoteRootRoute.self) { route in
                    switch route {
                    case .chat:
                        if let profile, let activeSessionRow, let activeSessionID {
                            RemoteChatView(profile: profile,
                                           session: activeSessionRow,
                                           drafts: remoteDrafts,
                                           onSwitchToLocal: onSwitchToLocal,
                                           onOpenDrawer: onOpenDrawer)
                                .id("\(profile.id.uuidString)|\(activeSessionID)")
                        }
                    }
                }
        }
    }

    private var remoteHomeCard: some View {
        ZStack {
            HMBackdrop()
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(profileStatus == .online ? HMColor.success : HMColor.warning)
                        .frame(width: 8, height: 8)
                    Text(profile?.name ?? "尚未配对远程电脑")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(HMColor.textSecondary)
                    Spacer(minLength: 0)
                }
                Text(profile?.name ?? "远程电脑")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(HMColor.textPrimary)
                Text("打开抽屉选择电脑上的会话；配对、线路与归档恢复仍可在「电脑」中管理。")
                    .font(.footnote)
                    .foregroundStyle(HMColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button {
                        HMHaptics.tap()
                        onOpenDrawer?()
                    } label: {
                        Label("打开会话抽屉", systemImage: "line.3.horizontal")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(HMColor.textPrimary)
                            .padding(.horizontal, 16)
                            .frame(height: 44)
                            .contentShape(Capsule())
                    }
                    .modifier(HMGlassCapsuleModifier())
                    .buttonStyle(.plain)
                    .accessibilityLabel("打开会话抽屉")

                    Button {
                        HMHaptics.tap()
                        onOpenProfiles?()
                    } label: {
                        Label("电脑", systemImage: "desktopcomputer")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(HMColor.textPrimary)
                            .padding(.horizontal, 16)
                            .frame(height: 44)
                            .contentShape(Capsule())
                    }
                    .modifier(HMGlassCapsuleModifier())
                    .buttonStyle(.plain)
                    .accessibilityLabel("配对与管理远程电脑")
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, HMMetrics.pagePadding)
            .padding(.top, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("远程")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 聊天详情：顶部仅返回/标题/按需工作台入口；进入后立即隐藏底部 Tab，返回整页侧边栏恢复 Tab。
struct ChatDetailView: View {
    @ObservedObject var chat: ConversationStore
    @Binding var hidesSolidTabBar: Bool
    /// 标题菜单里的「切换到电脑」入口：只切到远程 Tab，保留本机/远程各自 NavigationStack 原有路径。
    var onSwitchToRemote: (() -> Void)? = nil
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
        // ON 态根不注入 `.automatic` 后，由这里的 pushed `.hidden` 隐藏原生 Liquid Glass Tab；
        // OFF 态由 MainTabView 的根级隐藏覆盖原生条，并由 hidesSolidTabBar 隐藏实底自定义 Tab。
        .toolbar(.hidden, for: .tabBar)
        // 隐藏原生 navigationBar 后 UIKit 会重置 interactivePopGestureRecognizer.delegate；
        // 在详情页再挂一次桥接（与侧栏根同一 coordinator，幂等）确保左缘右滑返回始终可用。
        .hmEnableInteractivePop()
        .onAppear { hidesSolidTabBar = true }
        .onDisappear {
            hidesSolidTabBar = false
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
            HMGlassChromeButton(systemName: "chevron.left",
                                label: onOpenDrawer != nil ? "打开会话抽屉" : "返回侧边栏") {
                HMHaptics.tap()
                if let onOpenDrawer { onOpenDrawer() } else { dismiss() }
            }
            .frame(width: 48)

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
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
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
            if let onSwitchToRemote {
                HMDivider(leadingInset: 14)
                HMChatMenuRow(icon: "desktopcomputer",
                              title: "切换到电脑",
                              hint: "只切换底部标签，保留两边页面的当前位置") {
                    HMHaptics.tap()
                    closeHeaderPanel()
                    onSwitchToRemote()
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
    let onOpenChat: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searchText = ""
    @State private var searchIDs: Set<String>?
    @State private var renameTarget: SessionRow?
    @State private var renameText = ""
    @State private var showAddWorkspace = false
    @State private var selectedWorkspaceFilter: String?
    @State private var deletePrompt: SidebarDeletePrompt?
    @State private var deleteNotice: SidebarNotice?
    @State private var deleteInProgressID: String?
    @State private var deleteNoticeToken = 0
    @State private var showSessionManagement = false
    @State private var pendingSessionMenuAction: PendingSessionMenuAction?
    @State private var sessionMenuActionToken = 0
    @State private var collapsedWorkspaceIDs: Set<String> = Set(
        UserDefaults.standard.stringArray(forKey: "harness-mobile.sidebar.collapsed-workspaces.v1") ?? []
    )

    private var isSearching: Bool {
        searchIDs != nil || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
            if chat.archivedSessionIDs.contains(row.id) { return false }
            if let searchIDs { return searchIDs.contains(row.id) }
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            return query.isEmpty || row.title.localizedCaseInsensitiveContains(query)
        }
    }

    private func sessions(in workspace: WorkspaceRow) -> [SessionRow] {
        let ids = Set(workspace.sessionIds)
        return visibleSessions.filter { ids.contains($0.id) }
            .sorted { a, b in
                let pa = chat.pinnedSessionIDs.firstIndex(of: a.id) ?? Int.max
                let pb = chat.pinnedSessionIDs.firstIndex(of: b.id) ?? Int.max
                if pa != pb { return pa < pb }
                return a.updatedAt > b.updatedAt
            }
    }

    private var orphanSessions: [SessionRow] {
        let known = Set(chat.workspaces.flatMap { $0.sessionIds })
        return visibleSessions.filter { !known.contains($0.id) }.sorted { $0.updatedAt > $1.updatedAt }
    }

    private var enginePillTint: Color {
        chat.isReady ? HMColor.success : HMColor.warning
    }

    private var filteredWorkspaces: [WorkspaceRow] {
        guard let filter = selectedWorkspaceFilter else { return chat.workspaces }
        return chat.workspaces.filter { $0.id == filter }
    }

    var body: some View {
        ZStack {
            HMBackdrop()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let deleteNotice {
                        deleteNoticeBanner(deleteNotice)
                    }
                    engineStatusRow
                    searchField
                    workspaceFilterChips

                    ForEach(filteredWorkspaces) { workspace in
                        workspaceSection(workspace)
                    }

                    if selectedWorkspaceFilter == nil, !orphanSessions.isEmpty || chat.workspaces.isEmpty {
                        orphanSection
                    }

                    footer
                }
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.top, 6)
                .padding(.bottom, 28)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await chat.loadSessions() }
        }
        .navigationTitle("会话")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    HMHaptics.tap()
                    showAddWorkspace = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                }
                .accessibilityLabel("新建工作区")

                Button {
                    HMHaptics.tap()
                    Task {
                        await chat.startNewSession()
                        onOpenChat()
                    }
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .accessibilityLabel("新建会话")
            }
        }
        .onAppear { Task { await chat.loadSessions() } }
        .onChange(of: chat.workspaces) { _ in
            if let filter = selectedWorkspaceFilter, !chat.workspaces.contains(where: { $0.id == filter }) {
                selectedWorkspaceFilter = nil
            }
        }
        .sheet(isPresented: $showAddWorkspace) { AddWorkspaceView(chat: chat) }
        .sheet(isPresented: $showSessionManagement) { SessionManagementView(chat: chat) }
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
    }

    // MARK: 顶部

    /// Fish 式极简状态行：仅状态点 + 文字，不抢眼。
    private var engineStatusRow: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(enginePillTint)
                .frame(width: 6, height: 6)
            Text(chat.isReady ? "本机引擎已就绪" : "正在连接本机引擎")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }

    private var workspaceFilterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                HMSidebarFilterChip(title: "全部", count: visibleSessions.count, selected: selectedWorkspaceFilter == nil) {
                    HMHaptics.select()
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { selectedWorkspaceFilter = nil }
                }
                ForEach(chat.workspaces) { workspace in
                    HMSidebarFilterChip(title: workspace.title, count: sessions(in: workspace).count, selected: selectedWorkspaceFilter == workspace.id) {
                        HMHaptics.select()
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { selectedWorkspaceFilter = workspace.id }
                    }
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 2)
        }
    }

    private var searchField: some View {
        return HMSidebarSearchField(placeholder: "搜索会话", text: $searchText, onSubmit: {
            HMHaptics.tap()
            Task { searchIDs = searchText.isEmpty ? nil : Set(await chat.searchSessions(searchText)) }
        }, onClear: {
            searchIDs = nil
        })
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
                        onOpenChat()
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "tray.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                Text(chat.workspaces.isEmpty ? "默认工作区" : "其他会话")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            .padding(.top, 2)

            if orphanSessions.isEmpty {
                emptyHint("暂无会话")
            } else {
                sessionGroup(orphanSessions)
            }
        }
    }

    /// Fish 抽屉式轻列表：行独立 44pt，无外框/无图标块，当前行浅灰底，运行中绿点/等待橙点。
    private func sessionGroup(_ rows: [SessionRow]) -> some View {
        return VStack(spacing: 2) {
            ForEach(rows) { row in sessionRow(row) }
        }
    }

    private func emptyHint(_ text: String) -> some View {
        return HMSidebarEmptyHint(text: text)
    }

    @ViewBuilder
    private func sessionRow(_ row: SessionRow) -> some View {
        let isCurrent = row.id == chat.currentSessionID
        let isPinned = chat.pinnedSessionIDs.contains(row.id)
        Button {
            guard deleteInProgressID == nil else { return }
            HMHaptics.select()
            Task {
                await chat.switchSession(row.id)
                onOpenChat()
            }
        } label: {
            HMSidebarSessionRowContent(title: row.title, highlighted: isCurrent) {
                sessionRowTrailing(row, isCurrent: isCurrent, isPinned: isPinned, deleting: deleteInProgressID == row.id)
            }
        }
        .buttonStyle(HMScaleButtonStyle(pressedScale: 0.995))
        .disabled(deleteInProgressID != nil)
        .contextMenu {
            sessionContextMenu(for: row)
        }
        .accessibilityHint("轻点打开会话，长按打开操作菜单")
    }

    @ViewBuilder
    private func sessionRowTrailing(_ row: SessionRow, isCurrent: Bool, isPinned: Bool, deleting: Bool) -> some View {
        if isPinned {
            Image(systemName: "pin.fill")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(HMColor.textTertiary)
                .accessibilityHidden(true)
        }
        if deleting {
            ProgressView().controlSize(.mini).tint(HMColor.warning)
        } else if row.running {
            Circle().fill(HMColor.success).frame(width: 7, height: 7)
        } else if isCurrent && chat.pendingApproval != nil {
            Circle().fill(HMColor.warning).frame(width: 7, height: 7)
        }
    }

    // MARK: 会话删除（移入回收站 / 彻底删除）

    /// iOS 原生上下文菜单（与 Files 一致的桌面式长按菜单）：分组对应原 startsGroup，彻底删除保持 destructive。
    @ViewBuilder
    private func sessionContextMenu(for row: SessionRow) -> some View {
        let pinned = chat.pinnedSessionIDs.contains(row.id)
        let deleteBlocked = deleteInProgressID != nil || row.running
            || (row.id == chat.currentSessionID && chat.isSending)
        Button {
            queueSessionMenuAction("pin", row: row)
        } label: {
            Label(pinned ? "取消置顶" : "置顶会话", systemImage: pinned ? "pin.fill" : "pin")
        }
        Button {
            queueSessionMenuAction("rename", row: row)
        } label: {
            Label("重命名", systemImage: "square.and.pencil")
        }
        Button {
            queueSessionMenuAction("fork", row: row)
        } label: {
            Label("分叉会话", systemImage: "arrow.triangle.branch")
        }
        Divider()
        Button {
            queueSessionMenuAction("copyID", row: row)
        } label: {
            Label("复制会话 ID", systemImage: "doc.on.doc")
        }
        Button {
            queueSessionMenuAction("exportLog", row: row)
        } label: {
            Label("导出运行日志", systemImage: "square.and.arrow.up")
        }
        Divider()
        Button {
            queueSessionMenuAction("archive", row: row)
        } label: {
            Label("归档会话", systemImage: "archivebox")
        }
        Divider()
        // ViewBuilder 的 buildBlock 上限是 10 个直接子视图；末尾两项包在 Group 内。
        Group {
            Button {
                queueSessionMenuAction("trash", row: row)
            } label: {
                Label("移入回收站", systemImage: "trash")
            }
            .disabled(deleteBlocked)
            Button(role: .destructive) {
                queueSessionMenuAction("permanent", row: row)
            } label: {
                Label("彻底删除…", systemImage: "trash.fill")
            }
            .disabled(deleteBlocked)
        }
    }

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
                    onOpenChat()
                }
            }
        case "copyID":
            UIPasteboard.general.string = row.id
            HMHaptics.success()
        case "exportLog":
            Diagnostics.copyToPasteboard()
            HMHaptics.success()
        case "archive":
            HMHaptics.tap()
            Task { await chat.archiveSession(id: row.id) }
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
                .font(.system(size: 12.5, weight: .medium))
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

    private var footer: some View {
        VStack(spacing: 2) {
            Button {
                HMHaptics.tap()
                showSessionManagement = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "archivebox")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .frame(width: 20)
                    Text("回收站与归档")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(HMColor.textPrimary)
                    Spacer(minLength: 6)
                }
                .padding(.horizontal, 12)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("回收站与归档")
        }
        .padding(.top, 8)
    }
}
