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
    @Environment(\.hmGlassEnabled) private var glassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hidesSolidTabBar = false

    /// 液态玻璃只留给 Tab：ON（且系统未开启降低透明度/增强对比度）时完全交给系统原生 TabView；
    /// OFF 或辅助功能回退时隐藏原生 Tab bar，并绘制固定不透明实底 Tab（不再试图用 toolbarBackground 压住系统玻璃）。
    private var usesNativeGlassTabBar: Bool {
        glassEnabled && !reduceTransparency && contrast != .increased
    }

    var body: some View {
        TabView(selection: $tab) {
            LocalRootView(node: node, chat: chat, selectedTab: $tab, hidesSolidTabBar: $hidesSolidTabBar)
                .tabItem { Label("本机", systemImage: "iphone") }
                .tag(0)
                .modifier(HMTabBarNativeVisibility(hidden: !usesNativeGlassTabBar))
            RemoteConnectionsView()
                .tabItem { Label("远程", systemImage: "desktopcomputer") }
                .tag(1)
                .modifier(HMTabBarNativeVisibility(hidden: !usesNativeGlassTabBar))
            SettingsView(chat: chat)
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(2)
                .modifier(HMTabBarNativeVisibility(hidden: !usesNativeGlassTabBar))
        }
        .tint(HMColor.accent)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !usesNativeGlassTabBar && !hidesSolidTabBar {
                HMSolidTabBar(selection: $tab)
            }
        }
    }
}

/// 仅在需要隐藏原生 Tab bar 时施加 `.toolbar(.hidden, for: .tabBar)`；不需要隐藏时原样返回，不注入任何可见性。
/// 注意 1：液态玻璃 ON 态的 tab 根上不能写 `.toolbar(.automatic, for: .tabBar)`——根上的显式 `.automatic`
/// 会压过 pushed `ChatDetailView` 的 `.toolbar(.hidden, for: .tabBar)`，iOS 27 原生 Liquid Glass Tab
/// 因此在聊天详情页仍然显示并占用聊天区域（build24 真机反馈）。不注入时系统按默认规则显示原生 Tab。
/// 注意 2：本 modifier 只能用于 MainTabView 上随“液态玻璃开关”静态变化的 tab 根；
/// 切勿在 NavigationStack 上按 `path.isEmpty` 动态切换（条件分支改变 NavigationStack 的视图类型/identity，
/// 会导致底层 UINavigationController 重建、build25 真机左缘右滑返回失效）。
private struct HMTabBarNativeVisibility: ViewModifier {
    let hidden: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if hidden {
            content.toolbar(.hidden, for: .tabBar)
        } else {
            content
        }
    }
}

/// 固定不透明实底 Tab 栏（仅由非液态玻璃模式使用）：三栏图标+文字、选中淡强调底、顶部发丝线、底部安全区延展、56pt 热区。
private struct HMSolidTabBar: View {
    @Binding var selection: Int
    private let items: [(title: String, icon: String, selectedIcon: String)] = [
        (title: "本机", icon: "iphone", selectedIcon: "iphone"),
        (title: "远程", icon: "desktopcomputer", selectedIcon: "desktopcomputer"),
        (title: "设置", icon: "gearshape", selectedIcon: "gearshape.fill")
    ]

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(HMColor.hairline)
                .frame(height: 0.5)
            HStack(spacing: 0) {
                ForEach(items.indices, id: \.self) { index in
                    let item = items[index]
                    let active = selection == index
                    Button {
                        guard selection != index else { return }
                        HMHaptics.select()
                        selection = index
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: active ? item.selectedIcon : item.icon)
                                .font(.system(size: 18, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? HMColor.accent : HMColor.textSecondary)
                                .frame(width: 54, height: 30)
                                .background(active ? HMColor.accentSoft : Color.clear, in: Capsule())
                            Text(item.title)
                                .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? HMColor.accent : HMColor.textSecondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(HMScaleButtonStyle(pressedScale: 0.96))
                    .accessibilityLabel(item.title)
                    .accessibilityAddTraits(active ? [.isSelected] : [])
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 2)
            .padding(.bottom, 2)
        }
        .background(HMColor.surface.ignoresSafeArea(edges: .bottom))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("底部导航")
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

    private var presetTitle: String {
        if let match = chat.agentPresets.first(where: { $0.id == chat.selectedPreset }) { return match.name }
        switch chat.selectedPreset {
        case "standard": return "Agent"
        case "chat": return "聊天"
        default: return chat.selectedPreset
        }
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
    }

    /// 会话头部：左侧返回（视觉/热区 44/48pt）+ 居中身份标题胶囊（实底）+ 右侧工作台（44/48pt）。
    /// 会话显示设置已整体迁入「设置 → 会话显示」，此处不再保留「⋯」入口。
    private var chatHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            Button {
                HMHaptics.tap()
                dismiss()
            } label: {
                HMBarIcon(systemName: "chevron.left", size: 44, iconSize: 17)
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("返回侧边栏")

            Spacer(minLength: 4)

            HStack(spacing: 7) {
                HMChatIdentityMark(symbol: identitySymbol, isActive: chat.isSending, size: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(chat.currentTitle)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        if chat.isSending {
                            HMPulsingDot(color: chat.pendingApproval != nil ? HMColor.warning : HMColor.accent)
                        }
                        Text(statusText)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(chat.isSending ? (chat.pendingApproval != nil ? HMColor.warning : HMColor.accent) : HMColor.textSecondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(maxWidth: 300)
            .background(HMColor.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
            .layoutPriority(1)
            .accessibilityElement(children: .combine)

            Spacer(minLength: 4)

            if chat.isReady {
                Button {
                    HMHaptics.tap()
                    showWorkbench = true
                } label: {
                    HMBarIcon(systemName: "rectangle.3.group", size: 44, iconSize: 16)
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HMScaleButtonStyle())
                .accessibilityLabel("工作台")
            } else {
                Color.clear
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 2)
        .padding(.bottom, 6)
        .frame(maxWidth: 900)
        .frame(maxWidth: .infinity)
        .background {
            HMHeaderBarBackdrop(fill: HMColor.canvas, hairlineOnBottom: true)
                .ignoresSafeArea(edges: .top)
        }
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
        switch chat.selectedPreset {
        case "standard": return "Agent 模式 · 多步任务"
        case "chat": return "聊天模式 · 快速问答"
        default:
            let name = chat.agentPresets.first(where: { $0.id == chat.selectedPreset })?.name ?? chat.selectedPreset
            return "\(name) · 当前预设"
        }
    }

    var body: some View {
        ZStack {
            HMBackdrop()
            VStack(spacing: 0) {
                // 固定玻璃页头：滚动会话时始终可见引擎状态与新建入口，避免标题随长列表滚走。
                header
                    .padding(.horizontal, HMMetrics.pagePadding)
                    .padding(.top, 4)
                    .padding(.bottom, 8)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                    .background {
                        HMHeaderBarBackdrop(fill: HMColor.canvas, hairlineOnBottom: true)
                            .ignoresSafeArea(edges: .top)
                    }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if let deleteNotice {
                            deleteNoticeBanner(deleteNotice)
                        }
                        newSessionHero
                        HStack(spacing: 8) {
                            searchField
                            addWorkspaceButton
                        }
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
                    .padding(.top, 12)
                    .padding(.bottom, 28)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await chat.loadSessions() }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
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

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                HMBrandMark(size: 34, iconSize: 15)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Harness Mobile")
                        .font(.system(size: 17.5, weight: .bold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text("本机 · iPhone")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                }
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    Circle()
                        .fill(enginePillTint)
                        .frame(width: 6, height: 6)
                    Text(chat.isReady ? "引擎在线" : "连接中")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(enginePillTint)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(enginePillTint.opacity(0.11), in: Capsule())
                .overlay(Capsule().strokeBorder(enginePillTint.opacity(0.2), lineWidth: 0.8))
                .accessibilityElement(children: .combine)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("会话")
                    .font(.system(size: 25, weight: .bold))
                    .foregroundStyle(HMColor.textPrimary)
                Text("\(visibleSessions.count)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HMColor.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(HMColor.fillSoft, in: Capsule())
                Spacer(minLength: 0)
                Text("DSH · 127.0.0.1")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(HMColor.textTertiary)
            }
        }
    }

    private var newSessionHero: some View {
        Button {
            HMHaptics.tap()
            Task {
                await chat.startNewSession()
                onOpenChat()
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 40, height: 40)
                    .background(Color.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.7))
                VStack(alignment: .leading, spacing: 3) {
                    Text("新建会话")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.white)
                    Text(heroSubtitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.78))
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 62)
            .background(
                LinearGradient(
                    colors: [HMColor.bubbleStart, HMColor.bubbleEnd],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 24, style: .continuous)
            )
            .overlay(
                LinearGradient(colors: [Color.white.opacity(0.16), Color.clear], startPoint: .top, endPoint: .center)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            )
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8))
            .shadow(color: HMColor.bubbleEnd.opacity(0.22), radius: 14, x: 0, y: 7)
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .accessibilityLabel("新建会话")
    }

    private var addWorkspaceButton: some View {
        Button {
            HMHaptics.tap()
            showAddWorkspace = true
        } label: {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
                .frame(width: 44, height: 44)
                .hmSolid(in: RoundedRectangle(cornerRadius: 14, style: .continuous), fill: HMColor.surface, stroke: HMColor.hairline, shadow: false)
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .accessibilityLabel("新建工作区")
    }

    private var workspaceFilterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                workspaceChip(title: "全部", icon: "tray.full.fill", count: visibleSessions.count, selected: selectedWorkspaceFilter == nil) {
                    HMHaptics.select()
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { selectedWorkspaceFilter = nil }
                }
                ForEach(chat.workspaces) { workspace in
                    workspaceChip(title: workspace.title, icon: "folder.fill", count: sessions(in: workspace).count, selected: selectedWorkspaceFilter == workspace.id) {
                        HMHaptics.select()
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { selectedWorkspaceFilter = workspace.id }
                    }
                }
                Button {
                    HMHaptics.tap()
                    showAddWorkspace = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .bold))
                        Text("工作区")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(HMColor.textSecondary)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(HMColor.fillSoft, in: Capsule())
                    .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .contentShape(Capsule())
                }
                .buttonStyle(HMScaleButtonStyle())
                .accessibilityLabel("新建工作区")
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 2)
        }
    }

    private func workspaceChip(title: String, icon: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        return Button {
            action()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Text("\(count)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .opacity(0.65)
            }
            .foregroundStyle(selected ? HMColor.onInk : HMColor.textSecondary)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(selected ? AnyShapeStyle(HMColor.ink) : AnyShapeStyle(HMColor.surface), in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? Color.clear : HMColor.hairline, lineWidth: 0.8))
            .contentShape(Capsule())
        }
        .buttonStyle(HMScaleButtonStyle())
        .accessibilityLabel("\(title)，\(count) 个会话\(selected ? "，已选中" : "")")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(HMColor.textTertiary)
            TextField("搜索会话", text: $searchText)
                .font(.system(size: 15))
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
        .frame(height: 44)
        .hmSolid(in: RoundedRectangle(cornerRadius: 14, style: .continuous), fill: HMColor.surface, stroke: HMColor.hairline, shadow: false)
    }

    // MARK: 工作区与会话

    @ViewBuilder
    private func workspaceSection(_ workspace: WorkspaceRow) -> some View {
        let rows = sessions(in: workspace)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                Text(workspace.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                Text("\(rows.count)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HMColor.textTertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(HMColor.fillSoft, in: Capsule())
                Spacer(minLength: 4)
                Button {
                    HMHaptics.tap()
                    Task {
                        await chat.startNewSession(in: workspace)
                        onOpenChat()
                    }
                } label: {
                    HMBarIcon(systemName: "plus", size: 28, iconSize: 11)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HMScaleButtonStyle())
                .accessibilityLabel("在 \(workspace.title) 新建会话")
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)

            if rows.isEmpty {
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

    /// 一个分组内的会话收进同一张圆角容器（行间细线），当前会话用淡蓝底 + 左侧强调条标识。
    private func sessionGroup(_ rows: [SessionRow]) -> some View {
        return VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { index in
                sessionRow(rows[index])
                if index < rows.count - 1 {
                    HMDivider(leadingInset: 58)
                }
            }
        }
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(HMColor.hairline, lineWidth: 0.8)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func emptyHint(_ text: String) -> some View {
        return Text(text)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(HMColor.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(HMColor.fillSoft.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private func sessionRow(_ row: SessionRow) -> some View {
        let isCurrent = row.id == chat.currentSessionID
        let isPinned = chat.pinnedSessionIDs.contains(row.id)
        let icon: String = row.running ? "waveform" : (row.blank ? "plus.bubble" : "bubble.left.fill")
        Button {
            guard actionSession == nil, deleteInProgressID == nil else { return }
            HMHaptics.select()
            Task {
                await chat.switchSession(row.id)
                onOpenChat()
            }
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isCurrent ? HMColor.accent.opacity(0.15) : HMColor.fillSoft)
                        .frame(width: 34, height: 34)
                    Image(systemName: icon)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(isCurrent ? HMColor.accent : HMColor.textSecondary)
                }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                        .font(.system(size: 14.5, weight: isCurrent ? .semibold : .medium))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        if row.running {
                            Circle()
                                .fill(HMColor.accent)
                                .frame(width: 5, height: 5)
                            Text("运行中")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(HMColor.accent)
                        } else {
                            Text(isCurrent ? (row.blank ? "当前 · 空白会话" : "当前会话") : (row.blank ? "空白会话" : "会话"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(HMColor.textTertiary)
                        }
                        if isPinned, !row.running {
                            Text("·")
                                .font(.system(size: 11))
                                .foregroundStyle(HMColor.textTertiary)
                            Image(systemName: "pin.fill")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(HMColor.textTertiary)
                            Text("置顶")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(HMColor.textTertiary)
                        }
                    }
                }
                Spacer(minLength: 6)
                if deleteInProgressID == row.id {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(HMColor.warning)
                } else if row.running {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(HMColor.accent)
                } else if isCurrent {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9.5, weight: .heavy))
                        .foregroundStyle(HMColor.accent)
                        .frame(width: 21, height: 21)
                        .background(HMColor.accentSoft, in: Circle())
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(HMColor.textTertiary.opacity(0.75))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(isCurrent ? HMColor.accentSurface : Color.clear)
            .overlay(alignment: .leading) {
                if isCurrent {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(HMColor.accent)
                        .frame(width: 3, height: 24)
                        .padding(.leading, 3)
                }
            }
            .contentShape(Rectangle())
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
        VStack(alignment: .leading, spacing: 10) {
            Button {
                HMHaptics.tap()
                showSessionManagement = true
            } label: {
                HStack(spacing: 11) {
                    HMIconTile(systemName: "archivebox.fill", tint: HMColor.accent, size: 32, iconSize: 13)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("回收站与归档")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Text("恢复误删会话 · 取消归档 · 清理回收站")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(HMColor.textTertiary)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(HMColor.textTertiary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .hmCard(radius: 16, fill: HMColor.surface, shadow: false)
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("回收站与归档")
            .accessibilityHint("查看回收站并恢复会话，管理已归档会话")

            Button {
                HMHaptics.tap()
                onOpenSettings()
            } label: {
                HStack(spacing: 11) {
                    HMIconTile(systemName: "gearshape.fill", tint: HMColor.textSecondary, size: 32, iconSize: 13)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("设置与诊断")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Text("模型供应商 · 运行日志 · 版本信息")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(HMColor.textTertiary)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(HMColor.textTertiary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .hmCard(radius: 16, fill: HMColor.surface, shadow: false)
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(HMScaleButtonStyle())

            Text("会话与工作区来自官方 DSH；点左上角返回本页即可看到底部 Tab（本机 / 远程），继续浏览其他会话。")
                .font(.system(size: 11))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .padding(.horizontal, 4)
        }
        .padding(.top, 6)
    }
}
