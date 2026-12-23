import SwiftUI
import UIKit
import Combine

struct ContentView: View {
    @StateObject private var node = NodeHost.shared
    @StateObject private var chat = ChatStore()
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            LocalWorkspaceView(node: node, chat: chat)
                .tabItem { Label("本机", systemImage: "iphone") }
                .tag(0)
            RemoteConnectionsView()
                .tabItem { Label("远程", systemImage: "desktopcomputer") }
                .tag(1)
            SettingsView(chat: chat)
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(2)
        }
        .onAppear { node.start() }
        .onChange(of: node.launchURL) { value in
            if let value { chat.configure(launchURL: value) }
        }
    }
}

struct LocalWorkspaceView: View {
    @ObservedObject var node: NodeHost
    @ObservedObject var chat: ChatStore
    @State private var sidebarOpen = false
    @State private var showWorkbench = false
    @State private var keyboardVisible = false

    private var engineReady: Bool {
        if case .running(let record) = node.phase, record.engine?.state == "ready" { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .leading) {
                Group {
                    if engineReady {
                        ChatView(store: chat)
                    } else {
                        LaunchStatusView(phase: node.phase)
                    }
                }
                .navigationTitle(engineReady ? chat.currentTitle : "Harness Mobile")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { withAnimation(.easeOut(duration: 0.2)) { sidebarOpen = true } } label: {
                            Image(systemName: "line.3.horizontal")
                        }
                        .accessibilityLabel("打开侧边栏")
                    }
                    if engineReady {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button { showWorkbench = true } label: { Image(systemName: "rectangle.3.group") }
                                .accessibilityLabel("工作台")
                        }
                    }
                }

                if sidebarOpen {
                    Color.black.opacity(0.28).ignoresSafeArea()
                        .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { sidebarOpen = false } }
                    SidebarView(node: node, chat: chat) { sidebarOpen = false }
                        .frame(width: 310)
                        .transition(.move(edge: .leading))
                }
            }
            .gesture(
                DragGesture(minimumDistance: 24).onEnded { value in
                    if value.startLocation.x < 32, value.translation.width > 70 {
                        withAnimation(.easeOut(duration: 0.2)) { sidebarOpen = true }
                    }
                }
            )
            .toolbar((engineReady && (!chat.messages.isEmpty || keyboardVisible)) ? Visibility.hidden : Visibility.visible, for: .tabBar)
            .sheet(isPresented: $showWorkbench) { WorkbenchView(store: chat) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardVisible = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardVisible = false }
    }
}

struct SidebarView: View {
    @ObservedObject var node: NodeHost
    @ObservedObject var chat: ChatStore
    let onClose: () -> Void
    @State private var searchText = ""
    @State private var searchIDs: Set<String>?
    @State private var renameTarget: SessionRow?
    @State private var renameText = ""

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
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Harness Mobile").font(.headline)
                Label("本机 · iPhone", systemImage: "iphone").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18).padding(.top, 20).padding(.bottom, 12)

            Button {
                Task { await chat.startNewSession() }
                onClose()
            } label: {
                Label("新建会话", systemImage: "square.and.pencil")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10).padding(.horizontal, 12)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }
            .padding(.horizontal, 14)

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
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 14).padding(.top, 10)

            List {
                ForEach(chat.workspaces) { workspace in
                    Section {
                        let rows = sessions(in: workspace)
                        if rows.isEmpty { Text("暂无会话").font(.footnote).foregroundStyle(.secondary) }
                        ForEach(rows) { sessionRow($0) }
                    } header: {
                        Label(workspace.title, systemImage: "folder")
                    }
                }
                if !orphanSessions.isEmpty || chat.workspaces.isEmpty {
                    Section(chat.workspaces.isEmpty ? "默认工作区" : "其他会话") {
                        if orphanSessions.isEmpty { Text("暂无会话").font(.footnote).foregroundStyle(.secondary) }
                        ForEach(orphanSessions) { sessionRow($0) }
                    }
                }
            }
            .listStyle(.sidebar)
            .onAppear { Task { await chat.loadSessions() } }

            Divider()
            Button { onClose() } label: {
                Label("设置与诊断", systemImage: "gearshape").font(.footnote)
            }
            .padding(14)
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(.regularMaterial)
        .ignoresSafeArea(edges: .bottom)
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
            Task { await chat.switchSession(row.id) }
            onClose()
        } label: {
            HStack(spacing: 6) {
                if chat.pinnedSessionIDs.contains(row.id) { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary) }
                Text(row.title).lineLimit(1)
                if row.id == chat.currentSessionID { Spacer(); Image(systemName: "checkmark").font(.caption2).foregroundStyle(.secondary) }
                if row.running { if row.id != chat.currentSessionID { Spacer() }; ProgressView().controlSize(.mini) }
            }
        }
        .contextMenu {
            Button("重命名") { renameTarget = row; renameText = row.title }
            Button("分叉会话") {
                Task {
                    if let child = await chat.forkSession(id: row.id) {
                        await chat.switchSession(child)
                        onClose()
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
