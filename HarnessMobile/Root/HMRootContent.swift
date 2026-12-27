import SwiftUI
import UIKit

/// 统一根内容区：工作区标题 + 玻璃搜索/筛选图标 + 本机/远程列表 + 固定底部操作区。
/// query 只由本视图与搜索胶囊持有，不重建顶部数据源行。
struct HMRootContentView: View {
    @ObservedObject var chat: ConversationStore
    @ObservedObject var registry: ConnectionRegistry
    let source: HMRootSource
    let onSelectLocalSession: (String) -> Void

    let onOpenExtensions: () -> Void
    let onOpenSettings: () -> Void
    let onOpenRowRemote: (ConnectionProfile, RemoteSessionRow) -> Void
    let onOpenRepair: (UUID) -> Void
    let onRetryRemote: () -> Void

    @State private var archivedFilter: HMRootArchivedFilter = .load()
    @State private var query = ""
    @State private var searchIDs: Set<String>?
    @State private var searchExpanded = false
    @Namespace private var searchGlass
    @FocusState private var searchFieldFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var remoteProfile: ConnectionProfile? {
        guard case .remote(let id) = source else { return nil }
        return registry.profiles.first(where: { $0.id == id })
    }

    private var remoteState: RemoteConnectionState? {
        guard let profile = remoteProfile else { return nil }
        return registry.state(for: profile.id)
    }

    private var searchAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.85)
    }

    private var bottomBarHidden: Bool {
        searchExpanded && searchFieldFocused
    }

    var body: some View {
        VStack(spacing: 0) {
            modeSearchBar
            Divider().background(HMColor.hairline)
            contentBody
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomBar
                .opacity(bottomBarHidden ? 0 : 1)
                .allowsHitTesting(!bottomBarHidden)
                .accessibilityHidden(bottomBarHidden)
                .animation(searchAnimation, value: bottomBarHidden)
        }
        .refreshable {
            await refreshCurrentSource()
        }
        .onChange(of: source) { _, _ in
            query = ""
            searchIDs = nil
            searchFieldFocused = false
            withAnimation(searchAnimation) { searchExpanded = false }
        }
        .onChange(of: archivedFilter) { _, newValue in
            HMRootArchivedFilter.save(newValue)
        }
    }

    @MainActor
    private func refreshCurrentSource() async {
        switch source {
        case .local:
            await chat.loadSessions()
        case .remote:
            guard let profile = remoteProfile, let state = remoteState else { return }
            await state.load(profile: profile)
            if state.status == .online {
                await state.probeCurrentLine(profile: profile)
            }
        }
    }

    // MARK: - 工作区行：搜索 / 筛选

    private var modeSearchBar: some View {
        HStack(spacing: 8) {
            if !searchExpanded {
                Text("工作区")
                    .font(.headline)
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
            }
            GlassEffectContainer(spacing: 4) {
                HStack(spacing: 8) {
                    searchPill
                    if searchExpanded {
                        searchCancelButton
                    } else {
                        filterMenuButton
                    }
                }
                .frame(maxWidth: .infinity, alignment: searchExpanded ? .leading : .trailing)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .task(id: searchExpanded) { @MainActor in
            guard searchExpanded else {
                searchFieldFocused = false
                return
            }
            searchFieldFocused = true
            await Task.yield()
            guard !Task.isCancelled, searchExpanded else { return }
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, searchExpanded, !searchFieldFocused else { return }
            searchFieldFocused = true
        }
    }

    /// 同一玻璃视图在 44pt 搜索圆与展开胶囊间 morph（OpenCode DrawerSearchPill 口径），无 placeholder。
    private var searchPill: some View {
        HStack(spacing: 0) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(searchExpanded ? HMColor.textTertiary : HMColor.textPrimary)
                .frame(width: 20, height: 44)
                .padding(.leading, searchExpanded ? 14 : 12)
                .padding(.trailing, searchExpanded ? 8 : 12)
                .accessibilityHidden(true)
            if searchExpanded {
                TextField("", text: $query)
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(HMColor.textPrimary)
                    .tint(HMColor.accent)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($searchFieldFocused)
                    .onSubmit { submitSearch() }
                    .padding(.trailing, 14)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("搜索会话")
                    .transition(.opacity)
            }
        }
        .frame(height: 44)
        .frame(maxWidth: searchExpanded ? .infinity : nil, alignment: .leading)
        .clipShape(Capsule())
        .glassEffect(.regular.interactive(), in: .capsule)
        .glassEffectID("rootSearchPill", in: searchGlass)
        .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
        .contentShape(Capsule())
        .onTapGesture {
            if !searchExpanded { beginSearch() }
        }
        .accessibilityElement(children: searchExpanded ? .contain : .ignore)
        .accessibilityLabel("搜索会话")
        .accessibilityAddTraits(searchExpanded ? AccessibilityTraits() : .isButton)
        .accessibilityAction { if !searchExpanded { beginSearch() } }
    }

    private var searchCancelButton: some View {
        Button {
            endSearch()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(HMColor.textPrimary)
                .frame(width: 20, height: 20)
                .padding(12)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .glassEffectID("rootSearchCancel", in: searchGlass)
        .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
        .accessibilityLabel("关闭搜索")
    }

    private var filterMenuButton: some View {
        Menu {
            Picker("筛选会话", selection: $archivedFilter) {
                ForEach(HMRootArchivedFilter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(HMColor.textPrimary)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("视图选项，筛选会话")
    }

    private func beginSearch() {
        HMHaptics.tap()
        withAnimation(searchAnimation) { searchExpanded = true }
        searchFieldFocused = true
    }

    private func endSearch() {
        HMHaptics.tap()
        searchFieldFocused = false
        query = ""
        searchIDs = nil
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        withAnimation(searchAnimation) { searchExpanded = false }
    }

    private func submitSearch() {
        HMHaptics.tap()
        if case .local = source {
            Task { searchIDs = query.isEmpty ? nil : Set(await chat.searchSessions(query)) }
        }
    }

    // MARK: - 列表内容

    @ViewBuilder
    private var contentBody: some View {
        switch source {
        case .local:
            LocalSidebarPage(chat: chat,
                             onOpenChat: onSelectLocalSession,
                             query: $query,
                             searchIDs: $searchIDs,
                             archivedFilter: archivedFilter)
        case .remote:
            if let profile = remoteProfile, let state = remoteState {
                HMRootRemoteWorkspaceList(state: state,
                                          profile: profile,
                                          query: query,
                                          archivedFilter: archivedFilter,
                                          onOpenRow: { row in onOpenRowRemote(profile, row) },
                                          onOpenRepair: { onOpenRepair(profile.id) },
                                          onRetry: onRetryRemote,
                                          onRefresh: onRetryRemote)
            } else {
                VStack(spacing: 8) {
                    Text("尚未配对远程电脑")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(HMColor.textSecondary)
                    Text("点击右上角「+」→「配对电脑」添加。")
                        .font(.footnote)
                        .foregroundStyle(HMColor.textTertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - 底部：两枚独立 50pt 玻璃圆图标按钮

    private var bottomBar: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 8)
            HMGlassChromeButton(systemName: "puzzlepiece.extension.fill", label: "扩展", size: 50) {
                HMHaptics.tap()
                onOpenExtensions()
            }
            HMGlassChromeButton(systemName: "gearshape.fill", label: "设置", size: 50) {
                HMHaptics.tap()
                onOpenSettings()
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(Color.clear.contentShape(Rectangle()))
    }
}

// MARK: - 远程工作区（只读；归档行回原工作区）

private struct RemoteVisibleGroup: Identifiable {
    let group: RemoteWorkspaceGroup
    let rows: [RemoteSessionRow]
    var id: String { group.id }
}

private struct HMRootRemoteWorkspaceList: View {
    @ObservedObject var state: RemoteConnectionState
    let profile: ConnectionProfile
    let query: String
    let archivedFilter: HMRootArchivedFilter
    let onOpenRow: (RemoteSessionRow) -> Void
    let onOpenRepair: () -> Void
    let onRetry: () -> Void
    let onRefresh: () -> Void

    @State private var collapsedGroupIDs: Set<String> = []
    @State private var localNotice: String?
    @State private var localNoticeToken = 0

    private var collapsedStorageKey: String {
        "harness-mobile.root.remote.collapsed.\(profile.id.uuidString).v1"
    }

    private var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var archivedIDs: Set<String> {
        Set(state.archivedSessions.map(\.id))
    }

    private var groupedAll: [RemoteWorkspaceGroup] {
        state.combinedWorkspaceGroups.isEmpty ? state.workspaceGroups : state.combinedWorkspaceGroups
    }

    private var groupTitleBySessionID: [String: String] {
        var titles: [String: String] = [:]
        for group in groupedAll {
            for row in group.sessions where titles[row.id] == nil { titles[row.id] = group.title }
        }
        return titles
    }

    private func matches(_ row: RemoteSessionRow, q: String, groupTitle: String) -> Bool {
        guard !q.isEmpty else { return true }
        return row.title.localizedCaseInsensitiveContains(q)
            || (row.preview ?? "").localizedCaseInsensitiveContains(q)
            || groupTitle.localizedCaseInsensitiveContains(q)
    }

    private var pinnedRows: [RemoteSessionRow] {
        guard archivedFilter != .onlyArchived else { return [] }
        let q = normalizedQuery
        let titles = groupTitleBySessionID
        let archived = archivedIDs
        return state.sessions.filter { row in
            guard row.pinned, !archived.contains(row.id) else { return false }
            return matches(row, q: q, groupTitle: titles[row.id] ?? "")
        }
    }

    private func visibleGroups() -> [RemoteVisibleGroup] {
        let q = normalizedQuery
        let pinned = Set(pinnedRows.map(\.id))
        let archived = archivedIDs
        var result: [RemoteVisibleGroup] = []
        for group in groupedAll {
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
                if pinned.contains(row.id) { return false }
                return matches(row, q: q, groupTitle: group.title)
            }
            if !rows.isEmpty {
                result.append(RemoteVisibleGroup(group: group, rows: rows))
            }
        }
        return result
    }

    var body: some View {
        let groups = visibleGroups()
        let pinned = pinnedRows
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                remoteArchivedNotices(state)
                if let localNotice {
                    HMNotice(text: localNotice, tone: .warning, icon: "archivebox")
                        .padding(.horizontal, 10)
                        .padding(.bottom, 8)
                }
                if !pinned.isEmpty {
                    remotePlainHeader("已置顶", count: pinned.count)
                    ForEach(pinned) { row in
                        remoteRow(row, archived: false)
                    }
                }
                ForEach(groups) { item in
                    remoteGroupHeader(item.group, count: item.rows.count)
                    if !collapsedGroupIDs.contains(item.group.id) {
                        ForEach(item.rows) { row in
                            remoteRow(row, archived: archivedIDs.contains(row.id))
                        }
                    }
                }
                if groups.isEmpty && pinned.isEmpty {
                    remoteEmptyState
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 20)
        }
        .onAppear {
            collapsedGroupIDs = Set(UserDefaults.standard.stringArray(forKey: collapsedStorageKey) ?? [])
        }
        .onChange(of: profile.id) { _, _ in
            collapsedGroupIDs = Set(UserDefaults.standard.stringArray(forKey: collapsedStorageKey) ?? [])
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
            .padding(.horizontal, 14)
            .padding(.vertical, 20)
        } else if archivedFilter == .onlyArchived {
            Text(normalizedQuery.isEmpty ? "暂无已归档会话" : "没有匹配的已归档会话")
                .font(.system(size: 13))
                .foregroundStyle(HMColor.textTertiary)
                .padding(.horizontal, 14)
                .padding(.vertical, 20)
        } else {
            Text(normalizedQuery.isEmpty ? "还没有可显示的会话" : "没有匹配的会话")
                .font(.system(size: 13))
                .foregroundStyle(HMColor.textTertiary)
                .padding(.horizontal, 14)
                .padding(.vertical, 20)
        }
    }

    private func remotePlainHeader(_ title: String, count: Int) -> some View {
        return HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(1)
            Text("\(count)")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(HMColor.textTertiary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private func remoteGroupHeader(_ group: RemoteWorkspaceGroup, count: Int) -> some View {
        let collapsed = collapsedGroupIDs.contains(group.id)
        return Button {
            toggleGroup(group.id)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
                    .frame(width: 14)
                Image(systemName: group.isUngrouped ? "tray" : "folder")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                Text(group.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                Text("\(count)")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(HMColor.textTertiary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(group.title)，共 \(count) 个会话，\(collapsed ? "已折叠，轻点展开" : "已展开，轻点折叠")")
    }

    @ViewBuilder
    private func remoteRow(_ row: RemoteSessionRow, archived: Bool) -> some View {
        let status: HMDrawerStatus = archived ? .none : HMDrawerStatus.resolved(
            row.pendingInteraction == nil ? .none : .attention,
            row.running ? .running : .none
        )
        let drawerRow = HMDrawerRow(id: row.id,
                                    title: row.title,
                                    status: status,
                                    updatedAt: row.updatedAt,
                                    pinned: !archived && row.pinned,
                                    isCurrent: false,
                                    preview: row.preview,
                                    hasContextMenu: true,
                                    canPin: false,
                                    canRename: false,
                                    canFork: false,
                                    canArchive: false,
                                    canTrash: false,
                                    canPermanentDelete: false,
                                    deleteDisabled: archived,
                                    isArchived: archived,
                                    canUnarchive: archived,
                                    isRemoteReadOnly: true)
        ZStack(alignment: .trailing) {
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
                            })
            if state.isRestoringSessionID == row.id {
                ProgressView()
                    .controlSize(.small)
                    .padding(.trailing, 10)
                    .accessibilityHidden(true)
            }
        }
    }

    private func handleRemoteAction(_ action: HMDrawerAction, row: RemoteSessionRow) {
        switch action {
        case .unarchive:
            HMHaptics.tap()
            Task { await state.restoreArchivedSession(row, profile: profile) }
        case .copyID:
            UIPasteboard.general.string = row.id
            HMHaptics.success()
        case .refresh:
            HMHaptics.tap()
            onRefresh()
        default:
            break
        }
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
    if let notice = state.archivedGroupingNotice {
        HMNotice(text: notice, tone: .warning, icon: "exclamationmark.triangle.fill")
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
    }
    if let error = state.archivedActionError {
        HMNotice(text: error, tone: .error, icon: "exclamationmark.triangle.fill")
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
    }
    if let success = state.archivedActionSuccess {
        HMNotice(text: success, tone: .success, icon: "checkmark.circle.fill")
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
    }
}
