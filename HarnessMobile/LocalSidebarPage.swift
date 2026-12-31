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

private struct SidebarWorkspaceSection: Identifiable {
    let workspace: WorkspaceRow
    let rows: [SessionRow]
    var id: String { workspace.id }
}

/// 单次 body 求值的列表派生快照：可见会话只过滤一次，置顶/工作区/未分组的分组与排序复用同一份结果，
/// 不再让 body、置顶区、各工作区组与未分组区各自重复扫描、排序整张会话表（行为与原逐次计算结果一致）。
private struct SidebarListSnapshot {
    let pinnedRows: [SessionRow]
    let workspaceSections: [SidebarWorkspaceSection]
    let orphanRows: [SessionRow]
    let showsOrphanSection: Bool
    let hasVisibleSessions: Bool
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
    /// 工作区 `+` 新建会话在途集合：防重复点击，行尾显示转圈（对齐远程 isWritePending）。
    @State private var creatingSessionWorkspaceIDs: Set<String> = []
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

    private func rows(in workspace: WorkspaceRow,
                      visible: [SessionRow],
                      pinnedIDs: Set<String>) -> [SessionRow] {
        let ids = Set(workspace.sessionIds)
        return visible.filter { ids.contains($0.id) && !pinnedIDs.contains($0.id) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private func orphanRows(from visible: [SessionRow], pinnedIDs: Set<String>) -> [SessionRow] {
        let known = Set(chat.workspaces.flatMap { $0.sessionIds })
        return visible.filter { !known.contains($0.id) && !pinnedIDs.contains($0.id) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// 仅显示已归档：只保留含归档行的工作区组，避免空壳文件夹；置顶工作区按置顶顺序排前，其余保持原顺序。
    private func orderedWorkspaces(_ filtered: [SidebarWorkspaceSection]) -> [SidebarWorkspaceSection] {
        let pinnedIDs = metadata.pinnedWorkspaceIDs(scope: metadataScope)
        guard !pinnedIDs.isEmpty else { return filtered }
        let byID = Dictionary(filtered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var ordered: [SidebarWorkspaceSection] = []
        var used = Set<String>()
        for workspaceID in pinnedIDs where SessionLocalScope.isPinnableWorkspaceID(workspaceID) {
            guard let section = byID[workspaceID], used.insert(workspaceID).inserted else { continue }
            ordered.append(section)
        }
        for section in filtered where used.insert(section.id).inserted {
            ordered.append(section)
        }
        return ordered
    }

    private func isWorkspacePinned(_ id: String) -> Bool {
        metadata.isPinned(workspaceID: id, scope: metadataScope)
    }

    /// 全局「已置顶」：沿用 chat.pinnedSessionIDs 顺序；归档行不参与置顶，工作区组不重复。
    private func pinnedRows(from visible: [SessionRow]) -> [SessionRow] {
        let byID = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        return chat.pinnedSessionIDs.compactMap { id in
            guard seen.insert(id).inserted,
                  !chat.archivedSessionIDs.contains(id) else { return nil }
            return byID[id]
        }
    }

    private func makeListSnapshot() -> SidebarListSnapshot {
        let searching = isSearching
        let visible = visibleSessions
        let pinned = pinnedRows(from: visible)
        let pinnedIDs = Set(pinned.map(\.id))
        let allSections = chat.workspaces.map { workspace in
            SidebarWorkspaceSection(workspace: workspace,
                                    rows: rows(in: workspace, visible: visible, pinnedIDs: pinnedIDs))
        }
        let filtered = archivedFilter == .onlyArchived || searching
            ? allSections.filter { !$0.rows.isEmpty }
            : allSections
        let sections = orderedWorkspaces(filtered)
        let orphans = orphanRows(from: visible, pinnedIDs: pinnedIDs)
        let showsOrphans: Bool
        switch archivedFilter {
        case .onlyArchived:
            showsOrphans = !orphans.isEmpty
        case .hidden, .showAll:
            showsOrphans = !orphans.isEmpty || (chat.workspaces.isEmpty && !searching)
        }
        return SidebarListSnapshot(pinnedRows: pinned,
                                   workspaceSections: sections,
                                   orphanRows: orphans,
                                   showsOrphanSection: showsOrphans,
                                   hasVisibleSessions: !visible.isEmpty)
    }

    var body: some View {
        let snapshot = makeListSnapshot()
        return ZStack {
            HMBackdrop()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let notice = deleteNotice {
                        HMNotice(
                            text: notice.text,
                            tone: notice.isError ? .warning : .success,
                            icon: notice.isError ? "exclamationmark.triangle.fill" : "trash.circle.fill",
                            onClose: {
                                HMHaptics.tap()
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { deleteNotice = nil }
                            }
                        )
                        .transition(.opacity.combined(with: .move(edge: .top)))
                        .accessibilityElement(children: .contain)
                    }

                    if !snapshot.pinnedRows.isEmpty {
                        pinnedSection(snapshot.pinnedRows)
                    }

                    ForEach(snapshot.workspaceSections) { section in
                        workspaceSection(section)
                    }

                    if snapshot.showsOrphanSection {
                        orphanSection(snapshot.orphanRows)
                    }

                    if archivedFilter == .onlyArchived && !snapshot.hasVisibleSessions {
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
    private func workspaceSection(_ section: SidebarWorkspaceSection) -> some View {
        let workspace = section.workspace
        let rows = section.rows
        let collapsed = isWorkspaceCollapsed(workspace.id)
        let isPinned = isWorkspacePinned(workspace.id)
        let creatingSession = creatingSessionWorkspaceIDs.contains(workspace.id)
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
                    guard !creatingSession else { return }
                    creatingSessionWorkspaceIDs.insert(workspace.id)
                    Task { @MainActor in
                        defer { creatingSessionWorkspaceIDs.remove(workspace.id) }
                        let ok = await chat.startNewSession(in: workspace)
                        if ok, let id = chat.currentSessionID, !id.isEmpty {
                            onOpenChat(id)
                        } else {
                            let message = chat.errorText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            showDeleteNotice(message.isEmpty ? "新建会话失败，请稍后重试" : message, isError: true)
                        }
                    }
                } label: {
                    if creatingSession {
                        ProgressView()
                            .controlSize(.small)
                            .tint(HMColor.textSecondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                            .accessibilityHidden(true)
                    } else {
                        Image(systemName: "plus")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(HMColor.textSecondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .disabled(creatingSession)
                .accessibilityLabel("在 \(workspace.title) 新建会话")
                .accessibilityHint(Text(creatingSession ? "正在新建会话" : "在 \(workspace.title) 新建会话并打开"))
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

    @ViewBuilder
    private func orphanSection(_ rows: [SessionRow]) -> some View {
        let collapsed = isWorkspaceCollapsed(Self.orphanGroupID)
        let title = "未分组"
        VStack(alignment: .leading, spacing: 6) {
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

    /// 「未分组」组的本地折叠键；与工作区 id 同存 collapsedWorkspaces。
    private static let orphanGroupID = "__orphan__"

    /// 安静轻列表：行独立 44pt，无外框/无图标块，当前行 accentSoft 轻底 + 左侧 3pt accent 竖条，运行中 18pt 开口环/等待橙点。
    private func sessionGroup(_ rows: [SessionRow]) -> some View {
        return VStack(spacing: 2) {
            ForEach(rows) { row in sessionRow(row) }
        }
    }

    /// 「已置顶」不是文件夹：无折叠箭头，15 medium 组头样式与工作区列表区分层级。
    private func pinnedSection(_ rows: [SessionRow]) -> some View {
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                    .frame(width: 14, height: 14)
                    .accessibilityHidden(true)
                Text("已置顶")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                Text("\(rows.count)")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(.leading, HMSidebarRowLayout.contentLeadingInset)
            .padding(.trailing, HMSidebarRowLayout.contentLeadingInset)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
            sessionGroup(rows)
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
                            titleLeadingInset: HMSidebarRowLayout.sessionTitleLeadingInset)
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
            return "将删除工作区「\(title)」的登记；目录和会话记录都会保留，相关会话会显示在「未分组」中。"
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
}
