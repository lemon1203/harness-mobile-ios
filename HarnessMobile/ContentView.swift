import SwiftUI
import UIKit
import Combine

private enum ChatRoute: Hashable {
    case conversation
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

    var body: some View {
        TabView(selection: $tab) {
            LocalRootView(node: node, chat: chat, selectedTab: $tab)
                .tabItem { Label("本机", systemImage: "iphone") }
                .tag(0)
            RemoteConnectionsView()
                .tabItem { Label("远程", systemImage: "desktopcomputer") }
                .tag(1)
            SettingsView(chat: chat)
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(2)
        }
    }
}

/// 本机 Tab 的根就是整页侧边栏（工作区/会话/新建/搜索/设置入口）；选中会话后 push 到聊天详情。
struct LocalRootView: View {
    @ObservedObject var node: NodeHost
    @ObservedObject var chat: ChatStore
    @Binding var selectedTab: Int
    @State private var path: [ChatRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            LocalSidebarPage(chat: chat, onOpenChat: { path.append(.conversation) }, onOpenSettings: { selectedTab = 2 })
                .navigationTitle("本机")
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(for: ChatRoute.self) { _ in
                    ChatDetailView(chat: chat)
                }
        }
    }
}

/// 聊天详情：顶部仅返回/标题/按需工作台入口；进入后立即隐藏底部 Tab，返回整页侧边栏恢复 Tab。
struct ChatDetailView: View {
    @ObservedObject var chat: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var showWorkbench = false

    var body: some View {
        ChatView(store: chat)
            .navigationTitle(chat.currentTitle)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(true)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("返回侧边栏")
                }
                if chat.isReady {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showWorkbench = true } label: { Image(systemName: "rectangle.3.group") }
                            .accessibilityLabel("工作台")
                    }
                }
            }
            .toolbar(.hidden, for: .tabBar)
            .sheet(isPresented: $showWorkbench) { WorkbenchView(store: chat) }
    }
}

struct LocalSidebarPage: View {
    @ObservedObject var chat: ChatStore
    let onOpenChat: () -> Void
    let onOpenSettings: () -> Void
    @State private var searchText = ""
    @State private var searchIDs: Set<String>?
    @State private var renameTarget: SessionRow?
    @State private var renameText = ""
    @State private var showAddWorkspace = false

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

    var body: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "iphone").foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("本机 · iPhone").font(.subheadline.weight(.semibold))
                        Text("官方 DSH Web 引擎 · 127.0.0.1").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                Button {
                    Task {
                        await chat.startNewSession()
                        onOpenChat()
                    }
                } label: {
                    Label("新建会话", systemImage: "square.and.pencil")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button { showAddWorkspace = true } label: {
                    Label("新建工作区", systemImage: "folder.badge.plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Section {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索会话", text: $searchText)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit { Task { searchIDs = searchText.isEmpty ? nil : Set(await chat.searchSessions(searchText)) } }
                    if !searchText.isEmpty {
                        Button { searchText = ""; searchIDs = nil } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
            }

            ForEach(chat.workspaces) { workspace in
                Section {
                    let rows = sessions(in: workspace)
                    if rows.isEmpty { Text("暂无会话").font(.footnote).foregroundStyle(.secondary) }
                    ForEach(rows) { row in sessionRow(row) }
                } header: {
                    HStack {
                        Label(workspace.title, systemImage: "folder")
                        Spacer()
                        Button {
                            Task {
                                await chat.startNewSession(in: workspace)
                                onOpenChat()
                            }
                        } label: { Image(systemName: "plus.circle") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("在 \(workspace.title) 新建会话")
                    }
                }
            }

            if !orphanSessions.isEmpty || chat.workspaces.isEmpty {
                Section(chat.workspaces.isEmpty ? "默认工作区" : "其他会话") {
                    if orphanSessions.isEmpty { Text("暂无会话").font(.footnote).foregroundStyle(.secondary) }
                    ForEach(orphanSessions) { row in sessionRow(row) }
                }
            }

            Section {
                Button { onOpenSettings() } label: { Label("设置与诊断", systemImage: "gearshape") }
            } footer: {
                Text("会话与工作区来自官方 DSH；右滑返回这里即可看到底部 Tab 并切换本机 / 远程。")
            }
        }
        .listStyle(.insetGrouped)
        .onAppear { Task { await chat.loadSessions() } }
        .refreshable { await chat.loadSessions() }
        .sheet(isPresented: $showAddWorkspace) { AddWorkspaceView(chat: chat) }
        .alert("重命名会话", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("会话标题", text: $renameText)
            Button("取消", role: .cancel) { renameTarget = nil }
            Button("保存") {
                if let target = renameTarget { Task { await chat.renameSession(id: target.id, title: renameText) } }
                renameTarget = nil
            }
        }
    }

    @ViewBuilder
    private func sessionRow(_ row: SessionRow) -> some View {
        Button {
            Task {
                await chat.switchSession(row.id)
                onOpenChat()
            }
        } label: {
            HStack(spacing: 6) {
                if chat.pinnedSessionIDs.contains(row.id) { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary) }
                Text(row.title).lineLimit(1)
                Spacer()
                if row.id == chat.currentSessionID { Image(systemName: "checkmark").font(.caption2).foregroundStyle(.secondary) }
                if row.running { ProgressView().controlSize(.mini) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("重命名") { renameTarget = row; renameText = row.title }
            Button("分叉会话") {
                Task {
                    if let child = await chat.forkSession(id: row.id) {
                        await chat.switchSession(child)
                        onOpenChat()
                    }
                }
            }
            Button(chat.pinnedSessionIDs.contains(row.id) ? "取消置顶" : "置顶") {
                Task { await chat.setPinned(id: row.id, pinned: !chat.pinnedSessionIDs.contains(row.id)) }
            }
            Button("归档会话") { Task { await chat.archiveSession(id: row.id) } }
            Button("导出运行日志") { Diagnostics.copyToPasteboard() }
            Button("复制会话 ID") { UIPasteboard.general.string = row.id }
            Button("删除会话（需官方删除插件）", role: .destructive) {}.disabled(true)
        }
    }
}
