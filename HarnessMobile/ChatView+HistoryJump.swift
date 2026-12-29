import SwiftUI
import UIKit
import PhotosUI
import Combine

extension ChatView {

    // MARK: - 远程显式单页翻更早历史（下拉松手 / 顶部按钮；一次一页）

    private func canExplicitlyLoadOlder(in ids: [String]) -> Bool {
        store.usesExplicitOlderHistoryLoading
            && store.isReady
            && store.hasMoreHistory
            && !store.isLoadingOlderHistory
            && (store.olderHistoryError?.isEmpty ?? true)
            // 只有窗口已经顶到已加载历史头部时才允许显式翻页；否则先让上滑展开已加载的更早消息。
            && timeline.window.isAtHead(in: ids, session: sessionKey)
    }

    @ViewBuilder
    internal func timelineRemoteOlderEvents<Base: View>(_ base: Base,
                                                       proxy: ScrollViewProxy,
                                                       snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        if store.usesExplicitOlderHistoryLoading {
            base
                .modifier(ChatRemotePullOlderModifier(enabled: canExplicitlyLoadOlder(in: snapshot.ids),
                                                      threshold: 56,
                                                      onArmedChange: { armed in
                                                          if remoteOlderPullArmed != armed {
                                                              remoteOlderPullArmed = armed
                                                          }
                                                      },
                                                      onTrigger: { beginRemoteOlderLoad() }))
                .onDisappear {
                    if remoteOlderPullArmed { remoteOlderPullArmed = false }
                }
        } else {
            base
        }
    }

    /// 远程显式翻页：一次一页。加载完成前先记录内容高度与锚点，加载完成后用一次性内容增长
    /// 补偿把阅读位置保持在原锚点，不调用 scrollTo、不反复采样，不与手指/惯性滚动打架。
    internal func beginRemoteOlderLoad() {
        guard store.usesExplicitOlderHistoryLoading,
              store.isReady,
              store.hasMoreHistory,
              !store.isLoadingOlderHistory else { return }
        let anchorID = store.messages.first?.id
        let expectedHeight = timeline.scrollView?.contentSize.height ?? 0
        Task { @MainActor in
            let changed = await store.loadOlderHistory()
            guard !Task.isCancelled, changed, anchorID != nil else { return }
            await Task.yield()
            // 新页插在锚点上方；一次性补偿保持锚点在屏幕上的位置不变。
            timeline.compensateGrowthFrom(expectedHeight) {}
        }
    }

    @MainActor
    private func applyRemoteAnchorScroll(_ anchorID: UUID, proxy: ScrollViewProxy) {
        guard topContentInset > 0 else {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                proxy.scrollTo(anchorID, anchor: .top)
            }
            return
        }
        let inset = topContentInset
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(anchorID, anchor: .top)
        }
        // scrollTo(anchor: .top) 会把目标行贴到 ScrollView 顶部（叠层 header 后面）；
        // 底层 contentOffset 由 SwiftUI 在 transaction 提交阶段写入，因此下一拍再上移 topContentInset，
        // 让目标行顶部落在 header 下方约 12pt，且每次 scrollTo 只扣减一次，避免累计偏移。
        let viewport = timeline
        Task { @MainActor [weak viewport] in
            guard let scroll = viewport?.scrollView else { return }
            scroll.contentOffset.y = max(-scroll.adjustedContentInset.top,
                                         scroll.contentOffset.y - inset)
        }
    }

    // MARK: - 轮次导航目标滚动（稳定消息 UUID → 本地窗口展开/远程窗口聚焦后滚动）

    internal func timelineJumpEvents<Base: View>(_ base: Base,
                                                proxy: ScrollViewProxy,
                                                snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        return base.task(id: jumpMessageID?.wrappedValue) {
            guard let target = jumpMessageID?.wrappedValue else { return }
            await performJumpScroll(to: target, proxy: proxy, snapshot: snapshot)
        }
    }

    /// 只在主线程执行：本机先把窗口展开到目标行；远程直接聚焦到目标附近的有界窗口，
    /// 不把全部已加载历史铺出来。等 SwiftUI 提交目标窗口后无动画一次性滚到目标。
    @MainActor
    private func performJumpScroll(to target: UUID,
                                   proxy: ScrollViewProxy,
                                   snapshot: ChatTimelineRenderSnapshot<Store>) async {
        jumpScrollToken &+= 1
        let token = jumpScrollToken
        isJumpScrolling = true
        defer {
            if token == jumpScrollToken {
                isJumpScrolling = false
                if !Task.isCancelled, let binding = jumpMessageID, binding.wrappedValue == target {
                    binding.wrappedValue = nil
                }
            }
        }

        followBottom = false
        await Task.yield()
        guard !Task.isCancelled, jumpScrollToken == token else { return }

        // 重试循环内每次重新读 store.messages 重建快照：store 批量发布后目标才出现，
        // 用 task 求值时的旧 snapshot 会找不到目标、focus 用旧 ids，导致跳第一轮失败或锚错。
        var latest = snapshot
        var targetIndex = latest.index(of: target)
        if targetIndex == nil {
            // store 的 @Published 提交与 SwiftUI 体更新可能差一个 runloop，短暂等待稳定 UUID 出现。
            for _ in 0..<6 {
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                guard !Task.isCancelled, jumpScrollToken == token else { return }
                latest = ChatTimelineRenderSnapshot(store: store)
                targetIndex = latest.index(of: target)
                if targetIndex != nil { break }
            }
        }
        guard let targetIndex, latest.ids.indices.contains(targetIndex) else { return }

        if store.usesExplicitOlderHistoryLoading {
            // 远程：聚焦目标附近一段（目标在上沿，后续下滚再逐段展开），而不是铺开全部已加载历史。
            timeline.focus(on: targetIndex, in: latest.ids, session: sessionKey)
        } else {
            timeline.hold(targetIndex, in: latest.ids, session: sessionKey)
        }

        // 等 SwiftUI 提交目标窗口的首轮布局，一次性锚定；不再做多轮高度采样或重复 scrollTo。
        await Task.yield()
        do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
        guard !Task.isCancelled, jumpScrollToken == token else { return }
        applyRemoteAnchorScroll(target, proxy: proxy)
    }


}
