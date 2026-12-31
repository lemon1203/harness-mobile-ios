import SwiftUI
import UIKit

/// 统一根内容区：「工作区」纯文字行 + 本机/远程列表 + 固定底部两枚融合玻璃胶囊。
/// 搜索 query/searchIDs/展开/聚焦状态提升到 ContentView 的 HMRootSearchState（标题行与底部协同），
/// 避免敲字重建聊天根页。
struct HMRootContentView: View {
    @ObservedObject var chat: ConversationStore
    @ObservedObject var registry: ConnectionRegistry
    let source: HMRootSource
    @ObservedObject var search: HMRootSearchState
    @ObservedObject var metadata: SessionLocalMetadataStore
    /// 当前活动的远程会话 id（由 ContentView 按 profile 匹配后传入），用于远程列表当前行高亮。
    var activeRemoteSessionID: String? = nil
    let onSelectLocalSession: (String) -> Void

    let onOpenAddWorkspace: () -> Void
    let onOpenRemoteNewSession: (String) -> Void
    let onOpenProviders: () -> Void
    let onOpenPairing: () -> Void
    let onOpenExtensions: () -> Void
    let onOpenSettings: () -> Void
    let onOpenRowRemote: (ConnectionProfile, RemoteSessionRow) -> Void
    let onOpenRepair: (UUID) -> Void
    let onRetryRemote: () -> Void

    @State private var archivedFilter: HMRootArchivedFilter = .load()
    @State private var showArchivedFilterDialog = false
    @Namespace private var footerLeftGlass
    @Namespace private var footerRightGlass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 底部两枚胶囊固定占位（48 + 上下 8+8），改为 overlay 后列表高度不随搜索聚焦/键盘变化跳动。
    private static let bottomBarReservedHeight: CGFloat = 64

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
        search.expanded && search.focused
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                Text("工作区")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, HMMetrics.pagePadding)
                    .padding(.vertical, 6)
                    .accessibilityAddTraits(.isHeader)
                if showsModelSetupCard {
                    modelSetupCard
                        .padding(.horizontal, HMMetrics.pagePadding)
                        .padding(.bottom, 8)
                }
                contentBody
            }
            // 固定预留高度：搜索聚焦/取消只淡出胶囊，不让出/顶动列表或底部栏。
            .padding(.bottom, Self.bottomBarReservedHeight)
            .refreshable {
                await refreshCurrentSource()
            }

            bottomBar
                .opacity(bottomBarHidden ? 0 : 1)
                .allowsHitTesting(!bottomBarHidden)
                .accessibilityHidden(bottomBarHidden)
                .animation(searchAnimation, value: bottomBarHidden)
        }
        .confirmationDialog("筛选会话", isPresented: $showArchivedFilterDialog, titleVisibility: .visible) {
            ForEach(HMRootArchivedFilter.allCases) { filter in
                Button(filter == archivedFilter ? "✓ \(filter.title)" : filter.title) {
                    HMHaptics.select()
                    archivedFilter = filter
                }
                .accessibilityLabel(filter == archivedFilter ? "\(filter.title)，已选中" : filter.title)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("选择是否在会话列表中显示已归档会话。")
        }
        .onChange(of: source) { _, _ in
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            withAnimation(searchAnimation) { search.reset() }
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

    // MARK: - 列表内容

    @ViewBuilder
    private var contentBody: some View {
        switch source {
        case .local:
            LocalSidebarPage(chat: chat,
                             onOpenChat: onSelectLocalSession,
                             query: $search.query,
                             searchIDs: $search.searchIDs,
                             metadata: metadata,
                             metadataScope: SessionLocalScope.local,
                             archivedFilter: archivedFilter)
        case .remote:
            if let profile = remoteProfile, let state = remoteState {
                HMRootRemoteWorkspaceList(state: state,
                                          profile: profile,
                                          metadata: metadata,
                                          metadataScope: SessionLocalScope.remote(profileID: profile.id),
                                          query: search.query,
                                          archivedFilter: archivedFilter,
                                          activeRemoteSessionID: activeRemoteSessionID,
                                          onOpenRow: { row in onOpenRowRemote(profile, row) },
                                          onOpenRemoteNewSession: { workspaceID in onOpenRemoteNewSession(workspaceID) },
                                          onOpenRepair: { onOpenRepair(profile.id) },
                                          onRetry: onRetryRemote,
                                          onRefresh: onRetryRemote)
            } else {
                VStack(spacing: 8) {
                    Text("尚未配对远程电脑")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                    Text("点击底部「+」连接电脑添加。")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - 无模型配置引导（引擎已启动；仅本机来源顶部可见）

    private var showsModelSetupCard: Bool {
        source == .local && chat.isReady && (chat.models.isEmpty || chat.selectedModel == nil)
    }

    private var modelSetupCard: some View {
        HStack(alignment: .top, spacing: 12) {
            HMSettingsIconTile(symbol: "sparkles",
                               color: HMIconPalette.blue,
                               size: 30,
                               iconSize: 15,
                               cornerRadius: 8)
            VStack(alignment: .leading, spacing: 5) {
                Text("还没有可用模型")
                    .font(.system(size: 16.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                Text("引擎已启动；请添加 DeepSeek 官方 API Key 或自定义模型供应商后开始发送消息。")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    HMHaptics.tap()
                    onOpenProviders()
                } label: {
                    HStack(spacing: 4) {
                        Text("去配置模型")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(HMColor.textPrimary.opacity(0.11), in: Capsule())
                    .contentShape(Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("去配置模型")
                .accessibilityHint("打开模型与供应商，添加 DeepSeek 官方 API Key 或自定义模型供应商")
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: HMMetrics.radiusL, style: .continuous))
    }

    // MARK: - 底部：两枚原生融合玻璃胶囊（每格 48×48、图标 22pt，与顶部搜索圆同量级；左 96：新建工作区+筛选；右 144：连接+扩展+设置）

    private var bottomBar: some View {
        HStack(spacing: 0) {
            GlassEffectContainer(spacing: 0) {
                HStack(spacing: 0) {
                    footerButton(icon: "folder.badge.plus",
                                 label: "新建工作区",
                                 unionID: "rootBottomLeft",
                                 namespace: footerLeftGlass) {
                        HMHaptics.tap()
                        onOpenAddWorkspace()
                    }
                    footerButton(icon: "slider.horizontal.3",
                                 label: "视图选项，筛选会话，当前\(archivedFilter.title)",
                                 unionID: "rootBottomLeft",
                                 namespace: footerLeftGlass) {
                        HMHaptics.tap()
                        showArchivedFilterDialog = true
                    }
                }
            }
            Spacer(minLength: 8)
            GlassEffectContainer(spacing: 0) {
                HStack(spacing: 0) {
                    footerButton(icon: "desktopcomputer",
                                 label: "配对电脑",
                                 unionID: "rootBottomRight",
                                 namespace: footerRightGlass) {
                        HMHaptics.tap()
                        onOpenPairing()
                    }
                    footerButton(icon: "puzzlepiece.extension",
                                 label: "扩展",
                                 unionID: "rootBottomRight",
                                 namespace: footerRightGlass) {
                        HMHaptics.tap()
                        onOpenExtensions()
                    }
                    footerButton(icon: "gearshape",
                                 label: "设置",
                                 unionID: "rootBottomRight",
                                 namespace: footerRightGlass) {
                        HMHaptics.tap()
                        onOpenSettings()
                    }
                }
            }
        }
        .padding(.horizontal, HMMetrics.pagePadding)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(Color.clear.contentShape(Rectangle()))
    }

    private func footerButton(icon: String,
                              label: String,
                              unionID: String,
                              namespace: Namespace.ID,
                              action: @escaping () -> Void) -> some View {
        return Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(HMColor.textPrimary)
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .glassEffectUnion(id: unionID, namespace: namespace)
        .accessibilityLabel(label)
    }
}
