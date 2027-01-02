import SwiftUI

/// build 152 只读子会话页：独立整页（父聊天页保留在下方不销毁），
/// 顶部自有 44pt 返回 + 子会话标题 + 只读标识；正文复用远程历史统一富行渲染；
/// 底部固定不可编辑的「模型随父会话」只读条。全页没有任何发送/停止/续话/打断/附件/模型/审批/写操作。
struct SubagentConversationView: View {
    private enum Anchor: Hashable { case bottom }

    let target: SubagentConversationTarget
    private let onClose: () -> Void
    @StateObject private var model: SubagentConversationModel
    @EnvironmentObject private var settings: AppSettings
    @State private var readingRowID: String?
    @State private var pendingOlderAnchor: String?

    init(target: SubagentConversationTarget,
         makeClient: @escaping @MainActor () throws -> AIHubDirectClient,
         onClose: @escaping () -> Void) {
        self.target = target
        self.onClose = onClose
        _model = StateObject(wrappedValue: SubagentConversationModel(target: target, makeClient: makeClient))
    }

    var body: some View {
        ZStack {
            HMBackdrop()
            VStack(spacing: 0) {
                header
                content
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { readOnlyComposer }
        .tint(HMColor.accent)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { close() }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    private func close() {
        // 立即撤销所有读取；不等待 overlay 的移除动画，也不冒泡 dismiss 父会话。
        model.stop()
        onClose()
    }

    // MARK: - 顶部自有 header（44pt 返回 + 标题 + 只读标识；无写操作菜单）

    private var header: some View {
        ZStack {
            Text(target.title)
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 70)
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: 8) {
                HMGlassChromeButton(systemName: "chevron.left", label: "返回父会话") {
                    HMHaptics.tap()
                    close()
                }
                .fixedSize()
                Spacer(minLength: 0)
                Text("只读")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(HMColor.fillSoft, in: Capsule())
                    .accessibilityLabel("只读子会话")
            }
            .padding(.horizontal, 12)
        }
        .frame(minHeight: 50)
        .padding(.top, 4)
        .padding(.bottom, 4)
        .frame(maxWidth: 900)
        .frame(maxWidth: .infinity)
    }

    // MARK: - 正文状态（加载中 / 失败可重试 / 空态 / 真实历史）

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle, .loading:
            loadingView
        case .failed(let message):
            failureView(message)
        case .loaded:
            loadedView
        }
    }

    private var loadingView: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
            Text("正在读取子会话历史…")
                .font(.system(size: 14))
                .foregroundStyle(HMColor.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("正在读取子会话历史")
    }

    private func failureView(_ message: String) -> some View {
        return ScrollView {
            HMStateCard(icon: "exclamationmark.triangle",
                        title: "无法读取子会话历史",
                        message: message,
                        tint: HMColor.danger,
                        actionTitle: "重试") {
                model.retryInitial()
            }
            .padding(.horizontal, 16)
            .padding(.top, 48)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var loadedView: some View {
        VStack(spacing: 0) {
            // 最新消息默认落在底部；错误/断线重试不能藏在长历史的第一行上方。
            VStack(spacing: 6) { liveStatusStrip }
                .padding(.horizontal, HMChatMetrics.contentGutter)
                .frame(maxWidth: 780)
            timeline
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var timeline: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: HMChatMetrics.flowGap) {
                    olderStrip
                    if model.rows.isEmpty {
                        emptyState
                    } else {
                        LazyVStack(alignment: .leading, spacing: HMChatMetrics.flowGap) {
                            ForEach(model.rows) { row in
                                ConversationRowHost(row: row, activityBackend: .remote)
                                    .environmentObject(settings)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(Anchor.bottom)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, HMChatMetrics.contentGutter)
                .padding(.top, 10)
                .padding(.bottom, 12)
                .frame(maxWidth: 780)
                .frame(maxWidth: .infinity)
            }
            // 只给首屏和不足一屏的静态对齐设置底锚。不能设置 .sizeChanges，否则前插/行展开会跳底。
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .alignment)
            .scrollPosition(id: $readingRowID, anchor: .top)
            .onScrollPhaseChange { _, phase in
                // 请求期间用户已移开时尊重新阅读位置，由稳定行 ID 跟随，不强行拉回原首行。
                if phase == .interacting { pendingOlderAnchor = nil }
            }
            .onChange(of: model.isLoadingOlder) { _, loading in
                guard !loading, let anchor = pendingOlderAnchor else { return }
                pendingOlderAnchor = nil
                guard model.rows.first?.id != anchor,
                      model.rows.contains(where: { $0.id == anchor }) else { return }
                proxy.scrollTo(anchor, anchor: .top)
            }
            .onChange(of: model.initialScrollToken) { _, _ in
                pendingOlderAnchor = nil
                proxy.scrollTo(Anchor.bottom, anchor: .bottom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func loadOlder() {
        let first = model.rows.first?.id
        model.retryOlder()
        pendingOlderAnchor = model.isLoadingOlder ? first : nil
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            HMIconTile(systemName: "bubble.left.and.bubble.right",
                       tint: HMColor.textSecondary, size: 58, iconSize: 24)
            Text("暂无可见消息")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
            Text(model.hasMore ? "更早的历史中可能还有内容，可尝试加载更早的消息。" : "此子会话还没有可显示的消息。")
                .font(.system(size: 13))
                .foregroundStyle(HMColor.textTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 40)
        .accessibilityElement(children: .combine)
    }

    // MARK: - 非侵入式真实状态（实时连接 / 刷新失败），历史始终保持可读

    @ViewBuilder
    private var liveStatusStrip: some View {
        if let refreshError = model.refreshErrorMessage, !refreshError.isEmpty {
            statusNotice(text: "刷新最新内容失败：\(refreshError)",
                         actionTitle: "重试刷新",
                         accessibilityAction: "重试刷新最新内容") {
                model.retryRefresh()
            }
        }
        switch model.liveStatus {
        case .connecting:
            statusProgress(text: "正在连接实时更新…")
        case .reconnecting:
            statusProgress(text: "实时连接中断，正在重连…")
        case .disconnected(let message):
            statusNotice(text: "实时更新已断开：\(message) 历史仍可正常阅读。",
                         actionTitle: "重试实时",
                         accessibilityAction: "重试实时连接") {
                model.retryLive()
            }
        case .idle, .live:
            EmptyView()
        }
    }

    private func statusProgress(text: String) -> some View {
        return HStack(spacing: 8) {
            ProgressView()
                .controlSize(.mini)
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
    }

    private func statusNotice(text: String,
                              actionTitle: String,
                              accessibilityAction: String,
                              action: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HMColor.warning)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                HMHaptics.tap()
                action()
            } label: {
                Text(actionTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HMColor.accent)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityAction)
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(HMColor.warning.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 更早历史（真实 beforeSeq 游标；失败可重试，绝不把无进展当已到最早）

    @ViewBuilder
    private var olderStrip: some View {
        if model.isReloading {
            statusProgress(text: "正在重新读取子会话历史…")
        } else if let olderError = model.olderErrorMessage, !olderError.isEmpty {
            statusNotice(text: "加载更早消息失败：\(olderError)",
                         actionTitle: "重试",
                         accessibilityAction: "重试加载更早的消息") {
                loadOlder()
            }
        } else if model.hasMore {
            if model.isLoadingOlder {
                statusProgress(text: "正在加载更早的消息…")
            } else {
                Button {
                    HMHaptics.tap()
                    loadOlder()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 11, weight: .semibold))
                        Text("加载更早的消息")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(HMColor.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(HMScaleButtonStyle())
                .accessibilityLabel("加载更早的消息")
                .accessibilityHint("向前读取更早的子会话历史")
            }
        } else if !model.rows.isEmpty {
            Text("已到最早的消息")
                .font(.system(size: 12))
                .foregroundStyle(HMColor.textTertiary)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("已到最早的消息")
        }
    }

    // MARK: - 底部只读条（不可编辑、无发送/停止/续话/打断/附件/模型按钮；键盘不会弹起）

    private var readOnlyComposer: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.fill")
                .font(.footnote)
                .accessibilityHidden(true)
            Text("模型随父会话")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(HMColor.textSecondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(minHeight: 48)
        .background(HMColor.field, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(HMColor.hairline.opacity(0.6), lineWidth: 0.8)
        )
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .background { HMComposerBackdrop().ignoresSafeArea(.container, edges: .bottom) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("只读子会话，输入已禁用")
        .accessibilityValue("模型随父会话")
        .accessibilityAddTraits(.isStaticText)
    }
}
