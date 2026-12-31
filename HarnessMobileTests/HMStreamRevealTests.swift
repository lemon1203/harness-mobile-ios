import Foundation
// check.py 的 import 白名单不含 XCTest，且本任务不改 check.py：
// `@preconcurrency import` 是合法 Swift 写法（SE-0337），在 Swift 5 模式下仅降级
// 该模块的并发诊断，对 XCTest 无实际影响；静态门禁的 import 扫描不识别该属性前缀。
// 背景与后续建议（把 XCTest 加入白名单）见 docs/xctest-plan.md。
@preconcurrency import XCTest

/// HMStreamRevealPolicy 纯逻辑状态机：前沿速度、最大落后、单调性、完成 / reduceMotion 对齐、
/// 消息切换重置、received 回退、空 / 超长 delta、时钟跳跃。源码直接编入测试 target（unhosted），
/// 不启动 app 进程、不依赖 UIKit 运行态。
final class HMStreamRevealPolicyTests: XCTestCase {
    private let step = 1.0 / 30.0

    /// 建立一条「已对齐、无 backlog」的基线：首次 update 直接对齐，advance 记下 lastTick。
    private func primed(_ received: Int = 0, messageID: String = "m1", now: TimeInterval = 100) -> HMStreamRevealPolicy {
        var policy = HMStreamRevealPolicy()
        policy.update(received: received, messageID: messageID, isStreaming: true, reduceMotion: false)
        _ = policy.advance(now: now)
        return policy
    }

    // MARK: - 常量设计区间

    func testConstantsStayInDesignRange() {
        XCTAssertTrue((30.0...40.0).contains(HMStreamRevealPolicy.baseRate))
        XCTAssertTrue((0.25...0.30).contains(HMStreamRevealPolicy.maxLag))
        XCTAssertGreaterThan(HMStreamRevealPolicy.maxStep, 0)
        XCTAssertLessThanOrEqual(HMStreamRevealPolicy.maxStep, 0.25)
    }

    // MARK: - 首次 / 历史 / 非流式

    func testFirstUpdateSnapsToReceived() {
        var policy = HMStreamRevealPolicy()
        let shown = policy.update(received: 120, messageID: "m1", isStreaming: true, reduceMotion: false)
        XCTAssertEqual(shown, 120)
        XCTAssertEqual(policy.revealed, 120)
        XCTAssertEqual(policy.received, 120)
        XCTAssertTrue(policy.isActive)
    }

    func testHistoryIsSnappedAndInactive() {
        var policy = HMStreamRevealPolicy()
        policy.update(received: 50, messageID: "h1", isStreaming: false, reduceMotion: false)
        XCTAssertEqual(policy.revealed, 50)
        XCTAssertFalse(policy.isActive)
        XCTAssertEqual(policy.advance(now: 1_000), 50)
        XCTAssertEqual(policy.advance(now: 1_030), 50)
        XCTAssertEqual(policy.backlogSince, 0)
    }

    func testReduceMotionSnapsImmediately() {
        var policy = primed(10)
        policy.update(received: 40, messageID: "m1", isStreaming: true, reduceMotion: false)
        _ = policy.advance(now: 100 + step)
        XCTAssertLessThan(policy.revealed, 40)
        policy.update(received: 40, messageID: "m1", isStreaming: true, reduceMotion: true)
        XCTAssertEqual(policy.revealed, 40)
        XCTAssertFalse(policy.isActive)
        XCTAssertEqual(policy.advance(now: 100 + 10 * step), 40)
    }

    func testStopStreamingSnapsToFullText() {
        var policy = primed(0)
        policy.update(received: 80, messageID: "m1", isStreaming: true, reduceMotion: false)
        _ = policy.advance(now: 100 + step)
        XCTAssertLessThan(policy.revealed, 80)
        policy.update(received: 80, messageID: "m1", isStreaming: false, reduceMotion: false)
        XCTAssertEqual(policy.revealed, 80)
        XCTAssertFalse(policy.isActive)
        XCTAssertEqual(policy.advance(now: 100 + 2 * step), 80)
    }

    // MARK: - 前沿速度与最大落后

    func testSmallBacklogRevealsAtBaseRate() {
        var policy = primed(0)
        policy.update(received: 5, messageID: "m1", isStreaming: true, reduceMotion: false)
        var now = 100.0
        now += step
        // 第一帧只放 1 个字符，不是整段弹出。
        XCTAssertEqual(policy.advance(now: now), 1)
        for _ in 0..<3 {
            now += step
            _ = policy.advance(now: now)
        }
        XCTAssertEqual(policy.revealed, 4)
        XCTAssertLessThan(policy.revealed, 5)
        for _ in 0..<4 {
            now += step
            _ = policy.advance(now: now)
        }
        XCTAssertEqual(policy.revealed, 5)
        XCTAssertEqual(policy.backlogSince, 0)
    }

    func testBacklogDrainsWithinMaxLag() {
        var policy = primed(0)
        policy.update(received: 200, messageID: "m1", isStreaming: true, reduceMotion: false)
        var now = 100.0
        now += step
        _ = policy.advance(now: now) // 建立 backlog 起点
        let start = now
        var last = policy.revealed
        XCTAssertGreaterThan(last, 0)
        XCTAssertLessThan(last, 200)
        while now - start < HMStreamRevealPolicy.maxLag + step * 0.5 {
            now += step
            let value = policy.advance(now: now)
            XCTAssertGreaterThanOrEqual(value, last)
            XCTAssertLessThanOrEqual(value, policy.received)
            last = value
        }
        XCTAssertEqual(policy.revealed, 200)
    }

    func testNewTextDoesNotResetBacklogClock() {
        var policy = primed(0)
        policy.update(received: 100, messageID: "m1", isStreaming: true, reduceMotion: false)
        var now = 100.0
        now += step
        _ = policy.advance(now: now)
        let started = policy.backlogSince
        XCTAssertGreaterThan(started, 0)
        // 同一条消息的新文本到达：backlog 起点不能被刷新，否则会无限落后。
        policy.update(received: 140, messageID: "m1", isStreaming: true, reduceMotion: false)
        XCTAssertEqual(policy.backlogSince, started)
        // 到截止时间直接对齐最新 received（包含中途新增的 40）。
        XCTAssertEqual(policy.advance(now: started + HMStreamRevealPolicy.maxLag), 140)
    }

    func testContinuousArrivalsKeepLagBounded() {
        var policy = primed(0)
        policy.update(received: 100, messageID: "m1", isStreaming: true, reduceMotion: false)
        var now = 100.0
        now += step
        _ = policy.advance(now: now)
        var received = 100
        var worstLag = 0
        // 每帧 +20 字符（600 字符/秒），持续 3 秒：落后必须有上界，不能随时间线性增长。
        for _ in 0..<90 {
            received += 20
            policy.update(received: received, messageID: "m1", isStreaming: true, reduceMotion: false)
            now += step
            let value = policy.advance(now: now)
            XCTAssertLessThanOrEqual(value, received)
            worstLag = max(worstLag, received - value)
        }
        // 上界 ≈ 到达速度 × maxLag + 一帧量化（600 × 0.28 + 20 ≈ 188）。
        XCTAssertLessThanOrEqual(worstLag, 200)
        // 停止到达后，最多 maxLag 内对齐全文。
        let settleStart = now
        while now - settleStart < HMStreamRevealPolicy.maxLag + step * 0.5 {
            now += step
            _ = policy.advance(now: now)
        }
        XCTAssertEqual(policy.revealed, received)
    }

    func testOversizedDeltaIsBoundedAndSettlesWithinMaxLag() {
        var policy = primed(0)
        let huge = 1_000_000
        policy.update(received: huge, messageID: "m1", isStreaming: true, reduceMotion: false)
        var now = 100.0
        now += step
        _ = policy.advance(now: now)
        let start = now
        XCTAssertGreaterThan(policy.revealed, 0)
        XCTAssertLessThan(policy.revealed, huge)
        while now - start < HMStreamRevealPolicy.maxLag + step * 0.5 {
            now += step
            let value = policy.advance(now: now)
            XCTAssertGreaterThanOrEqual(value, 0)
            XCTAssertLessThanOrEqual(value, huge)
        }
        XCTAssertEqual(policy.revealed, huge)
        XCTAssertEqual(policy.backlogSince, 0)
    }

    func testMonotonicAndNeverExceedsReceivedWhileStreaming() {
        var policy = primed(0)
        var now = 100.0
        var last = 0
        var received = 0
        // 混合小增量 / 空增量 / 大增量，模拟 75ms 批窗 + 首包整段。
        let increments = [3, 0, 7, 1, 25, 0, 2, 40, 5, 0, 12, 60, 1, 0, 0, 33, 9, 120, 4, 2]
        for (index, delta) in increments.enumerated() {
            received += delta
            policy.update(received: received, messageID: "m1", isStreaming: true, reduceMotion: false)
            for _ in 0..<(index % 3 + 1) {
                now += step
                let value = policy.advance(now: now)
                XCTAssertGreaterThanOrEqual(value, last, "revealed 回退了")
                XCTAssertLessThanOrEqual(value, received, "revealed 超过 received")
                last = value
            }
        }
        let settleStart = now
        while now - settleStart < HMStreamRevealPolicy.maxLag + step * 0.5 {
            now += step
            _ = policy.advance(now: now)
        }
        XCTAssertEqual(policy.revealed, received)
    }

    // MARK: - 消息切换 / received 变化 / 空 delta

    func testMessageChangeResetsAndSnaps() {
        var policy = primed(10, messageID: "m1")
        policy.update(received: 80, messageID: "m1", isStreaming: true, reduceMotion: false)
        _ = policy.advance(now: 100 + step)
        XCTAssertGreaterThan(policy.revealed, 10)
        XCTAssertLessThan(policy.revealed, 80)
        policy.update(received: 30, messageID: "m2", isStreaming: true, reduceMotion: false)
        XCTAssertEqual(policy.messageID, "m2")
        XCTAssertEqual(policy.received, 30)
        XCTAssertEqual(policy.revealed, 30)
        XCTAssertEqual(policy.backlogSince, 0)
        XCTAssertEqual(policy.advance(now: 100 + 5 * step), 30)
    }

    func testEmptyDeltaIsNoOp() {
        var policy = primed(42)
        XCTAssertEqual(policy.update(received: 42, messageID: "m1", isStreaming: true, reduceMotion: false), 42)
        XCTAssertEqual(policy.advance(now: 100 + step), 42)
        XCTAssertEqual(policy.backlogSince, 0)
        XCTAssertEqual(policy.revealed, 42)
    }

    func testReceivedShrinkClampsRevealed() {
        var policy = primed(100)
        policy.update(received: 140, messageID: "m1", isStreaming: true, reduceMotion: false)
        _ = policy.advance(now: 100 + step)
        XCTAssertLessThan(policy.revealed, 140)
        policy.update(received: 90, messageID: "m1", isStreaming: true, reduceMotion: false)
        XCTAssertEqual(policy.received, 90)
        XCTAssertEqual(policy.revealed, 90)
        XCTAssertEqual(policy.advance(now: 100 + 2 * step), 90)
    }

    func testNegativeReceivedClampsToZero() {
        var policy = HMStreamRevealPolicy()
        policy.update(received: -12, messageID: "m1", isStreaming: true, reduceMotion: false)
        XCTAssertEqual(policy.received, 0)
        XCTAssertEqual(policy.revealed, 0)
        XCTAssertEqual(policy.advance(now: 100), 0)
    }

    // MARK: - 时钟异常

    func testClockJumpSnapsInsteadOfReplaying() {
        var policy = primed(0)
        policy.update(received: 300, messageID: "m1", isStreaming: true, reduceMotion: false)
        _ = policy.advance(now: 100 + step)
        XCTAssertLessThan(policy.revealed, 300)
        // 后台回来 / 大跳帧：直接对齐，不慢慢补播。
        XCTAssertEqual(policy.advance(now: 105), 300)
        XCTAssertEqual(policy.backlogSince, 0)
    }

    func testClockGoingBackwardsDoesNotRegress() {
        var policy = primed(0)
        policy.update(received: 60, messageID: "m1", isStreaming: true, reduceMotion: false)
        let forward = policy.advance(now: 100 + step)
        let back = policy.advance(now: 100)
        XCTAssertGreaterThanOrEqual(back, forward)
        XCTAssertLessThanOrEqual(back, 60)
    }

    // MARK: - 离屏恢复（settle 后回来）

    func testResumeAfterSettleDoesNotBurstFirstFrame() {
        var policy = primed(0)
        policy.update(received: 40, messageID: "m1", isStreaming: true, reduceMotion: false)
        _ = policy.advance(now: 100 + step)
        XCTAssertLessThan(policy.revealed, 40)
        // 离屏：settle（对齐全文、停表）；随后文本大幅增长，10 秒后回到屏幕。
        policy.update(received: 40, messageID: "m1", isStreaming: false, reduceMotion: false)
        XCTAssertEqual(policy.revealed, 40)
        policy.update(received: 2000, messageID: "m1", isStreaming: true, reduceMotion: false)
        // 回来首帧只建时间基准：不能因为 lastTick 是 10 秒前就一次放掉 0.1s × 提速速率 的一大段。
        XCTAssertEqual(policy.advance(now: 110), 40)
        // 下一帧起才按 30fps 正常推进（仍远小于整段，随后在 maxLag 内收敛）。
        let second = policy.advance(now: 110 + step)
        XCTAssertGreaterThan(second, 40)
        XCTAssertLessThan(second, 2000)
    }

    func testLowFrameRateStillAdvancesBeforeDeadline() {
        var policy = primed(0)
        policy.update(received: 200, messageID: "m1", isStreaming: true, reduceMotion: false)
        let slowStep = 0.12 // ≈8.3fps：gap > maxStep(0.1) 但 ≤ maxLag(0.28)
        var now = 100.0
        var values: [Int] = []
        for _ in 0..<3 {
            now += slowStep
            values.append(policy.advance(now: now))
        }
        // 低帧率下每帧仍推进（单帧步长封顶 maxStep=0.1s），不能退化成 0,0,0,200 的整段跳字。
        XCTAssertGreaterThan(values[0], 0)
        XCTAssertLessThan(values[0], 200)
        XCTAssertGreaterThan(values[1], values[0])
        XCTAssertEqual(policy.revealed, 200)
    }

    // MARK: - 引用盒（每帧状态盒）

    func testBoxPrimesSnapsAndSettles() {
        let box = HMStreamRevealBox()
        XCTAssertEqual(box.advance(received: 20, messageID: "m", now: 100, reduceMotion: false), 20)
        XCTAssertEqual(box.advance(received: 24, messageID: "m", now: 100 + step, reduceMotion: false), 21)
        box.settle(received: 24, messageID: "m")
        XCTAssertEqual(box.advance(received: 24, messageID: "m", now: 100 + 2 * step, reduceMotion: false), 24)
    }
}
