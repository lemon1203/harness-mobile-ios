import SwiftUI

/// 远程会话只读历史首版：权威薄窗口 + 手动向前翻页 + 手动刷新/2.8s 增量轮询，不提供任何写操作入口。
struct RemoteHistoryView: View {
    @StateObject private var store: RemoteHistoryStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var followBottom = true
    @State private var hasNewContentWhileReading = false
    @State private var didInitialScroll = false
    @State private var viewportHeight: CGFloat = 0
    @State private var bottomMetrics = RemoteHistoryBottomMetrics.zero
    @State private var lastContentHeight: CGFloat = 0
    /// 活动过程展开/折叠的用户选择，按 item.id 持有，避免 2.8s 轮询替换 items 时重置。
    @State private var activityChoiceByID: [String: Bool] = [:]

    private static let bottomID = "remote-history-bottom"
    private static let scrollCoordinateSpace = "remote-history-scroll"
    private static let bottomThreshold: CGFloat = 24

    private var isNearBottom: Bool {
        guard viewportHeight > 0, bottomMetrics.bottomY > 0 else { return true }
        return bottomMetrics.bottomY <= viewportHeight + Self.bottomThreshold
    }

    init(profile: ConnectionProfile, session: RemoteSessionRow) {
        _store = StateObject(wrappedValue: RemoteHistoryStore(profile: profile, session: session))
    }

    var body: some View {
        ZStack {
            HMBackdrop()
            VStack(spacing: 0) {
                readonlyHeader
                content
            }
        }
        .navigationTitle(store.title)
        .navigationBarTitleDisplayMode(.inline)
        .hmEnableInteractivePop()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    HMHaptics.tap()
                    Task { await store.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(store.isLoading || store.isRefreshing)
                .accessibilityLabel(store.isRefreshing ? "正在刷新远程历史" : "刷新远程历史")
            }
        }
        .task(id: store.sessionID) {
            didInitialScroll = false
            followBottom = true
            hasNewContentWhileReading = false
            viewportHeight = 0
            bottomMetrics = .zero
            lastContentHeight = 0
            await store.load()
        }
        .task(id: scenePhase == .active) {
            if scenePhase == .active {
                store.startPolling()
            } else {
                store.stopPolling()
            }
        }
        .onDisappear {
            store.stopPolling()
            store.cancel()
        }
    }

    private var readonlyHeader: some View {
        HStack(spacing: 7) {
            Image(systemName: "lock.shield")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HMColor.textSecondary)
            Text("只读历史 · 来自电脑端会话")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
            Spacer(minLength: 6)
            if let subtitle = store.subtitle {
                Text(subtitle)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(HMColor.textTertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, HMMetrics.pagePadding)
        .padding(.vertical, 9)
        .background(HMColor.surface)
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoading && store.items.isEmpty {
            loadingState
        } else if store.items.isEmpty, let error = store.errorMessage {
            fullErrorState(error)
        } else if store.isEmpty {
            emptyState
        } else {
            timeline
        }
    }

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
                .tint(HMColor.accent)
            Text("正在读取远程会话历史…")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func fullErrorState(_ message: String) -> some View {
        return VStack(spacing: 0) {
            HMStateCard(
                icon: store.needsRepair ? "person.crop.circle.badge.exclamationmark" : "wifi.exclamationmark",
                title: store.needsRepair ? "需要重新配对" : "无法读取远程历史",
                message: message,
                tint: HMColor.warning,
                actionTitle: "重试",
                action: { Task { await store.load() } }
            )
            if store.needsRepair {
                Text("请返回远程列表重新扫码配对后再打开会话。")
                    .font(.system(size: 12))
                    .foregroundStyle(HMColor.textTertiary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 10)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, HMMetrics.pagePadding)
        .padding(.top, 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var emptyState: some View {
        VStack(spacing: 0) {
            HMStateCard(
                icon: "bubble.left.and.bubble.right",
                title: "会话暂无历史消息",
                message: "电脑端尚未产生可读取的历史记录；可下拉或点右上角刷新。",
                tint: HMColor.textSecondary
            )
            Spacer(minLength: 0)
        }
        .padding(.horizontal, HMMetrics.pagePadding)
        .padding(.top, 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var timeline: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    VStack(alignment: .leading, spacing: ChatTimelineWindow.rowSpacing) {
                        if let error = store.errorMessage {
                            inlineError(error)
                        }
                        olderLoader

                        ForEach(store.items) { item in
                            RemoteHistoryItemRow(item: item,
                                                 showMetadata: metadataRowIDs.contains(item.id),
                                                 choice: $activityChoiceByID[item.id])
                                .id(item.id)
                        }

                        bottomSentinel
                        readOnlyFooter
                    }
                    .padding(.horizontal, HMMetrics.pagePadding)
                    .padding(.top, 12)
                    .frame(maxWidth: HMMetrics.readableWidth)
                    .frame(maxWidth: .infinity)
                    .background(
                        GeometryReader { contentGeometry in
                            Color.clear.preference(
                                key: RemoteHistoryBottomMetricsKey.self,
                                value: RemoteHistoryBottomMetrics(
                                    contentHeight: contentGeometry.size.height,
                                    bottomY: contentGeometry.frame(in: .named(Self.scrollCoordinateSpace)).maxY
                                )
                            )
                        }
                    )
                }
                .coordinateSpace(name: Self.scrollCoordinateSpace)
                .onPreferenceChange(RemoteHistoryBottomMetricsKey.self) { metrics in
                    applyBottomMetrics(metrics)
                }
                .overlay(
                    GeometryReader { viewportGeometry in
                        Color.clear
                            .preference(key: RemoteHistoryViewportHeightKey.self,
                                        value: viewportGeometry.size.height)
                    }
                    .allowsHitTesting(false)
                )
                .onPreferenceChange(RemoteHistoryViewportHeightKey.self) { height in
                    applyViewportGeometry(height: height)
                }
                .scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(.bottom)
                .refreshable { await store.refresh() }
                .onAppear {
                    if !didInitialScroll, !store.items.isEmpty {
                        didInitialScroll = true
                        viewportHeight = 0
                        bottomMetrics = .zero
                        lastContentHeight = 0
                        scrollToBottomAfterLayout(proxy: proxy, animated: false, force: true)
                    }
                }
                .onChange(of: store.prependRequestID) { _, _ in
                    followBottom = false
                    hasNewContentWhileReading = false
                    guard let anchor = store.prependAnchorID else { return }
                    withTransaction(Transaction(animation: nil)) {
                        proxy.scrollTo(anchor, anchor: .top)
                    }
                }
                .onChange(of: store.appendRequestID) { _, _ in
                    handleContentAppend(proxy: proxy)
                }

                if !followBottom && hasNewContentWhileReading {
                    Button {
                        scrollToBottom(proxy: proxy)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.down")
                            Text("有新内容")
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(HMColor.onInk)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(HMColor.ink, in: Capsule())
                    }
                    .buttonStyle(HMScaleButtonStyle())
                    .padding(.trailing, HMMetrics.pagePadding)
                    .padding(.bottom, 22)
                    .accessibilityLabel("有新内容，回到最新消息")
                }
            }
        }
    }

    /// 仅提供 scrollTo 锚点，不在 onAppear/onDisappear 改 followBottom；几何由 PreferenceKey 报告。
    private var bottomSentinel: some View {
        Color.clear
            .frame(height: 1)
            .id(Self.bottomID)
    }

    private var metadataRowIDs: Set<String> {
        RemoteHistoryPresentation.metadataRowIDs(in: store.items)
    }

    private func applyBottomMetrics(_ metrics: RemoteHistoryBottomMetrics) {
        guard didInitialScroll else { return }
        let previousContentHeight = lastContentHeight
        let previousDistance = viewportHeight > 0 ? max(0, bottomMetrics.bottomY - viewportHeight) : 0
        bottomMetrics = metrics
        lastContentHeight = metrics.contentHeight

        // 参考 ChatBottomFollow：追加前在底部且内容高度增长时保持跟随，避免几何回调抢在延迟 scrollTo 前翻转。
        if metrics.contentHeight > previousContentHeight, previousDistance <= Self.bottomThreshold {
            followBottom = true
            if hasNewContentWhileReading { hasNewContentWhileReading = false }
            return
        }
        let near = isNearBottom
        if near != followBottom { followBottom = near }
        if near && hasNewContentWhileReading { hasNewContentWhileReading = false }
    }

    private func applyViewportGeometry(height: CGFloat) {
        guard didInitialScroll, height > 0 else { return }
        if viewportHeight != height { viewportHeight = height }
        let near = isNearBottom
        if near != followBottom { followBottom = near }
        if near && hasNewContentWhileReading { hasNewContentWhileReading = false }
    }

    private func handleContentAppend(proxy: ScrollViewProxy) {
        if !didInitialScroll {
            didInitialScroll = true
            viewportHeight = 0
            bottomMetrics = .zero
            lastContentHeight = 0
            scrollToBottomAfterLayout(proxy: proxy, animated: false, force: true)
            return
        }
        if followBottom {
            scrollToBottomAfterLayout(proxy: proxy, animated: false, force: true)
        } else {
            hasNewContentWhileReading = true
        }
    }

    private func scrollToBottom(proxy: ScrollViewProxy) {
        HMHaptics.tap()
        followBottom = true
        hasNewContentWhileReading = false
        bottomMetrics = .zero
        lastContentHeight = 0
        scrollToBottomAfterLayout(proxy: proxy, animated: true, force: true)
    }

    /// 等 SwiftUI 完成一轮布局后再贴底，避免流式增量刚插入、内容高度未更新时抢滚导致空白/错位。
    private func scrollToBottomAfterLayout(proxy: ScrollViewProxy, animated: Bool, force: Bool) {
        Task { @MainActor in
            await Task.yield()
            try? await Task.sleep(nanoseconds: 16_000_000)
            guard !Task.isCancelled, force || followBottom else { return }
            withTransaction(Transaction(animation: animated ? .easeOut(duration: 0.2) : nil)) {
                proxy.scrollTo(Self.bottomID, anchor: .bottom)
            }
        }
    }

    private func inlineError(_ message: String) -> some View {
        return VStack(spacing: 6) {
            HMNotice(text: message, tone: .error, icon: "exclamationmark.triangle.fill")
            HStack(spacing: 18) {
                Button {
                    HMHaptics.tap()
                    Task { await store.refresh() }
                } label: {
                    Text("重试刷新")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(HMColor.accent)
                }
                .buttonStyle(.plain)
                Button {
                    HMHaptics.tap()
                    Task { await store.load() }
                } label: {
                    Text("重新加载")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(HMColor.accent)
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    @ViewBuilder
    private var olderLoader: some View {
        VStack(spacing: 6) {
            if let error = store.olderErrorMessage {
                HMNotice(text: error, tone: .error, icon: "exclamationmark.triangle.fill")
                Button {
                    HMHaptics.tap()
                    Task { await store.loadOlder() }
                } label: {
                    Text("重试加载更早消息")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(HMColor.accent)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .center)
            } else if store.isLoadingOlder {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(HMColor.textSecondary)
                    Text("正在加载更早消息…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(HMColor.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 6)
            } else if store.hasMore {
                Button {
                    HMHaptics.tap()
                    Task { await store.loadOlder() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up")
                        Text("加载更早消息")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(HMColor.surface, in: Capsule())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .padding(.vertical, 2)
    }

    private var readOnlyFooter: some View {
        Text("已加载 \(store.items.count) 条历史 · 只读模式，不支持发送、审批或编辑。")
            .font(.system(size: 11.5))
            .foregroundStyle(HMColor.textTertiary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 10)
    }
}

/// 单个 PreferenceKey 同时上报内容高度与底边滚动位置，不包裹 ScrollView 内容、不触发加载副作用。
struct RemoteHistoryBottomMetrics: Equatable {
    var contentHeight: CGFloat = 0
    var bottomY: CGFloat = 0
    static let zero = RemoteHistoryBottomMetrics()
}

struct RemoteHistoryBottomMetricsKey: PreferenceKey {
    static var defaultValue: RemoteHistoryBottomMetrics = .zero
    static func reduce(value: inout RemoteHistoryBottomMetrics, nextValue: () -> RemoteHistoryBottomMetrics) {
        let next = nextValue()
        value = RemoteHistoryBottomMetrics(contentHeight: max(value.contentHeight, next.contentHeight),
                                           bottomY: max(value.bottomY, next.bottomY))
    }
}

struct RemoteHistoryViewportHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
