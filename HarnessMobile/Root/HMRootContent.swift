import SwiftUI

/// 统一根内容区：工作区标题 + 搜索/筛选纯图标 + 本机/远程列表 + 固定底部操作区。
/// query 只由本视图持有，不重建顶部数据源行。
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var remoteProfile: ConnectionProfile? {
        guard case .remote(let id) = source else { return nil }
        return registry.profiles.first(where: { $0.id == id })
    }

    private var remoteState: RemoteConnectionState? {
        guard let profile = remoteProfile else { return nil }
        return registry.state(for: profile.id)
    }

    private var isSearching: Bool {
        searchIDs != nil || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            modeSearchBar
            Divider().background(HMColor.hairline)
            contentBody
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomBar
        }
        .refreshable {
            await refreshCurrentSource()
        }
        .onChange(of: source) { _, _ in
            query = ""
            searchIDs = nil
            searchExpanded = false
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

    private var modeSearchBar: some View {
        HStack(spacing: 8) {
            if searchExpanded {
                HMSidebarSearchField(placeholder: source == .local ? "搜索会话" : "搜索远程会话",
                                     text: $query,
                                     onSubmit: submitSearch,
                                     onClear: { searchIDs = nil },
                                     dismissKeyboardOnSubmit: true)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                HMGlassChromeButton(systemName: "xmark", label: "关闭搜索") {
                    HMHaptics.tap()
                    query = ""
                    searchIDs = nil
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { searchExpanded = false }
                }
            } else {
                Text("工作区")
                    .font(.headline)
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button {
                    HMHaptics.tap()
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { searchExpanded = true }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(HMColor.textPrimary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("搜索会话")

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
                }
                .buttonStyle(.plain)
                .accessibilityLabel("视图选项，筛选会话")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private func submitSearch() {
        HMHaptics.tap()
        if case .local = source {
            Task { searchIDs = query.isEmpty ? nil : Set(await chat.searchSessions(query)) }
        }
    }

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
                switch archivedFilter {
                case .hidden:
                    HMRootRemoteWorkspaceList(state: state,
                                              profile: profile,
                                              query: query,
                                              onOpenRow: { row in onOpenRowRemote(profile, row) },
                                              onOpenRepair: { onOpenRepair(profile.id) },
                                              onRetry: onRetryRemote)
                case .onlyArchived:
                    HMRootRemoteArchivedList(state: state,
                                             profile: profile,
                                             query: query,
                                             onOpenRepair: { onOpenRepair(profile.id) },
                                             onRetry: onRetryRemote)
                case .showAll:
                    HMRootRemoteWorkspaceList(state: state,
                                              profile: profile,
                                              query: query,
                                              onOpenRow: { row in onOpenRowRemote(profile, row) },
                                              onOpenRepair: { onOpenRepair(profile.id) },
                                              onRetry: onRetryRemote,
                                              showArchivedSection: true)
                }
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

    private var bottomBar: some View {
        HStack(spacing: 0) {
            Button {
                HMHaptics.tap()
                onOpenExtensions()
            } label: {
                Label {
                    Text("扩展")
                        .font(.body.weight(.semibold))
                } icon: {
                    Image(systemName: "puzzlepiece.extension.fill")
                        .font(.system(size: 20, weight: .semibold))
                }
                .foregroundStyle(HMColor.textPrimary)
                .padding(.horizontal, 18)
                .frame(height: 50)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityLabel("扩展")

            Spacer(minLength: 12)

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

// MARK: - 远程工作区（只读）

private struct HMRootRemoteWorkspaceList: View {
    @ObservedObject var state: RemoteConnectionState
    let profile: ConnectionProfile
    let query: String
    let onOpenRow: (RemoteSessionRow) -> Void
    let onOpenRepair: () -> Void
    let onRetry: () -> Void
    var showArchivedSection: Bool = false

    private var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var visibleRows: [RemoteSessionRow] {
        let q = normalizedQuery
        guard !q.isEmpty else { return state.sessions }
        var titles: [String: String] = [:]
        for group in state.workspaceGroups {
            for row in group.sessions where titles[row.id] == nil { titles[row.id] = group.title }
        }
        return state.sessions.filter { row in
            row.title.localizedCaseInsensitiveContains(q)
                || (row.preview ?? "").localizedCaseInsensitiveContains(q)
                || (titles[row.id] ?? "").localizedCaseInsensitiveContains(q)
        }
    }

    private var pinnedRows: [RemoteSessionRow] {
        visibleRows.filter(\.pinned)
    }

    private var pinnedIDs: Set<String> { Set(pinnedRows.map(\.id)) }

    private var archivedRows: [RemoteSessionRow] {
        let q = normalizedQuery
        guard !q.isEmpty else { return state.archivedSessions }
        return state.archivedSessions.filter {
            $0.title.localizedCaseInsensitiveContains(q) || ($0.preview ?? "").localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if !pinnedRows.isEmpty {
                    remoteHeader("已置顶", count: pinnedRows.count)
                    ForEach(pinnedRows) { row in rowView(row, pinned: true) }
                }
                ForEach(state.workspaceGroups) { group in
                    let ids = Set(group.sessions.map(\.id))
                    let rows = visibleRows.filter { ids.contains($0.id) && !pinnedIDs.contains($0.id) }
                    if !rows.isEmpty {
                        remoteHeader(group.title, count: rows.count)
                        ForEach(rows) { row in rowView(row, pinned: false) }
                    }
                }
                if showArchivedSection {
                    if !archivedRows.isEmpty {
                        remoteHeader("已归档", count: archivedRows.count)
                    }
                    remoteArchivedNotices(state)
                    ForEach(archivedRows) { row in
                        HMRootRemoteArchivedCompactRow(state: state, profile: profile, row: row)
                    }
                }
                if visibleRows.isEmpty && !(showArchivedSection && !archivedRows.isEmpty) {
                    remoteEmptyState
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 20)
        }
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
        } else {
            Text(normalizedQuery.isEmpty ? "还没有可显示的会话" : "没有匹配的会话")
                .font(.system(size: 13))
                .foregroundStyle(HMColor.textTertiary)
                .padding(.horizontal, 14)
                .padding(.vertical, 20)
        }
    }

    @ViewBuilder
    private func remoteHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 6) {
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
    private func rowView(_ row: RemoteSessionRow, pinned: Bool) -> some View {
        let status = HMDrawerStatus.resolved(
            row.pendingInteraction == nil ? .none : .attention,
            row.running ? .running : .none
        )
        let drawerRow = HMDrawerRow(id: row.id,
                                    title: row.title,
                                    status: status,
                                    updatedAt: row.updatedAt,
                                    pinned: pinned,
                                    isCurrent: false,
                                    hasContextMenu: false,
                                    canPin: false,
                                    canRename: false,
                                    canFork: false,
                                    canArchive: false,
                                    canTrash: false,
                                    canPermanentDelete: false,
                                    deleteDisabled: false)
        return HMDrawerRowView(row: drawerRow,
                               onSelect: {
                                   HMHaptics.select()
                                   onOpenRow(row)
                               },
                               onAction: { _, _ in })
    }
}

// MARK: - 远程已归档（只读 + 真实恢复）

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

/// 「全部对话（显示已归档）」底部的归档行：灰显、无状态点、右侧 44pt 恢复图标按钮。
private struct HMRootRemoteArchivedCompactRow: View {
    @ObservedObject var state: RemoteConnectionState
    let profile: ConnectionProfile
    let row: RemoteSessionRow

    var body: some View {
        HStack(spacing: 8) {
            Text(row.title)
                .font(.body)
                .foregroundStyle(HMColor.textTertiary)
                .lineLimit(1)
            Spacer(minLength: 6)
            if state.isRestoringSessionID == row.id {
                ProgressView().controlSize(.small)
                    .frame(width: 44, height: 44)
            } else {
                Button {
                    HMHaptics.tap()
                    Task { await state.restoreArchivedSession(row, profile: profile) }
                } label: {
                    Image(systemName: "arrow.up.bin")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("恢复 \(row.title)")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .contentShape(Rectangle())
    }
}

private struct HMRootRemoteArchivedList: View {
    @ObservedObject var state: RemoteConnectionState
    let profile: ConnectionProfile
    let query: String
    let onOpenRepair: () -> Void
    let onRetry: () -> Void

    private var rows: [RemoteSessionRow] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return state.archivedSessions }
        return state.archivedSessions.filter {
            $0.title.localizedCaseInsensitiveContains(q) || ($0.preview ?? "").localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                remoteArchivedNotices(state)
                ForEach(rows) { row in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.title)
                                .font(.body)
                                .foregroundStyle(HMColor.textPrimary)
                                .lineLimit(1)
                            if let preview = row.preview, !preview.isEmpty {
                                Text(preview)
                                    .font(.footnote)
                                    .foregroundStyle(HMColor.textSecondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 6)
                        if state.isRestoringSessionID == row.id {
                            ProgressView().controlSize(.small)
                        } else {
                            Button {
                                HMHaptics.tap()
                                Task { await state.restoreArchivedSession(row, profile: profile) }
                            } label: {
                                Text("恢复")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(HMColor.textPrimary)
                                    .padding(.horizontal, 12)
                                    .frame(height: 44)
                                    .contentShape(Capsule())
                            }
                            .modifier(HMGlassCapsuleModifier())
                            .buttonStyle(.plain)
                            .accessibilityLabel("恢复 \(row.title)")
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 60)
                    .contentShape(Rectangle())
                }
                if rows.isEmpty {
                    if state.needsRepair || state.status == .unpaired {
                        Button {
                            HMHaptics.tap()
                            onOpenRepair()
                        } label: {
                            Text("凭据已失效，重新配对")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(HMColor.warning)
                                .frame(height: 44)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 14)
                    } else if state.status == .offline {
                        Button {
                            HMHaptics.tap()
                            onRetry()
                        } label: {
                            Text("离线，点击重试")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(HMColor.warning)
                                .frame(height: 44)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 14)
                    } else {
                        Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "暂无已归档会话" : "没有匹配的已归档会话")
                            .font(.system(size: 13))
                            .foregroundStyle(HMColor.textTertiary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 20)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 20)
        }
    }
}
