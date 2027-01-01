import SwiftUI
import UIKit

// MARK: - 远程工作区（只读；归档行回原工作区）

private struct RemoteVisibleGroup: Identifiable {
    let group: RemoteWorkspaceGroup
    let rows: [RemoteSessionRow]
    var id: String { group.id }
}

private enum RemotePromptKind: Equatable {
    case renameSession(sessionID: String, title: String)
    case archiveRunningSession(sessionID: String, title: String)
    case sessionActive(RemoteSessionActivePrompt)
    case renameWorkspace(workspaceID: String, title: String)
    case addWorkspaceDirectory(workspaceID: String, title: String, directories: [String])
    case deleteWorkspace(workspaceID: String, title: String)
}

private struct RemotePrompt: Identifiable, Equatable {
    let id = UUID()
    let kind: RemotePromptKind
}

private enum RemoteRootSheet: Identifiable {
    case tags(SessionTagEditorTarget)
    case taskNotifications(TaskNotificationTargetContext)

    var id: String {
        switch self {
        case .tags(let target):
            return "tags-\(target.id.uuidString)"
        case .taskNotifications(let context):
            return "task-notifications-\(context.id.uuidString)"
        }
    }
}

/// 单次 body 内复用的远程连接态 / 写权限判定：避免每行重复读权限集合、pending 集合与状态字段。
private struct RemoteRowAccess {
    let writeBlocked: Bool
    let filesWriteAllowed: Bool
    let inputAllowed: Bool
    let dispatchAllowed: Bool
    let pendingWriteKeys: Set<RemoteWriteKey>

    func isWritePending(sessionID: String) -> Bool {
        pendingWriteKeys.contains(.session(sessionID))
    }
}

/// 单次 body 求值的列表派生快照：`groupedAll`、归档集合、置顶行与可见分组各只算一次。
private struct RemoteListSnapshot {
    let groups: [RemoteVisibleGroup]
    let pinnedRows: [RemoteSessionRow]
    let archivedIDs: Set<String>
    let access: RemoteRowAccess
}

internal struct HMRootRemoteWorkspaceList: View {
    @ObservedObject var state: RemoteConnectionState
    let profile: ConnectionProfile
    @ObservedObject var metadata: SessionLocalMetadataStore
    let metadataScope: String
    let query: String
    let archivedFilter: HMRootArchivedFilter
    let activeRemoteSessionID: String?
    let onOpenRow: (RemoteSessionRow) -> Void
    /// 工作区 `+`：打开共享远程新建会话草稿欢迎页并预选该工作区（不立即在 PC 铸空白会话）。
    let onOpenRemoteNewSession: (String) -> Void
    let onOpenRepair: () -> Void
    let onRetry: () -> Void
    let onRefresh: () -> Void

    @EnvironmentObject private var taskNotifications: TaskNotificationCoordinator
    @EnvironmentObject private var taskNotificationPreferences: TaskNotificationPreferences

    @State private var collapsedGroupIDs: Set<String> = []
    @State private var localNotice: String?
    @State private var localNoticeToken = 0
    @State private var activeRootSheet: RemoteRootSheet?
    @State private var rootSheetRequestToken = 0
    @State private var remotePrompt: RemotePrompt?
    @State private var remotePromptText = ""
    @State private var queuedPromptKind: RemotePromptKind?
    @State private var promptToken = 0
    @State private var remotePendingBaseline: [String: String] = [:]
    @State private var remotePendingBaselineReady = false
    @State private var actionSuccessClearToken = 0

    private var collapsedStorageKey: String {
        "harness-mobile.root.remote.collapsed.\(profile.id.uuidString).v1"
    }

    private var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var archivedIDs: Set<String> {
        Set(state.archivedSessions.map(\.id))
    }

    /// 真实 `/workspaces` 返回 `workspaceItems` 时以其为权威顺序/集合，合并分组中的会话；
    /// 无会话的真实工作区生成空组（供 0 计数、折叠、长按菜单与右侧 `+` 新建会话）。
    /// `workspaceItems` 为空（/workspaces 失败或旧宿主）时保留原有 grouped 降级。
    private var groupedAll: [RemoteWorkspaceGroup] {
        let baseGroups = state.combinedWorkspaceGroups.isEmpty ? state.workspaceGroups : state.combinedWorkspaceGroups
        let items = state.workspaceItems
        guard !items.isEmpty else { return baseGroups }
        var baseByID: [String: RemoteWorkspaceGroup] = [:]
        for group in baseGroups where !group.isUngrouped {
            if baseByID[group.id] == nil { baseByID[group.id] = group }
        }
        let assignedSessionIDs = Set(items.flatMap { $0.sessionIds })
        var result: [RemoteWorkspaceGroup] = []
        var seen = Set<String>()
        for item in items {
            guard seen.insert(item.id).inserted else { continue }
            let existing = baseByID[item.id]
            let trimmedTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedPath = item.path.trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(RemoteWorkspaceGroup(id: item.id,
                                               title: trimmedTitle.isEmpty ? (existing?.title ?? "未命名工作区") : trimmedTitle,
                                               path: trimmedPath.isEmpty ? (existing?.path ?? "") : trimmedPath,
                                               sessions: existing?.sessions ?? []))
        }
        if let ungrouped = baseGroups.first(where: { $0.isUngrouped }) {
            let remaining = ungrouped.sessions.filter { !assignedSessionIDs.contains($0.id) }
            if !remaining.isEmpty {
                result.append(RemoteWorkspaceGroup(id: ungrouped.id,
                                                   title: ungrouped.title,
                                                   path: ungrouped.path,
                                                   sessions: remaining))
            }
        }
        return result
    }

    private func groupTitleBySessionID(_ groups: [RemoteWorkspaceGroup]) -> [String: String] {
        var titles: [String: String] = [:]
        for group in groups {
            for row in group.sessions where titles[row.id] == nil { titles[row.id] = group.title }
        }
        return titles
    }

    private var parsedSearch: SessionSearchQuery {
        SessionSearchQuery(rawQuery: query)
    }

    private func matches(_ row: RemoteSessionRow, query parsed: SessionSearchQuery, groupTitle: String) -> Bool {
        guard !parsed.isEmpty else { return true }
        let tags = metadata.tags(scope: metadataScope, sessionID: row.id)
        return parsed.matches(title: row.title,
                              preview: row.preview,
                              workspaceTitle: groupTitle,
                              tags: tags)
    }

    private func pinnedRows(parsed: SessionSearchQuery,
                            archived: Set<String>,
                            titles: [String: String]) -> [RemoteSessionRow] {
        guard archivedFilter != .onlyArchived else { return [] }
        return state.sessions.filter { row in
            guard row.pinned, !archived.contains(row.id) else { return false }
            return matches(row, query: parsed, groupTitle: titles[row.id] ?? "")
        }
    }

    private func visibleGroups(parsed: SessionSearchQuery,
                               pinnedIDs: Set<String>,
                               archived: Set<String>,
                               allGroups: [RemoteWorkspaceGroup]) -> [RemoteVisibleGroup] {
        let includeEmptyWorkspaceGroups = normalizedQuery.isEmpty
            && archivedFilter != .onlyArchived
            && !state.workspaceItems.isEmpty
        var result: [RemoteVisibleGroup] = []
        for group in allGroups {
            let rows = group.sessions.filter { row in
                let isArchived = archived.contains(row.id)
                switch archivedFilter {
                case .hidden:
                    if isArchived { return false }
                case .showAll:
                    break
                case .onlyArchived:
                    if !isArchived { return false }
                }
                if pinnedIDs.contains(row.id) { return false }
                return matches(row, query: parsed, groupTitle: group.title)
            }
            if !rows.isEmpty {
                result.append(RemoteVisibleGroup(group: group, rows: rows))
            } else if includeEmptyWorkspaceGroups, !group.isUngrouped, group.sessions.isEmpty {
                // 默认/无搜索/非 onlyArchived 时才显示真实 0 会话工作区；搜索或仅归档不显示空壳。
                result.append(RemoteVisibleGroup(group: group, rows: []))
            }
        }
        return orderedVisibleGroups(result)
    }

    /// 一次 body 只建一份快照：`groupedAll` / 归档集合 / 置顶行 / 可见分组 / 行内权限与连接态都不再逐区或逐行重复求值。
    /// 同一份状态在同一拍内求值结果与原逐次计算一致，仅减少重复扫描与集合重建。
    private func makeSnapshot() -> RemoteListSnapshot {
        let parsed = parsedSearch
        let archived = archivedIDs
        let allGroups = groupedAll
        let titles = groupTitleBySessionID(allGroups)
        let pinned = pinnedRows(parsed: parsed, archived: archived, titles: titles)
        let groups = visibleGroups(parsed: parsed,
                                   pinnedIDs: Set(pinned.map(\.id)),
                                   archived: archived,
                                   allGroups: allGroups)
        let access = RemoteRowAccess(writeBlocked: remoteConnectionWriteBlocked,
                                     filesWriteAllowed: filesWriteAllowed,
                                     inputAllowed: inputAllowed,
                                     dispatchAllowed: dispatchAllowed,
                                     pendingWriteKeys: state.pendingWriteKeys)
        return RemoteListSnapshot(groups: groups, pinnedRows: pinned, archivedIDs: archived, access: access)
    }

    /// 置顶工作区按置顶顺序排前，其余保持 `/workspaces` 原顺序；`__ungrouped__` 永远最后且不参与置顶。
    private func orderedVisibleGroups(_ items: [RemoteVisibleGroup]) -> [RemoteVisibleGroup] {
        guard !items.isEmpty else { return [] }
        let pinnedIDs = metadata.pinnedWorkspaceIDs(scope: metadataScope)
        guard !pinnedIDs.isEmpty else { return items }
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var ordered: [RemoteVisibleGroup] = []
        var used = Set<String>()
        for workspaceID in pinnedIDs where SessionLocalScope.isPinnableWorkspaceID(workspaceID) {
            guard let item = byID[workspaceID], !item.group.isUngrouped,
                  used.insert(workspaceID).inserted else { continue }
            ordered.append(item)
        }
        for item in items where !item.group.isUngrouped {
            if used.insert(item.id).inserted { ordered.append(item) }
        }
        for item in items where item.group.isUngrouped {
            ordered.append(item)
        }
        return ordered
    }

    private func isWorkspacePinned(_ id: String) -> Bool {
        metadata.isPinned(workspaceID: id, scope: metadataScope)
    }

    /// 离线 / 需重新配对 / 正在读取时禁用远程写项；本地标签、复制 ID、刷新仍可用。
    private var remoteConnectionWriteBlocked: Bool {
        state.isLoading || state.status != .online || state.needsRepair
    }

    private var filesWriteAllowed: Bool {
        state.permissionGranted("files.write") != false
    }

    private var inputAllowed: Bool {
        state.permissionGranted("input") != false
    }

    private var dispatchAllowed: Bool {
        state.permissionGranted("dispatch") != false
    }

    private func workspaceItem(for workspaceID: String) -> RemoteWorkspaceItem? {
        state.workspaceItems.first(where: { $0.id == workspaceID })
    }

    var body: some View {
        let snapshot = makeSnapshot()
        let groups = snapshot.groups
        let pinned = snapshot.pinnedRows
        let archived = snapshot.archivedIDs
        let access = snapshot.access
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                remoteArchivedNotices(state)
                if let localNotice {
                    HMNotice(text: localNotice, tone: .warning, icon: "archivebox")
                }
                if !pinned.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        remotePlainHeader("已置顶", count: pinned.count)
                        VStack(spacing: 2) {
                            ForEach(pinned) { row in
                                remoteRow(row, archived: false, access: access)
                            }
                        }
                    }
                }
                ForEach(groups) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        remoteGroupHeader(item.group, count: item.rows.count)
                        if !collapsedGroupIDs.contains(item.group.id) {
                            if item.rows.isEmpty && !item.group.isUngrouped {
                                HMSidebarEmptyHint(text: "这个工作区还没有会话")
                            } else {
                                VStack(spacing: 2) {
                                    ForEach(item.rows) { row in
                                        remoteRow(row, archived: archived.contains(row.id), access: access)
                                    }
                                }
                            }
                        }
                    }
                }
                if groups.isEmpty && pinned.isEmpty {
                    remoteEmptyState
                }
            }
            .padding(.horizontal, HMMetrics.pagePadding)
            .padding(.top, 6)
            .padding(.bottom, 28)
        }
        .onAppear {
            collapsedGroupIDs = Set(UserDefaults.standard.stringArray(forKey: collapsedStorageKey) ?? [])
            primeRemotePendingBaseline()
            scheduleActionSuccessAutoClear(state.archivedActionSuccess)
            if let prompt = state.sessionActivePrompt {
                queueRemotePrompt(.sessionActive(prompt), delay: 0.35)
            }
        }
        .onChange(of: profile.id) { _, _ in
            collapsedGroupIDs = Set(UserDefaults.standard.stringArray(forKey: collapsedStorageKey) ?? [])
            rootSheetRequestToken &+= 1
            activeRootSheet = nil
            promptToken &+= 1
            remotePrompt = nil
            queuedPromptKind = nil
            remotePendingBaseline = [:]
            remotePendingBaselineReady = false
            DispatchQueue.main.async {
                primeRemotePendingBaseline()
            }
        }
        .onChange(of: state.sessionActivePrompt) { _, prompt in
            guard let prompt else { return }
            queueRemotePrompt(.sessionActive(prompt), delay: 0.35)
        }
        .onChange(of: state.sessions) { _, rows in
            handleRemoteSessionsChange(rows)
        }
        .onChange(of: state.status) { _, _ in
            markRemotePendingBaselineReadyIfNeeded()
        }
        .onChange(of: state.isLoading) { _, _ in
            markRemotePendingBaselineReadyIfNeeded()
        }
        .onChange(of: state.archivedActionSuccess) { _, success in
            scheduleActionSuccessAutoClear(success)
        }
        .onDisappear {
            promptToken &+= 1
            remotePrompt = nil
            queuedPromptKind = nil
            rootSheetRequestToken &+= 1
            activeRootSheet = nil
            remotePendingBaseline = [:]
            remotePendingBaselineReady = false
        }
        .sheet(item: $activeRootSheet, onDismiss: { presentQueuedPromptAfterSheet() }) { sheet in
            remoteRootSheetContent(sheet)
        }
        .alert(remotePromptTitle(remotePrompt),
               isPresented: remotePromptBinding,
               presenting: remotePrompt) { prompt in
            remotePromptActions(prompt)
        } message: { prompt in
            Text(remotePromptMessage(prompt.kind))
        }
    }

    /// 所有远程写动作成功提示 4 秒自动消失；错误提示保留到用户操作/刷新。
    /// 新写操作/刷新清空或替换成功文案时 token 递增，旧计时不会误清刚出现的新提示。
    private func scheduleActionSuccessAutoClear(_ success: String?) {
        actionSuccessClearToken &+= 1
        let token = actionSuccessClearToken
        guard let success, !success.isEmpty else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled,
                  token == actionSuccessClearToken,
                  state.archivedActionSuccess == success else { return }
            state.clearActionSuccess()
        }
    }

    private func toggleGroup(_ id: String) {
        HMHaptics.select()
        if collapsedGroupIDs.contains(id) { collapsedGroupIDs.remove(id) }
        else { collapsedGroupIDs.insert(id) }
        UserDefaults.standard.set(Array(collapsedGroupIDs).sorted(), forKey: collapsedStorageKey)
    }

    @ViewBuilder
    private var remoteEmptyState: some View {
        if state.needsRepair || state.status == .unpaired {
            VStack(alignment: .leading, spacing: 8) {
                Text("凭据已失效，请重新配对")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.warning)
                Button {
                    HMHaptics.tap()
                    onOpenRepair()
                } label: {
                    Text("重新配对")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(HMColor.textPrimary)
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .contentShape(Capsule())
                }
                .modifier(HMGlassCapsuleModifier())
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 16)
        } else if state.status == .offline {
            VStack(alignment: .leading, spacing: 8) {
                Text("离线，无法读取会话")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.warning)
                Button {
                    HMHaptics.tap()
                    onRetry()
                } label: {
                    Text("重试")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(HMColor.textPrimary)
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .contentShape(Capsule())
                }
                .modifier(HMGlassCapsuleModifier())
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 16)
        } else if state.status == .connecting || state.status == .disconnected || state.isLoading {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(state.status == .disconnected ? "未连接" : "正在加载会话…")
                    .font(.system(size: 13))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 20)
        } else if archivedFilter == .onlyArchived {
            if let notice = state.archivedGroupingNotice {
                // build 135：归档列表确实无可用数据（瞬时失败且无上次成功数据 / 权限不足）才在此给出原因 + 重试；
                // 有旧数据时保留展示不提示，瞬时失败不弹主列表上方全宽警告。
                archivedUnavailableState(notice)
            } else {
                Text(normalizedQuery.isEmpty ? "暂无已归档会话" : "没有匹配的已归档会话")
                    .font(.system(size: 13))
                    .foregroundStyle(HMColor.textTertiary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 20)
            }
        } else {
            Text(normalizedQuery.isEmpty ? "还没有可显示的会话" : "没有匹配的会话")
                .font(.system(size: 13))
                .foregroundStyle(HMColor.textTertiary)
                .padding(.horizontal, 12)
                .padding(.vertical, 20)
        }
    }

    /// 「已归档」筛选且确实无可用归档数据：在归档区域给出真实原因 + 重试（只重取归档，不切 connecting、不动主列表）。
    private func archivedUnavailableState(_ notice: String) -> some View {
        return VStack(alignment: .leading, spacing: 8) {
            Text(notice)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(HMColor.warning)
                .fixedSize(horizontal: false, vertical: true)
            if state.isRetryingArchived {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在重试…")
                        .font(.system(size: 13))
                        .foregroundStyle(HMColor.textSecondary)
                }
                .frame(height: 44)
                .accessibilityElement(children: .combine)
            } else {
                Button {
                    HMHaptics.tap()
                    Task { await state.retryArchivedList() }
                } label: {
                    Text("重试")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(HMColor.textPrimary)
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .contentShape(Capsule())
                }
                .modifier(HMGlassCapsuleModifier())
                .buttonStyle(.plain)
                .accessibilityHint("重新读取已归档会话列表")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 16)
    }

    /// 「已置顶」不是文件夹：无折叠箭头，15 medium 组头样式与本机 pinnedSection 一致。
    private func remotePlainHeader(_ title: String, count: Int) -> some View {
        return HStack(spacing: 8) {
            Image(systemName: "pin.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HMColor.textSecondary)
                .frame(width: 14, height: 14)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(1)
            Text("\(count)")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
            Spacer(minLength: 0)
        }
        .padding(.leading, HMSidebarRowLayout.contentLeadingInset)
        .padding(.trailing, HMSidebarRowLayout.contentLeadingInset)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .accessibilityAddTraits(.isHeader)
    }

    /// 远程文件夹行：与本机共用 HMSidebarWorkspaceHeader（彩色 tile + 16.5 标题 + 44 折叠热区）；
    /// 真实工作区整行长按打开工作区菜单（未分组无菜单）。
    /// 行尾不再显示 `…`：有 dispatch 权限时显示与本地一致的 `+` 新建会话，pending 时显示 ProgressView。
    @ViewBuilder
    private func remoteGroupHeader(_ group: RemoteWorkspaceGroup, count: Int) -> some View {
        let pinned = !group.isUngrouped && isWorkspacePinned(group.id)
        let collapsed = collapsedGroupIDs.contains(group.id)
        if group.isUngrouped {
            HMSidebarWorkspaceHeader(
                title: group.title,
                count: count,
                collapsed: collapsed,
                iconName: "tray",
                isPinned: false,
                accessibilityText: "\(group.title)，共 \(count) 个会话，\(collapsed ? "已折叠，轻点展开" : "已展开，轻点折叠")",
                onToggle: { toggleGroup(group.id) }
            ) {
                EmptyView()
            }
        } else {
            HMSidebarWorkspaceHeader(
                title: group.title,
                count: count,
                collapsed: collapsed,
                iconName: "folder",
                isPinned: pinned,
                accessibilityText: "\(group.title)，\(pinned ? "已置顶，" : "")共 \(count) 个会话，\(collapsed ? "已折叠，轻点展开" : "已展开，轻点折叠")",
                onToggle: { toggleGroup(group.id) }
            ) {
                remoteWorkspaceAccessory(for: group)
            }
            .contextMenu {
                workspaceContextMenu(for: group, pinned: pinned)
            }
        }
    }

    /// 真实工作区整行长按菜单：本地偏好（置顶 / 任务提醒）+ 原 `…` 里的写操作（按 files.write / 在线 / pending 禁用）。
    @ViewBuilder
    private func workspaceContextMenu(for group: RemoteWorkspaceGroup, pinned: Bool) -> some View {
        let blocked = remoteConnectionWriteBlocked || state.isWritePending(workspaceID: group.id)
        Button {
            HMHaptics.tap()
            metadata.togglePinned(workspaceID: group.id, scope: metadataScope)
        } label: {
            Label(pinned ? "取消置顶" : "置顶项目",
                  systemImage: pinned ? "pin.slash" : "pin")
        }
        Divider()
        Button {
            HMHaptics.tap()
            queueTaskNotificationSheet(taskNotificationWorkspaceContext(for: group))
        } label: {
            Label("任务提醒", systemImage: "bell")
        }
        if filesWriteAllowed {
            Divider()
            Button {
                HMHaptics.tap()
                let item = workspaceItem(for: group.id)
                queueRemotePrompt(.renameWorkspace(workspaceID: group.id,
                                                   title: item?.title ?? group.title))
            } label: {
                Label("重命名工作区", systemImage: "pencil")
            }
            .disabled(blocked)
            Button {
                HMHaptics.tap()
                let item = workspaceItem(for: group.id)
                queueRemotePrompt(.addWorkspaceDirectory(workspaceID: group.id,
                                                         title: item?.title ?? group.title,
                                                         directories: item?.directories ?? []))
            } label: {
                Label("添加目录", systemImage: "folder.badge.plus")
            }
            .disabled(blocked)
            Divider()
            Button(role: .destructive) {
                HMHaptics.tap()
                let item = workspaceItem(for: group.id)
                queueRemotePrompt(.deleteWorkspace(workspaceID: group.id,
                                                   title: item?.title ?? group.title))
            } label: {
                Label("删除工作区", systemImage: "trash")
            }
            .disabled(blocked)
        }
    }

    @ViewBuilder
    private func remoteWorkspaceAccessory(for group: RemoteWorkspaceGroup) -> some View {
        if state.isWritePending(workspaceID: group.id) {
            ProgressView()
                .controlSize(.small)
                .tint(HMColor.textSecondary)
                .frame(width: 44, height: 44)
                .allowsHitTesting(false)
                .accessibilityLabel("正在处理工作区操作")
        } else {
            // 只读/离线/无 dispatch 也允许打开共享欢迎页，由草稿页给出真实禁用原因，不静默隐藏入口。
            Button {
                HMHaptics.tap()
                onOpenRemoteNewSession(group.id)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("在 \(group.title) 新建会话")
            .accessibilityHint("在此工作区开始新会话，首次发送后落地到电脑端")
        }
    }

    @ViewBuilder
    private func remoteRow(_ row: RemoteSessionRow, archived: Bool, access: RemoteRowAccess) -> some View {
        let running = remoteIsRunning(row)
        let status: HMDrawerStatus = archived ? .none : HMDrawerStatus.resolved(
            row.pendingInteraction == nil ? .none : .attention,
            running ? .running : .none
        )
        let pending = access.isWritePending(sessionID: row.id)
        let writeDisabled = access.writeBlocked || pending
        let drawerRow = HMDrawerRow(id: row.id,
                                    title: row.title,
                                    status: status,
                                    updatedAt: row.updatedAt,
                                    pinned: !archived && row.pinned,
                                    isCurrent: archived ? false : (row.id == activeRemoteSessionID),
                                    preview: row.preview,
                                    hasContextMenu: true,
                                    canPin: !archived && access.filesWriteAllowed,
                                    canRename: !archived && access.inputAllowed,
                                    canFork: !archived && access.dispatchAllowed,
                                    canArchive: !archived && access.filesWriteAllowed,
                                    canTrash: false,
                                    canPermanentDelete: false,
                                    deleteDisabled: archived,
                                    isArchived: archived,
                                    canUnarchive: archived && access.filesWriteAllowed,
                                    isRemote: true,
                                    remoteWritesDisabled: writeDisabled)
        // 远程会话不再显示行尾 `…`：全部操作只走长按（及 VoiceOver 自定义动作），状态环/橙点仍占右侧。
        HMDrawerRowView(row: drawerRow,
                        onSelect: {
                            if archived {
                                showLocalNotice("已归档对话暂时无法查看，请取消归档后查看")
                                return
                            }
                            HMHaptics.select()
                            onOpenRow(row)
                        },
                        onAction: { action, _ in
                            handleRemoteAction(action, row: row)
                        },
                        titleLeadingInset: HMSidebarRowLayout.sessionTitleLeadingInset)
    }

    private func remoteSessionWriteAllowed(permission: String, sessionID: String) -> Bool {
        guard !state.isWritePending(sessionID: sessionID) else { return false }
        return state.permissionGranted(permission) != false
    }

    /// 行运行态（build 135）：列表快照 `row.running`（`state.load`/静默刷新权威）或聊天页实时上报的 live 覆盖。
    /// 生成中不必等根页刷新即可显示运行环；离开后仍在跑的 live 覆盖由权威刷新 reconcile 清理 stale。
    private func remoteIsRunning(_ row: RemoteSessionRow) -> Bool {
        row.running || state.isLiveRunning(row.id)
    }

    private func handleRemoteAction(_ action: HMDrawerAction, row: RemoteSessionRow) {
        switch action {
        case .tags:
            queueTagEditor(for: row)
        case .alerts:
            queueTaskNotificationSheet(taskNotificationSessionContext(for: row))
        case .pin:
            guard remoteSessionWriteAllowed(permission: "files.write", sessionID: row.id) else { return }
            HMHaptics.tap()
            Task { await state.setSessionPinned(!row.pinned, sessionID: row.id, profile: profile) }
        case .rename:
            guard remoteSessionWriteAllowed(permission: "input", sessionID: row.id) else { return }
            queueRemotePrompt(.renameSession(sessionID: row.id, title: row.title))
        case .fork:
            guard remoteSessionWriteAllowed(permission: "dispatch", sessionID: row.id) else { return }
            HMHaptics.tap()
            Task {
                if let childID = await state.forkSession(sessionID: row.id, profile: profile),
                   let child = state.sessions.first(where: { $0.id == childID }) {
                    onOpenRow(child)
                }
            }
        case .copyID:
            UIPasteboard.general.string = row.id
            HMHaptics.success()
        case .refresh:
            HMHaptics.tap()
            onRefresh()
        case .archive:
            guard remoteSessionWriteAllowed(permission: "files.write", sessionID: row.id) else { return }
            if remoteIsRunning(row) {
                queueRemotePrompt(.archiveRunningSession(sessionID: row.id, title: row.title))
            } else {
                HMHaptics.tap()
                Task { await state.archiveSession(sessionID: row.id, stopActivity: false, profile: profile) }
            }
        case .unarchive:
            guard remoteSessionWriteAllowed(permission: "files.write", sessionID: row.id) else { return }
            HMHaptics.tap()
            Task { await state.restoreArchivedSession(row, profile: profile) }
        default:
            break
        }
    }

    // MARK: - 远程动作弹窗（统一单一 alert，0.35s 避开菜单收起）

    private var remotePromptBinding: Binding<Bool> {
        Binding(get: { remotePrompt != nil },
                set: { presented in
                    if !presented { dismissRemotePrompt() }
                })
    }

    private func queueRemotePrompt(_ kind: RemotePromptKind, delay: TimeInterval = 0.35) {
        promptToken &+= 1
        let token = promptToken
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard token == promptToken else { return }
            presentRemotePrompt(RemotePrompt(kind: kind))
        }
    }

    private func presentRemotePrompt(_ prompt: RemotePrompt) {
        if case .sessionActive(let active) = prompt.kind {
            guard state.sessionActivePrompt?.id == active.id else { return }
        }
        guard remotePrompt == nil, activeRootSheet == nil else {
            queuedPromptKind = prompt.kind
            return
        }
        switch prompt.kind {
        case .renameSession(_, let title):
            remotePromptText = title
        case .renameWorkspace(_, let title):
            remotePromptText = title
        default:
            remotePromptText = ""
        }
        remotePrompt = prompt
    }

    private func presentQueuedPromptAfterSheet() {
        guard let next = queuedPromptKind else { return }
        queuedPromptKind = nil
        queueRemotePrompt(next, delay: 0.35)
    }

    private func dismissRemotePrompt() {
        guard let current = remotePrompt else { return }
        remotePrompt = nil
        if case .sessionActive(let active) = current.kind,
           state.sessionActivePrompt?.id == active.id {
            state.clearSessionActivePrompt()
        }
        guard let next = queuedPromptKind else { return }
        queuedPromptKind = nil
        queueRemotePrompt(next, delay: 0.35)
    }

    private func remotePromptTitle(_ prompt: RemotePrompt?) -> String {
        guard let prompt else { return "远程操作" }
        switch prompt.kind {
        case .renameSession:
            return "重命名会话"
        case .archiveRunningSession, .sessionActive:
            return "停止并归档此会话？"
        case .renameWorkspace:
            return "重命名工作区"
        case .addWorkspaceDirectory:
            return "添加目录"
        case .deleteWorkspace:
            return "删除工作区？"
        }
    }

    private func remotePromptMessage(_ kind: RemotePromptKind) -> String {
        switch kind {
        case .renameSession(_, let title):
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty
                ? "输入新的会话标题，保存后同步到远程电脑。"
                : "为「\(trimmed)」输入新的会话标题，保存后同步到远程电脑。"
        case .archiveRunningSession(_, let title):
            return "「\(title)」仍有正在进行的工作。归档会先停止这些工作；之后可在筛选菜单中查看并取消归档，被停止的工作不会自动继续。"
        case .sessionActive(let active):
            var lines: [String] = []
            if let raw = active.message?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                lines.append(raw)
            }
            let summary = active.activity.map(\.summaryText).joined(separator: "、")
            if !summary.isEmpty {
                lines.append("电脑端仍在运行：\(summary)。")
            }
            lines.append("「\(active.title)」需先停止这些活动才能归档；确认后将停止并归档，取消会保留会话。")
            return lines.joined(separator: "\n")
        case .renameWorkspace(_, let title):
            return "为工作区「\(title)」输入新名称；只修改电脑端工作区登记，不移动目录或会话。"
        case .addWorkspaceDirectory(_, let title, let directories):
            var text = "向「\(title)」添加电脑上的目录。请输入电脑上的绝对路径，且位于电脑允许访问的范围内。"
            let dirs = directories.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if !dirs.isEmpty {
                text += "\n当前目录：\(dirs.joined(separator: "、"))"
            }
            return text
        case .deleteWorkspace(_, let title):
            return "将把「\(title)」从工作区列表中移除。目录和会话记录会保留，其会话将显示在「未分组」下。"
        }
    }

    @ViewBuilder
    private func remotePromptActions(_ prompt: RemotePrompt) -> some View {
        switch prompt.kind {
        case .renameSession(let sessionID, _):
            TextField("会话标题", text: $remotePromptText)
            Button("取消", role: .cancel) { dismissRemotePrompt() }
            Button("保存") {
                let title = remotePromptText
                dismissRemotePrompt()
                HMHaptics.tap()
                Task { await state.renameSession(sessionID: sessionID, title: title, profile: profile) }
            }
        case .renameWorkspace(let workspaceID, _):
            TextField("工作区名称", text: $remotePromptText)
            Button("取消", role: .cancel) { dismissRemotePrompt() }
            Button("保存") {
                let title = remotePromptText
                dismissRemotePrompt()
                HMHaptics.tap()
                Task { await state.renameWorkspace(workspaceID: workspaceID, title: title, profile: profile) }
            }
        case .addWorkspaceDirectory(let workspaceID, _, _):
            TextField("例如：/Users/name/project 或 D:\\project", text: $remotePromptText)
            Button("取消", role: .cancel) { dismissRemotePrompt() }
            Button("添加") {
                let path = remotePromptText
                dismissRemotePrompt()
                HMHaptics.tap()
                Task { await state.addWorkspaceDirectory(workspaceID: workspaceID, path: path, profile: profile) }
            }
        case .deleteWorkspace(let workspaceID, _):
            Button("取消", role: .cancel) { dismissRemotePrompt() }
            Button("删除工作区", role: .destructive) {
                dismissRemotePrompt()
                HMHaptics.tap()
                Task { await state.deleteWorkspace(workspaceID: workspaceID, profile: profile) }
            }
        case .archiveRunningSession(let sessionID, _):
            Button("取消", role: .cancel) { dismissRemotePrompt() }
            Button("停止并归档", role: .destructive) {
                dismissRemotePrompt()
                HMHaptics.tap()
                Task { await state.archiveSession(sessionID: sessionID, stopActivity: true, profile: profile) }
            }
        case .sessionActive(let active):
            Button("取消", role: .cancel) {
                state.clearSessionActivePrompt()
                dismissRemotePrompt()
            }
            Button("停止并归档", role: .destructive) {
                let sessionID = active.id
                state.clearSessionActivePrompt()
                dismissRemotePrompt()
                HMHaptics.tap()
                Task { await state.archiveSession(sessionID: sessionID, stopActivity: true, profile: profile) }
            }
        }
    }

    // MARK: - 远程根列表 sheet（标签编辑 / 任务提醒统一为一个 activeRootSheet）

    @ViewBuilder
    private func remoteRootSheetContent(_ sheet: RemoteRootSheet) -> some View {
        switch sheet {
        case .tags(let target):
            SessionTagEditorSheet(target: target,
                                  initialTags: metadata.tags(scope: target.scope, sessionID: target.sessionID),
                                  onSave: { tags in
                metadata.setTags(tags, scope: target.scope, sessionID: target.sessionID)
            })
        case .taskNotifications(let context):
            TaskNotificationSettingsSheet(context: context,
                                          preferences: taskNotificationPreferences,
                                          initialValues: taskNotificationPreferences.resolvedValues(for: context))
        }
    }

    private func taskNotificationSessionContext(for row: RemoteSessionRow) -> TaskNotificationTargetContext {
        let workspaceID = groupedAll.first(where: { group in
            !group.isUngrouped && group.sessions.contains(where: { $0.id == row.id })
        })?.id
        return TaskNotificationTargetContext(scope: metadataScope,
                                             target: .session(row.id),
                                             title: row.title,
                                             workspaceID: workspaceID)
    }

    private func taskNotificationWorkspaceContext(for group: RemoteWorkspaceGroup) -> TaskNotificationTargetContext {
        let item = workspaceItem(for: group.id)
        return TaskNotificationTargetContext(scope: metadataScope,
                                             target: .workspace(group.id),
                                             title: item?.title ?? group.title,
                                             workspaceID: nil)
    }

    private func queueTaskNotificationSheet(_ context: TaskNotificationTargetContext) {
        rootSheetRequestToken &+= 1
        let token = rootSheetRequestToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard token == rootSheetRequestToken else { return }
            activeRootSheet = .taskNotifications(context)
        }
    }

    /// 等原生 contextMenu 收起后再呈现 sheet；本地标签只写本机 store，不发远程写请求。
    private func queueTagEditor(for row: RemoteSessionRow) {
        rootSheetRequestToken &+= 1
        let token = rootSheetRequestToken
        let target = SessionTagEditorTarget(sessionID: row.id, title: row.title, scope: metadataScope)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard token == rootSheetRequestToken else { return }
            activeRootSheet = .tags(target)
        }
    }

    // MARK: - 远程列表 pendingInteraction 观察（初始 load 不补发，仅真实刷新 nil→非 nil 提醒）

    private func pendingInteractionMap(_ rows: [RemoteSessionRow]) -> [String: String] {
        var map: [String: String] = [:]
        for row in rows {
            if let raw = row.pendingInteraction?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                map[row.id] = raw
            }
        }
        return map
    }

    private func primeRemotePendingBaseline() {
        remotePendingBaseline = pendingInteractionMap(state.sessions)
        remotePendingBaselineReady = !state.sessions.isEmpty
            || (state.status == .online && !state.isLoading)
    }

    private func markRemotePendingBaselineReadyIfNeeded() {
        guard !remotePendingBaselineReady else { return }
        guard state.status == .online, !state.isLoading else { return }
        remotePendingBaseline = pendingInteractionMap(state.sessions)
        remotePendingBaselineReady = true
    }

    private func handleRemoteSessionsChange(_ rows: [RemoteSessionRow]) {
        let snapshot = pendingInteractionMap(rows)
        guard remotePendingBaselineReady else {
            if !rows.isEmpty || (state.status == .online && !state.isLoading) {
                remotePendingBaseline = snapshot
                remotePendingBaselineReady = true
            }
            return
        }
        for row in rows {
            guard let pending = snapshot[row.id], !pending.isEmpty else { continue }
            let previous = remotePendingBaseline[row.id] ?? ""
            if previous.isEmpty {
                notifyRemoteAttention(for: row, pending: pending)
            }
        }
        remotePendingBaseline = snapshot
    }

    private func notifyRemoteAttention(for row: RemoteSessionRow, pending: String) {
        let workspaceID = groupedAll.first(where: { group in
            !group.isUngrouped && group.sessions.contains(where: { $0.id == row.id })
        })?.id
        // 远程列表只下发 pendingInteraction 类型（approval / plan-review / question），无请求 ID；
        // 用本次 nil→非 nil 跃迁时间作为事件键，确保通知标识唯一且同一快照不会重复提醒。
        let transitionKey = "remote|\(profile.id.uuidString)|\(row.id)|attention|\(pending)|\(Date().timeIntervalSince1970)"
        taskNotifications.notify(category: .attention,
                                 destination: .remote(profileID: profile.id, sessionID: row.id),
                                 title: row.title,
                                 workspaceID: workspaceID,
                                 eventKey: transitionKey)
    }

    private func showLocalNotice(_ text: String) {
        localNoticeToken &+= 1
        let token = localNoticeToken
        withAnimation(.easeOut(duration: 0.18)) { localNotice = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
            guard localNoticeToken == token else { return }
            withAnimation(.easeOut(duration: 0.18)) { localNotice = nil }
        }
    }
}

@MainActor
@ViewBuilder
private func remoteArchivedNotices(_ state: RemoteConnectionState) -> some View {
    // build 135：归档读取失败原因不再作为主列表上方全宽警告；
    // 仅在「已归档」筛选且确实无可用归档数据时由 `remoteEmptyState` 在归档区域展示原因 + 重试。
    if let error = state.archivedActionError {
        HMNotice(text: error, tone: .error, icon: "exclamationmark.triangle.fill")
    }
    if let success = state.archivedActionSuccess {
        HMNotice(text: success, tone: .success, icon: "checkmark.circle.fill")
    }
}
