import SwiftUI

/// 远程会话只读历史首版：权威薄窗口 + 向前翻页 + 手动刷新，不提供任何写操作入口。
struct RemoteHistoryView: View {
    @StateObject private var store: RemoteHistoryStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var followBottom = true
    @State private var hasNewContentWhileReading = false
    @State private var didInitialScroll = false
    /// 活动过程展开/折叠的用户选择，按 item.id 持有，避免 2.8s 轮询替换 items 时重置。
    @State private var activityChoiceByID: [String: Bool] = [:]

    private static let bottomID = "remote-history-bottom"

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
                        RemoteHistoryTopSentinel(canLoad: store.canLoadOlder) {
                            Task { await store.loadOlder() }
                        }
                        .id(store.items.first?.id ?? "top")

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
                    }
                    .padding(.horizontal, HMMetrics.pagePadding)
                    .padding(.top, 12)
                    .frame(maxWidth: HMMetrics.readableWidth)
                    .frame(maxWidth: .infinity)

                    bottomSentinel
                    readOnlyFooter
                }
                .scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(.bottom)
                .refreshable { await store.refresh() }
                .onAppear {
                    if !didInitialScroll, !store.items.isEmpty {
                        didInitialScroll = true
                        scrollToBottomAfterLayout(proxy: proxy, animated: false, force: true)
                    }
                }
                .onChange(of: store.prependRequestID) { _, _ in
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

    private var bottomSentinel: some View {
        Color.clear
            .frame(height: 1)
            .id(Self.bottomID)
            .onAppear {
                followBottom = true
                hasNewContentWhileReading = false
            }
            .onDisappear { followBottom = false }
    }

    private var metadataRowIDs: Set<String> {
        RemoteHistoryPresentation.metadataRowIDs(in: store.items)
    }

    private func handleContentAppend(proxy: ScrollViewProxy) {
        if !didInitialScroll {
            didInitialScroll = true
            scrollToBottomAfterLayout(proxy: proxy, animated: false, force: true)
            return
        }
        if followBottom {
            scrollToBottomAfterLayout(proxy: proxy, animated: false, force: false)
        } else {
            hasNewContentWhileReading = true
        }
    }

    private func scrollToBottom(proxy: ScrollViewProxy) {
        HMHaptics.tap()
        followBottom = true
        hasNewContentWhileReading = false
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

/// 滚到顶部（或初始薄窗口未铺满屏幕）时触发加载更早一页；错误态下不自动重试。
private struct RemoteHistoryTopSentinel: View {
    let canLoad: Bool
    let onReachTop: () -> Void

    var body: some View {
        Color.clear
            .frame(height: 1)
            .onAppear {
                if canLoad { onReachTop() }
            }
    }
}
