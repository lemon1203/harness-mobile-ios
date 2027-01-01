import SwiftUI
import UIKit
import Combine

extension ChatView {

    func timelineEarlyEvents<Base: View>(_ base: Base,
                                                  proxy: ScrollViewProxy,
                                                  snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        return timelineSessionEvents(timelineLifecycleEvents(base), proxy: proxy, snapshot: snapshot)
    }

    private func timelineLifecycleEvents<Base: View>(_ base: Base) -> some View {
        return base
            .onAppear {
                screenshotCoordinator.refresh()
                let key = draftKey
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
                    guard store.consumeDraftFocus(for: key) else { return }
                    if !store.draftText(for: key).isEmpty || !store.draftImages(for: key).isEmpty {
                        composerFocused = true
                    }
                }
                Task {
                    await store.refreshAgentPresets()
                    await store.refreshSlashCommands()
                }
            }
            .onDisappear {
                isTimelineScrolling = false
                if composerFocused || !draft.isEmpty || !pendingImages.isEmpty || !pendingFiles.isEmpty {
                    store.noteDraftFocus(for: draftKey)
                }
            }
    }

    private func timelineSessionEvents<Base: View>(_ base: Base,
                                                   proxy: ScrollViewProxy,
                                                   snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        return base
            .onChange(of: store.currentSessionID) { _, _ in
                clearRunningStatusHold()
                isTimelineScrolling = false
                timeline.resetOlderGate()
                // 切会话后旧会话若在上滑读历史，不重置 followBottom 会让回底钮常显、生成中不跟随。
                followBottom = true
                Task { await store.refreshSlashCommands() }
            }
            .onChange(of: store.selectedPreset) { _ in
                Task { await store.refreshSlashCommands() }
            }
            .onChange(of: draft) { newValue in
                if newValue.isEmpty { busyModeOverride = nil }
                if newValue == "/", store.slashCommands.isEmpty {
                    Task { await store.refreshSlashCommands() }
                }
            }
            .background {
                ChatTimelineFollow(messages: snapshot.messages, isSending: store.isSending) {
                    guard !isJumpScrolling else { return }
                    followBottom = true
                    scrollToBottom(proxy, animated: false)
                } turnStarted: {
                    guard !isJumpScrolling else { return }
                    if followBottom { scrollToBottom(proxy, animated: false) }
                }
            }
    }

    func timelineLateEvents<Base: View>(_ base: Base,
                                                 proxy: ScrollViewProxy,
                                                 snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        return timelineStatsAndSceneEvents(
            timelineKeyboardEvents(timelineScrollRequestEvents(base, proxy: proxy)),
            proxy: proxy)
    }

    private func timelineScrollRequestEvents<Base: View>(_ base: Base, proxy: ScrollViewProxy) -> some View {
        return base.onChange(of: scrollRequest) { _, _ in
            if followBottom { scrollToBottom(proxy, animated: false) }
        }
                // 底部浮动列自身高度变化（统计条/待发条等）时：跟随中按实测列高贴底，上滑读历史不介入。
        .onChange(of: bottomColumnGap) { oldGap, newGap in
            guard canRescrollForBottomColumnChange, abs(newGap - oldGap) > 0.5 else { return }
            bottomColumnRescrollToken &+= 1
            let token = bottomColumnRescrollToken
            Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(48)) } catch { return }
                guard !Task.isCancelled, token == bottomColumnRescrollToken,
                      canRescrollForBottomColumnChange else { return }
                // force：列高变化可小于 25pt 阈值（多行输入逐行长高），也必须贴到真正底部；
                // 只会由「列高实测变化 + 跟随中 + 防抖去重」触发一次，滚动本身不改变列高，不会成环。
                scrollToBottom(proxy, animated: false, force: true)
            }
        }
    }

    /// 列高补滚介入条件：跟随中、非跳转、键盘不在显隐（键盘引起的统计条增减已由既有几何跟随处理）。
    private var canRescrollForBottomColumnChange: Bool {
        followBottom && !isJumpScrolling && !isKeyboardVisible
            && Date().timeIntervalSince(keyboardLastChangedAt) > 0.6
    }

    private func timelineKeyboardEvents<Base: View>(_ base: Base) -> some View {
        return base
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
                applyKeyboardVisibility(true, note: note)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { note in
                applyKeyboardVisibility(true, note: note)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { note in
                applyKeyboardVisibility(false, note: note)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { note in
                applyKeyboardVisibility(false, note: note)
            }
    }

    /// 同一 transaction 里用系统键盘 duration/curve 更新 isKeyboardVisible（统计条与 composer 共用过渡）。
    private func applyKeyboardVisibility(_ visible: Bool, note: Notification) {
        let animation = reduceMotion ? nil : HMKeyboardAnimation.animation(from: note)
        withTransaction(Transaction(animation: animation)) {
            if isKeyboardVisible != visible {
                keyboardLastChangedAt = Date()
            }
            isKeyboardVisible = visible
        }
    }

    private func timelineStatsAndSceneEvents<Base: View>(_ base: Base, proxy: ScrollViewProxy) -> some View {
        return base
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    isKeyboardVisible = false
                    isTimelineScrolling = false
                }
                handleChatScenePhase(phase, proxy)
            }
    }

    @MainActor
    func loadOlderPage() async {
        // 生成长回复期间也允许翻更早历史（rebuild 在 store 内保留进行中的 live 流式态）。
        guard !Task.isCancelled, !isJumpScrolling, store.pendingBusySends.isEmpty,
              store.hasMoreHistory, !store.isLoadingOlderHistory else { return }
        _ = await store.loadOlderHistory()
    }

    // MARK: - 消息操作（仅复制单条回复；会话级分叉在侧栏 contextMenu）

    func copyMessageText(_ message: ChatMessage) {
        UIPasteboard.general.string = message.text
        HMHaptics.success()
        copyResetToken &+= 1
        let token = copyResetToken
        copiedMessageID = message.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            guard copyResetToken == token else { return }
            copiedMessageID = nil
        }
    }

    /// 从被点击的已发送图片打开会话级画廊：按 store.messages 时间顺序与消息内顺序计算初始索引，
    /// 覆盖全部消息（含尾窗外历史加载的图片），不依赖 visibleMessages 尾窗。
    func openSessionImage(_ attachment: ChatImageAttachment) {
        let all = store.messages.flatMap { $0.images }
        guard let index = all.firstIndex(where: { $0.id == attachment.id }) else { return }
        imagePreview.presentGallery(initialIndex: index)
    }

    /// 用户主动上翻后浮在 composer 上方右侧的 44pt 圆形回到底部按钮；
    /// 生成中对整个圆按钮施加呼吸 glow/scale（reduceMotion 时静止），不再用旁边小圆点。
    func backToBottomButton(_ proxy: ScrollViewProxy) -> some View {
        return Button {
            resumeFollow(proxy)
        } label: {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(Circle().strokeBorder(HMColor.hairline, lineWidth: 0.6))
                .shadow(color: HMColor.shadow, radius: 6, x: 0, y: 2)
                .frame(width: 44, height: 44)
                .overlay {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                }
                .modifier(HMBackToBottomBreathing(active: store.isSending && !reduceMotion))
                .contentShape(Circle())
        }
        .buttonStyle(HMScaleButtonStyle())
        .accessibilityLabel(store.isSending ? "正在生成，回到底部并跟随最新输出" : "回到底部")
    }

    /// 正在生成时整圆呼吸：外圈 accent glow + 轻微 scale 脉冲；reduceMotion 时修饰为空、保持静止。
    private struct HMBackToBottomBreathing: ViewModifier {
        let active: Bool
        @State private var pulsing = false

        func body(content: Content) -> some View {
            return content
                .scaleEffect(active && pulsing ? 1.06 : 1)
                .shadow(color: HMColor.accent.opacity(active && pulsing ? 0.48 : 0.12),
                        radius: active && pulsing ? 14 : 4, x: 0, y: 0)
                .onAppear {
                    guard active else { return }
                    withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                        pulsing = true
                    }
                }
                .onChange(of: active) { _, now in
                    if now {
                        withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                            pulsing = true
                        }
                    } else {
                        pulsing = false
                    }
                }
        }
    }

    /// 点击回到底部：恢复跟随并滚到稳定底部哨兵；不需要多次延迟补滚。
    private func resumeFollow(_ proxy: ScrollViewProxy) {
        HMHaptics.tap()
        followBottom = true
        scrollToBottom(proxy, animated: true)
    }

    /// App 回前台时视口高度/error banner/安全区可能几帧内变化：跟随中重新贴底，已上翻阅读历史则不抢位置
    /// （仅由 `HMChatScrollBoundsBridge` 对越界 offset 做 clamp）。
    private func handleChatScenePhase(_ phase: ScenePhase, _ proxy: ScrollViewProxy) {
        switch phase {
        case .active:
            screenshotCoordinator.refresh()
            guard followBottom else { return }
            scrollToBottom(proxy, animated: false)
        default:
            break
        }
    }

    /// 窗口聚焦在历史中段（不贴尾）时，贴底前先切回尾部尾窗，否则底部哨兵只是窗口下沿、滚不到最新消息。
    private func ensureTailWindow() -> Bool {
        guard timeline.window.session == sessionKey, !timeline.window.followsTail else { return false }
        guard !store.messages.isEmpty else { return false }
        let ids = store.messages.map(\.id.uuidString)
        timeline.resetTail(in: ids, session: sessionKey)
        return true
    }

    /// 滚到底部哨兵：resetTail 后等首轮布局提交再有限重试；force 跳过 atEnd 早退；reveal 走 revealBottom。
    func scrollToBottom(_ proxy: ScrollViewProxy,
                                animated: Bool = true,
                                force: Bool = false,
                                reveal: Bool = false) {
        let reset = ensureTailWindow()
        Task { @MainActor in
            await Task.yield()
            // yield 期间用户拖动/跳转或窗口翻成非尾窗 → 放弃这次贴底滚动。
            guard followBottom, !isJumpScrolling, timeline.window.followsTail else { return }
            let scroll = timeline.scrollView
            // resetTail 后新尾窗未提交时旧聚焦窗口的 atEnd 不代表到底：观察到布局变化或至少提交一次 scrollTo 才允许早退。
            var observedTailLayout = !reset
            if reset {
                for _ in 0..<4 {
                    if let scroll {
                        let before = scroll.contentSize.height
                        let previousOffset = scroll.contentOffset.y
                        scroll.layoutIfNeeded()
                        if scroll.contentSize.height != before || scroll.contentOffset.y != previousOffset {
                            observedTailLayout = true
                            break
                        }
                    }
                    do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                    scroll?.layoutIfNeeded()
                }
            }
            if reveal {
                await revealBottom(proxy)
                return
            }
            let attempts = reset ? 3 : 1
            for attempt in 0..<attempts {
                if !force, observedTailLayout, timeline.atEnd { break }
                if animated, !reduceMotion {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(chatBottomAnchorID, anchor: .bottom)
                    }
                } else {
                    proxy.scrollTo(chatBottomAnchorID, anchor: .bottom)
                }
                observedTailLayout = true
                guard attempt + 1 < attempts else { break }
                do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
                scroll?.layoutIfNeeded()
                if !force, observedTailLayout, timeline.atEnd { break }
                await Task.yield()
            }
        }
    }

    /// 首屏/切会话 reveal：.initialOffset(.bottom) 只在 ScrollView 初次建立时生效（空态建在 top）→ 有限轮贴底。
    @MainActor
    private func revealBottom(_ proxy: ScrollViewProxy) async {
        for attempt in 0..<6 {
            if Task.isCancelled { return }
            guard followBottom, !isJumpScrolling, timeline.window.followsTail else { return }
            let scroll = timeline.scrollView
            if let scroll, scroll.isDragging || scroll.isDecelerating { return }
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                proxy.scrollTo(chatBottomAnchorID, anchor: .bottom)
            }
            scroll?.layoutIfNeeded()
            if let scroll, bottomDistance(scroll) <= 1.5 { return }
            guard attempt + 1 < 6 else { return }
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
            await Task.yield()
        }
    }

    /// 滚动区底部余量（contentSize + bottomInset − 视口下沿）；与 ChatBottomFollow.distance 同口径。
    private func bottomDistance(_ scroll: UIScrollView) -> CGFloat {
        let inset = scroll.adjustedContentInset
        return scroll.contentSize.height + inset.bottom - (scroll.contentOffset.y + scroll.bounds.height)
    }

}
