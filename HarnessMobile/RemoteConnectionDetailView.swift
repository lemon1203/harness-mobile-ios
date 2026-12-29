import SwiftUI
import UIKit

/// 远程只读详情：读取 Keychain 凭据 → E2EE 拉取 sessions 与归档列表；仅提供归档恢复，不提供发送/模型/归档等其它写操作。
internal struct RemoteConnectionDetailView: View {
    let profile: ConnectionProfile
    @ObservedObject var state: RemoteConnectionState
    @ObservedObject var registry: ConnectionRegistry
    let remoteDrafts: RemoteChatDraftStore
    var onSwitchToLocal: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showRepair = false
    @State private var showNetworkLines = false
    @State private var collapsedWorkspaceIDs: Set<String> = []
    @State private var searchText = ""
    @State private var contentMode: RemoteDetailContentMode = .workspaces

    /// 远程详情侧栏的两个互斥内容模式：工作区列表 / 已归档列表。
    private enum RemoteDetailContentMode: Equatable {
        case workspaces
        case archived
    }

    private var currentProfile: ConnectionProfile {
        registry.profiles.first(where: { $0.id == profile.id }) ?? profile
    }

    private var collapsedDefaultsKey: String {
        "harness-mobile.remote.collapsed-workspaces.\(profile.id.uuidString)"
    }

    private var isSearching: Bool {
        !normalizedQuery.isEmpty
    }

    private var normalizedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 工作区模式：先按搜索词过滤标题 / 预览 / 工作区名；不调用任何远端搜索接口。
    private var searchMatchedGroups: [RemoteWorkspaceGroup] {
        let query = normalizedQuery
        return state.workspaceGroups.map { group in
            let rows = group.sessions.filter { row in
                guard !query.isEmpty else { return true }
                if row.title.localizedCaseInsensitiveContains(query) { return true }
                if (row.preview ?? "").localizedCaseInsensitiveContains(query) { return true }
                return group.title.localizedCaseInsensitiveContains(query)
            }
            return RemoteWorkspaceGroup(id: group.id, title: group.title, path: group.path, sessions: rows)
        }
    }

    private var totalSearchMatchedCount: Int {
        return searchMatchedGroups.reduce(0) { $0 + $1.sessions.count }
    }

    private var filteredGroups: [RemoteWorkspaceGroup] {
        return searchMatchedGroups.filter { !$0.sessions.isEmpty }
    }

    /// 已归档模式同样受当前搜索词过滤（标题 / 预览），计数 M 与此列表一致。
    private var searchMatchedArchivedSessions: [RemoteSessionRow] {
        let query = normalizedQuery
        guard !query.isEmpty else { return state.archivedSessions }
        return state.archivedSessions.filter { row in
            if row.title.localizedCaseInsensitiveContains(query) { return true }
            return (row.preview ?? "").localizedCaseInsensitiveContains(query)
        }
    }

    private func isRemoteWorkspaceCollapsed(_ id: String) -> Bool {
        if isSearching { return false }
        return collapsedWorkspaceIDs.contains(id)
    }

    var body: some View {
        ZStack {
            HMBackdrop()
            VStack(spacing: 0) {
                profileHeader
                content
            }
        }
        .navigationTitle(currentProfile.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task { await refreshDetail() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(state.isLoading || state.status == .unpaired || state.status == .connecting)
                .accessibilityLabel(state.isLoading ? "正在刷新远程会话" : "刷新远程会话")
            }
        }
        .task(id: profile.id) {
            loadCollapsedWorkspaceIDs()
            await refreshDetail()
        }
        .onDisappear {
            state.disconnect()
        }
        .sheet(isPresented: $showRepair, onDismiss: {
            Task { await refreshDetail() }
        }) {
            AIHubPairingSheet(registry: registry, repairProfileID: currentProfile.id)
        }
        .sheet(isPresented: $showNetworkLines) {
            RemoteNetworkLinesSheet(profile: currentProfile, registry: registry, state: state)
        }
    }

    private var profileHeader: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                HMIconTile(systemName: "desktopcomputer", tint: HMColor.accent, size: 38, iconSize: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(currentProfile.name)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    Text(currentProfile.displayAddress)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                HMBadge(text: state.status.title, tint: state.status.tint)
            }
            .padding(13)

        HMDivider()

        Button {
            HMHaptics.tap()
            showNetworkLines = true
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "network")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                Text("网络线路")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                Text(currentProfile.lineMode.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HMColor.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(HMColor.control, in: Capsule())
                Text(currentProfile.displayAddress)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(HMColor.textTertiary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(state.isAutoSelecting ? "自动选择中…" : state.currentLineProbe.displayText)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(state.isAutoSelecting ? HMColor.textSecondary : state.currentLineProbe.tint)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("网络线路，\(currentProfile.lineMode.title)，当前 \(currentProfile.displayAddress)，延迟 \(state.currentLineProbe.displayText)")
        }
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    /// 统一详情刷新：先拉会话，再按当前模式自动选最快或只探测当前线路延迟。
    private func refreshDetail() async {
        await state.load(profile: currentProfile)
        guard state.status == .online else { return }
        let updated = await state.refreshConnectionInfo(profile: currentProfile, registry: registry)
        if currentProfile.lineMode == .automatic {
            await state.autoSelectBestLine(profile: updated, registry: registry)
        } else {
            await state.probeCurrentLine(profile: updated)
        }
    }

    @ViewBuilder
    private var content: some View {
        if state.needsRepair || state.status == .unpaired {
            repairState
        } else if state.isLoading || state.status == .connecting
                    || (state.sessions.isEmpty && state.status == .disconnected && state.errorMessage == nil) {
            loadingState
        } else if let error = state.errorMessage {
            errorState(error)
        } else {
            sessionList
        }
    }

    private var repairState: some View {
        VStack(spacing: 12) {
            HMStateCard(
                icon: "qrcode.viewfinder",
                title: "需要重新配对",
                message: state.errorMessage ?? "尚未配对或凭据已失效，请重新扫码配对。",
                tint: HMColor.accent,
                actionTitle: "重新配对",
                action: { showRepair = true }
            )
            Text("也可以返回远程列表，左滑删除这台电脑的档案。")
                .font(.system(size: 12))
                .foregroundStyle(HMColor.textTertiary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, HMMetrics.pagePadding)
        .padding(.top, 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
                .tint(HMColor.accent)
            Text("正在读取远程会话…")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func errorState(_ message: String) -> some View {
        return VStack(spacing: 0) {
            HMStateCard(
                icon: "wifi.exclamationmark",
                title: "无法读取远程会话",
                message: message,
                tint: HMColor.warning,
                actionTitle: "重试",
                action: {
                    Task { await refreshDetail() }
                }
            )
            Spacer(minLength: 0)
        }
        .padding(.horizontal, HMMetrics.pagePadding)
        .padding(.top, 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(HMColor.textTertiary)
            Text("这台电脑还没有会话")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
            Text("电脑上的 AI Hub 会话出现后会显示在这里；已归档会话可在「已归档」中查看。")
                .font(.system(size: 12))
                .foregroundStyle(HMColor.textTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 26)
        .accessibilityElement(children: .combine)
    }

    private var sessionList: some View {
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                HMSidebarSearchField(placeholder: "搜索远程会话", text: $searchText, dismissKeyboardOnSubmit: true)
                remoteContentModeChips
                if let notice = state.autoSelectionNotice {
                    HMNotice(text: notice, tone: .success, icon: "checkmark.circle.fill")
                }
                remoteModeContent
                remoteFooter
            }
            .padding(.horizontal, HMMetrics.pagePadding)
            .padding(.top, 6)
            .padding(.bottom, 28)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await refreshDetail() }
    }

    /// 顶部两个互斥内容模式胶囊：工作区 N / 已归档 M；计数都随当前搜索词更新。
    @ViewBuilder
    private var remoteContentModeChips: some View {
        HStack(spacing: 8) {
            HMSidebarFilterChip(title: "工作区",
                                count: totalSearchMatchedCount,
                                selected: contentMode == .workspaces) {
                selectContentMode(.workspaces)
            }
            HMSidebarFilterChip(title: "已归档",
                                count: searchMatchedArchivedSessions.count,
                                selected: contentMode == .archived) {
                selectContentMode(.archived)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 2)
        .padding(.vertical, 2)
    }

    private func selectContentMode(_ mode: RemoteDetailContentMode) {
        guard contentMode != mode else { return }
        HMHaptics.select()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            contentMode = mode
        }
    }

    @ViewBuilder
    private var remoteModeContent: some View {
        switch contentMode {
        case .workspaces:
            workspaceModeContent
        case .archived:
            archivedModeContent
        }
    }

    @ViewBuilder
    private var workspaceModeContent: some View {
        if state.sessions.isEmpty && !isSearching {
            emptyState
        } else {
            ForEach(filteredGroups) { group in
                remoteWorkspaceSection(group)
            }
            if filteredGroups.isEmpty {
                HMSidebarEmptyHint(text: isSearching ? "没有匹配的会话" : "还没有可显示的会话")
            }
        }
    }

    /// 已归档模式：只展示归档列表（搜索同时过滤）+ 恢复/归档加载结果提示 + 空态/失败提示。
    @ViewBuilder
    private var archivedModeContent: some View {
        let archivedRows = searchMatchedArchivedSessions
        archivedActionNotice
        if let notice = state.archivedGroupingNotice {
            HMNotice(text: notice, tone: .warning, icon: "exclamationmark.triangle.fill")
        }
        if !archivedRows.isEmpty {
            VStack(spacing: 4) {
                ForEach(archivedRows) { row in
                    RemoteArchivedSessionRow(
                        row: row,
                        isRestoring: state.isRestoringSessionID == row.id,
                        onRestore: {
                            Task { await state.restoreArchivedSession(row, profile: currentProfile) }
                        }
                    )
                }
            }
        } else if state.archivedGroupingNotice == nil {
            archivedEmptyState
        }
    }

    private var archivedEmptyState: some View {
        return VStack(spacing: 8) {
            Image(systemName: "archivebox")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(HMColor.textTertiary)
            Text(isSearching ? "没有匹配的归档会话" : "暂无已归档会话")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
            if !isSearching {
                Text("电脑端归档的会话会显示在这里，可恢复到工作区列表。")
                    .font(.system(size: 12))
                    .foregroundStyle(HMColor.textTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 26)
        .accessibilityElement(children: .combine)
    }

    private func remoteWorkspaceSection(_ group: RemoteWorkspaceGroup) -> some View {
        return remoteWorkspaceSectionContent(group, collapsed: isRemoteWorkspaceCollapsed(group.id))
    }

    private func remoteWorkspaceSectionContent(_ group: RemoteWorkspaceGroup, collapsed: Bool) -> some View {
        return VStack(alignment: .leading, spacing: 6) {
            HMSidebarWorkspaceHeader(
                title: group.title,
                count: group.sessions.count,
                collapsed: collapsed,
                iconName: group.isUngrouped ? "tray.fill" : "folder",
                accessibilityText: "\(group.title)，共 \(group.sessions.count) 个会话，\(collapsed ? "已折叠，轻点展开" : "已展开，轻点折叠")",
                onToggle: { toggleWorkspaceGroup(group.id) }
            ) {
                EmptyView()
            }
            if !collapsed {
                VStack(spacing: 2) {
                    ForEach(group.sessions) { row in
                        RemoteSessionRowView(profile: currentProfile,
                                             row: row,
                                             remoteDrafts: remoteDrafts,
                                             onSwitchToLocal: onSwitchToLocal)
                    }
                }
            }
        }
    }

    private var remoteFooter: some View {
        return VStack(alignment: .leading, spacing: 4) {
            if let notice = state.workspaceGroupingNotice {
                Text(notice)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(HMColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("点击会话可查看电脑端历史记录；已归档会话可恢复，不支持在此发送或操作。")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(HMColor.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var archivedActionNotice: some View {
        if let success = state.archivedActionSuccess {
            HMNotice(text: success, tone: .success, icon: "checkmark.circle.fill")
        } else if let error = state.archivedActionError {
            HMNotice(text: error, tone: .error, icon: "exclamationmark.triangle.fill")
        }
    }

    private struct RemoteArchivedSessionRow: View {
        let row: RemoteSessionRow
        let isRestoring: Bool
        let onRestore: () -> Void

        var body: some View {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    if let preview = row.preview, !preview.isEmpty {
                        Text(preview)
                            .font(.system(size: 11.5))
                            .foregroundStyle(HMColor.textTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if isRestoring {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(HMColor.textSecondary)
                        .frame(width: 52)
                } else {
                    Button {
                        HMHaptics.tap()
                        onRestore()
                    } label: {
                        Text("恢复")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(HMColor.accent)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(HMColor.control, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .disabled(isRestoring)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("已归档，\(row.title)\(isRestoring ? "，正在恢复" : "，轻点恢复")")
        }
    }

    private func loadCollapsedWorkspaceIDs() {
        let stored = UserDefaults.standard.stringArray(forKey: collapsedDefaultsKey) ?? []
        collapsedWorkspaceIDs = Set(stored)
    }

    private func toggleWorkspaceGroup(_ id: String) {
        HMHaptics.select()
        if collapsedWorkspaceIDs.contains(id) {
            collapsedWorkspaceIDs.remove(id)
        } else {
            collapsedWorkspaceIDs.insert(id)
        }
        if collapsedWorkspaceIDs.isEmpty {
            UserDefaults.standard.removeObject(forKey: collapsedDefaultsKey)
        } else {
            UserDefaults.standard.set(Array(collapsedWorkspaceIDs).sorted(), forKey: collapsedDefaultsKey)
        }
    }
}
