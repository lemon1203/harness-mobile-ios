import Foundation
// check.py 的 import 白名单不含 XCTest（同其他纯逻辑测试）：`@preconcurrency import` 合法（SE-0337）。
// unhosted 测试直接编译 HMChatTimelinePolicy.swift（Foundation-only），无需 import HarnessMobile / UIKit。
@preconcurrency import XCTest

/// HMChatScrollPolicy（build 140 flipped UITableView 语义）纯状态机 + 纯几何测试。
final class HMChatTimelinePolicyTests: XCTestCase {
    // 默认 fixture：内容 8000、视口 1000、table insetTop=100（视觉底遮挡）、insetBottom=80（视觉顶 header）。
    // 统一贴底 bottomOffsetY = -insetTop - 1 = -101，maxOffset = 8000 + 80 - 1000 = 7080；lookahead = 10000（10 屏覆盖本夹具可滚动区）。
    private func metrics(offsetY: CGFloat = -101,
                         contentHeight: CGFloat = 8000,
                         boundsHeight: CGFloat = 1000,
                         insetTop: CGFloat = 100,
                         insetBottom: CGFloat = 80,
                         offsetDelta: CGFloat = 0,
                         isUserScrolling: Bool = false,
                         isUserTracking: Bool = false,
                         canLoadOlder: Bool = true,
                         isJumping: Bool = false,
                         isInitialLanding: Bool = false,
                         prefetchArmed: Bool = false,
                         now: TimeInterval = 0,
                         followBottomOffsetY: CGFloat? = nil) -> HMChatScrollPolicy.Metrics {
        HMChatScrollPolicy.Metrics(
            offsetY: offsetY, contentHeight: contentHeight, boundsHeight: boundsHeight,
            insetTop: insetTop, insetBottom: insetBottom, offsetDelta: offsetDelta,
            isUserScrolling: isUserScrolling, isUserTracking: isUserTracking,
            canLoadOlder: canLoadOlder, isJumping: isJumping, isInitialLanding: isInitialLanding,
            prefetchArmed: prefetchArmed, now: now, followBottomOffsetY: followBottomOffsetY
        )
    }

    /// browsing + 已真实向视觉顶滚动武装（canLoadOlder=false 隔离预取触发，保持 lastPrefetchAt=0 供各用例自测节流）。
    private func browsingArmedOutsideRunway(now: TimeInterval = 0) -> HMChatScrollPolicy {
        var policy = HMChatScrollPolicy()
        _ = policy.handleDragBegan(metrics(offsetY: 400, isUserScrolling: true, isUserTracking: true, now: now))
        _ = policy.handleScrolled(
            metrics(offsetY: 800, offsetDelta: 400, isUserScrolling: true, isUserTracking: true, canLoadOlder: false, now: now),
            pullOverscroll: 0
        )
        return policy
    }

    // MARK: - 常量、距底/距顶、短内容、inset

    func testDefaultsAndThresholds() {
        let policy = HMChatScrollPolicy()
        XCTAssertEqual(policy.mode, .following)
        XCTAssertFalse(policy.showsJumpButton)
        XCTAssertFalse(policy.pullArmed)
        XCTAssertFalse(policy.prefetchArmed)
        XCTAssertFalse(policy.canAutoPrefetch)
        XCTAssertEqual(policy.emptyStreak, 0)
        XCTAssertFalse(policy.prefetchPaused)
        XCTAssertFalse(policy.reachedOldest)
        XCTAssertEqual(HMChatScrollPolicy.bottomThreshold, 25)
        XCTAssertEqual(HMChatScrollPolicy.prefetchLookaheadScreens, 10)
        XCTAssertEqual(HMChatScrollPolicy.estimatedRowHeight, 120)
        XCTAssertEqual(HMChatScrollPolicy.prefetchMinInterval, 0.20)
        XCTAssertEqual(HMChatScrollPolicy.prefetchPageLimit, 8)
        XCTAssertEqual(HMChatScrollPolicy.prefetchEmptyBackoff, 1.2)
        XCTAssertEqual(HMChatScrollPolicy.manualPullThreshold, 56)
        XCTAssertEqual(HMChatScrollPolicy.prefetchEmptyPageLimit, 2)
        verifyFollowBottomOffsetYContract()
    }

    /// 方案 B 的 followBottomOffsetY（effective bottom）与 10 屏跑道纯逻辑校验（挂在现有方法下保持用例总数不变）。
    private func verifyFollowBottomOffsetYContract() {
        // 默认 nil 保持 141 fallback 旧行为（bottomOffsetY=-101）。
        XCTAssertNil(metrics().followBottomOffsetY)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromBottom(metrics(offsetY: -76)), 25, accuracy: 0.0001)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromBottom(metrics(offsetY: -75)), 26, accuracy: 0.0001)
        // 非 nil 时用 followBottomOffsetY（199 = bottomOffsetY + 300）替代 legacy bottomOffsetY。
        XCTAssertEqual(HMChatScrollPolicy.distanceFromBottom(metrics(offsetY: 199, followBottomOffsetY: 199)), 0, accuracy: 0.0001)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromBottom(metrics(offsetY: 224, followBottomOffsetY: 199)), 25, accuracy: 0.0001)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromBottom(metrics(offsetY: 100, followBottomOffsetY: 199)), -99, accuracy: 0.0001)

        // 距 effective bottom 25pt 仍跟随；26pt 离开跟随，只有在 10 屏跑道内才同时预取。
        var within = HMChatScrollPolicy(), inside = HMChatScrollPolicy(), outside = HMChatScrollPolicy()
        XCTAssertEqual(within.handleScrolled(metrics(offsetY: 224, offsetDelta: 10, isUserScrolling: true, followBottomOffsetY: 199)), [])
        XCTAssertEqual(within.mode, .following)
        var crossing = metrics(offsetY: 225, offsetDelta: 30, isUserScrolling: true, followBottomOffsetY: 199)
        XCTAssertEqual(inside.handleScrolled(crossing), [.setFollowing(false), .requestOlderHistory])
        crossing.contentHeight = 20000
        XCTAssertEqual(outside.handleScrolled(crossing), [.setFollowing(false)])
        XCTAssertEqual(outside.mode, .browsing)

        // browsing 回到 effective bottom 25pt 内恢复 following；settled 阈值同样相对 effective bottom。
        var back = browsingArmedOutsideRunway()
        XCTAssertEqual(back.handleScrolled(metrics(offsetY: 224, offsetDelta: -50, isUserScrolling: true, followBottomOffsetY: 199)), [.setFollowing(true)])
        var settledBrowse = browsingArmedOutsideRunway()
        XCTAssertEqual(settledBrowse.handleSettled(metrics(offsetY: 224, followBottomOffsetY: 199)), [.setFollowing(true), .pinBottom])
        var settledFollow = HMChatScrollPolicy()
        XCTAssertEqual(settledFollow.handleSettled(metrics(offsetY: 199, followBottomOffsetY: 199)), [])
        XCTAssertEqual(settledFollow.handleSettled(metrics(offsetY: 204, followBottomOffsetY: 199)), [.pinBottom])
        XCTAssertEqual(settledFollow.handleSettled(metrics(offsetY: -101, followBottomOffsetY: 199)), [.pinBottom])

        // resumeFollowFromButton / 预取 distanceFromBottom 门控都走 followBottomOffsetY。
        var resume = browsingArmedOutsideRunway()
        XCTAssertEqual(resume.resumeFollowFromButton(metrics(offsetY: 500, followBottomOffsetY: 199)), [.setFollowing(true), .pinBottom])
        let prefetch = browsingArmedOutsideRunway()
        XCTAssertNil(prefetch.prefetchDelay(metrics(offsetY: 224, followBottomOffsetY: 199)))
        XCTAssertEqual(prefetch.prefetchDelay(metrics(offsetY: 225, followBottomOffsetY: 199)), 0)

        // 10 屏跑道数值边界（contentHeight=20000 → maxOffset=19080，跑道 10000，边界 offset=9080）。
        var exact10 = browsingArmedOutsideRunway()
        XCTAssertEqual(exact10.handleScrolled(metrics(offsetY: 9080, contentHeight: 20000, now: 10)), [.requestOlderHistory])
        var outside10 = browsingArmedOutsideRunway()
        XCTAssertEqual(outside10.handleScrolled(metrics(offsetY: 9079.5, contentHeight: 20000, now: 10)), [])
    }

    func testFlippedDistanceFromBottomAndTop() {
        // 贴底：bottomOffsetY(100) = -100 - 1 = -101（比几何 -insetTop 再退 1pt 保证状态栏回调出口）。
        let bottom = metrics(offsetY: -101)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromBottom(bottom), 0, accuracy: 0.0001)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromBottom(offsetY: -101, insetTop: 100), 0)
        // maxOffset=7080，distanceFromTop = 7080 - (-101) = 7181。
        XCTAssertEqual(HMChatScrollPolicy.distanceFromTop(bottom), 7181, accuracy: 0.0001)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromTop(offsetY: -101, contentHeight: 8000,
                                                         boundsHeight: 1000, insetTop: 100, insetBottom: 80), 7181)
        // 向视觉顶（更早）移动：offset 增大，距底增大、距顶减小。
        let away = metrics(offsetY: 100)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromBottom(away), 201, accuracy: 0.0001)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromTop(away), 6980, accuracy: 0.0001)
        // 视觉顶：offset = maxOffset = 7080。
        let top = metrics(offsetY: 7080)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromTop(top), 0, accuracy: 0.0001)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromBottom(top), 7181, accuracy: 0.0001)
        XCTAssertEqual(HMChatScrollPolicy.bottomOffsetY(insetTop: 100), -101)
    }

    func testMaxOffsetShortContentEqualsBottomOffset() {
        // 短内容：content 200 + header 68 - bounds 800 = -532 < bottomOffsetY(-121) → maxOffset 取 -121。
        let maxY = HMChatScrollPolicy.maxOffsetY(contentHeight: 200, boundsHeight: 800, insetTop: 120, insetBottom: 68)
        XCTAssertEqual(maxY, -121, accuracy: 0.0001)
        XCTAssertEqual(maxY, HMChatScrollPolicy.bottomOffsetY(insetTop: 120))
        XCTAssertEqual(HMChatScrollPolicy.distanceFromTop(offsetY: -121, contentHeight: 200,
                                                         boundsHeight: 800, insetTop: 120, insetBottom: 68), 0)
        XCTAssertEqual(HMChatScrollPolicy.pullOverscroll(offsetY: -121, contentHeight: 200,
                                                        boundsHeight: 800, insetTop: 120, insetBottom: 68), 0)
    }

    func testZeroInsetBottomOffsetKeepsStatusBarTapExit() {
        XCTAssertEqual(HMChatScrollPolicy.bottomOffsetY(insetTop: 0), -1)
        XCTAssertEqual(HMChatScrollPolicy.bottomOffsetY(insetTop: 98), -99)
        XCTAssertEqual(HMChatScrollPolicy.bottomOffsetY(insetTop: 100), -101)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromBottom(offsetY: -1, insetTop: 0), 0)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromBottom(offsetY: -101, insetTop: 100), 0)
        XCTAssertTrue(HMChatScrollPolicy.isAtBottom(offsetY: -101, insetTop: 100))
        XCTAssertTrue(HMChatScrollPolicy.isAtBottom(offsetY: -1, insetTop: 0))
        // 贴底下界统一为 bottomOffsetY（比 -insetTop 低 1pt），不会被 clamp 拉回 -insetTop。
        XCTAssertEqual(HMChatScrollPolicy.clampedOffset(-1, contentHeight: 8000, boundsHeight: 1000,
                                                       insetTop: 0, insetBottom: 60), -1)
        XCTAssertEqual(HMChatScrollPolicy.clampedOffset(-50, contentHeight: 8000, boundsHeight: 1000,
                                                       insetTop: 0, insetBottom: 60), -1)
        // 短内容 insetTop=0：maxOffset 也收敛到 -1。
        XCTAssertEqual(HMChatScrollPolicy.maxOffsetY(contentHeight: 200, boundsHeight: 800,
                                                    insetTop: 0, insetBottom: 60), -1)
        // insetTop 0 ↔ 100 切换时 following 精确贴新底点（真实贴底输入）。
        XCTAssertEqual(HMChatScrollPolicy.offsetAfterBottomInsetChange(
            oldOffsetY: -101, oldInsetTop: 100, newInsetTop: 0,
            contentHeight: 5000, boundsHeight: 852, insetBottom: 68, isFollowing: true
        ), -1)
        XCTAssertEqual(HMChatScrollPolicy.offsetAfterBottomInsetChange(
            oldOffsetY: -1, oldInsetTop: 0, newInsetTop: 100,
            contentHeight: 5000, boundsHeight: 852, insetBottom: 68, isFollowing: true
        ), -101)
    }

    func testPullOverscrollFormula() {
        // 正常内容：offset 超过 maxOffset 7080 才计 pullOverscroll。
        XCTAssertEqual(HMChatScrollPolicy.pullOverscroll(offsetY: 7140, contentHeight: 8000,
                                                        boundsHeight: 1000, insetTop: 100, insetBottom: 80), 60)
        XCTAssertEqual(HMChatScrollPolicy.pullOverscroll(offsetY: 7000, contentHeight: 8000,
                                                        boundsHeight: 1000, insetTop: 100, insetBottom: 80), 0)
        // 短内容：maxOffset=-121，offset=-50 时越过视觉顶距离为 -50 - (-121) = 71。
        XCTAssertEqual(HMChatScrollPolicy.pullOverscroll(offsetY: -50, contentHeight: 200,
                                                        boundsHeight: 800, insetTop: 120, insetBottom: 68), 71)
    }

    func testClampedOffsetBounds() {
        XCTAssertEqual(HMChatScrollPolicy.clampedOffset(-500, contentHeight: 8000, boundsHeight: 1000,
                                                       insetTop: 100, insetBottom: 80), -101)
        XCTAssertEqual(HMChatScrollPolicy.clampedOffset(9000, contentHeight: 8000, boundsHeight: 1000,
                                                       insetTop: 100, insetBottom: 80), 7080)
        // 短内容下界=上界=-121，任意输入收敛到 -121。
        XCTAssertEqual(HMChatScrollPolicy.clampedOffset(50, contentHeight: 200, boundsHeight: 800,
                                                       insetTop: 120, insetBottom: 68), -121)
        XCTAssertEqual(HMChatScrollPolicy.clampedOffset(-300, contentHeight: 200, boundsHeight: 800,
                                                       insetTop: 120, insetBottom: 68), -121)
    }

    func testOffsetAfterBottomInsetChangeFlippedSign() {
        // bottomObstruction（table contentInset.top）增大 Δ=34：贴底 bottomOffsetY 从 -65 变为 -99（减少 Δ）。
        // 屏幕视觉 y = offset + H - localY，offset 减 34 使内容同步上移 34 避开升高的 composer。
        let target = HMChatScrollPolicy.offsetAfterBottomInsetChange(
            oldOffsetY: -65, oldInsetTop: 64, newInsetTop: 98,
            contentHeight: 5000, boundsHeight: 852, insetBottom: 68, isFollowing: true
        )
        XCTAssertEqual(target, -99, accuracy: 0.0001)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromBottom(offsetY: target, insetTop: 98), 0)

        // 近底 browsing（距底 +10pt，offset = -65 + 10 = -55）保持距底距离不变：new offset=-89，new distance=-89-(-99)=10。
        let near = HMChatScrollPolicy.offsetAfterBottomInsetChange(
            oldOffsetY: -55, oldInsetTop: 64, newInsetTop: 98,
            contentHeight: 5000, boundsHeight: 852, insetBottom: 68, isFollowing: false
        )
        XCTAssertEqual(near, -89, accuracy: 0.0001)
        XCTAssertEqual(HMChatScrollPolicy.distanceFromBottom(offsetY: near, insetTop: 98), 10, accuracy: 0.0001)

        // 阅读中段（距底 >25）：offset 不变，内容屏幕位置不动。
        XCTAssertEqual(HMChatScrollPolicy.offsetAfterBottomInsetChange(
            oldOffsetY: 500, oldInsetTop: 64, newInsetTop: 98,
            contentHeight: 5000, boundsHeight: 852, insetBottom: 68, isFollowing: false
        ), 500)
    }

    func testVerticalScrollIndicatorInsetsFlipped() {
        let normal = HMChatScrollPolicy.verticalScrollIndicatorInsets(
            bottomObstruction: 98, headerInset: 68, boundsHeight: 852
        )
        XCTAssertEqual(normal.top, 98, accuracy: 0.0001)
        XCTAssertEqual(normal.bottom, 68, accuracy: 0.0001)

        let tight = HMChatScrollPolicy.verticalScrollIndicatorInsets(
            bottomObstruction: 350, headerInset: 68, boundsHeight: 390, minTrackLength: 80
        )
        XCTAssertEqual(tight.top, 242, accuracy: 0.0001)
        XCTAssertEqual(390 - tight.top - tight.bottom, 80, accuracy: 0.0001)
    }

    // MARK: - follow / browse 阈值与方向

    func testDragBeganEntersBrowsingImmediatelyAtBottom() {
        var policy = HMChatScrollPolicy()
        let commands = policy.handleDragBegan(metrics(offsetY: -101, isUserScrolling: true, isUserTracking: true, now: 1))
        XCTAssertEqual(commands, [.setFollowing(false)])
        XCTAssertEqual(policy.mode, .browsing)
        XCTAssertTrue(policy.showsJumpButton)
        XCTAssertFalse(policy.prefetchArmed)
    }

    func testTowardVisualTopOffsetIncreaseLeavesFollowingBeyond25() {
        var policy = HMChatScrollPolicy()
        // 向视觉顶移动 200pt，距底 201 > 25；距顶 19,080 - 100 = 18,980pt，跑道外只武装不请求。
        let m = metrics(offsetY: 100, contentHeight: 20000, offsetDelta: 200, isUserScrolling: true, isUserTracking: true, now: 1)
        XCTAssertEqual(policy.handleScrolled(m), [.setFollowing(false)])
        XCTAssertEqual(policy.mode, .browsing)
        XCTAssertTrue(policy.prefetchArmed)
        XCTAssertTrue(policy.canAutoPrefetch)
    }

    func testUpwardTowardTopWithin25KeepsFollowing() {
        var policy = HMChatScrollPolicy()
        // 距底 10pt（贴底 -101 + 10 = -91）→ 仍 following，handleScrolled 不 pin；停稳距底 10>0.5 补一次 pin。
        let commands = policy.handleScrolled(
            metrics(offsetY: -91, offsetDelta: 10, isUserScrolling: true, isUserTracking: true, now: 1)
        )
        XCTAssertEqual(commands, [])
        XCTAssertEqual(policy.mode, .following)
        let settled = policy.handleSettled(metrics(offsetY: -91, now: 1.2))
        XCTAssertEqual(settled, [.pinBottom])
        XCTAssertEqual(policy.mode, .following)
    }

    func testBrowsingScrollTowardBottomWithin25RestoresFollowingWithoutHardPin() {
        var policy = browsingArmedOutsideRunway()
        // 向视觉底（更新）滚动：offsetDelta < 0；offset = -101 + 25 = -76 → 距底 25（边界含等号）。
        let commands = policy.handleScrolled(
            metrics(offsetY: -76, offsetDelta: -200, isUserScrolling: true, isUserTracking: true, now: 2)
        )
        XCTAssertEqual(commands, [.setFollowing(true)])
        XCTAssertEqual(policy.mode, .following)
        XCTAssertFalse(policy.showsJumpButton)
        XCTAssertFalse(policy.prefetchArmed)

        // 距底 26pt（offset=-75）仍 browsing。
        var above = browsingArmedOutsideRunway()
        let stay = above.handleScrolled(
            metrics(offsetY: -75, offsetDelta: -100, isUserScrolling: true, isUserTracking: true, canLoadOlder: false, now: 2)
        )
        XCTAssertEqual(stay, [])
        XCTAssertEqual(above.mode, .browsing)
    }

    func testProgrammaticScrollDoesNotChangeModeOrArm() {
        var policy = HMChatScrollPolicy()
        let up = policy.handleScrolled(metrics(offsetY: 1000, offsetDelta: 1100, isUserScrolling: false, now: 1))
        XCTAssertEqual(up, [])
        XCTAssertEqual(policy.mode, .following)
        XCTAssertFalse(policy.prefetchArmed)

        var browse = browsingArmedOutsideRunway()
        let down = browse.handleScrolled(metrics(offsetY: -100, offsetDelta: -4000, isUserScrolling: false, now: 2))
        XCTAssertEqual(down, [])
        XCTAssertEqual(browse.mode, .browsing)
    }

    func testJumpingBlocksScrolledSettledAndPull() {
        var following = HMChatScrollPolicy()
        XCTAssertEqual(following.handleScrolled(
            metrics(offsetY: 100, offsetDelta: 200, isUserScrolling: true, isJumping: true, now: 1)
        ), [])
        XCTAssertEqual(following.mode, .following)

        var browse = browsingArmedOutsideRunway()
        XCTAssertEqual(browse.handleScrolled(
            metrics(offsetY: 7080, offsetDelta: 100, isUserScrolling: true, isUserTracking: true, isJumping: true, now: 2),
            pullOverscroll: 80
        ), [])
        XCTAssertEqual(browse.handleSettled(metrics(offsetY: 100, isJumping: true, now: 2.1)), [])
        XCTAssertEqual(browse.mode, .browsing)
    }

    func testHandleSettledFollowingPinsOnlyWhenDriftedBeyondEpsilon() {
        var policy = HMChatScrollPolicy()
        XCTAssertEqual(policy.handleSettled(metrics(offsetY: -101, now: 1)), [])
        XCTAssertEqual(policy.handleSettled(metrics(offsetY: -100.7, now: 2)), [])
        XCTAssertEqual(policy.handleSettled(metrics(offsetY: -95, now: 3)), [.pinBottom])
        XCTAssertEqual(policy.handleSettled(metrics(offsetY: -110, now: 4)), [.pinBottom])
        XCTAssertEqual(policy.mode, .following)
    }

    func testHandleSettledBrowsingAtBottomRestoresFollowAndPins() {
        for distance in [CGFloat(25), 0, -3] {
            var policy = browsingArmedOutsideRunway()
            // 统一贴底 bottomOffsetY=-101；目标 offset = -101 + distance。
            let commands = policy.handleSettled(metrics(offsetY: -101 + distance, now: 5))
            XCTAssertEqual(commands, [.setFollowing(true), .pinBottom], "distance=\(distance)")
            XCTAssertEqual(policy.mode, .following)
        }
    }

    func testHandleSettledBrowsingFarFromBottomStaysBrowsing() {
        var policy = browsingArmedOutsideRunway()
        // 10 屏跑道下 offset=800（距顶 6280 < 10000）已在跑道内：canLoadOlder=false 隔离预取时不写 offset。
        let commands = policy.handleSettled(metrics(offsetY: 800, canLoadOlder: false, now: 5))
        XCTAssertEqual(commands, [])
        XCTAssertEqual(policy.mode, .browsing)
        XCTAssertTrue(policy.showsJumpButton)
        XCTAssertTrue(policy.prefetchArmed)
        // 允许加载时停稳在 10 屏跑道内触发续页补跑道，但仍保持 browsing。
        var refill = browsingArmedOutsideRunway()
        XCTAssertEqual(refill.handleSettled(metrics(offsetY: 800, now: 5)), [.requestOlderHistory])
        XCTAssertEqual(refill.mode, .browsing)
    }

    func testInsetChangedAndContentAppliedFollowRules() {
        var following = HMChatScrollPolicy()
        XCTAssertEqual(following.handleInsetChanged(oldInsetTop: 64, newInsetTop: 120), [.pinBottom])
        XCTAssertEqual(following.handleContentApplied(anchorDelta: 30), [.pinBottom])

        var browsing = browsingArmedOutsideRunway()
        XCTAssertEqual(browsing.handleInsetChanged(oldInsetTop: 64, newInsetTop: 120), [])
        XCTAssertEqual(browsing.handleContentApplied(anchorDelta: -30), [])
        XCTAssertEqual(browsing.mode, .browsing)
    }

    func testResumeFollowAndSessionReset() {
        var policy = browsingArmedOutsideRunway(now: 5)
        _ = policy.handleScrolled(
            metrics(offsetY: 7160, isUserTracking: true, now: 6), pullOverscroll: 80
        )
        XCTAssertTrue(policy.pullArmed)
        let resumed = policy.resumeFollowFromButton(metrics(offsetY: 100, now: 7))
        XCTAssertEqual(resumed, [.setFollowing(true), .pinBottom])
        XCTAssertEqual(policy.mode, .following)
        XCTAssertFalse(policy.pullArmed)
        XCTAssertFalse(policy.prefetchArmed)

        var dirty = browsingArmedOutsideRunway(now: 8)
        _ = dirty.handleScrolled(metrics(offsetY: 4400, offsetDelta: 100, isUserScrolling: true, now: 9))
        dirty.notePrefetchCompleted(addedRows: false, hasError: true, hasMore: true, now: 9.2)
        let reset = dirty.resetForSessionChange()
        XCTAssertEqual(reset, [.setFollowing(true), .setPullArmed(false)])
        XCTAssertEqual(dirty, HMChatScrollPolicy())
    }

    // MARK: - apply 钟控与纯 append 分类、锚恢复符号

    func testCanApplySnapshotNeverDuringTrackingOrDragging() {
        for force in [false, true] {
            XCTAssertFalse(HMChatScrollPolicy.canApplySnapshot(
                isTracking: true, isDragging: false, isDecelerating: false, isApplying: false, force: force))
            XCTAssertFalse(HMChatScrollPolicy.canApplySnapshot(
                isTracking: false, isDragging: true, isDecelerating: false, isApplying: false, force: force))
            XCTAssertFalse(HMChatScrollPolicy.canApplySnapshot(
                isTracking: true, isDragging: false, isDecelerating: true, isApplying: false, force: force))
        }
        XCTAssertFalse(HMChatScrollPolicy.canApplySnapshot(
            isTracking: false, isDragging: false, isDecelerating: false, isApplying: true, force: true))
    }

    func testCanApplySnapshotConservativeDecelerationAndJumpGating() {
        // 保守策略：惯性中被动 apply 等停稳（force=false 不 apply），显式命令 force 可越过惯性。
        XCTAssertFalse(HMChatScrollPolicy.canApplySnapshot(
            isTracking: false, isDragging: false, isDecelerating: true, isApplying: false, force: false))
        XCTAssertTrue(HMChatScrollPolicy.canApplySnapshot(
            isTracking: false, isDragging: false, isDecelerating: true, isApplying: false, force: true))
        // 跳转中被动 apply 让位给跳转循环的 force flush。
        XCTAssertFalse(HMChatScrollPolicy.canApplySnapshot(
            isTracking: false, isDragging: false, isDecelerating: false, isApplying: false, isJumping: true, force: false))
        XCTAssertTrue(HMChatScrollPolicy.canApplySnapshot(
            isTracking: false, isDragging: false, isDecelerating: false, isApplying: false, isJumping: true, force: true))
        XCTAssertTrue(HMChatScrollPolicy.canApplySnapshot(
            isTracking: false, isDragging: false, isDecelerating: false, isApplying: false, force: false))
    }

    func testPureHistoryAppendClassifierDisplayOrder() {
        // newest→oldest：新历史 append 在旧项之后（historyBar 之前），bar 后移不影响分类。
        let old = ["m3", "m2", "m1", "hm-history-bar"]
        let appended = ["m3", "m2", "m1", "m0a", "m0b", "hm-history-bar"]
        XCTAssertTrue(HMChatScrollPolicy.isPureHistoryAppend(oldIDs: old, newIDs: appended))
        // 在 index 0（视觉底部）插入新消息不属于纯历史 append。
        let newerAtBottom = ["m4", "m3", "m2", "m1", "hm-history-bar"]
        XCTAssertFalse(HMChatScrollPolicy.isPureHistoryAppend(oldIDs: old, newIDs: newerAtBottom))
        // 重排/删除旧行不算纯 append。
        XCTAssertFalse(HMChatScrollPolicy.isPureHistoryAppend(oldIDs: old, newIDs: ["m2", "m3", "m1"]))
        XCTAssertFalse(HMChatScrollPolicy.isPureHistoryAppend(oldIDs: [], newIDs: ["m1"]))
        // chrome 有无变化、内部移动仍按非 chrome 核心前缀判断。
        XCTAssertTrue(HMChatScrollPolicy.isPureHistoryAppend(oldIDs: ["m3", "m2"], newIDs: ["m3", "m2", "m1", "hm-history-bar"]))
    }

    func testAnchorRestoredOffsetSignAndClamping() {
        // convertedY（view 中视觉 minY）随 offset 同向变化：锚行 apply 后屏幕位置从 200 下移到 320（+120），
        // 要把内容推回上方 120，offset 应从 1000 减到 880。
        let restored = HMChatScrollPolicy.anchorRestoredOffset(
            offsetBefore: 1000, oldScreenMinY: 200, newScreenMinY: 320,
            contentHeight: 8000, boundsHeight: 1000, insetTop: 100, insetBottom: 80
        )
        XCTAssertEqual(restored, 880, accuracy: 0.0001)
        // 验证 self-consistency：newOffset 下 convertedY = 320 + (880 - 1000) = 200 = oldScreenMinY。
        XCTAssertEqual(320 + (restored - 1000), 200, accuracy: 0.0001)

        // 反向：锚行向上跑了 60（200 → 140）→ offset 加 60。
        let up = HMChatScrollPolicy.anchorRestoredOffset(
            offsetBefore: 1000, oldScreenMinY: 200, newScreenMinY: 140,
            contentHeight: 8000, boundsHeight: 1000, insetTop: 100, insetBottom: 80
        )
        XCTAssertEqual(up, 1060, accuracy: 0.0001)
        // 边界 clamp（insetTop=100 时下界为 bottomOffsetY=-101）。
        XCTAssertEqual(HMChatScrollPolicy.anchorRestoredOffset(
            offsetBefore: -80, oldScreenMinY: 200, newScreenMinY: 400,
            contentHeight: 8000, boundsHeight: 1000, insetTop: 100, insetBottom: 80
        ), -101)
    }

    func testJumpOffsetYFormulaAndConvertSign() {
        // currentOffset=500，convertedMinY=300（目标视觉顶当前在屏幕 y=300），目标视觉 y = topContentInset(56)+10 = 66。
        // newOffset = 500 + (66 - 300) = 266；模拟换算新屏幕 y = 300 + (266 - 500) = 66。
        let target = HMChatScrollPolicy.jumpOffsetY(
            currentOffset: 500, convertedMinY: 300, topContentInset: 56,
            contentHeight: 8000, boundsHeight: 1000, insetTop: 100, insetBottom: 80
        )
        XCTAssertEqual(target, 266, accuracy: 0.0001)
        XCTAssertEqual(300 + (target - 500), 66, accuracy: 0.0001)

        // 目标行靠近视觉底（convertedMinY 很大），需要往下放很远，offset 不能低于贴底 bottomOffsetY=-101。
        let nearBottom = HMChatScrollPolicy.jumpOffsetY(
            currentOffset: 200, convertedMinY: 1200, topContentInset: 56,
            contentHeight: 8000, boundsHeight: 1000, insetTop: 100, insetBottom: 80
        )
        XCTAssertEqual(nearBottom, -101, accuracy: 0.0001)
        // 未越界自洽例：6900 + (66 - 900) = 6066（< 上界 7080，不夹紧）。
        let unclampedTop = HMChatScrollPolicy.jumpOffsetY(
            currentOffset: 6900, convertedMinY: 900, topContentInset: 56,
            contentHeight: 8000, boundsHeight: 1000, insetTop: 100, insetBottom: 80
        )
        XCTAssertEqual(unclampedTop, 6066, accuracy: 0.0001)
        // 目标行接近已加载视觉顶（maxOffset=7080）：6900 + (66 - (-200)) = 7166 → 夹紧到 7080。
        let nearTop = HMChatScrollPolicy.jumpOffsetY(
            currentOffset: 6900, convertedMinY: -200, topContentInset: 56,
            contentHeight: 8000, boundsHeight: 1000, insetTop: 100, insetBottom: 80
        )
        XCTAssertEqual(nearTop, 7080, accuracy: 0.0001)
    }

    // MARK: - 自动预取阈值、冷却、空页、错误、停止

    func testPrefetchBlockedWhileFollowingEvenIfNearTop() {
        var policy = HMChatScrollPolicy()
        policy.noteUserScrolledTowardTop()
        XCTAssertTrue(policy.prefetchArmed)
        // following 下即便人在 lookahead 内也不自动预取（mode 必须是 browsing）。
        let commands = policy.handleScrolled(metrics(offsetY: 4400, offsetDelta: 0, isUserScrolling: false, now: 10))
        XCTAssertEqual(commands, [])
        XCTAssertEqual(policy.mode, .following)
        XCTAssertFalse(policy.canAutoPrefetch)
    }

    func testPrefetchTriggersWithinLookaheadWhenBrowsing() {
        var policy = browsingArmedOutsideRunway(now: 0)
        // offset 4400 → distanceFromTop = 7080 - 4400 = 2680 < 10000（10 屏跑道）。
        let commands = policy.handleScrolled(
            metrics(offsetY: 4400, offsetDelta: 50, isUserScrolling: true, isUserTracking: true, now: 10)
        )
        XCTAssertEqual(commands, [.requestOlderHistory])
        XCTAssertEqual(policy.lastPrefetchAt, 10)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 10.20, accuracy: 0.0001)
    }

    func testPrefetchLookaheadBoundaryAndHeaderInset() {
        // 10 屏跑道：contentHeight=20000 时 maxOffset=19080，距顶恰好 10000（offset=9080）触发，10000.5（9079.5）不触发。
        var exact = browsingArmedOutsideRunway()
        XCTAssertEqual(exact.handleScrolled(metrics(offsetY: 9080, contentHeight: 20000, now: 10)), [.requestOlderHistory])
        var justOutside = browsingArmedOutsideRunway()
        XCTAssertEqual(justOutside.handleScrolled(metrics(offsetY: 9079.5, contentHeight: 20000, now: 10)), [])

        // 同一 offset=9000（contentHeight=20000），header 从 0 到 80 时 maxOffset 由 19000 变 19080、距顶由 10000 变 10080。
        var noHeader = browsingArmedOutsideRunway()
        XCTAssertEqual(noHeader.handleScrolled(metrics(offsetY: 9000, contentHeight: 20000, insetBottom: 0, now: 10)), [.requestOlderHistory])
        var withHeader = browsingArmedOutsideRunway()
        XCTAssertEqual(withHeader.handleScrolled(metrics(offsetY: 9000, contentHeight: 20000, insetBottom: 80, now: 10)), [])
    }

    func testPrefetchBlockedFlagsBoundsAndNearBottomShortContent() {
        var policy = browsingArmedOutsideRunway()
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4400, canLoadOlder: false, now: 10)), [])
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4400, isJumping: true, now: 10)), [])
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4400, isInitialLanding: true, now: 10)), [])
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4400, boundsHeight: 0, now: 10)), [])
        XCTAssertEqual(policy.lastPrefetchAt, 0)
        // 条件恢复后立即可触发（未发请求不消耗节流）。
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4400, now: 10)), [.requestOlderHistory])

        // 短内容贴底（距底 ≤25）即便距视觉顶也在 10 屏内也不自动预取；离开底部后才允许。
        var shortPolicy = HMChatScrollPolicy()
        _ = shortPolicy.handleDragBegan(metrics(offsetY: -101, contentHeight: 1200, isUserScrolling: true, isUserTracking: true))
        XCTAssertEqual(shortPolicy.handleScrolled(
            metrics(offsetY: -101, contentHeight: 1200, now: 5), pullOverscroll: 0
        ), [])
        XCTAssertEqual(shortPolicy.handleScrolled(
            metrics(offsetY: 50, contentHeight: 1200, offsetDelta: 150, isUserScrolling: true, isUserTracking: true, now: 6)
        ), [.requestOlderHistory])
    }

    func testPrefetchThrottleInterval() {
        var policy = browsingArmedOutsideRunway()
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4400, now: 10)), [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: true, hasError: false, hasMore: true, now: 10.1)
        XCTAssertEqual(policy.prefetchDelay(metrics(offsetY: 4400, now: 10.1)) ?? -1, 0.1, accuracy: 0.0001)
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4400, now: 10.19)), [])
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4400, now: 10.2)), [.requestOlderHistory])
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 10.4, accuracy: 0.0001)
        // 请求或布局已经用完间隔，完成后无需再等。宿主仍持锁时，任何入口都不消耗节流。
        let waiting = metrics(offsetY: 4400, canLoadOlder: false, now: 11)
        XCTAssertNil(policy.prefetchDelay(waiting))
        XCTAssertNil(policy.takePrefetchCommand(waiting))
        XCTAssertEqual(policy.handleSettled(waiting), [])
        XCTAssertEqual(policy.lastPrefetchAt, 10.2)
        policy.notePrefetchCompleted(addedRows: true, hasError: false, hasMore: true, now: 11)
        XCTAssertEqual(policy.takePrefetchCommand(metrics(offsetY: 4400, now: 11)), .requestOlderHistory)
    }

    func testEmptyPageBacksOffAndTwoEmptyPagesPause() {
        var policy = browsingArmedOutsideRunway()
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4400, now: 10), pullOverscroll: 0), [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: false, hasError: false, hasMore: true, now: 10.2)
        XCTAssertEqual(policy.emptyStreak, 1)
        XCTAssertFalse(policy.prefetchPaused)
        XCTAssertTrue(policy.prefetchArmed)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 11.4, accuracy: 0.0001)
        XCTAssertEqual(policy.prefetchDelay(metrics(offsetY: 4400, now: 10.2)) ?? -1, 1.2, accuracy: 0.0001)
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4400, now: 11.3)), [])
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4400, now: 11.5)), [.requestOlderHistory])

        policy.notePrefetchCompleted(addedRows: false, hasError: false, hasMore: true, now: 11.6)
        XCTAssertEqual(policy.emptyStreak, 2)
        XCTAssertTrue(policy.prefetchPaused)
        XCTAssertFalse(policy.prefetchArmed)
        XCTAssertFalse(policy.canAutoPrefetch)
        XCTAssertNil(policy.prefetchDelay(metrics(offsetY: 4400, now: 20)))
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4400, offsetDelta: 50, isUserScrolling: true, now: 20)), [])
        XCTAssertEqual(policy.handleSettled(metrics(offsetY: 4400, now: 21)), [])
        XCTAssertEqual(policy.lastPrefetchAt, 11.5)
    }

    func testErrorPausesUntilNewGesture() {
        var policy = browsingArmedOutsideRunway()
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4400, now: 10)), [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: false, hasError: true, hasMore: true, now: 10.2)
        XCTAssertTrue(policy.prefetchPaused)
        XCTAssertFalse(policy.prefetchArmed)
        XCTAssertEqual(policy.emptyStreak, 0)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 11.4, accuracy: 0.0001)
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4450, offsetDelta: 50, isUserScrolling: true, now: 20)), [])
        XCTAssertFalse(policy.prefetchArmed)
        XCTAssertEqual(policy.handleSettled(metrics(offsetY: 4450, now: 21)), [])

        _ = policy.handleDragBegan(metrics(offsetY: 4450, now: 22))
        XCTAssertFalse(policy.prefetchPaused)
        XCTAssertFalse(policy.prefetchArmed)
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4460, offsetDelta: 10, isUserScrolling: true, now: 22.5)), [.requestOlderHistory])
    }

    func testReachedOldestBlocksForSessionAndReloadOrResetClears() {
        var policy = browsingArmedOutsideRunway()
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4400, now: 10)), [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: false, hasError: false, hasMore: false, now: 10.2)
        XCTAssertTrue(policy.reachedOldest)
        XCTAssertFalse(policy.prefetchArmed)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 10.2)
        _ = policy.handleDragBegan(metrics(offsetY: 4400, now: 20))
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4450, offsetDelta: 50, isUserScrolling: true, now: 20.5)), [])
        XCTAssertTrue(policy.reachedOldest)

        policy.noteHistoryReloaded()
        XCTAssertFalse(policy.reachedOldest)
        XCTAssertFalse(policy.prefetchPaused)
        XCTAssertFalse(policy.prefetchArmed)
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4460, offsetDelta: 10, isUserScrolling: true, now: 21)), [.requestOlderHistory])
    }

    func testManualPrefetchRetryClearsPauseAndBackoffImmediately() {
        var policy = browsingArmedOutsideRunway()
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4400, now: 10)), [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: false, hasError: true, hasMore: true, now: 10.2)
        XCTAssertEqual(policy.handleSettled(metrics(offsetY: 4400, now: 10.3)), [])
        policy.noteManualPrefetchRetry(now: 10.5)
        XCTAssertFalse(policy.prefetchPaused)
        XCTAssertTrue(policy.prefetchArmed)
        XCTAssertEqual(policy.emptyStreak, 0)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 10.5, accuracy: 0.0001)
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4400, now: 10.5)), [.requestOlderHistory])
    }

    func testSuccessfulPageResetsEmptyStreak() {
        var policy = browsingArmedOutsideRunway()
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4400, now: 10)), [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: false, hasError: false, hasMore: true, now: 10.1)
        XCTAssertEqual(policy.emptyStreak, 1)
        // 手动重试后成功新增一页 → 清空页计数与暂停。
        policy.noteManualPrefetchRetry(now: 10.3)
        policy.notePrefetchCompleted(addedRows: true, hasError: false, hasMore: true, now: 10.4)
        XCTAssertEqual(policy.emptyStreak, 0)
        XCTAssertFalse(policy.prefetchPaused)
    }

    func testSettledAndEvaluateFillRunwayWithoutNewGesture() {
        var policy = browsingArmedOutsideRunway()
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 4400, now: 10)), [.requestOlderHistory])
        policy.notePrefetchCompleted(addedRows: true, hasError: false, hasMore: true, now: 10.1)
        // 用户停在同一 offset，短页只新增 240pt。到期后仅一个入口能发出请求。
        XCTAssertEqual(policy.handleSettled(metrics(offsetY: 4400, contentHeight: 8240, now: 10.15)), [])
        let short = metrics(offsetY: 4400, contentHeight: 8240, now: 10.2)
        XCTAssertEqual(policy.handleSettled(short), [.requestOlderHistory])
        XCTAssertNil(policy.takePrefetchCommand(short))
        XCTAssertEqual(policy.handleScrolled(short), [])
        policy.notePrefetchCompleted(addedRows: true, hasError: false, hasMore: true, now: 10.5)
        // 正在惯性滚动时也能补，填到超过 10 屏（contentHeight=18000 时距顶 12080 > 10000）后，旧任务醒来必须重读距离。
        let moving = metrics(offsetY: 5000, contentHeight: 8500, isUserScrolling: true, now: 10.5)
        XCTAssertEqual(policy.takePrefetchCommand(moving), .requestOlderHistory)
        policy.notePrefetchCompleted(addedRows: true, hasError: false, hasMore: true, now: 11)
        XCTAssertNil(policy.prefetchDelay(metrics(offsetY: 5000, contentHeight: 18000, now: 11)))
        XCTAssertNil(policy.takePrefetchCommand(metrics(offsetY: 5000, contentHeight: 18000, now: 11)))

        // 连续极短页耗尽预算，滚动、定时器和停稳都不能再请求。新手势恢复。
        for page in 4...8 {
            let step = metrics(offsetY: 5000, contentHeight: 8500 + CGFloat(page * 50), now: Double(10 + page))
            XCTAssertEqual(policy.takePrefetchCommand(step), .requestOlderHistory)
            policy.notePrefetchCompleted(addedRows: true, hasError: false, hasMore: true, now: step.now + 0.1)
        }
        let near = metrics(offsetY: 5500, offsetDelta: 100, isUserScrolling: true, now: 22)
        XCTAssertEqual(policy.completedHistoryPages, 8)
        XCTAssertNil(policy.takePrefetchCommand(near))
        XCTAssertEqual(policy.handleScrolled(near), [])
        XCTAssertEqual(policy.handleSettled(near), [])
        _ = policy.handleDragBegan(near)
        XCTAssertEqual(policy.handleScrolled(near), [.requestOlderHistory])
    }

    // MARK: - 下拉手动加载（顶部 overscroll 武装、松手 manualLoadOlder）

    func testPullArmsAt56OnlyWhileTrackingAndWaitsForRelease() {
        var policy = HMChatScrollPolicy()
        _ = policy.handleDragBegan(metrics(offsetY: 6900, isUserScrolling: true, isUserTracking: true, now: 1))
        // 距顶 maxOffset=7080；offset=7135 → overscroll=55 不武装。
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 7135, offsetDelta: 235, isUserScrolling: true, isUserTracking: true, now: 1.1), pullOverscroll: 55), [])
        // overscroll=56 武装但只发 setPullArmed，不同帧发 load（松手才发）。
        let arm = policy.handleScrolled(metrics(offsetY: 7136, offsetDelta: 1, isUserScrolling: true, isUserTracking: true, now: 1.2), pullOverscroll: 56)
        XCTAssertEqual(arm, [.setPullArmed(true)])
        XCTAssertTrue(policy.pullArmed)
        XCTAssertEqual(policy.lastPrefetchAt, 0)
        // 继续深拉不重复发。
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 7200, offsetDelta: 64, isUserScrolling: true, isUserTracking: true, now: 1.3), pullOverscroll: 120), [])

        // 松手：disarm + requestManualPullLoad 一次，并记节流基准。
        let release = policy.handlePullReleased(now: 1.4)
        XCTAssertEqual(release, [.setPullArmed(false), .requestManualPullLoad])
        XCTAssertFalse(policy.pullArmed)
        XCTAssertEqual(policy.nextPrefetchAllowedAt, 1.6, accuracy: 0.0001)
        XCTAssertEqual(policy.handlePullReleased(now: 1.5), [])
    }

    func testPullDisarmsWhenPulledBackBeforeRelease() {
        var policy = HMChatScrollPolicy()
        _ = policy.handleDragBegan(metrics(offsetY: 7000, isUserScrolling: true, isUserTracking: true, now: 1))
        XCTAssertEqual(policy.handleScrolled(
            metrics(offsetY: 7140, offsetDelta: 140, isUserScrolling: true, isUserTracking: true, now: 1.1), pullOverscroll: 60
        ), [.setPullArmed(true)])
        // 拉回 overscroll=20（仍在视觉顶越界区，但手指仍在拖）：只 disarm，不触发手动也不抢自动预取。
        XCTAssertEqual(policy.handleScrolled(
            metrics(offsetY: 7100, offsetDelta: -40, isUserScrolling: true, isUserTracking: true, now: 1.2), pullOverscroll: 20
        ), [.setPullArmed(false)])
        XCTAssertFalse(policy.pullArmed)
        XCTAssertEqual(policy.handlePullReleased(now: 1.3), [])
    }

    func testPullDoesNotRearmDuringInertialBounceAndReleaseNeedsTracking() {
        var policy = HMChatScrollPolicy()
        _ = policy.handleDragBegan(metrics(offsetY: 7000, isUserScrolling: true, isUserTracking: true, now: 1))
        // 惯性回弹越界（isUserTracking=false，即使 isUserScrolling=true）不武装下拉。
        let inertial = policy.handleScrolled(
            metrics(offsetY: 7150, offsetDelta: 80, isUserScrolling: true, isUserTracking: false, now: 1.1), pullOverscroll: 70
        )
        XCTAssertEqual(inertial, [])
        XCTAssertNil(policy.prefetchDelay(metrics(offsetY: 7150, now: 1.2)))
        XCTAssertNil(policy.takePrefetchCommand(metrics(offsetY: 7150, now: 1.2)))
        XCTAssertEqual(policy.handleSettled(metrics(offsetY: 7150, now: 1.2)), [])
        XCTAssertFalse(policy.pullArmed)
        XCTAssertEqual(policy.handlePullReleased(now: 1.2), [])
    }

    func testPullBlockedWhenCannotLoadOrShortContentPullWorks() {
        var policy = HMChatScrollPolicy()
        _ = policy.handleDragBegan(metrics(offsetY: 7000, isUserScrolling: true, isUserTracking: true, now: 1))
        XCTAssertEqual(policy.handleScrolled(
            metrics(offsetY: 7160, offsetDelta: 160, isUserScrolling: true, isUserTracking: true, canLoadOlder: false, now: 1.1),
            pullOverscroll: 80
        ), [])
        XCTAssertFalse(policy.pullArmed)

        // 短内容（maxOffset=bottomOffsetY=-121）也能向视觉顶拉出 overscroll 并 armed。
        var shortPolicy = HMChatScrollPolicy()
        _ = shortPolicy.handleDragBegan(metrics(offsetY: -121, contentHeight: 200, boundsHeight: 800, insetTop: 120, insetBottom: 68, isUserScrolling: true, isUserTracking: true, now: 1))
        let arm = shortPolicy.handleScrolled(
            metrics(offsetY: -61, contentHeight: 200, boundsHeight: 800, insetTop: 120, insetBottom: 68, offsetDelta: 60, isUserScrolling: true, isUserTracking: true, now: 1.1),
            pullOverscroll: 60
        )
        XCTAssertEqual(arm, [.setPullArmed(true)])
    }

    func testSyntheticEvaluateKeepsPullArmedAndSettleDisarmsStrayPull() {
        var policy = HMChatScrollPolicy()
        _ = policy.handleDragBegan(metrics(offsetY: 7000, isUserScrolling: true, isUserTracking: true, now: 1))
        _ = policy.handleScrolled(
            metrics(offsetY: 7150, offsetDelta: 150, isUserScrolling: true, isUserTracking: true, now: 1.1), pullOverscroll: 70
        )
        XCTAssertTrue(policy.pullArmed)
        // 合成评估调用（isUserTracking=false、pullOverscroll 传 0，但 offset 仍越界）不复位 armed。
        XCTAssertEqual(policy.handleScrolled(metrics(offsetY: 7150, offsetDelta: 0, isUserTracking: false, now: 1.2), pullOverscroll: 0), [])
        XCTAssertTrue(policy.pullArmed)
        // 异常停稳兜底：handleSettled 清理残留 pullArmed（canLoadOlder=false 隔离预取分支，单测 disarm 行为）。
        let settled = policy.handleSettled(metrics(offsetY: 7080, canLoadOlder: false, now: 2))
        XCTAssertEqual(settled, [.setPullArmed(false)])
        XCTAssertFalse(policy.pullArmed)
    }

    func testHandleDragBeganClearsStrayPullArmed() {
        var policy = HMChatScrollPolicy()
        _ = policy.handleDragBegan(metrics(offsetY: 7000, isUserScrolling: true, isUserTracking: true, now: 1))
        _ = policy.handleScrolled(
            metrics(offsetY: 7150, offsetDelta: 150, isUserScrolling: true, isUserTracking: true, now: 1.1), pullOverscroll: 70
        )
        XCTAssertEqual(policy.handleDragBegan(metrics(offsetY: 7140, isUserTracking: true, now: 2)), [.setFollowing(false), .setPullArmed(false)])
        XCTAssertFalse(policy.pullArmed)
    }

    // MARK: - 跳转状态机与 atBottom

    func testJumpLifecycleHelpers() {
        var policy = HMChatScrollPolicy()
        XCTAssertEqual(policy.noteJumpStarted(), [.setFollowing(false)])
        XCTAssertEqual(policy.mode, .browsing)
        XCTAssertFalse(policy.prefetchArmed)
        XCTAssertEqual(policy.noteJumpEnded(atBottom: false), [])
        XCTAssertEqual(policy.mode, .browsing)
        XCTAssertEqual(policy.noteJumpEnded(atBottom: true), [.setFollowing(true), .pinBottom])
        XCTAssertEqual(policy.mode, .following)
    }

    func testJumpInterruptedKeepsBrowsingWithoutPin() {
        var policy = HMChatScrollPolicy()
        _ = policy.noteJumpStarted()
        XCTAssertEqual(policy.noteJumpInterrupted(), [.setFollowing(false)])
        XCTAssertEqual(policy.mode, .browsing)
        XCTAssertFalse(policy.pullArmed)
    }

    func testIsAtBottomThresholdBoundary() {
        // distanceFromBottom = offsetY - (-101)：offset=-101→0；-76→25；-75.9→25.1；-120→-19。
        XCTAssertTrue(HMChatScrollPolicy.isAtBottom(offsetY: -101, insetTop: 100))
        XCTAssertTrue(HMChatScrollPolicy.isAtBottom(offsetY: -76, insetTop: 100))
        XCTAssertFalse(HMChatScrollPolicy.isAtBottom(offsetY: -75.9, insetTop: 100))
        XCTAssertTrue(HMChatScrollPolicy.isAtBottom(offsetY: -120, insetTop: 100))
    }

    // MARK: - bottomObstruction、topGapForItem 兼容契约、idle repaint 守卫

    func testBottomObstructionSameSpaceAndFallbacks() {
        XCTAssertEqual(HMChatScrollPolicy.bottomObstruction(
            rootHeight: 852, columnMinYInRoot: 754, columnHeight: 98, legacyGap: 64
        ), 98, accuracy: 0.0001)
        XCTAssertEqual(HMChatScrollPolicy.bottomObstruction(
            rootHeight: 852, columnMinYInRoot: 720, columnHeight: 98, legacyGap: 64
        ), 132, accuracy: 0.0001)
        // 回调乱序：列高已先到 98、minY 仍旧 → 取 max 不被拉低。
        XCTAssertEqual(HMChatScrollPolicy.bottomObstruction(
            rootHeight: 852, columnMinYInRoot: 794, columnHeight: 98, legacyGap: 58
        ), 98, accuracy: 0.0001)
        // 几何未就绪 fallback 与全 0。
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

    func testTopGapForItemChronologicalContractPreserved() {
        // plan 侧按时间序（oldest→newest）调用，签名与语义不得改变。
        let items: [HMChatScrollPolicy.GapItem] = [
            .init(id: "bar", role: .chrome),
            .init(id: "u0", role: .user),
            .init(id: "a1", role: .assistant),
            .init(id: "u1", role: .user),
            .init(id: "a2", role: .assistant),
        ]
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 0, in: items, firstUserID: "u0", lastUserID: "a2"), 0)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 1, in: items, firstUserID: "u0", lastUserID: "a2"), 16)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 2, in: items, firstUserID: "u0", lastUserID: "a2"), 20)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 3, in: items, firstUserID: "u0", lastUserID: "a2"), 20)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 4, in: items, firstUserID: "u0", lastUserID: "a2"), 20)
        // 连续 user 且非首末边界：prev user +4 且 cur user +4 → 24。
        let users: [HMChatScrollPolicy.GapItem] = [
            .init(id: "u0", role: .user), .init(id: "u1", role: .user),
            .init(id: "u2", role: .user), .init(id: "a3", role: .assistant),
        ]
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 1, in: users), 24)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 2, in: users), 24)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: -1, in: items), 0)
        XCTAssertEqual(HMChatScrollPolicy.topGapForItem(at: 0, in: []), 0)
    }

    func testShouldRunIdleRepaintExhaustiveCombinations() {
        let flags = [false, true]
        var count = 0
        for a in flags {
            for b in flags {
                for c in flags {
                    for d in flags {
                        count += 1
                        XCTAssertEqual(
                            HMChatScrollPolicy.shouldRunIdleRepaint(
                                isUserScrollingActive: a, isProgrammaticScrollAnimating: b,
                                isJumping: c, hasDeferredApply: d
                            ),
                            !(a || b || c || d)
                        )
                    }
                }
            }
        }
        XCTAssertEqual(count, 16)
    }
}
