import SwiftUI
import UIKit
import PhotosUI
import Combine

extension ChatView {

    // MARK: - 远程显式单页翻更早历史（下拉松手 / 顶部按钮；一次一页）

    private func canExplicitlyLoadOlder(in ids: [String]) -> Bool {
        store.usesExplicitOlderHistoryLoading
            && !isJumpScrolling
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

    /// 远程翻页：一次一页，成功后自动展开新页紧邻锚行的一段（build 135 无缝续页）。
    /// `loadOlderHistory()` 只把更早一页 prepend 进 store，当前窗口仍绘制原来的行（window.first 不变）。
    /// 这里以加载前的窗口首行（锚行）为锚捕获屏幕坐标；加载完成、布局提交后：
    /// 1) 自动把窗口上沿展开 16 行到新页紧邻锚行的位置（`expandOlderWindow`：anchoredAbove 硬保 + 隔帧裁尾，
    ///    窗口仍有界 48 行），继续上滑即可看到新页，不必再拉一次/点一次；
    /// 2) 再 `restoreAnchor` 把锚行拉回加载前的屏幕坐标（补偿 start==0 顶部条 ↔ start>0 触发器的高度差与多 pass 残差）。
    /// 锚行几何尚未回报（`anchorY == nil`）时退回一次性 contentSize 增长补偿（`compensateGrowthFrom`）。
    /// `automatic == true`（顶部触发器自动续页）**不清闸门**：一次持续上滑可连续取页/展开；手动入口
    /// （下拉松手 / 顶部小按钮 / 错误重试）清闸门，避免同一次等待里紧接着再自动多翻一页。
    internal func beginRemoteOlderLoad(automatic: Bool = false) {
        guard store.usesExplicitOlderHistoryLoading,
              !isJumpScrolling,
              store.isReady,
              store.hasMoreHistory,
              !store.isLoadingOlderHistory,
              // 只有窗口已顶到已加载头部才允许显式翻页；中途展开窗口时不能有第二页插队。
              timeline.window.isAtHead(in: store.messages.map(\.id.uuidString), session: sessionKey) else { return }
        let session = sessionKey
        let jump = jumpScrollToken
        let anchorID = timeline.window.first
        let anchorY = anchorID.flatMap { timeline.anchorScreenY(ofRow: $0) }
        let expectedHeight = timeline.scrollView?.contentSize.height ?? 0
        // 手动入口清闸门：同一次手势/等待不会紧接着再自动多翻一页。自动续页自身刚经 gate 消费（处于冷却），
        // 这里不能 reset，否则会解除武装、把一次持续上滑截断成每页都要重新起手势。
        if !automatic { timeline.resetOlderGate() }
        Task { @MainActor in
            guard sessionKey == session, jump == jumpScrollToken, !isJumpScrolling,
                  !store.isLoadingOlderHistory else { return }
            // `loadOlderHistory()` 的 true 只表示分页有进展（抓到页/游标前进/历史变化），不保证新增可见行；
            // 记录加载前 id 序列，加载后据此区分“真实更早可见行插入”与仅工具更新/游标推进/纯更新。
            let previousIDs = store.messages.map(\.id.uuidString)
            let changed = await store.loadOlderHistory()
            guard !Task.isCancelled, changed else { return }
            // 加载期间切了会话 / 窗口已换：不再对旧锚/新会话做任何展开或补偿。
            guard sessionKey == session, timeline.window.session == session,
                  jump == jumpScrollToken, !isJumpScrolling, timeline.window.first == anchorID else { return }
            let freshIDs = store.messages.map(\.id.uuidString)
            // 只有锚点前确实新增了更早可见行（或窗口锚缺失时旧序列确为新序列尾部、前面纯新增）才继续；
            // 没有新可见行时直接返回：不展开、不恢复锚点、不补偿增长。
            let insertedEarlier: Bool = {
                if let anchorID,
                   let previousAnchorIndex = previousIDs.firstIndex(of: anchorID),
                   let freshAnchorIndex = freshIDs.firstIndex(of: anchorID) {
                    return freshAnchorIndex > previousAnchorIndex
                }
                return freshIDs.count > previousIDs.count
                    && Array(freshIDs.suffix(previousIDs.count)) == previousIDs
            }()
            guard insertedEarlier else { return }
            // 新页已 prepend（store.messages 已含更早页）：立即自动展开紧邻锚行的 16 行
            // （锚定硬保 + 隔帧裁尾，窗口仍有界）。不等额外一拍：窗口仍停在已加载头部时，
            // 自动续页触发器可能被重启并在 40ms 后抢跑第二页；先展开让 start > 0、触发器卸载。
            if let anchorID, timeline.window.first == anchorID,
               let anchorIndex = freshIDs.firstIndex(of: anchorID), anchorIndex > 0 {
                expandOlderWindow(to: ChatTimelineWindow.back(from: anchorIndex), in: freshIDs, anchorID: anchorID)
            }
            await Task.yield()
            guard sessionKey == session, timeline.window.session == session,
                  jump == jumpScrollToken, !isJumpScrolling else { return }
            if let anchorID, let anchorY {
                // 以加载前窗口首行为锚，按实际布局把它的屏幕坐标收敛回捕获值（用户接管滚动即停）。
                timeline.restoreAnchor(id: anchorID, screenY: anchorY)
            } else {
                // 行几何尚未回报：兜底按内容高度增长补一次（等价旧 observeGrowth cap 1）。
                timeline.compensateGrowthFrom(expectedHeight)
            }
        }
    }

    @MainActor
    private func applyRemoteAnchorScroll(_ anchorID: UUID, proxy: ScrollViewProxy,
                                         target: UUID, session: String, token: Int) async {
        let inset = topContentInset
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(anchorID, anchor: .top)
        }
        // scrollTo(anchor: .top) 会把目标行贴到 ScrollView 顶部（叠层 header 后面）；
        // 底层 contentOffset 由 SwiftUI 在 transaction 提交阶段写入，因此下一拍再上移 topContentInset + 10，
        // 让目标行顶部落在 header 下方约 10pt，且每次 scrollTo 只扣减一次，避免累计偏移。
        guard inset > 0 else { return }
        let scroll = timeline.scrollView
        await Task.yield()
        guard isCurrentJump(target, session: session, token: token), timeline.window.session == session,
              let scroll, scroll === timeline.scrollView else { return }
        scroll.contentOffset.y = max(-scroll.adjustedContentInset.top, scroll.contentOffset.y - (inset + 10))
    }

    private func isCurrentJump(_ target: UUID, session: String, token: Int) -> Bool {
        guard !Task.isCancelled, sessionKey == session, token == jumpScrollToken,
              jumpMessageID?.wrappedValue == target else { return false }
        if let scroll = timeline.scrollView, scroll.isTracking || scroll.isDragging || scroll.isDecelerating { return false }
        return true
    }

    func cancelLegacyJump() {
        jumpScrollToken &+= 1
        isJumpScrolling = false
        if jumpMessageID?.wrappedValue != nil { jumpMessageID?.wrappedValue = nil }
    }

    // MARK: - 轮次导航目标滚动（稳定消息 UUID → 本地窗口展开/远程窗口聚焦后滚动）

    internal func timelineJumpEvents<Base: View>(_ base: Base,
                                                proxy: ScrollViewProxy) -> some View {
        let target = jumpMessageID?.wrappedValue
        let session = sessionKey
        return base.task(id: target) {
            guard !Task.isCancelled, let target, target == jumpMessageID?.wrappedValue, session == sessionKey else { return }
            await performJumpScroll(to: target, proxy: proxy, session: session)
        }
    }

    /// 只在主线程执行：本机与远程统一聚焦到目标附近的有界窗口，不把全部已加载历史铺出来。
    /// 等 SwiftUI 提交目标窗口后无动画锚定；若目标未布局导致 scrollTo 落空，
    /// 在 isJumpScrolling 保护下有限重试，直到目标离开底部或重试用尽。
    @MainActor
    private func performJumpScroll(to target: UUID,
                                   proxy: ScrollViewProxy,
                                   session: String) async {
        jumpScrollToken &+= 1
        let token = jumpScrollToken
        isJumpScrolling = true
        // 跳转期间禁止上行自动加载：开始即清闸门，结束后再清一次（不自动武装，等用户新的上滑手势）。
        timeline.resetOlderGate()
        defer {
            if token == jumpScrollToken, session == sessionKey {
                isJumpScrolling = false
                timeline.resetOlderGate()
                // 跳转期间（isJumping 短路）用户若把列表拖回真底并停稳，那一次 `.idle` 被丢弃；
                // 结束后补一次等价判定：只有窗口真贴尾且当前确实在底部才恢复跟随，
                // 跳到历史中部（!followsTail 或不在底）不受影响，不会把定位抢回底部。
                if timeline.window.followsTail, timeline.atEnd {
                    followBottom = true
                }
                if !Task.isCancelled, let binding = jumpMessageID, binding.wrappedValue == target {
                    binding.wrappedValue = nil
                }
            }
        }

        await Task.yield()
        guard isCurrentJump(target, session: session, token: token) else { return }

        // 使用当前 store 的版本化索引，避免在 6 次等待内反复为未改变的历史重建索引。
        var latest = snapshotCache.snapshot(store: store, sessionKey: session)
        var targetIndex = latest.index(of: target)
        if targetIndex == nil {
            // store 的 @Published 提交与 SwiftUI 体更新可能差一个 runloop，短暂等待稳定 UUID 出现。
            for _ in 0..<6 {
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                guard isCurrentJump(target, session: session, token: token) else { return }
                latest = snapshotCache.snapshot(store: store, sessionKey: session)
                targetIndex = latest.index(of: target)
                if targetIndex != nil { break }
            }
        }
        guard let targetIndex, latest.ids.indices.contains(targetIndex) else {
            onShowNotice?("目标消息当前不可见（可能已被折叠）。", .warning)
            return
        }

        // 本机若用 hold(targetIndex) 会把 target..<ids.count 全部铺开（followsTail=true），
        // 长会话跳第 1 轮时一次性物化整段已加载历史，32ms 内布局未稳导致 scrollTo 落空或被拉回底部。
        // 统一用 focus 的有界窗口后，本机与远程走同一条已验证的跳转滚动链路。
        // 轮次导航的 UUID 可能落在 assistant 行（远程 history 的 turn 排序优先 assistant，
        // 或本机同 seq 的 assistant 排在 user 前）。视觉上应定位到该轮的用户提问气泡：
        // 以该轮号/相邻 seq 区间内最靠前的 user 消息为准，找不到再回退传入的 target。
        let anchor = resolvedTurnUserAnchor(for: target, in: latest) ?? target
        // 用户气泡可能排在传入 target 之前（同轮 assistant 被优先选中时），窗口上沿要退到它那里。
        let focusIndex = min(targetIndex, latest.index(of: anchor) ?? targetIndex)
        let hasRowsBelow = focusIndex + ChatTimelineWindow.part < latest.ids.count
        followBottom = false
        timeline.focus(on: focusIndex, in: latest.ids, session: session)

        // 等 SwiftUI 提交目标窗口的首轮布局，再一次性锚定；
        // 目标行/图片撑高导致第一次 scrollTo 静默失败时，有限重试（仍受 isJumpScrolling 保护）。
        for attempt in 0..<3 {
            do { try await Task.sleep(for: .milliseconds(attempt == 0 ? 32 : 60)) } catch { return }
            guard isCurrentJump(target, session: session, token: token), timeline.window.session == session else { return }
            await applyRemoteAnchorScroll(anchor, proxy: proxy, target: target, session: session, token: token)
            guard isCurrentJump(target, session: session, token: token), hasRowsBelow, timeline.stuckAtBottom else { return }
        }
    }

    /// 目标若不是用户消息，先回退同一轮最靠前的用户气泡；同轮无 user（如 turn == nil）时
    /// 退到 target 之前最近的一条用户消息，仍找不到才返回 nil 由调用方回退 target。
    private func resolvedTurnUserAnchor(for target: UUID,
                                        in snapshot: ChatTimelineRenderSnapshot<Store>) -> UUID? {
        guard let targetIndex = snapshot.index(of: target) else { return nil }
        let messages = snapshot.messages
        let targetMessage = messages[targetIndex]
        if targetMessage.role == .user { return target }
        if let turn = targetMessage.turn,
           let sameTurnUser = messages.first(where: { $0.turn == turn && $0.role == .user }) {
            return sameTurnUser.id
        }
        return messages[..<targetIndex].last(where: { $0.role == .user })?.id
    }


}
