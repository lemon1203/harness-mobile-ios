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
        .tint(HMColor.accent)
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

    private var statusText: String {
        if chat.isSending { return "正在生成" }
        let mode = chat.selectedPreset == "standard" ? "Agent" : "聊天"
        if let model = chat.selectedModel { return "\(mode) · \(model.name)" }
        return mode
    }

    var body: some View {
        ChatView(store: chat)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(true)
            .toolbar(.visible, for: .navigationBar)
            .toolbarBackground(HMColor.canvas, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        HMHaptics.tap()
                        dismiss()
                    } label: {
                        HMBarIcon(systemName: "chevron.left", size: 34, iconSize: 14)
                    }
                    .buttonStyle(HMScaleButtonStyle())
                    .accessibilityLabel("返回侧边栏")
                }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text(chat.currentTitle)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            if chat.isSending {
                                HMPulsingDot(color: HMColor.accent)
                            }
                            Text(statusText)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(HMColor.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: 210)
                    .accessibilityElement(children: .combine)
                }
                if chat.isReady {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            HMHaptics.tap()
                            showWorkbench = true
                        } label: {
                            HMBarIcon(systemName: "rectangle.3.group", size: 34, iconSize: 13.5)
                        }
                        .buttonStyle(HMScaleButtonStyle())
                        .accessibilityLabel("工作台")
                    }
                }
            }
            .toolbar(.hidden, for: .tabBar)
            .sheet(isPresented: $showWorkbench) { WorkbenchView(store: chat) }
    }
}

// MARK: - 本机侧边栏（整页）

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

    private var enginePillTint: Color {
        chat.isReady ? HMColor.success : HMColor.warning
    }

    var body: some View {
        ZStack {
            HMBackdrop()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    header
                    actionTiles
                    searchField

                    ForEach(chat.workspaces) { workspace in
                        workspaceSection(workspace)
                    }

                    if !orphanSessions.isEmpty || chat.workspaces.isEmpty {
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
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { Task { await chat.loadSessions() } }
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

    // MARK: 顶部

    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 12) {
                HMBrandMark(size: 42, iconSize: 19)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Harness Mobile")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text("本机 · iPhone")
                        .font(.system(size: 12.5, weight: .medium))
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
            Text("官方 DSH Web 引擎 · 127.0.0.1")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(HMColor.textTertiary)
                .padding(.leading, 54)
        }
        .padding(.top, 6)
    }

    private var actionTiles: some View {
        HStack(spacing: 10) {
            Button {
                HMHaptics.tap()
                Task {
                    await chat.startNewSession()
                    onOpenChat()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 14.5, weight: .semibold))
                    Text("新建会话")
                        .font(.system(size: 15, weight: .semibold))
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10.5, weight: .bold))
                        .opacity(0.55)
                }
                .foregroundStyle(HMColor.onInk)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(HMColor.ink, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(HMScaleButtonStyle())

            Button {
                HMHaptics.tap()
                showAddWorkspace = true
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 14.5, weight: .semibold))
                    Text("工作区")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(HMColor.textPrimary)
                .frame(width: 68, height: 50)
                .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("新建工作区")
        }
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
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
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
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(HMColor.textSecondary)
                        .frame(width: 28, height: 28)
                        .background(HMColor.fillSoft, in: Circle())
                        .overlay(Circle().strokeBorder(HMColor.hairline, lineWidth: 0.6))
                        .contentShape(Circle())
                }
                .buttonStyle(HMScaleButtonStyle())
                .accessibilityLabel("在 \(workspace.title) 新建会话")
            }
            .padding(.horizontal, 4)
            .padding(.top, 2)

            if rows.isEmpty {
                emptyHint("这个工作区还没有会话")
            } else {
                VStack(spacing: 8) {
                    ForEach(rows) { row in sessionRow(row) }
                }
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
                VStack(spacing: 8) {
                    ForEach(orphanSessions) { row in sessionRow(row) }
                }
            }
        }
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
        Button {
            HMHaptics.select()
            Task {
                await chat.switchSession(row.id)
                onOpenChat()
            }
        } label: {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(isCurrent ? HMColor.accent : Color.clear)
                    .frame(width: 3, height: 30)
                    .padding(.leading, 8)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.title)
                        .font(.system(size: 15, weight: isCurrent ? .semibold : .medium))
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
                        if isPinned {
                            if row.running {
                                Text("·")
                                    .font(.system(size: 11))
                                    .foregroundStyle(HMColor.textTertiary)
                            }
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
                if row.running {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(HMColor.accent)
                } else if isCurrent {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9.5, weight: .heavy))
                        .foregroundStyle(HMColor.accent)
                        .frame(width: 22, height: 22)
                        .background(HMColor.accentSoft, in: Circle())
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(HMColor.textTertiary.opacity(0.75))
                }
            }
            .padding(.trailing, 12)
            .padding(.vertical, 10)
            .background(isCurrent ? HMColor.accentSurface : HMColor.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isCurrent ? HMColor.accent.opacity(0.26) : HMColor.hairline, lineWidth: 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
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

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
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
