import Foundation
// check.py 的 import 白名单不含 XCTest（同 ChatTimelineWindowTests）：`@preconcurrency import` 是合法 Swift（SE-0337），
// 静态门禁的 import 扫描不识别该属性前缀；unhosted 测试直接编译 HMChatTimelinePolicy.swift，无需 import HarnessMobile。
@preconcurrency import XCTest

/// HMChatScrollPolicy 纯状态机 + 纯几何公式（build 136 Wave 1-B）。
/// 源码直接编入测试 target（unhosted），不启动 app / Node / UIKit；与 UIKit 容器（HMChatListViewController）共用同一份策略。
final class HMChatTimelinePolicyTests: XCTestCase {
    // MARK: - 夹具

    /// 默认几何：内容 5000、视口 1000 → 贴底 offset = 4000；lookahead = 2.2 × 1000 = 2200。
    private func metrics(offsetY: CGFloat = 0,
                         contentHeight: CGFloat = 5000,
                         boundsHeight: CGFloat = 1000,
                         insetTop: CGFloat = 0,
                         insetBottom: CGFloat = 0,
                         offsetDelta: CGFloat = 0,
                         isUserScrolling: Bool = false,
                         canLoadOlder: Bool = true,
                         isJumping: Bool = false,
                         isInitialLanding: Bool = false,
                         prefetchArmed: Bool = false,
                         now: TimeInterval = 0) -> HMChatScrollPolicy.Metrics {
        HMChatScrollPolicy.Metrics(offsetY: offsetY, contentHeight: contentHeight, boundsHeight: boundsHeight, insetTop: insetTop, insetBottom: insetBottom, offsetDelta: offsetDelta, isUserScrolling: isUserScrolling, canLoadOlder: canLoadOlder, isJumping: isJumping, isInitialLanding: isInitialLanding, prefetchArmed: prefetchArmed, now: now)
    }

    /// 「browsing + 已由真实上滑武装、但距顶 2600pt（> 2.2 屏）故尚未触发预取」的状态。
    private func browsingArmed(now: TimeInterval = 0) -> HMChatScrollPolicy {
        var policy = HMChatScrollPolicy()
        _ = policy.handleDragBegan(metrics(offsetY: 3000, now: now))
        _ = policy.handleScrolled(metrics(offsetY: 2600, offsetDelta: -400, isUserScrolling: true, now: now), pullOverscroll: 0)
        return policy
    }

    // MARK: - 默认值与常量

    func testDefaultsAndThresholds() {
        let policy = HMChatScrollPolicy()
        XCTAssertEqual(policy.mode, .following)
        XCTAssertFalse(policy.showsJumpButton)
        XCTAssertFalse(policy.pullArmed)
        XCTAssertFalse(policy.prefetchArmed)
        XCTAssertFalse(policy.canAutoPrefetch)
        XCTAssertEqual(policy.lastPrefetchAt, 0)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 0)
        XCTAssertEqual(policy.emptyStreak, 0)
        XCTAssertFalse(policy.prefetchPaused)
        XCTAssertFalse(policy.reachedOldest)
        XCTAssertEqual(policy, HMChatScrollPolicy())
        // 蓝图阈值：static 常量（容器用 HMChatScrollPolicy.bottomThreshold 等访问）。
        XCTAssertEqual(HMChatScrollPolicy.bottomThreshold, 25)
        XCTAssertEqual(HMChatScrollPolicy.prefetchLookaheadScreens, 2.2)
        XCTAssertEqual(HMChatScrollPolicy.prefetchMinInterval, 0.35)
        XCTAssertEqual(HMChatScrollPolicy.prefetchEmptyBackoff, 1.2)
        XCTAssertEqual(HMChatScrollPolicy.manualPullThreshold, 56)
        XCTAssertEqual(HMChatScrollPolicy.prefetchEmptyPageLimit, 2)
    }

    // MARK: - handleDragBegan

    func testDragBeganEntersBrowsingImmediately() {
        var policy = HMChatScrollPolicy()
        // 距底 1000pt（远超 25pt）：拖动第一帧即退出跟随，不等越过阈值。
        let commands = policy.handleDragBegan(metrics(offsetY: 3000, isUserScrolling: true, now: 1))
        XCTAssertEqual(commands, [.setFollowing(false)])
        XCTAssertEqual(policy.mode, .browsing)
        XCTAssertTrue(policy.showsJumpButton)
        XCTAssertFalse(policy.prefetchArmed) // 拖动本身不武装，要真实上滑
        // 幂等：已在 browsing 时再来一次仍返回同一命令。
        let again = policy.handleDragBegan(metrics(offsetY: 3000, now: 2))
        XCTAssertEqual(again, [.setFollowing(false)])
        XCTAssertEqual(policy.mode, .browsing)
    }

    func testDragBeganClearsErrorPauseAndEmptyStreak() {
        var policy = browsingArmed()
        let first = policy.handleScrolled(metrics(offsetY: 100, now: 10), pullOverscroll: 0)
        XCTAssertEqual(first, [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: false, hasError: true, hasMore: true, now: 10.2)
        XCTAssertTrue(policy.prefetchPaused)
        XCTAssertFalse(policy.prefetchArmed)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 11.4, accuracy: 0.0001)
        _ = policy.handleDragBegan(metrics(offsetY: 100, now: 12))
        XCTAssertFalse(policy.prefetchPaused)
        XCTAssertEqual(policy.emptyStreak, 0)
        XCTAssertFalse(policy.prefetchArmed)
    }

    // MARK: - handleScrolled：模式切换

    func testUserScrollUpWhileFollowingEntersBrowsingAndArms() {
        var policy = HMChatScrollPolicy()
        // 无 handleDragBegan（例如惯性）：following 下真实用户上滑且距底 400pt（> 25）→ browsing + 武装。
        let commands = policy.handleScrolled(metrics(offsetY: 3600, offsetDelta: -200, isUserScrolling: true, now: 1), pullOverscroll: 0)
        XCTAssertEqual(commands, [.setFollowing(false)])
        XCTAssertEqual(policy.mode, .browsing)
        XCTAssertTrue(policy.showsJumpButton)
        XCTAssertTrue(policy.prefetchArmed)
        XCTAssertEqual(policy.lastPrefetchAt, 0) // 距顶 3600 > 2200，不预取
    }

    func testUpwardScrollWithinThresholdKeepsFollowing() {
        var policy = HMChatScrollPolicy()
        // 距底 10pt（≤25）内上滑：不够离开跟随。
        let commands = policy.handleScrolled(metrics(offsetY: 3990, offsetDelta: -10, isUserScrolling: true, now: 1), pullOverscroll: 0)
        XCTAssertEqual(commands, [])
        XCTAssertEqual(policy.mode, .following)
        // 停稳仍在 25pt 内：保持 following，并清掉临时武装（不留下跨手势的 armed）。
        let settled = policy.handleSettled(metrics(offsetY: 3990, now: 1.2))
        XCTAssertEqual(settled, [])
        XCTAssertEqual(policy.mode, .following)
        XCTAssertFalse(policy.prefetchArmed)
    }

    func testProgrammaticUpwardScrollDoesNotLeaveFollowing() {
        var policy = HMChatScrollPolicy()
        // isUserScrolling == false（锚定补偿 / 程序化滚动）：即使 offset 上移、Metrics.prefetchArmed 为 true 也不改意图。
        let commands = policy.handleScrolled(metrics(offsetY: 3600, offsetDelta: -200, isUserScrolling: false, prefetchArmed: true, now: 1), pullOverscroll: 0)
        XCTAssertEqual(commands, [])
        XCTAssertEqual(policy.mode, .following)
        XCTAssertFalse(policy.prefetchArmed)
        let settled = policy.handleSettled(metrics(offsetY: 3600, now: 2))
        XCTAssertEqual(settled, [])
        XCTAssertEqual(policy.mode, .following)
    }

    func testBrowsingDownToBottomRestoresFollowingWithoutHardPin() {
        var policy = browsingArmed()
        // 向下滚到距底 5pt（≤25）：立即恢复 following、清 armed；不硬 pin（惯性继续，停稳/回底再收口）。
        let commands = policy.handleScrolled(metrics(offsetY: 3995, offsetDelta: 395, isUserScrolling: true, now: 2), pullOverscroll: 0)
        XCTAssertEqual(commands, [.setFollowing(true)])
        XCTAssertEqual(policy.mode, .following)
        XCTAssertFalse(policy.showsJumpButton)
        XCTAssertFalse(policy.prefetchArmed)
    }

    func testBrowsingDownButAboveThresholdStaysBrowsing() {
        var policy = browsingArmed()
        // 向下滚到距底 40pt（> 25）：仍不算回到真正底部。
        let commands = policy.handleScrolled(metrics(offsetY: 3960, offsetDelta: 40, isUserScrolling: true, now: 2), pullOverscroll: 0)
        XCTAssertEqual(commands, [])
        XCTAssertEqual(policy.mode, .browsing)
        XCTAssertTrue(policy.prefetchArmed)
    }

    func testJumpingBlocksModeFlipsAndSettle() {
        var following = HMChatScrollPolicy()
        let up = following.handleScrolled(metrics(offsetY: 3600, offsetDelta: -200, isUserScrolling: true, isJumping: true, now: 1), pullOverscroll: 0)
        XCTAssertEqual(up, [])
        XCTAssertEqual(following.mode, .following)
        XCTAssertFalse(following.prefetchArmed)

        var browsing = browsingArmed()
        let down = browsing.handleScrolled(metrics(offsetY: 3995, offsetDelta: 395, isUserScrolling: true, isJumping: true, now: 2), pullOverscroll: 0)
        XCTAssertEqual(down, [])
        XCTAssertEqual(browsing.mode, .browsing)

        let settled = browsing.handleSettled(metrics(offsetY: 3995, isJumping: true, now: 2.1))
        XCTAssertEqual(settled, [])
        XCTAssertEqual(browsing.mode, .browsing)
        XCTAssertTrue(browsing.showsJumpButton)
    }

    // MARK: - handleInsetChanged / handleContentApplied（锚定补偿）

    func testInsetChangedAndContentAppliedFollowRules() {
        // following：底部 inset 变化（键盘 / composer）→ 无动画贴底；browsing：绝不贴底（容器自行按 anchorDelta 补偿）。
        var following = HMChatScrollPolicy()
        let inset = following.handleInsetChanged(oldBottom: 0, newBottom: 300, metrics(offsetY: 3500, now: 1))
        XCTAssertEqual(inset, [.pinBottom])
        XCTAssertEqual(following.mode, .following)
        // 省略 m 的旧式两参调用同样可用（m 不参与判定）。
        let insetNoMetrics = following.handleInsetChanged(oldBottom: 300, newBottom: 0)
        XCTAssertEqual(insetNoMetrics, [.pinBottom])

        var browsing = browsingArmed()
        XCTAssertTrue(browsing.canAutoPrefetch)
        let browsingInset = browsing.handleInsetChanged(oldBottom: 0, newBottom: 300, metrics(offsetY: 2000, now: 2))
        XCTAssertEqual(browsingInset, [])
        XCTAssertEqual(browsing.mode, .browsing)
        XCTAssertTrue(browsing.prefetchArmed)

        // 内容应用：following → 贴底（无论 anchorDelta）；browsing → 空命令，offset 补偿由容器负责。
        var followingContent = HMChatScrollPolicy()
        let followApplied = followingContent.handleContentApplied(anchorDelta: 120, metrics(offsetY: 3500, now: 3))
        XCTAssertEqual(followApplied, [.pinBottom])
        let followAppliedNoMetrics = followingContent.handleContentApplied(anchorDelta: 0)
        XCTAssertEqual(followAppliedNoMetrics, [.pinBottom])
        let browsingApplied = browsing.handleContentApplied(anchorDelta: 120, metrics(offsetY: 2000, now: 4))
        XCTAssertEqual(browsingApplied, [])
        XCTAssertEqual(browsing.mode, .browsing)

        // 内容应用不武装预取、也不在近顶时自行发请求：预取只由 handleScrolled / handleSettled 判定。
        var nearTop = HMChatScrollPolicy()
        _ = nearTop.handleDragBegan(metrics(offsetY: 2200, now: 0))
        let armedApplied = nearTop.handleContentApplied(anchorDelta: 0, metrics(offsetY: 100, now: 5))
        XCTAssertEqual(armedApplied, [])
        XCTAssertFalse(nearTop.prefetchArmed)
        XCTAssertEqual(nearTop.lastPrefetchAt, 0)
        // 已 armed 且近顶时：内容应用仍只返回空命令，不消耗节流、不发请求；随后停稳才触发。
        var armed = browsingArmed()
        let armedNearTop = armed.handleContentApplied(anchorDelta: 0, metrics(offsetY: 100, now: 5))
        XCTAssertEqual(armedNearTop, [])
        XCTAssertEqual(armed.lastPrefetchAt, 0)
        XCTAssertTrue(armed.prefetchArmed)
        let settled = armed.handleSettled(metrics(offsetY: 100, now: 6))
        XCTAssertEqual(settled, [.requestOlderHistory])
        XCTAssertEqual(armed.lastPrefetchAt, 6)
    }

    // MARK: - handleSettled

    func testSettledBrowsingAtBottomRestoresFollowingAndPins() {
        // 25 恰好算底部（旧语义 <= 25），0 与负距离同样恢复。
        for distance in [CGFloat(25), 0, -3] {
            var policy = browsingArmed()
            let commands = policy.handleSettled(metrics(offsetY: 4000 - distance, now: 5))
            XCTAssertEqual(commands, [.setFollowing(true), .pinBottom], "distance=\(distance)")
            XCTAssertEqual(policy.mode, .following, "distance=\(distance)")
            XCTAssertFalse(policy.showsJumpButton)
            XCTAssertFalse(policy.prefetchArmed)
        }
    }

    func testSettledBrowsingAboveThresholdStaysBrowsing() {
        var policy = browsingArmed()
        // 距离 26pt：停稳但仍在历史中，不恢复；距顶 3974 > lookahead 也不预取。
        let commands = policy.handleSettled(metrics(offsetY: 3974, now: 5))
        XCTAssertEqual(commands, [])
        XCTAssertEqual(policy.mode, .browsing)
        XCTAssertTrue(policy.showsJumpButton)
        XCTAssertTrue(policy.prefetchArmed)
    }

    func testSettledBrowsingNearTopTriggersPrefetchWithoutGesture() {
        var policy = browsingArmed(now: 0.1)
        let commands = policy.handleSettled(metrics(offsetY: 200, now: 5))
        XCTAssertEqual(commands, [.requestOlderHistory])
        XCTAssertEqual(policy.lastPrefetchAt, 5)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 5.35, accuracy: 0.0001)
        XCTAssertEqual(policy.mode, .browsing)
        XCTAssertEqual(policy.emptyStreak, 0)
    }

    // MARK: - 自动预取的准入 / 边界 / 节流

    func testPrefetchBlockedWhileFollowing() {
        var policy = HMChatScrollPolicy()
        // 刚从底部往上滑了一点点（仍在 25pt 内）不会预取：following 绝不后台拉更早历史。
        policy.noteUserScrolledUp()
        XCTAssertTrue(policy.prefetchArmed)
        let commands = policy.handleScrolled(metrics(offsetY: 3990, offsetDelta: -10, isUserScrolling: true, now: 10), pullOverscroll: 0)
        XCTAssertEqual(commands, [])
        XCTAssertEqual(policy.mode, .following)
        // 即使人为把 offset 放到顶部，following 仍不预取。
        let nearTop = policy.handleSettled(metrics(offsetY: 100, now: 11))
        XCTAssertEqual(nearTop, [])
        XCTAssertEqual(policy.mode, .following)
        XCTAssertEqual(policy.lastPrefetchAt, 0)
    }

    func testPrefetchBlockedWhenNotArmed() {
        var policy = HMChatScrollPolicy()
        _ = policy.handleDragBegan(metrics(offsetY: 3900, now: 0))
        XCTAssertEqual(policy.mode, .browsing)
        XCTAssertFalse(policy.prefetchArmed)
        // browsing 但从未真实上滑（例如只是按住 / 向下拖）：近顶、时间充足也不请求。
        let commands = policy.handleScrolled(metrics(offsetY: 100, now: 10), pullOverscroll: 0)
        XCTAssertEqual(commands, [])
        XCTAssertEqual(policy.lastPrefetchAt, 0)
    }

    func testPrefetchTriggersInLookaheadWhenBrowsingArmed() {
        var policy = browsingArmed()
        let commands = policy.handleScrolled(metrics(offsetY: 100, now: 10), pullOverscroll: 0)
        XCTAssertEqual(commands, [.requestOlderHistory])
        XCTAssertEqual(policy.lastPrefetchAt, 10)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 10.35, accuracy: 0.0001)
    }

    func testPrefetchLookaheadBoundaryUsesInsetTop() {
        // 2.2 × 1000 = 2200（精确）；严格小于才触发。
        var policy = browsingArmed()
        let atBoundary = policy.handleScrolled(metrics(offsetY: 2200, now: 10), pullOverscroll: 0)
        XCTAssertEqual(atBoundary, [])
        let inside = policy.handleScrolled(metrics(offsetY: 2199, now: 10), pullOverscroll: 0)
        XCTAssertEqual(inside, [.requestOlderHistory])
        XCTAssertEqual(policy.lastPrefetchAt, 10)

        // 计入 insetTop：2100 + 100 = 2200 不触发；2099 + 100 = 2199 触发。
        var inset = browsingArmed()
        let insetBoundary = inset.handleScrolled(metrics(offsetY: 2100, insetTop: 100, now: 10), pullOverscroll: 0)
        XCTAssertEqual(insetBoundary, [])
        let insetInside = inset.handleScrolled(metrics(offsetY: 2099, insetTop: 100, now: 10), pullOverscroll: 0)
        XCTAssertEqual(insetInside, [.requestOlderHistory])
        XCTAssertEqual(inset.lastPrefetchAt, 10)
    }

    func testPrefetchFlagsBlockTrigger() {
        var policy = browsingArmed()
        let cannotLoad = policy.handleScrolled(metrics(offsetY: 100, canLoadOlder: false, now: 10), pullOverscroll: 0)
        XCTAssertEqual(cannotLoad, [])
        let jumping = policy.handleScrolled(metrics(offsetY: 100, isJumping: true, now: 10), pullOverscroll: 0)
        XCTAssertEqual(jumping, [])
        let landing = policy.handleScrolled(metrics(offsetY: 100, isInitialLanding: true, now: 10), pullOverscroll: 0)
        XCTAssertEqual(landing, [])
        let zeroBounds = policy.handleScrolled(metrics(offsetY: 100, contentHeight: 100, boundsHeight: 0, now: 10), pullOverscroll: 0)
        XCTAssertEqual(zeroBounds, [])
        XCTAssertEqual(policy.lastPrefetchAt, 0)
        // 条件恢复后同一次 now 仍可触发（未触发不消耗节流窗口）。
        let commands = policy.handleScrolled(metrics(offsetY: 100, now: 10), pullOverscroll: 0)
        XCTAssertEqual(commands, [.requestOlderHistory])
        XCTAssertEqual(policy.lastPrefetchAt, 10)
    }

    func testPrefetchThrottleThirtyFiveMilliseconds() {
        var policy = browsingArmed()
        let first = policy.handleScrolled(metrics(offsetY: 100, now: 10), pullOverscroll: 0)
        XCTAssertEqual(first, [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: true, hasError: false, hasMore: true, now: 10.1)
        // 下一帧（0.3s 后）仍被 0.35s 节流挡住。
        let throttled = policy.handleScrolled(metrics(offsetY: 100, now: 10.3), pullOverscroll: 0)
        XCTAssertEqual(throttled, [])
        XCTAssertEqual(policy.lastPrefetchAt, 10)
        // 超过节流窗口后可续下一页。
        let next = policy.handleScrolled(metrics(offsetY: 100, now: 10.4), pullOverscroll: 0)
        XCTAssertEqual(next, [.requestOlderHistory])
        XCTAssertEqual(policy.lastPrefetchAt, 10.4)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 10.75, accuracy: 0.0001)
    }

    // MARK: - 预取记账：空页 / 暂停 / 错误 / 到最早 / 重试

    func testEmptyPageBacksOffOnePointTwoSeconds() {
        var policy = browsingArmed()
        let first = policy.handleScrolled(metrics(offsetY: 100, now: 10), pullOverscroll: 0)
        XCTAssertEqual(first, [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: false, hasError: false, hasMore: true, now: 10.2)
        XCTAssertEqual(policy.emptyStreak, 1)
        XCTAssertFalse(policy.prefetchPaused)
        XCTAssertTrue(policy.prefetchArmed)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 11.4, accuracy: 0.0001)
        let tooSoon = policy.handleScrolled(metrics(offsetY: 100, now: 11.3), pullOverscroll: 0)
        XCTAssertEqual(tooSoon, [])
        let retry = policy.handleScrolled(metrics(offsetY: 100, now: 11.5), pullOverscroll: 0)
        XCTAssertEqual(retry, [.requestOlderHistory])
        XCTAssertEqual(policy.lastPrefetchAt, 11.5)
    }

    func testTwoEmptyPagesPauseAutomaticPrefetch() {
        var policy = browsingArmed()
        let first = policy.handleScrolled(metrics(offsetY: 100, now: 10), pullOverscroll: 0)
        XCTAssertEqual(first, [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: false, hasError: false, hasMore: true, now: 10.1)
        XCTAssertEqual(policy.emptyStreak, 1)
        let second = policy.handleScrolled(metrics(offsetY: 100, now: 11.5), pullOverscroll: 0)
        XCTAssertEqual(second, [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: false, hasError: false, hasMore: true, now: 11.6)
        XCTAssertEqual(policy.emptyStreak, 2)
        XCTAssertTrue(policy.prefetchPaused)
        XCTAssertFalse(policy.prefetchArmed)
        XCTAssertFalse(policy.canAutoPrefetch)
        // 之后无论多晚、无论滚动还是停稳都不再自动请求。
        let late = policy.handleScrolled(metrics(offsetY: 100, now: 100), pullOverscroll: 0)
        XCTAssertEqual(late, [])
        let settled = policy.handleSettled(metrics(offsetY: 100, now: 101))
        XCTAssertEqual(settled, [])
        XCTAssertEqual(policy.mode, .browsing)
        XCTAssertEqual(policy.lastPrefetchAt, 11.5)
    }

    func testNewDragClearsEmptyPauseAndRetriesAfterThrottle() {
        var policy = browsingArmed()
        let first = policy.handleScrolled(metrics(offsetY: 100, now: 10), pullOverscroll: 0)
        XCTAssertEqual(first, [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: false, hasError: false, hasMore: true, now: 10.1)
        let second = policy.handleScrolled(metrics(offsetY: 100, now: 11.5), pullOverscroll: 0)
        XCTAssertEqual(second, [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: false, hasError: false, hasMore: true, now: 11.6)
        XCTAssertTrue(policy.prefetchPaused)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 12.8, accuracy: 0.0001)

        // 新手势（用户重新上滑）解除暂停 / 空页计数，但新拖动本身不武装。
        _ = policy.handleDragBegan(metrics(offsetY: 100, now: 12))
        XCTAssertFalse(policy.prefetchPaused)
        XCTAssertEqual(policy.emptyStreak, 0)
        XCTAssertFalse(policy.prefetchArmed)
        let noArm = policy.handleScrolled(metrics(offsetY: 100, now: 12.1), pullOverscroll: 0)
        XCTAssertEqual(noArm, [])
        // 真实上滑重新武装；退避窗口（到 12.8）过后触发。
        let tooSoon = policy.handleScrolled(metrics(offsetY: 90, offsetDelta: -10, isUserScrolling: true, now: 12.2), pullOverscroll: 0)
        XCTAssertEqual(tooSoon, [])
        XCTAssertTrue(policy.prefetchArmed)
        let retry = policy.handleScrolled(metrics(offsetY: 90, now: 13.0), pullOverscroll: 0)
        XCTAssertEqual(retry, [.requestOlderHistory])
        XCTAssertEqual(policy.lastPrefetchAt, 13.0)
    }

    func testSuccessfulPageResetsEmptyStreakAndPause() {
        var policy = browsingArmed()
        let first = policy.handleScrolled(metrics(offsetY: 100, now: 10), pullOverscroll: 0)
        XCTAssertEqual(first, [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: false, hasError: false, hasMore: true, now: 10.1)
        XCTAssertEqual(policy.emptyStreak, 1)
        // 空页退避期间用户下拉手动加载并成功：清空计数、解除暂停、保留武装。
        let pull = policy.handleScrolled(metrics(offsetY: -80, now: 10.4), pullOverscroll: 80)
        XCTAssertEqual(pull, [.setPullArmed(true), .requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: true, hasError: false, hasMore: true, now: 10.6)
        XCTAssertEqual(policy.emptyStreak, 0)
        XCTAssertFalse(policy.prefetchPaused)
        XCTAssertTrue(policy.prefetchArmed)
        XCTAssertTrue(policy.pullArmed)
    }

    func testErrorStopsAutomaticUntilNewGesture() {
        var policy = browsingArmed()
        let first = policy.handleScrolled(metrics(offsetY: 100, now: 10), pullOverscroll: 0)
        XCTAssertEqual(first, [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: false, hasError: true, hasMore: true, now: 10.2)
        XCTAssertTrue(policy.prefetchPaused)
        XCTAssertFalse(policy.prefetchArmed)
        XCTAssertEqual(policy.emptyStreak, 0)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 11.4, accuracy: 0.0001)
        // 错误后继续上滑 / 停稳：不重新武装、不自动重试（错误即停）。
        let holdingUp = policy.handleScrolled(metrics(offsetY: 90, offsetDelta: -10, isUserScrolling: true, now: 20), pullOverscroll: 0)
        XCTAssertEqual(holdingUp, [])
        XCTAssertFalse(policy.prefetchArmed)
        let settled = policy.handleSettled(metrics(offsetY: 90, now: 21))
        XCTAssertEqual(settled, [])
        XCTAssertEqual(policy.lastPrefetchAt, 10)

        // 新手势：handleDragBegan 清暂停；真实上滑后重试。
        _ = policy.handleDragBegan(metrics(offsetY: 90, now: 22))
        XCTAssertFalse(policy.prefetchPaused)
        let stillNoArm = policy.handleScrolled(metrics(offsetY: 90, now: 22.5), pullOverscroll: 0)
        XCTAssertEqual(stillNoArm, [])
        let retry = policy.handleScrolled(metrics(offsetY: 80, offsetDelta: -10, isUserScrolling: true, now: 23), pullOverscroll: 0)
        XCTAssertEqual(retry, [.requestOlderHistory])
        XCTAssertEqual(policy.lastPrefetchAt, 23)
    }

    func testHasMoreFalseStopsRequestsForSession() {
        var policy = browsingArmed()
        let first = policy.handleScrolled(metrics(offsetY: 100, now: 10), pullOverscroll: 0)
        XCTAssertEqual(first, [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: true, hasError: false, hasMore: false, now: 10.2)
        XCTAssertTrue(policy.reachedOldest)
        XCTAssertFalse(policy.prefetchArmed)
        XCTAssertEqual(policy.emptyStreak, 0)
        // 到达最早后：继续上滑、停稳、甚至新手势都不再请求（容器仍报 canLoadOlder 也不放行）。
        let up = policy.handleScrolled(metrics(offsetY: 90, offsetDelta: -10, isUserScrolling: true, now: 20), pullOverscroll: 0)
        XCTAssertEqual(up, [])
        XCTAssertFalse(policy.prefetchArmed)
        let settled = policy.handleSettled(metrics(offsetY: 90, now: 21))
        XCTAssertEqual(settled, [])
        _ = policy.handleDragBegan(metrics(offsetY: 90, now: 22))
        let again = policy.handleScrolled(metrics(offsetY: 80, offsetDelta: -10, isUserScrolling: true, now: 23), pullOverscroll: 0)
        XCTAssertEqual(again, [])
        XCTAssertTrue(policy.reachedOldest)

        // 空页 + hasMore == false：同样到达最早，不算空页、不暂停。
        var emptyFinal = browsingArmed()
        let request = emptyFinal.handleScrolled(metrics(offsetY: 100, now: 10), pullOverscroll: 0)
        XCTAssertEqual(request, [.requestOlderHistory])
        emptyFinal.notePrefetchCompleted(addedRows: false, hasError: false, hasMore: false, now: 10.1)
        XCTAssertTrue(emptyFinal.reachedOldest)
        XCTAssertEqual(emptyFinal.emptyStreak, 0)
        XCTAssertFalse(emptyFinal.prefetchPaused)
        let after = emptyFinal.handleSettled(metrics(offsetY: 100, now: 20))
        XCTAssertEqual(after, [])
    }

    // MARK: - 下拉手动加载

    func testPullThresholdArmRequestAndDisarm() {
        var policy = HMChatScrollPolicy()
        _ = policy.handleDragBegan(metrics(offsetY: -60, now: 1))
        // 未到 56pt：不武装、不请求。
        let below = policy.handleScrolled(metrics(offsetY: -50, now: 1.1), pullOverscroll: 55)
        XCTAssertEqual(below, [])
        XCTAssertFalse(policy.pullArmed)
        // 越过 56pt：武装 + 请求一次，并记节流基准。
        let arm = policy.handleScrolled(metrics(offsetY: -60, now: 1.2), pullOverscroll: 56)
        XCTAssertEqual(arm, [.setPullArmed(true), .requestOlderHistory])
        XCTAssertTrue(policy.pullArmed)
        XCTAssertEqual(policy.lastPrefetchAt, 1.2)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 1.55, accuracy: 0.0001)
        // 继续拉：同一次下拉不重复请求。
        let deeper = policy.handleScrolled(metrics(offsetY: -100, now: 1.3), pullOverscroll: 100)
        XCTAssertEqual(deeper, [])
        XCTAssertTrue(policy.pullArmed)
        XCTAssertEqual(policy.lastPrefetchAt, 1.2)
        // 拉回阈值以下：只复位指示。
        let release = policy.handleScrolled(metrics(offsetY: -20, now: 1.4), pullOverscroll: 20)
        XCTAssertEqual(release, [.setPullArmed(false)])
        XCTAssertFalse(policy.pullArmed)
    }

    func testPullBlockedWhenCannotLoadOlderOrJumping() {
        var policy = HMChatScrollPolicy()
        _ = policy.handleDragBegan(metrics(offsetY: -80, now: 1))
        let cannotLoad = policy.handleScrolled(metrics(offsetY: -80, canLoadOlder: false, now: 1.1), pullOverscroll: 80)
        XCTAssertEqual(cannotLoad, [])
        XCTAssertFalse(policy.pullArmed)
        let jumping = policy.handleScrolled(metrics(offsetY: -80, isJumping: true, now: 1.2), pullOverscroll: 80)
        XCTAssertEqual(jumping, [])
        XCTAssertFalse(policy.pullArmed)
        XCTAssertEqual(policy.lastPrefetchAt, 0)
    }

    func testPullTakesPrecedenceOverAutoPrefetchInSameCall() {
        var policy = browsingArmed()
        // 近顶 + 已 armed + 下拉 80：同一拍只发一个 requestOlderHistory（手动优先）。
        let commands = policy.handleScrolled(metrics(offsetY: -80, offsetDelta: -20, isUserScrolling: true, now: 10), pullOverscroll: 80)
        XCTAssertEqual(commands, [.setPullArmed(true), .requestOlderHistory])
        XCTAssertEqual(policy.lastPrefetchAt, 10)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 10.35, accuracy: 0.0001)
        XCTAssertTrue(policy.pullArmed)
    }

    func testSettledDisarmsPullAndDoesNotFollow() {
        var policy = browsingArmed()
        let pull = policy.handleScrolled(metrics(offsetY: -80, now: 10), pullOverscroll: 80)
        XCTAssertEqual(pull, [.setPullArmed(true), .requestOlderHistory])
        // 松手停稳：先复位下拉指示；仍在历史中不恢复跟随；节流窗口内不自动续页。
        let settled = policy.handleSettled(metrics(offsetY: -10, now: 10.3))
        XCTAssertEqual(settled, [.setPullArmed(false)])
        XCTAssertFalse(policy.pullArmed)
        XCTAssertEqual(policy.mode, .browsing)
        XCTAssertEqual(policy.lastPrefetchAt, 10)
    }

    func testSyntheticEvaluateCallKeepsPullArmedWhileOverscrolled() {
        var policy = browsingArmed()
        let pull = policy.handleScrolled(metrics(offsetY: -80, now: 10), pullOverscroll: 80)
        XCTAssertEqual(pull, [.setPullArmed(true), .requestOlderHistory])
        // 预取完成后的评估调用：pullOverscroll 传 0、offset 仍在越界（-80）且节流未过 → 不复位指示、不重复请求。
        let evaluate = policy.handleScrolled(metrics(offsetY: -80, now: 10.2), pullOverscroll: 0)
        XCTAssertEqual(evaluate, [])
        XCTAssertTrue(policy.pullArmed)
        XCTAssertEqual(policy.lastPrefetchAt, 10)
        // offset 真实回落到阈值内（-20）后，即便上报值滞后也会复位（此刻仍在 0.35s 节流内，不续页）。
        let released = policy.handleScrolled(metrics(offsetY: -20, now: 10.3), pullOverscroll: 20)
        XCTAssertEqual(released, [.setPullArmed(false)])
        XCTAssertFalse(policy.pullArmed)
    }

    func testSuccessfulPullKeepsPullArmedUntilRelease() {
        var policy = browsingArmed()
        let pull = policy.handleScrolled(metrics(offsetY: -80, now: 10), pullOverscroll: 80)
        XCTAssertEqual(pull, [.setPullArmed(true), .requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: true, hasError: false, hasMore: true, now: 10.2)
        XCTAssertTrue(policy.pullArmed) // 未松手 / 未回弹前保持指示
        // 回弹到阈值内（此刻仍在 0.35s 节流内）：只复位下拉指示，不额外触发自动续页。
        let release = policy.handleScrolled(metrics(offsetY: -30, now: 10.3), pullOverscroll: 30)
        XCTAssertEqual(release, [.setPullArmed(false)])
        XCTAssertFalse(policy.pullArmed)
        XCTAssertEqual(policy.lastPrefetchAt, 10)
    }

    // MARK: - 回底按钮 / 重置 / 跳转 helpers

    func testResumeFollowFromButton() {
        var policy = browsingArmed()
        let pull = policy.handleScrolled(metrics(offsetY: -80, now: 10), pullOverscroll: 80)
        XCTAssertEqual(pull, [.setPullArmed(true), .requestOlderHistory])
        XCTAssertTrue(policy.pullArmed)
        let commands = policy.resumeFollowFromButton(metrics(offsetY: 100, now: 11))
        XCTAssertEqual(commands, [.setFollowing(true), .pinBottom])
        XCTAssertEqual(policy.mode, .following)
        XCTAssertFalse(policy.showsJumpButton)
        XCTAssertFalse(policy.pullArmed)
        XCTAssertFalse(policy.prefetchArmed)
        // 恢复跟随后不再自动预取（即使仍停在顶部）。
        let after = policy.handleSettled(metrics(offsetY: 100, now: 12))
        XCTAssertEqual(after, [])
        XCTAssertEqual(policy.lastPrefetchAt, 10)
    }

    func testResetForSessionChangeClearsEverything() {
        var policy = browsingArmed()
        let pull = policy.handleScrolled(metrics(offsetY: -80, now: 10), pullOverscroll: 80)
        XCTAssertEqual(pull, [.setPullArmed(true), .requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: false, hasError: false, hasMore: true, now: 10.2)
        XCTAssertEqual(policy.emptyStreak, 1)
        XCTAssertTrue(policy.pullArmed)
        let commands = policy.resetForSessionChange()
        XCTAssertEqual(commands, [.setFollowing(true), .setPullArmed(false)])
        XCTAssertEqual(policy, HMChatScrollPolicy())
        XCTAssertEqual(policy.mode, .following)
        XCTAssertFalse(policy.showsJumpButton)
        XCTAssertEqual(policy.lastPrefetchAt, 0)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 0)
        XCTAssertFalse(policy.reachedOldest)
    }

    func testReachedOldestClearedByReset() {
        var policy = browsingArmed()
        let request = policy.handleScrolled(metrics(offsetY: 100, now: 10), pullOverscroll: 0)
        XCTAssertEqual(request, [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: false, hasError: false, hasMore: false, now: 10.1)
        XCTAssertTrue(policy.reachedOldest)
        let commands = policy.resetForSessionChange()
        XCTAssertEqual(commands, [.setFollowing(true), .setPullArmed(false)])
        XCTAssertFalse(policy.reachedOldest)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 0)
        // 新会话重新上滑可再次预取。
        _ = policy.handleDragBegan(metrics(offsetY: 2600, now: 20))
        let up = policy.handleScrolled(metrics(offsetY: 100, offsetDelta: -2500, isUserScrolling: true, now: 21), pullOverscroll: 0)
        XCTAssertEqual(up, [.requestOlderHistory])
    }

    func testManualPrefetchRetryClearsPauseAndBackoff() {
        var policy = browsingArmed()
        let first = policy.handleScrolled(metrics(offsetY: 100, now: 10), pullOverscroll: 0)
        XCTAssertEqual(first, [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: false, hasError: true, hasMore: true, now: 10.2)
        XCTAssertTrue(policy.prefetchPaused)
        let blocked = policy.handleSettled(metrics(offsetY: 100, now: 10.3))
        XCTAssertEqual(blocked, [])
        XCTAssertTrue(policy.prefetchPaused)
        policy.noteManualPrefetchRetry(now: 10.5)
        XCTAssertFalse(policy.prefetchPaused)
        XCTAssertTrue(policy.prefetchArmed)
        XCTAssertEqual(policy.emptyStreak, 0)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 10.5, accuracy: 0.0001)
        let retried = policy.handleScrolled(metrics(offsetY: 100, now: 10.5), pullOverscroll: 0)
        XCTAssertEqual(retried, [.requestOlderHistory])
        XCTAssertEqual(policy.lastPrefetchAt, 10.5)
    }

    func testManualPrefetchRetryOverridesReachedOldest() {
        var policy = browsingArmed()
        let first = policy.handleScrolled(metrics(offsetY: 100, now: 10), pullOverscroll: 0)
        XCTAssertEqual(first, [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: false, hasError: false, hasMore: false, now: 10.1)
        XCTAssertTrue(policy.reachedOldest)
        let blocked = policy.handleSettled(metrics(offsetY: 100, now: 20))
        XCTAssertEqual(blocked, [])
        // 显式手动重试覆盖「已到最早」结论（容器只在可加载时提供重试入口）。
        policy.noteManualPrefetchRetry(now: 21)
        XCTAssertFalse(policy.reachedOldest)
        XCTAssertTrue(policy.prefetchArmed)
        let retried = policy.handleScrolled(metrics(offsetY: 100, now: 21), pullOverscroll: 0)
        XCTAssertEqual(retried, [.requestOlderHistory])
        XCTAssertEqual(policy.lastPrefetchAt, 21)
    }

    func testHistoryReloadedClearsReachedOldestAndPause() {
        var policy = browsingArmed()
        let first = policy.handleScrolled(metrics(offsetY: 100, now: 10), pullOverscroll: 0)
        XCTAssertEqual(first, [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: false, hasError: false, hasMore: false, now: 10.1)
        XCTAssertTrue(policy.reachedOldest)
        let blocked = policy.handleSettled(metrics(offsetY: 100, now: 20))
        XCTAssertEqual(blocked, [])
        // 同一会话内刷新 / resync 重新装载历史：解除「已到最早」，但不把程序化刷新当用户上滑（不武装）。
        policy.noteHistoryReloaded()
        XCTAssertFalse(policy.reachedOldest)
        XCTAssertFalse(policy.prefetchPaused)
        XCTAssertEqual(policy.emptyStreak, 0)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 0)
        XCTAssertFalse(policy.prefetchArmed)
        XCTAssertEqual(policy.mode, .browsing)
        // 随后真实上滑重新武装即可续页。
        let up = policy.handleScrolled(metrics(offsetY: 90, offsetDelta: -10, isUserScrolling: true, now: 21), pullOverscroll: 0)
        XCTAssertEqual(up, [.requestOlderHistory])
        XCTAssertEqual(policy.lastPrefetchAt, 21)
    }

    func testJumpHelpers() {
        var fromFollowing = HMChatScrollPolicy()
        let started = fromFollowing.noteJumpStarted()
        XCTAssertEqual(started, [.setFollowing(false)])
        XCTAssertEqual(fromFollowing.mode, .browsing)
        XCTAssertTrue(fromFollowing.showsJumpButton)

        var policy = browsingArmed()
        let jumpStart = policy.noteJumpStarted()
        XCTAssertEqual(jumpStart, [.setFollowing(false)])
        XCTAssertEqual(policy.mode, .browsing)
        XCTAssertFalse(policy.prefetchArmed)
        let stayed = policy.noteJumpEnded(atBottom: false)
        XCTAssertEqual(stayed, [])
        XCTAssertEqual(policy.mode, .browsing)
        let atBottom = policy.noteJumpEnded(atBottom: true)
        XCTAssertEqual(atBottom, [.setFollowing(true), .pinBottom])
        XCTAssertEqual(policy.mode, .following)
        XCTAssertFalse(policy.showsJumpButton)
    }

    // MARK: - 纯几何公式

    func testDistanceFromBottomFormula() {
        let mid = metrics(offsetY: 1180, contentHeight: 2000, boundsHeight: 800, insetBottom: 34, now: 0)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromBottom(mid), 54, accuracy: 0.0001)
        let bottom = metrics(offsetY: 1234, contentHeight: 2000, boundsHeight: 800, insetBottom: 34)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromBottom(bottom), 0, accuracy: 0.0001)
        let past = metrics(offsetY: 1300, contentHeight: 2000, boundsHeight: 800, insetBottom: 34)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromBottom(past), -66, accuracy: 0.0001)
        // insetTop 不参与距底公式（lookahead 用的是 offsetY + insetTop）。
        let withTop = metrics(offsetY: 1180, contentHeight: 2000, boundsHeight: 800, insetTop: 59, insetBottom: 34)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromBottom(withTop), 54, accuracy: 0.0001)
    }

    func testBottomOffsetYClampsToTopInset() {
        // 长内容：content + insetBottom - bounds。
        XCTAssertEqual(HMChatScrollPolicy.bottomOffsetY(contentHeight: 2000, boundsHeight: 800, insetBottom: 34, insetTop: 59), 1234)
        // 短内容：不低于 -insetTop。
        XCTAssertEqual(HMChatScrollPolicy.bottomOffsetY(contentHeight: 300, boundsHeight: 800, insetBottom: 34, insetTop: 59), -59)
        XCTAssertEqual(HMChatScrollPolicy.bottomOffsetY(contentHeight: 100, boundsHeight: 800, insetBottom: 0, insetTop: 0), 0)
        // 与 distanceFromBottom 自洽：贴底 offset 处距离为 0；偏移 20 → 距离 20。
        let atBottom = metrics(offsetY: 1234, contentHeight: 2000, boundsHeight: 800, insetTop: 59, insetBottom: 34)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromBottom(atBottom), 0, accuracy: 0.0001)
        let above = metrics(offsetY: 1214, contentHeight: 2000, boundsHeight: 800, insetTop: 59, insetBottom: 34)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromBottom(above), 20, accuracy: 0.0001)
    }

    func testShortContentTopInset() {
        // pinsToBottom：短内容顶部留白 = 视口底 - 内容高（至少 baseTopInset）。
        XCTAssertEqual(HMChatScrollPolicy.shortContentTopInset(contentHeight: 300, boundsHeight: 800, insetBottom: 0, baseTopInset: 56, pinsToBottom: true), 500)
        XCTAssertEqual(HMChatScrollPolicy.shortContentTopInset(contentHeight: 300, boundsHeight: 800, insetBottom: 100, baseTopInset: 56, pinsToBottom: true), 400)
        // 内容够长（或底部让位足够）：保持 baseTopInset。
        XCTAssertEqual(HMChatScrollPolicy.shortContentTopInset(contentHeight: 1000, boundsHeight: 800, insetBottom: 0, baseTopInset: 56, pinsToBottom: true), 56)
        XCTAssertEqual(HMChatScrollPolicy.shortContentTopInset(contentHeight: 300, boundsHeight: 800, insetBottom: 500, baseTopInset: 56, pinsToBottom: true), 56)
        // 不贴底（空态 / 非短内容）：恒为 baseTopInset。
        XCTAssertEqual(HMChatScrollPolicy.shortContentTopInset(contentHeight: 300, boundsHeight: 800, insetBottom: 0, baseTopInset: 56, pinsToBottom: false), 56)
    }

    func testJumpOffsetY() {
        // 目标行 content 坐标 1200；header 56 + 10pt 余量 → offset 1134。
        XCTAssertEqual(HMChatScrollPolicy.jumpOffsetY(frameMinY: 1200, topContentInset: 56, insetTop: 0), 1134)
        // 目标贴近内容顶：不超过内容最顶（-insetTop）。
        XCTAssertEqual(HMChatScrollPolicy.jumpOffsetY(frameMinY: 30, topContentInset: 56, insetTop: 0), 0)
        XCTAssertEqual(HMChatScrollPolicy.jumpOffsetY(frameMinY: 30, topContentInset: 56, insetTop: 59), -36)
        XCTAssertEqual(HMChatScrollPolicy.jumpOffsetY(frameMinY: 0, topContentInset: 56, insetTop: 59), -59)
        // headroom 可调（默认 10）。
        XCTAssertEqual(HMChatScrollPolicy.jumpOffsetY(frameMinY: 1200, topContentInset: 56, insetTop: 0, headroom: 12), 1132)
    }

    // MARK: - 顶部 gap 公式

    func testTopGapBasicTurnSpacing() {
        let items: [HMChatScrollPolicy.GapItem] = [
            .init(id: "u0", role: .user),
            .init(id: "a1", role: .assistant),
            .init(id: "u1", role: .user),
            .init(id: "a2", role: .assistant),
        ]
        // 首项 0；user→assistant = 16 + prevBottomExtra(4) = 20；assistant→user = 16 + curTopExtra(4) = 20。
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 0, in: items, firstUserID: "u0", lastUserID: "a2"), 0)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 1, in: items, firstUserID: "u0", lastUserID: "a2"), 20)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 2, in: items, firstUserID: "u0", lastUserID: "a2"), 20)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 3, in: items, firstUserID: "u0", lastUserID: "a2"), 20)
    }

    func testTopGapConsecutiveUsersIs24() {
        let items: [HMChatScrollPolicy.GapItem] = [
            .init(id: "u0", role: .user),
            .init(id: "u1", role: .user),
            .init(id: "u2", role: .user),
            .init(id: "a3", role: .assistant),
        ]
        // 连续 user：prev(user) +4 且 cur(user) +4 → 24；其后 assistant 为 16 + 4 = 20。
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 0, in: items, firstUserID: "u0", lastUserID: "a3"), 0)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 1, in: items, firstUserID: "u0", lastUserID: "a3"), 24)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 2, in: items, firstUserID: "u0", lastUserID: "a3"), 24)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 3, in: items, firstUserID: "u0", lastUserID: "a3"), 20)
    }

    func testTopGapChromeAndPlainRows() {
        // 普通 assistant→assistant：16。
        let plain: [HMChatScrollPolicy.GapItem] = [
            .init(id: "a0", role: .assistant),
            .init(id: "a1", role: .assistant),
            .init(id: "a2", role: .assistant),
        ]
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 1, in: plain, firstUserID: "a0", lastUserID: "a2"), 16)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 2, in: plain, firstUserID: "a0", lastUserID: "a2"), 16)

        // chrome（header / 分隔 / 尾部占位）不参与 user 额外 4pt；首项仍为 0。
        let mixed: [HMChatScrollPolicy.GapItem] = [
            .init(id: "c0", role: .chrome),
            .init(id: "u0", role: .user),
            .init(id: "a1", role: .assistant),
            .init(id: "c2", role: .chrome),
        ]
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 0, in: mixed, firstUserID: "c0", lastUserID: "c2"), 0)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 1, in: mixed, firstUserID: "c0", lastUserID: "c2"), 20) // cur user 非首行
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 2, in: mixed, firstUserID: "c0", lastUserID: "c2"), 20) // prev user
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 3, in: mixed, firstUserID: "c0", lastUserID: "c2"), 16)
    }

    func testTopGapBoundaryIDsAndNilDefaults() {
        let items: [HMChatScrollPolicy.GapItem] = [
            .init(id: "u0", role: .user),
            .init(id: "a1", role: .assistant),
            .init(id: "u1", role: .user),
            .init(id: "a2", role: .assistant),
        ]
        // nil 边界 = items.first / items.last：与显式传首末行 id 等价。
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 1, in: items), 20)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 2, in: items), 20)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 3, in: items), 20)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 1, in: items, firstUserID: "u0", lastUserID: "a2"),
                       HMChatScrollPolicy.topGapForItem(at: 1, in: items))
        // 边界 id 指向「最后一条 user 消息」（u1）时：u1 的 bottom extra 不加 → 其回复 a2 为 16。
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 3, in: items, firstUserID: "u0", lastUserID: "u1"), 16)
        // 自定义 flowGap / userExtra：assistant→user 仅 curTopExtra → 12 + 6 = 18。
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 2, in: items, flowGap: 12, userExtra: 6), 18)
        // 连续 user 且 firstUserID 指向第二个 user：curTopExtra 不加，只剩 prev 的 +4 → 20。
        let users: [HMChatScrollPolicy.GapItem] = [
            .init(id: "u0", role: .user),
            .init(id: "u1", role: .user),
        ]
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 1, in: users, firstUserID: "u1", lastUserID: "u1"), 20)
    }

    func testTopGapOutOfRangeAndEmpty() {
        let items: [HMChatScrollPolicy.GapItem] = [
            .init(id: "u0", role: .user),
            .init(id: "a1", role: .assistant),
        ]
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: -1, in: items), 0)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 2, in: items), 0)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 0, in: []), 0)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 3, in: []), 0)
    }

    // MARK: - 前插预补偿位移（build 137 真机“接近顶部卡一下”修复的纯函数）

    func testEstimatedPrependShiftCountsOnlyNewItemsBeforeAnchor() {
        let old = ["bar", "m1", "m2", "m3"]
        let new = ["bar", "m0a", "m0b", "m1", "m2", "m3"]
        // 锚在 m1：bar 已存在不计；m0a/m0b 为新增 → 2 × 120。
        XCTAssertEqual(HMChatScrollPolicy.estimatedPrependShift(oldIDs: old, newIDs: new, anchorID: "m1"), 240)
        // 锚在 m2：前面新增仍只有 m0a/m0b → 240（m1 是旧项，不计）。
        XCTAssertEqual(HMChatScrollPolicy.estimatedPrependShift(oldIDs: old, newIDs: new, anchorID: "m2"), 240)
        // 锚在首位 bar：其前无新增 → 0。
        XCTAssertEqual(HMChatScrollPolicy.estimatedPrependShift(oldIDs: old, newIDs: new, anchorID: "bar"), 0)
        // 锚在 m0a（新项）时也按它前面的新增计数（bar 旧、不计）→ 0。
        XCTAssertEqual(HMChatScrollPolicy.estimatedPrependShift(oldIDs: old, newIDs: new, anchorID: "m0a"), 0)
        // 第二次前插：前页的 m0a/m0b 已属旧项，不重复计入。
        let new2 = ["bar", "older", "m0a", "m0b", "m1", "m2", "m3"]
        XCTAssertEqual(HMChatScrollPolicy.estimatedPrependShift(oldIDs: new, newIDs: new2, anchorID: "m1"), 120)
    }

    func testEstimatedPrependShiftEdgeCasesAndCustomHeight() {
        // nil 锚 / 锚不在新列表中 / 无变化 / 空列表 → 0。
        XCTAssertEqual(HMChatScrollPolicy.estimatedPrependShift(oldIDs: ["a"], newIDs: ["x", "a"], anchorID: nil), 0)
        XCTAssertEqual(HMChatScrollPolicy.estimatedPrependShift(oldIDs: ["a"], newIDs: ["x", "a"], anchorID: "gone"), 0)
        XCTAssertEqual(HMChatScrollPolicy.estimatedPrependShift(oldIDs: ["a", "b"], newIDs: ["a", "b"], anchorID: "a"), 0)
        XCTAssertEqual(HMChatScrollPolicy.estimatedPrependShift(oldIDs: [], newIDs: [], anchorID: "a"), 0)
        // 新增前插包含新 chrome 行（historyBar）也按同一估算行高计入；自定义行高生效。
        XCTAssertEqual(HMChatScrollPolicy.estimatedPrependShift(
            oldIDs: ["m1", "m2"], newIDs: ["bar", "m0", "m1", "m2"], anchorID: "m1",
            estimatedRowHeight: 80
        ), 160)
        XCTAssertEqual(HMChatScrollPolicy.estimatedPrependShift(
            oldIDs: ["m1"], newIDs: ["m0", "m1"], anchorID: "m1"
        ), HMChatScrollPolicy.estimatedRowHeight)
    }

    // MARK: - 底部遮挡合成 / inset 变化 offset / indicator insets（build 137 底部回归修复）

    func testBottomObstructionSameSpaceAndFallbacks() {
        // build 137 回归复现：列表真实底 = root 底（852），列高 98（列顶 754）；旧 legacyGap 少算 34pt 为 64，
        // 新遮挡必须回到 98，不能被旧 gap 拉低。
        let fixed = HMChatScrollPolicy.bottomObstruction(
            rootHeight: 852, columnMinYInRoot: 754, columnHeight: 98, legacyGap: 64
        )
        XCTAssertEqual(fixed, 98, accuracy: 0.0001)
        XCTAssertNotEqual(fixed, 64)
        // 不变量：列表底（= root 底）− 遮挡 == 列顶（末条消息再扣 19pt 尾部余量，必在胶囊顶列顶+4 之上）。
        let lastMessageBottomInRoot = 852 - fixed - 19
        XCTAssertLessThan(lastMessageBottomInRoot, 754 + 4)

        // 列底比 root 底高 34pt（列底 818、列顶 720）的机型：root 底到列顶是 132，不少算底部 34pt。
        XCTAssertEqual(HMChatScrollPolicy.bottomObstruction(
            rootHeight: 852, columnMinYInRoot: 720, columnHeight: 98, legacyGap: 64
        ), 132, accuracy: 0.0001)

        // 回调乱序：列高已先到 98、minY 仍是旧值（对应高 58），max 兜底不取旧的 58。
        XCTAssertEqual(HMChatScrollPolicy.bottomObstruction(
            rootHeight: 852, columnMinYInRoot: 794, columnHeight: 98, legacyGap: 58
        ), 98, accuracy: 0.0001)

        // 几何未就绪兜底：优先列高与 legacyGap 的较大者；全 0 / 负输入安全归 0。
        XCTAssertEqual(HMChatScrollPolicy.bottomObstruction(
            rootHeight: 0, columnMinYInRoot: -1, columnHeight: 98, legacyGap: 64
        ), 98, accuracy: 0.0001)
        XCTAssertEqual(HMChatScrollPolicy.bottomObstruction(
            rootHeight: 852, columnMinYInRoot: -1, columnHeight: 0, legacyGap: 64
        ), 64, accuracy: 0.0001)
        XCTAssertEqual(HMChatScrollPolicy.bottomObstruction(
            rootHeight: 0, columnMinYInRoot: -1, columnHeight: 0, legacyGap: 0
        ), 0)
    }

    func testOffsetAfterBottomInsetChangeModes() {
        let contentHeight: CGFloat = 2000
        let boundsHeight: CGFloat = 852
        let insetTop: CGFloat = 68
        let oldInset: CGFloat = 64
        let newInset: CGFloat = 98 // Δ = 34
        let oldBottomOffset = HMChatScrollPolicy.bottomOffsetY(
            contentHeight: contentHeight, boundsHeight: boundsHeight, insetBottom: oldInset, insetTop: insetTop
        )
        let newBottomOffset = HMChatScrollPolicy.bottomOffsetY(
            contentHeight: contentHeight, boundsHeight: boundsHeight, insetBottom: newInset, insetTop: insetTop
        )

        // 1) following：无论原位置在哪都直接贴新底。
        let followingTarget = HMChatScrollPolicy.offsetAfterBottomInsetChange(
            oldOffsetY: oldBottomOffset, oldInsetBottom: oldInset, newInsetBottom: newInset,
            contentHeight: contentHeight, boundsHeight: boundsHeight, insetTop: insetTop, isFollowing: true
        )
        XCTAssertEqual(followingTarget, newBottomOffset, accuracy: 0.0001)

        // 2) 原在近底（恰好贴底）但非 following：补偿 Δ=34，内容底仍落在新遮挡边界上（不被列高增长盖住）。
        let nearBottomTarget = HMChatScrollPolicy.offsetAfterBottomInsetChange(
            oldOffsetY: oldBottomOffset, oldInsetBottom: oldInset, newInsetBottom: newInset,
            contentHeight: contentHeight, boundsHeight: boundsHeight, insetTop: insetTop, isFollowing: false
        )
        XCTAssertEqual(nearBottomTarget, newBottomOffset, accuracy: 0.0001)
        XCTAssertEqual(contentHeight - nearBottomTarget, boundsHeight - newInset, accuracy: 0.0001)

        // 2b) 近底 10pt（≤25）非 following：保持相对列顶间距不被 34pt 顶下去。
        let slightlyAbove = oldBottomOffset - 10
        let nearTarget = HMChatScrollPolicy.offsetAfterBottomInsetChange(
            oldOffsetY: slightlyAbove, oldInsetBottom: oldInset, newInsetBottom: newInset,
            contentHeight: contentHeight, boundsHeight: boundsHeight, insetTop: insetTop, isFollowing: false
        )
        XCTAssertEqual(nearTarget, min(slightlyAbove + 34, newBottomOffset), accuracy: 0.0001)

        // 3) 阅读历史中段（距底 > 25pt）：offset 不动。
        let browsingOffset = oldBottomOffset - 400
        XCTAssertEqual(HMChatScrollPolicy.offsetAfterBottomInsetChange(
            oldOffsetY: browsingOffset, oldInsetBottom: oldInset, newInsetBottom: newInset,
            contentHeight: contentHeight, boundsHeight: boundsHeight, insetTop: insetTop, isFollowing: false
        ), browsingOffset)

        // 4) 短内容 inset 增大仍不低于 -insetTop。
        XCTAssertEqual(HMChatScrollPolicy.offsetAfterBottomInsetChange(
            oldOffsetY: -insetTop, oldInsetBottom: 64, newInsetBottom: 200,
            contentHeight: 100, boundsHeight: boundsHeight, insetTop: insetTop, isFollowing: true
        ), -insetTop)
    }

    func testShortContentBottomNeverCrossesBottomInsetBoundary() {
        let boundsHeight: CGFloat = 800
        let baseTop: CGFloat = 68
        for insetBottom in [CGFloat(64), CGFloat(98), CGFloat(132)] {
            for contentHeight in [CGFloat(0), CGFloat(50), CGFloat(300), CGFloat(600), CGFloat(640), CGFloat(1000), CGFloat(2000)] {
                let topInset = HMChatScrollPolicy.shortContentTopInset(
                    contentHeight: contentHeight, boundsHeight: boundsHeight,
                    insetBottom: insetBottom, baseTopInset: baseTop, pinsToBottom: true
                )
                let offset = HMChatScrollPolicy.bottomOffsetY(
                    contentHeight: contentHeight, boundsHeight: boundsHeight,
                    insetBottom: insetBottom, insetTop: topInset
                )
                // 内容底在列表本地坐标为 contentHeight - offset，不得越过 boundsHeight - insetBottom（遮挡列顶）。
                XCTAssertLessThanOrEqual(
                    contentHeight - offset, boundsHeight - insetBottom + 0.5,
                    "C=\(contentHeight), insetB=\(insetBottom), top=\(topInset), offset=\(offset)"
                )
            }
        }
    }

    func testVerticalScrollIndicatorInsetsRule() {
        // 正常：top 固定 baseTopInset（68），bottom 等于遮挡（98）；轨道底 = 852 - 98，与内容底线重合。
        let normal = HMChatScrollPolicy.verticalScrollIndicatorInsets(
            baseTopInset: 68, obstruction: 98, boundsHeight: 852
        )
        XCTAssertEqual(normal.top, 68, accuracy: 0.0001)
        XCTAssertEqual(normal.bottom, 98, accuracy: 0.0001)
        XCTAssertEqual(852 - normal.bottom, 852 - 98, accuracy: 0.0001)

        // 横屏/动态大字极端列高：夹紧 bottom 保证轨道长度至少 minTrackLength，不为负、不翻转。
        let tight = HMChatScrollPolicy.verticalScrollIndicatorInsets(
            baseTopInset: 68, obstruction: 350, boundsHeight: 390, minTrackLength: 80
        )
        XCTAssertEqual(tight.bottom, 242, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(390 - tight.top - tight.bottom, 80 - 0.0001)

        // 负输入安全归 0；bounds 未就绪仍返回非负原值。
        let negative = HMChatScrollPolicy.verticalScrollIndicatorInsets(
            baseTopInset: -10, obstruction: -20, boundsHeight: 0
        )
        XCTAssertEqual(negative.top, 0)
        XCTAssertEqual(negative.bottom, 0)
    }

    // MARK: - idle repaint 守卫与跨 cell 高度缓存判定（build 138 性能第二批）

    func testIdleRepaintGuardModesAndSpecificBlockers() {
        // 非滚动 idle（无论 following 还是 browsing）：允许运行。
        XCTAssertTrue(HMChatScrollPolicy.shouldRunIdleRepaint(
            isUserScrollingActive: false, isProgrammaticScrollAnimating: false, isJumping: false))
        // 显式构造 browsing policy：idle 可运行，但 browsing + 拖动/惯性滚动必须 false（修 `||` 优先级 bug）。
        var policy = HMChatScrollPolicy()
        _ = policy.handleDragBegan(metrics(offsetY: 3000, isUserScrolling: true, now: 1))
        XCTAssertEqual(policy.mode, .browsing)
        XCTAssertTrue(HMChatScrollPolicy.shouldRunIdleRepaint(
            isUserScrollingActive: false, isProgrammaticScrollAnimating: false, isJumping: false))
        XCTAssertFalse(HMChatScrollPolicy.shouldRunIdleRepaint(
            isUserScrollingActive: true, isProgrammaticScrollAnimating: false, isJumping: false))
        // 程序化滚动 / 跳转 / pending prepend 单独存在时也必须 false。
        XCTAssertFalse(HMChatScrollPolicy.shouldRunIdleRepaint(
            isUserScrollingActive: false, isProgrammaticScrollAnimating: true, isJumping: false))
        XCTAssertFalse(HMChatScrollPolicy.shouldRunIdleRepaint(
            isUserScrollingActive: false, isProgrammaticScrollAnimating: false, isJumping: true))
        XCTAssertFalse(HMChatScrollPolicy.shouldRunIdleRepaint(
            isUserScrollingActive: false, isProgrammaticScrollAnimating: false, isJumping: false, hasPendingPrepend: true))
    }

    func testIdleRepaintGuardExhaustiveCombinations() {
        let flags = [false, true]
        var count = 0
        for a in flags {
            for b in flags {
                for c in flags {
                    for d in flags {
                        count += 1
                        XCTAssertEqual(
                            HMChatScrollPolicy.shouldRunIdleRepaint(
                                isUserScrollingActive: a,
                                isProgrammaticScrollAnimating: b,
                                isJumping: c,
                                hasPendingPrepend: d
                            ),
                            !(a || b || c || d),
                            "a=\(a), b=\(b), c=\(c), d=\(d)"
                        )
                    }
                }
            }
        }
        XCTAssertEqual(count, 16)
    }

    func testCachedRowHeightReuseRules() {
        XCTAssertEqual(HMChatScrollPolicy.rowHeightCacheMaxEntries, 240)
        XCTAssertLessThan(HMChatScrollPolicy.rowHeightCachePruneTarget, HMChatScrollPolicy.rowHeightCacheMaxEntries)
        XCTAssertGreaterThan(HMChatScrollPolicy.rowHeightCachePruneTarget, 0)
        // 完全匹配：命中（含 0.49pt 宽度容差内）。
        XCTAssertTrue(HMChatScrollPolicy.shouldReuseCachedRowHeight(
            entryWidth: 393, offeredWidth: 393, entryEpoch: "e1", currentEpoch: "e1",
            tokenMatches: true, topGapMatches: true))
        XCTAssertTrue(HMChatScrollPolicy.shouldReuseCachedRowHeight(
            entryWidth: 393, offeredWidth: 393.49, entryEpoch: "e1", currentEpoch: "e1",
            tokenMatches: true, topGapMatches: true))
        // 宽度差 ≥0.5 或 offeredWidth ≤ 0：不命中。
        XCTAssertFalse(HMChatScrollPolicy.shouldReuseCachedRowHeight(
            entryWidth: 393, offeredWidth: 393.5, entryEpoch: "e1", currentEpoch: "e1",
            tokenMatches: true, topGapMatches: true))
        XCTAssertFalse(HMChatScrollPolicy.shouldReuseCachedRowHeight(
            entryWidth: 393, offeredWidth: 0, entryEpoch: "e1", currentEpoch: "e1",
            tokenMatches: true, topGapMatches: true))
        // epoch（字号/Dynamic Type/工作过程设置等）变化：不命中。
        XCTAssertFalse(HMChatScrollPolicy.shouldReuseCachedRowHeight(
            entryWidth: 393, offeredWidth: 393, entryEpoch: "e1", currentEpoch: "e2",
            tokenMatches: true, topGapMatches: true))
        // diffToken 或 topGap 不一致：不命中。
        XCTAssertFalse(HMChatScrollPolicy.shouldReuseCachedRowHeight(
            entryWidth: 393, offeredWidth: 393, entryEpoch: "e1", currentEpoch: "e1",
            tokenMatches: false, topGapMatches: true))
        XCTAssertFalse(HMChatScrollPolicy.shouldReuseCachedRowHeight(
            entryWidth: 393, offeredWidth: 393, entryEpoch: "e1", currentEpoch: "e1",
            tokenMatches: true, topGapMatches: false))
    }
}
