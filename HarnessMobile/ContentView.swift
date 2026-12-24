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
    @StateObject private var chat = ChatStore()
    @State private var tab = 0
    @Environment(\.scenePhase) private var scenePhase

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
                MainTabView(node: node, chat: chat, tab: $tab)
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
    @ObservedObject var chat: ChatStore
    @Binding var tab: Int
    @State private var hidesSolidTabBar = false  // 兼容 LocalRootView 绑定；始终原生 Tab

    var body: some View {
        TabView(selection: $tab) {
            LocalRootView(node: node, chat: chat, selectedTab: $tab, hidesSolidTabBar: $hidesSolidTabBar)
                .tabItem { Label("本机", systemImage: "iphone") }
                .tag(0)
            RemoteConnectionsView()
                .tabItem { Label("远程", systemImage: "desktopcomputer") }
                .tag(1)
            SettingsView(chat: chat)
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(2)
        }
        .tint(HMColor.accent)
    }
}

/// 本机 Tab 的根就是整页侧边栏（工作区/会话/新建/搜索/设置入口）；选中会话后 push 到聊天详情。
struct LocalRootView: View {
    @ObservedObject var node: NodeHost
    @ObservedObject var chat: ChatStore
    @Binding var selectedTab: Int
    @Binding var hidesSolidTabBar: Bool
    @State private var path: [ChatRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            LocalSidebarPage(chat: chat, onOpenChat: { path.append(.conversation) }, onOpenSettings: { selectedTab = 2 })
                .hmEnableInteractivePop()
                .navigationDestination(for: ChatRoute.self) { _ in
                    ChatDetailView(chat: chat, hidesSolidTabBar: $hidesSolidTabBar)
                }
        }
    }
}

/// 聊天详情：顶部仅返回/标题/按需工作台入口；进入后立即隐藏底部 Tab，返回整页侧边栏恢复 Tab。
struct ChatDetailView: View {
    @ObservedObject var chat: ChatStore
    @Binding var hidesSolidTabBar: Bool
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var showWorkbench = false
    @State private var showHeaderMenu = false
    @State private var showModeSheet = false
    @State private var showModelPanel = false
    @State private var showPermissionPicker = false
    @State private var showSessionActions = false
    @State private var pendingPermissionChoice: PermissionOption?
    @State private var pendingPermission: PermissionOption?
    @State private var renameSessionTarget = false
    @State private var renameSessionText = ""
    @State private var confirmDeletePermanent = false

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
                ChatView(store: chat)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .onDisappear { hidesSolidTabBar = false }
        .sheet(isPresented: $showWorkbench) { WorkbenchView(store: chat) }
        .sheet(isPresented: $showModeSheet) { HMPresetModeSheet(store: chat) }
        .sheet(isPresented: $showModelPanel) {
            ModelPanelView(store: chat) { showModelPanel = false }
        }
        .sheet(isPresented: $showPermissionPicker, onDismiss: { handlePendingPermissionChoice() }) {
            PermissionPickerSheet(
                title: "Agent 权限",
                subtitle: "当前会话的权限，切换后立即生效（当前：\(chat.currentPermissionDisplayName)）",
                options: chat.permissionOptions,
                selectedValue: chat.currentPermission,
                footerNote: "权限只影响当前会话；新会话默认权限在「设置 → 默认权限」中配置。选择完全访问或自动前会再次确认。",
                onChoose: { option in pendingPermissionChoice = option }
            )
            .environmentObject(settings)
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
        .sheet(isPresented: $showSessionActions) { sessionActionSheet }
        .alert("重命名会话", isPresented: $renameSessionTarget) {
            TextField("会话标题", text: $renameSessionText)
            Button("取消", role: .cancel) { renameSessionTarget = false }
            Button("保存") {
                if let sid = chat.currentSessionID, !renameSessionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Task { await chat.renameSession(id: sid, title: renameSessionText) }
                }
                renameSessionTarget = false
            }
        }
        .sheet(isPresented: $confirmDeletePermanent) {
            SessionDeleteConfirmSheet(title: chat.currentTitle, isCurrent: true, onConfirm: {
                if let sid = chat.currentSessionID {
                    Task { _ = try? await chat.deleteSessionPermanently(id: sid) }
                }
            })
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

    private var sessionActionSheet: some View {
        let row = SessionRow(id: chat.currentSessionID ?? "",
                             title: chat.currentTitle,
                             running: chat.isSending,
                             cwd: nil,
                             updatedAt: Date().timeIntervalSince1970,
                             blank: false)
        let blocked = chat.isSending
        return HMSolidActionSheet(
            title: "会话操作",
            subject: row.title,
            items: [
                HMSolidActionItem(id: "rename", title: "重命名", icon: "square.and.pencil"),
                HMSolidActionItem(id: "fork", title: "分叉会话", icon: "arrow.triangle.branch", isDisabled: blocked),
                HMSolidActionItem(id: "archive", title: "归档会话", icon: "archivebox", isDisabled: blocked, startsGroup: true),
                HMSolidActionItem(id: "trash", title: "移入回收站", icon: "trash", tone: .warning, isDisabled: blocked, startsGroup: true),
                HMSolidActionItem(id: "permanent", title: "彻底删除…", icon: "trash.fill", tone: .destructive, isDisabled: blocked)
            ],
            footerNote: blocked ? "该会话正在运行；请先停止后再执行删除/归档操作。" : nil,
            onSelect: { action in
                switch action {
                case "rename":
                    renameSessionText = chat.currentTitle
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { renameSessionTarget = true }
                case "fork":
                    guard let sid = chat.currentSessionID else { return }
                    Task { if let child = await chat.forkSession(id: sid) { await chat.switchSession(child) } }
                case "archive":
                    guard let sid = chat.currentSessionID else { return }
                    Task { await chat.archiveSession(id: sid) }
                case "trash":
                    guard let sid = chat.currentSessionID else { return }
                    Task { _ = try? await chat.moveSessionToTrash(id: sid) }
                case "permanent":
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { confirmDeletePermanent = true }
                default: break
                }
            }
        )
    }

    /// 三列对称：左圆形返回 / 中真正居中玻璃胶囊 / 右圆形工作台；点胶囊弹单层玻璃操作卡片。
    private var chatHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            HMGlassChromeButton(systemName: "chevron.left", label: "返回侧边栏") {
                HMHaptics.tap()
                dismiss()
            }
            .frame(width: 48)

            ZStack(alignment: .top) {
                Button {
                    HMHaptics.tap()
                    withAnimation(.easeOut(duration: 0.16)) { showHeaderMenu.toggle() }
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
                    .frame(height: 40)
                    .modifier(HMGlassCapsuleModifier())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(chat.currentTitle)，\(statusText)，轻点打开会话选项")

                if showHeaderMenu {
                    headerMenuCard
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                        .zIndex(2)
                }
            }
            .frame(maxWidth: 300)
            .frame(maxWidth: .infinity, alignment: .center)

            if chat.isReady {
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
        VStack(alignment: .leading, spacing: 0) {
            menuRow(icon: "slider.horizontal.3", title: "切换模式", value: presetTitle) {
                showHeaderMenu = false
                showModeSheet = true
            }
            HMDivider(leadingInset: 14)
            menuRow(icon: "cpu", title: "选择模型", value: chat.selectedModel?.name ?? "选择模型") {
                showHeaderMenu = false
                showModelPanel = true
            }
            if chat.selectedPreset != "chat" {
                HMDivider(leadingInset: 14)
                menuRow(icon: "checkmark.shield", title: "Agent 权限", value: chat.currentPermissionDisplayName) {
                    showHeaderMenu = false
                    showPermissionPicker = true
                }
            }
            HMDivider(leadingInset: 14)
            menuRow(icon: "ellipsis.circle", title: "会话操作…", value: nil) {
                showHeaderMenu = false
                showSessionActions = true
            }
        }
        .padding(.vertical, 4)
        .modifier(HMGlassContainerModifier(cornerRadius: 18))
        .shadow(color: HMColor.shadow, radius: 10, x: 0, y: 6)
        .offset(y: 46)
    }

    private func menuRow(icon: String, title: String, value: String?, action: @escaping () -> Void) -> some View {
        Button {
            action()
        } label: {
            HStack(spacing: 9) {
                Image(systemName: icon).font(.system(size: 13, weight: .medium)).foregroundStyle(HMColor.textSecondary).frame(width: 18)
                Text(title).font(.system(size: 14, weight: .regular)).foregroundStyle(HMColor.textPrimary)
                Spacer(minLength: 6)
                if let value {
                    Text(value).font(.system(size: 12, weight: .regular)).foregroundStyle(HMColor.textSecondary).lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

// MARK: - 本机侧边栏（整页）

struct LocalSidebarPage: View {
    @ObservedObject var chat: ChatStore
    let onOpenChat: () -> Void
    let onOpenSettings: () -> Void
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
    @State private var actionSession: SessionRow?
    @State private var pendingSessionMenuAction: PendingSessionMenuAction?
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

    private var heroSubtitle: String {
        let name = HMPresetDisplay.name(for: chat.selectedPreset,
                                        officialName: chat.agentPresets.first(where: { $0.id == chat.selectedPreset })?.name)
        return "\(name) · 当前模式"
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
                    newSessionRow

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
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack(spacing: 4) {
                    Button {
                        HMHaptics.tap()
                        showAddWorkspace = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(HMColor.accent)
                            .frame(width: 40, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(HMScaleButtonStyle())
                    .accessibilityLabel("新建工作区")

                    Button {
                        HMHaptics.tap()
                        Task {
                            await chat.startNewSession()
                            onOpenChat()
                        }
                    } label: {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(HMColor.accent)
                            .frame(width: 40, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(HMScaleButtonStyle())
                    .accessibilityLabel("新建会话")
                }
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
        .sheet(item: $actionSession, onDismiss: { executePendingSessionMenuAction() }) { row in
            let blocked = deleteInProgressID != nil || row.running
                || (row.id == chat.currentSessionID && chat.isSending)
            HMSolidActionSheet(
                title: "会话操作",
                subject: row.title,
                items: sessionMenuItems(for: row),
                footerNote: blocked
                    ? "该会话正在运行；请先停止后再移入回收站或彻底删除。"
                    : "彻底删除会先移入回收站，再永久清除条目，并会再次确认。",
                onSelect: { actionID in
                    pendingSessionMenuAction = PendingSessionMenuAction(session: row, action: actionID)
                }
            )
        }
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

    private var newSessionRow: some View {
        Button {
            HMHaptics.tap()
            Task {
                await chat.startNewSession()
                onOpenChat()
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(HMColor.ink)
                    .frame(width: 20)
                Text("新会话")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(HMColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .accessibilityLabel("新建会话，当前\(heroSubtitle)")
    }

    private var workspaceFilterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                workspaceChip(title: "全部", count: visibleSessions.count, selected: selectedWorkspaceFilter == nil) {
                    HMHaptics.select()
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { selectedWorkspaceFilter = nil }
                }
                ForEach(chat.workspaces) { workspace in
                    workspaceChip(title: workspace.title, count: sessions(in: workspace).count, selected: selectedWorkspaceFilter == workspace.id) {
                        HMHaptics.select()
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { selectedWorkspaceFilter = workspace.id }
                    }
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 2)
        }
    }

    private func workspaceChip(title: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        return Button {
            action()
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text("\(count)")
                    .font(.system(size: 11.5, weight: .medium))
                    .opacity(0.65)
            }
            .foregroundStyle(selected ? HMColor.accent : HMColor.textSecondary)
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background(selected ? AnyShapeStyle(HMColor.control) : AnyShapeStyle(HMColor.surface), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(HMScaleButtonStyle())
        .accessibilityLabel("\(title)，\(count) 个会话\(selected ? "，已选中" : "")")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(HMColor.textTertiary)
            TextField("搜索会话", text: $searchText)
                .font(.system(size: 15.5))
                .foregroundStyle(HMColor.textPrimary)
                .tint(HMColor.accent)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit {
                    HMHaptics.tap()
                    Task { searchIDs = searchText.isEmpty ? nil : Set(await chat.searchSessions(searchText)) }
                }
            if !searchText.isEmpty {
                Button {
                    HMHaptics.tap()
                    searchText = ""
                    searchIDs = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(HMColor.textTertiary)
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
        .background(HMColor.surfaceMuted, in: Capsule())
    }

    // MARK: 工作区与会话

    @ViewBuilder
    private func workspaceSection(_ workspace: WorkspaceRow) -> some View {
        let rows = sessions(in: workspace)
        let collapsed = isWorkspaceCollapsed(workspace.id)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Button {
                    toggleWorkspaceCollapsed(workspace.id)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(HMColor.textTertiary)
                            .rotationEffect(.degrees(collapsed ? -90 : 0))
                            .frame(width: 14)
                        Image(systemName: "folder")
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(HMColor.textSecondary)
                        Text(workspace.title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(1)
                        Text("\(rows.count)")
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(HMColor.textTertiary)
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(workspace.title)，共 \(rows.count) 个会话，\(collapsed ? "已折叠，轻点展开" : "已展开，轻点折叠")")

                HMGlassChromeButton(systemName: "plus", label: "在 \(workspace.title) 新建会话") {
                    HMHaptics.tap()
                    Task {
                        await chat.startNewSession(in: workspace)
                        onOpenChat()
                    }
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)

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
        return Text(text)
            .font(.system(size: 13, weight: .regular))
            .foregroundStyle(HMColor.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
    }

    @ViewBuilder
    private func sessionRow(_ row: SessionRow) -> some View {
        let isCurrent = row.id == chat.currentSessionID
        let isPinned = chat.pinnedSessionIDs.contains(row.id)
        Button {
            guard actionSession == nil, deleteInProgressID == nil else { return }
            HMHaptics.select()
            Task {
                await chat.switchSession(row.id)
                onOpenChat()
            }
        } label: {
            HStack(spacing: 8) {
                Text(row.title)
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(HMColor.textTertiary)
                        .accessibilityHidden(true)
                }
                if deleteInProgressID == row.id {
                    ProgressView().controlSize(.mini).tint(HMColor.warning)
                } else if row.running {
                    Circle().fill(HMColor.success).frame(width: 7, height: 7)
                } else if isCurrent && chat.pendingApproval != nil {
                    Circle().fill(HMColor.warning).frame(width: 7, height: 7)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(isCurrent ? HMColor.surfaceMuted : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle(pressedScale: 0.995))
        .disabled(deleteInProgressID == row.id)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.42, maximumDistance: 26)
                .onEnded { _ in
                    guard deleteInProgressID == nil else { return }
                    HMHaptics.press()
                    actionSession = row
                }
        )
        .accessibilityHint("轻点打开会话，长按打开操作菜单")
        .accessibilityAction(named: Text("更多操作")) {
            guard deleteInProgressID == nil else { return }
            HMHaptics.press()
            actionSession = row
        }
    }

    // MARK: 会话删除（移入回收站 / 彻底删除）

    private func sessionMenuItems(for row: SessionRow) -> [HMSolidActionItem] {
        let pinned = chat.pinnedSessionIDs.contains(row.id)
        let deleteBlocked = deleteInProgressID != nil || row.running
            || (row.id == chat.currentSessionID && chat.isSending)
        return [
            HMSolidActionItem(id: "pin",
                              title: pinned ? "取消置顶" : "置顶会话",
                              icon: pinned ? "pin.fill" : "pin"),
            HMSolidActionItem(id: "rename", title: "重命名", icon: "square.and.pencil"),
            HMSolidActionItem(id: "fork", title: "分叉会话", icon: "arrow.triangle.branch"),
            HMSolidActionItem(id: "copyID", title: "复制会话 ID", icon: "doc.on.doc", startsGroup: true),
            HMSolidActionItem(id: "exportLog", title: "导出运行日志", icon: "square.and.arrow.up"),
            HMSolidActionItem(id: "archive", title: "归档会话", icon: "archivebox", startsGroup: true),
            HMSolidActionItem(id: "trash",
                              title: "移入回收站",
                              icon: "trash",
                              tone: .warning,
                              isDisabled: deleteBlocked,
                              startsGroup: true),
            HMSolidActionItem(id: "permanent",
                              title: "彻底删除…",
                              icon: "trash.fill",
                              tone: .destructive,
                              isDisabled: deleteBlocked)
        ]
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

            Button {
                HMHaptics.tap()
                onOpenSettings()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(HMColor.textPrimary)
                        .frame(width: 32, height: 32)
                        .background(HMColor.control, in: Circle())
                    Text("设置")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(HMColor.textPrimary)
                    Spacer(minLength: 4)
                    HStack(spacing: 5) {
                        Circle().fill(enginePillTint).frame(width: 6, height: 6)
                        Text(chat.isReady ? "引擎运行中" : "连接中")
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(HMColor.textSecondary)
                    }
                }
                .padding(.horizontal, 8)
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("设置，\(chat.isReady ? "引擎运行中" : "连接中")")
        }
        .padding(.top, 8)
    }
}
