import SwiftUI
import UIKit

/// 全局唯一抽屉壳：本机/远程只换数据源，行视图/搜索/手势/无障碍共用一套。
struct HMDrawerOverlay: View {
    @ObservedObject var chat: ConversationStore
    @ObservedObject var registry: ConnectionRegistry
    @ObservedObject var actionCoordinator: HMDrawerLocalActionCoordinator
    @Binding var isPresented: Bool
    @Binding var backend: HMDrawerBackend
    @Binding var refreshToken: Int
    @Binding var activeRemoteProfileID: UUID?
    @Binding var activeRemoteSessionID: String?

    let onSelectLocal: (String) -> Void
    let onSelectRemote: (UUID, String) -> Void
    let onNewLocalSession: () -> Void
    let onOpenSettings: () -> Void
    let onOpenExtensions: () -> Void
    let onOpenLocalArchive: () -> Void
    let onOpenRemoteArchive: (UUID) -> Void
    let onOpenRemoteProfiles: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searchText = ""
    @State private var searchIDs: Set<String>?
    @State private var searchExpanded = false
    @State private var cachedEntries: [HMDrawerSnapshotEntry] = []
    @State private var cachedScope = ""
    @State private var loadedScope = ""
    @State private var lastRefreshFailed = false
    @State private var isLoading = false
    @State private var toastText: String?
    @State private var dragTranslation: CGFloat = 0
    @State private var isDragging = false

    private var remoteProfile: ConnectionProfile? {
        guard case .remote(let profileID) = backend else { return nil }
        return registry.profiles.first(where: { $0.id == profileID }) ?? registry.profiles.first
    }

    private var remoteState: RemoteConnectionState? {
        guard let profile = remoteProfile else { return nil }
        return registry.state(for: profile.id)
    }

    private var authoritativeModel: HMDrawerModel {
        switch backend {
        case .local:
            return .buildLocal(sessions: chat.sessions,
                               pinnedIDs: chat.pinnedSessionIDs,
                               archivedIDs: chat.archivedSessionIDs,
                               currentSessionID: chat.currentSessionID,
                               pendingApprovalID: chat.pendingApproval != nil ? chat.currentSessionID : nil,
                               isSending: chat.isSending,
                               searchText: "",
                               searchIDs: nil)
        case .remote(let profileID):
            let resolvedID = remoteProfile?.id ?? profileID
            return Self.buildRemoteModel(scope: backend.scopeKey,
                                         state: remoteState,
                                         currentSessionID: resolvedID == activeRemoteProfileID ? activeRemoteSessionID : nil,
                                         searchText: "")
        }
    }

    private var liveModel: HMDrawerModel {
        switch backend {
        case .local:
            return .buildLocal(sessions: chat.sessions,
                               pinnedIDs: chat.pinnedSessionIDs,
                               archivedIDs: chat.archivedSessionIDs,
                               currentSessionID: chat.currentSessionID,
                               pendingApprovalID: chat.pendingApproval != nil ? chat.currentSessionID : nil,
                               isSending: chat.isSending,
                               searchText: searchText,
                               searchIDs: searchIDs)
        case .remote(let profileID):
            let resolvedID = remoteProfile?.id ?? profileID
            return Self.buildRemoteModel(scope: backend.scopeKey,
                                         state: remoteState,
                                         currentSessionID: resolvedID == activeRemoteProfileID ? activeRemoteSessionID : nil,
                                         searchText: searchText)
        }
    }

    private static func buildRemoteModel(scope: String,
                                         state: RemoteConnectionState?,
                                         currentSessionID: String?,
                                         searchText: String) -> HMDrawerModel {
        guard let state else {
            return .buildRemote(scope: scope,
                                rows: [],
                                archivedCount: 0,
                                currentSessionID: currentSessionID,
                                searchText: searchText,
                                workspaceTitleBySessionID: [:])
        }
        var titles: [String: String] = [:]
        for group in state.workspaceGroups {
            for row in group.sessions where titles[row.id] == nil { titles[row.id] = group.title }
        }
        return .buildRemote(scope: scope,
                            rows: state.sessions,
                            archivedCount: state.archivedSessions.count,
                            currentSessionID: currentSessionID,
                            searchText: searchText,
                            workspaceTitleBySessionID: titles)
    }

    private var cachedModel: HMDrawerModel {
        guard cachedScope == backend.scopeKey else {
            return .fromCache(scope: backend.scopeKey, entries: [], isDegraded: true)
        }
        return .fromCache(scope: backend.scopeKey, entries: cachedEntries, isDegraded: true)
    }

    private var hasActiveSearchFilter: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || searchIDs != nil
    }

    /// 缓存首帧只在「本次启动尚未成功加载过、且无搜索过滤」时回填。
    /// 自检场景：搜到 0 条不回填；归档/删除最后一条不复现；成功空结果清旧缓存；首次离线仍出缓存首帧。
    private var displayedModel: HMDrawerModel {
        let live = liveModel
        let shouldUseCacheFirstFrame = !hasActiveSearchFilter
            && loadedScope != backend.scopeKey
            && live.isEmpty
            && !cachedModel.isEmpty
        return shouldUseCacheFirstFrame ? cachedModel : live
    }

    private var isBusyLoading: Bool {
        if isLoading { return true }
        switch backend {
        case .local: return !chat.isReady
        case .remote: return remoteState?.status == .connecting || remoteState?.status == .disconnected
        }
    }

    private var showDegradedBanner: Bool {
        guard lastRefreshFailed && !isBusyLoading && !displayedModel.isEmpty else { return false }
        switch backend {
        case .local:
            return !chat.isReady || chat.errorText != nil
        case .remote:
            return remoteState?.status == .offline || remoteState?.status == .unpaired
        }
    }

    var body: some View {
        GeometryReader { geo in
            let width = min(max(geo.size.width - 28, 260), 360)
            let offset = panelOffset(width: width)
            let scrim = scrimOpacity(width: width)
            ZStack(alignment: .leading) {
                if isPresented || isDragging || scrim > 0 {
                    Color.black.opacity(scrim)
                        .contentShape(Rectangle())
                        .onTapGesture { close() }
                        .transition(.opacity)
                        .animation(reduceMotion ? .easeInOut(duration: 0.12) : nil, value: isPresented)
                }
                drawerPanel(width: width, isOpen: isPresented)
                    .offset(x: offset)
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 12, coordinateSpace: .local)
                            .onChanged { value in
                                guard isPresented, abs(value.translation.height) < abs(value.translation.width) else { return }
                                isDragging = true
                                dragTranslation = min(0, max(-width, value.translation.width))
                            }
                            .onEnded { value in
                                guard isDragging else { return }
                                let shouldClose = value.translation.width < -60 || value.predictedEndTranslation.width < -160
                                settle(open: !shouldClose)
                            }
                    )
                    .allowsHitTesting(isPresented || isDragging)
                    .accessibilityHidden(!isPresented)
                if !isPresented {
                    Color.clear
                        .frame(width: 28)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 10, coordinateSpace: .local)
                                .onChanged { value in
                                    guard abs(value.translation.height) < abs(value.translation.width) else { return }
                                    isDragging = true
                                    dragTranslation = min(width, max(0, value.translation.width))
                                }
                                .onEnded { value in
                                    guard isDragging else { return }
                                    let shouldOpen = value.translation.width > 40 || value.predictedEndTranslation.width > 120
                                    settle(open: shouldOpen)
                                }
                        )
                        .accessibilityHidden(true)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
        }
        .onChange(of: backend.scopeKey, initial: true) { _, _ in
            cachedScope = ""
            cachedEntries = []
            loadedScope = ""
            lastRefreshFailed = false
            toastText = nil
            closeSearch()
            Task { await refresh() }
        }
        .onChange(of: refreshToken) { _, _ in
            Task { await refresh() }
        }
        .onChange(of: chat.isReady) { _, ready in
            if ready, case .local = backend { Task { await refresh() } }
        }
        .onChange(of: isPresented) { _, presented in
            if presented {
                Self.dismissKeyboard()
                Task { await refresh() }
            } else {
                closeSearch()
                toastText = nil
            }
        }
        .alert("重命名会话", isPresented: Binding(get: { actionCoordinator.renameTarget != nil },
                                                set: { if !$0 { actionCoordinator.renameTarget = nil } })) {
            TextField("会话标题", text: $actionCoordinator.renameText)
            Button("取消", role: .cancel) { actionCoordinator.renameTarget = nil }
            Button("保存") { actionCoordinator.confirmRename() }
        }
        .sheet(item: $actionCoordinator.deletePrompt) { prompt in
            SessionDeleteConfirmSheet(title: prompt.row.title,
                                      isCurrent: prompt.row.id == chat.currentSessionID,
                                      onConfirm: { actionCoordinator.confirmPermanentDelete() })
        }
    }

    @MainActor
    private func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        lastRefreshFailed = false
        defer { isLoading = false }
        switch backend {
        case .local:
            let succeeded = await chat.reloadSessionsForDrawer()
            guard !Task.isCancelled else { return }
            if succeeded {
                commitCache(from: authoritativeModel)
            } else if chat.isReady {
                lastRefreshFailed = true
            }
        case .remote:
            guard let profile = remoteProfile, let state = remoteState else {
                commitCache(from: HMDrawerModel(scope: backend.scopeKey))
                return
            }
            await state.load(profile: profile)
            // 若归档/管理页等其它 owner 的 load 正在进行，等待其结束再按权威状态提交，
            // 避免把“调用后立即返回、仍在 connecting”误判为成功或永久不提交首轮缓存。
            if state.isLoading || state.status == .connecting {
                for _ in 0..<120 {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                    if !state.isLoading && state.status != .connecting { break }
                }
            }
            guard !Task.isCancelled else { return }
            if state.status == .online {
                commitCache(from: authoritativeModel)
            } else if state.status != .connecting {
                lastRefreshFailed = true
            }
        }
    }

    @MainActor
    private func commitCache(from model: HMDrawerModel) {
        guard model.scope == backend.scopeKey else { return }
        HMDrawerSnapshotCache.save(scope: model.scope, entries: model.snapshotEntries)
        cachedEntries = model.snapshotEntries
        cachedScope = model.scope
        loadedScope = model.scope
        lastRefreshFailed = false
    }

    private func panelOffset(width: CGFloat) -> CGFloat {
        if isDragging {
            return isPresented ? min(0, dragTranslation) : -width + max(0, dragTranslation)
        }
        return isPresented ? 0 : -width
    }

    private func scrimOpacity(width: CGFloat) -> CGFloat {
        let progress = isPresented
            ? (isDragging ? max(0, 1 + dragTranslation / width) : 1)
            : (isDragging ? max(0, dragTranslation / width) : 0)
        return progress * 0.24
    }

    private func settle(open: Bool) {
        let animation: Animation? = reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.9, blendDuration: 0)
        withAnimation(animation) {
            isDragging = false
            dragTranslation = 0
            isPresented = open
        }
    }

    private func open() {
        HMHaptics.tap()
        settle(open: true)
    }

    private func close() {
        settle(open: false)
    }

    private func closeSearch() {
        searchText = ""
        searchIDs = nil
        searchExpanded = false
    }

    private static func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func submitSearch() {
        HMHaptics.tap()
        if case .local = backend {
            Task { searchIDs = searchText.isEmpty ? nil : Set(await chat.searchSessions(searchText)) }
        }
    }

    @ViewBuilder
    private func drawerPanel(width: CGFloat, isOpen: Bool) -> some View {
        let model = displayedModel
        VStack(spacing: 0) {
            header
            Divider()
            if showDegradedBanner {
                HStack(spacing: 6) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HMColor.warning)
                    Text("显示上次缓存的会话，刷新失败")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            }
            if case .remote = backend, remoteState?.status == .unpaired, !displayedModel.isEmpty {
                remotePairingPrompt
            }
            if let toastText {
                HMDrawerNoticeRow(notice: HMDrawerNotice(text: toastText, isError: true),
                                  onDismiss: { self.toastText = nil })
            }
            if let notice = actionCoordinator.deleteNotice {
                HMDrawerNoticeRow(notice: notice, onDismiss: { actionCoordinator.deleteNotice = nil })
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !model.pinnedRows.isEmpty {
                        sectionHeader("已置顶")
                        ForEach(model.pinnedRows) { row in rowView(row) }
                    }
                    if !model.recentRows.isEmpty {
                        sectionHeader("最近")
                        ForEach(model.recentRows) { row in rowView(row) }
                    }
                    emptyState(model: model)
                    archiveEntry(model: model)
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await refresh() }
            footer
        }
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .background(HMColor.canvas.ignoresSafeArea())
        .accessibilityAddTraits(isOpen ? .isModal : [])
        .accessibilityAction(.escape) { close() }
    }

    @ViewBuilder
    private func emptyState(model: HMDrawerModel) -> some View {
        if model.isEmpty {
            if case .remote = backend, (remoteProfile == nil || remoteState?.status == .unpaired) {
                remotePairingPrompt
            } else if isBusyLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在加载会话…")
                        .font(.system(size: 13))
                        .foregroundStyle(HMColor.textTertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 20)
            } else if lastRefreshFailed {
                Text("加载失败，下拉重试")
                    .font(.system(size: 13))
                    .foregroundStyle(HMColor.warning)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 20)
            } else {
                Text(searchText.isEmpty ? "还没有会话" : "没有匹配的会话")
                    .font(.system(size: 13))
                    .foregroundStyle(HMColor.textTertiary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 20)
            }
        }
    }

    @ViewBuilder
    private var remotePairingPrompt: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(remoteProfile == nil ? "尚未配对远程电脑" : "凭据已失效，请重新配对")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
            Button {
                HMHaptics.tap()
                close()
                onOpenRemoteProfiles()
            } label: {
                Text(remoteProfile == nil ? "打开电脑配对" : "重新配对")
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
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(HMColor.textSecondary)
            .padding(.horizontal, 10)
            .padding(.top, 14)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func rowView(_ row: HMDrawerRow) -> some View {
        HMDrawerRowView(row: row,
                        onSelect: {
                            HMHaptics.select()
                            if row.isCachedOnly {
                                toastText = "正在刷新会话，请稍后重试"
                                Task { await refresh() }
                                return
                            }
                            closeSearch()
                            switch backend {
                            case .local: onSelectLocal(row.id)
                            case .remote(let profileID): onSelectRemote(profileID, row.id)
                            }
                            close()
                        },
                        onAction: { action, target in actionCoordinator.queue(action, row: target) })
    }

    @ViewBuilder
    private func archiveEntry(model: HMDrawerModel) -> some View {
        switch backend {
        case .local:
            Button {
                HMHaptics.tap()
                close()
                onOpenLocalArchive()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "archivebox")
                        .font(.system(size: 14))
                        .foregroundStyle(HMColor.textSecondary)
                        .frame(width: 20)
                    Text("回收站与归档")
                        .font(.body)
                        .foregroundStyle(HMColor.textPrimary)
                    Spacer(minLength: 6)
                    if model.archivedCount > 0 {
                        Text("\(model.archivedCount)")
                            .font(.footnote)
                            .foregroundStyle(HMColor.textTertiary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(HMColor.textTertiary)
                }
                .padding(.horizontal, 12)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
        case .remote(let profileID):
            if remoteProfile != nil {
                Button {
                    HMHaptics.tap()
                    close()
                    onOpenRemoteArchive(profileID)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "archivebox")
                            .font(.system(size: 14))
                            .foregroundStyle(HMColor.textSecondary)
                            .frame(width: 20)
                        Text("已归档")
                            .font(.body)
                            .foregroundStyle(HMColor.textPrimary)
                        Spacer(minLength: 6)
                        if model.archivedCount > 0 {
                            Text("\(model.archivedCount)")
                                .font(.footnote)
                                .foregroundStyle(HMColor.textTertiary)
                        }
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(HMColor.textTertiary)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
            }
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                if !searchExpanded {
                    backendSwitcher
                    Spacer(minLength: 4)
                }
                if searchExpanded {
                    HMSidebarSearchField(placeholder: backend == .local ? "搜索会话" : "搜索远程会话",
                                         text: $searchText,
                                         onSubmit: submitSearch,
                                         onClear: { searchIDs = nil },
                                         dismissKeyboardOnSubmit: true)
                    .frame(height: 44)
                    Button {
                        closeSearch()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(HMColor.textSecondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭搜索")
                } else {
                    Button {
                        HMHaptics.tap()
                        searchExpanded = true
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .modifier(HMGlassCapsuleModifier())
                    .buttonStyle(.plain)
                    .accessibilityLabel("搜索会话")
                }
            }
            .padding(.horizontal, 10)
            if case .remote = backend, let profile = remoteProfile, registry.profiles.count > 1 {
                Menu {
                    ForEach(registry.profiles) { item in
                        Button {
                            activeRemoteProfileID = item.id
                            backend = .remote(profileID: item.id)
                        } label: {
                            Label(item.name, systemImage: item.id == profile.id ? "checkmark" : "desktopcomputer")
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(profile.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(HMColor.textSecondary)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(HMColor.textTertiary)
                    }
                    .frame(minHeight: 44)
                    .padding(.horizontal, 10)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切换远程电脑，当前 \(profile.name)")
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private var backendSwitcher: some View {
        HStack(spacing: 4) {
            backendButton(title: "本机", isSelected: !isRemoteBackend) {
                backend = .local
                closeSearch()
            }
            backendButton(title: "远程", isSelected: isRemoteBackend) {
                guard let id = activeRemoteProfileID ?? registry.profiles.first?.id else {
                    close()
                    onOpenRemoteProfiles()
                    return
                }
                activeRemoteProfileID = id
                backend = .remote(profileID: id)
                closeSearch()
            }
        }
    }

    private func backendButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            HMHaptics.select()
            action()
        } label: {
            Text(title)
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? HMColor.textPrimary : HMColor.textSecondary)
                .padding(.horizontal, 12)
                .frame(height: 44)
                .contentShape(Capsule())
        }
        .modifier(HMGlassCapsuleModifier())
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var isRemoteBackend: Bool {
        if case .remote = backend { return true }
        return false
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if case .local = backend {
                Button {
                    HMHaptics.tap()
                    close()
                    onNewLocalSession()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 14, weight: .medium))
                        Text("新建会话")
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(HMColor.textPrimary)
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .contentShape(Capsule())
                }
                .modifier(HMGlassCapsuleModifier())
                .buttonStyle(.plain)
                .accessibilityLabel("新建会话")
            } else {
                Button {
                    HMHaptics.tap()
                    close()
                    onOpenRemoteProfiles()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 14, weight: .medium))
                        Text("电脑")
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(HMColor.textPrimary)
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .contentShape(Capsule())
                }
                .modifier(HMGlassCapsuleModifier())
                .buttonStyle(.plain)
                .accessibilityLabel("配对与管理远程电脑")
            }
            Spacer(minLength: 8)
            Button {
                HMHaptics.tap()
                close()
                onOpenExtensions()
            } label: {
                Image(systemName: "puzzlepiece.extension")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .modifier(HMGlassCapsuleModifier())
            .buttonStyle(.plain)
            .accessibilityLabel("扩展")

            Button {
                HMHaptics.tap()
                close()
                onOpenSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .modifier(HMGlassCapsuleModifier())
            .buttonStyle(.plain)
            .accessibilityLabel("设置")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.clear.contentShape(Rectangle()))
    }
}

private struct HMDrawerNoticeRow: View {
    let notice: HMDrawerNotice
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(notice.isError ? HMColor.warning : HMColor.success)
            Text(notice.text)
                .font(.system(size: 12))
                .foregroundStyle(HMColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(HMColor.textSecondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}
