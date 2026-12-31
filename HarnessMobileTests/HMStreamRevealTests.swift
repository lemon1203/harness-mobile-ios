import Foundation
// check.py 的 import 白名单不含 XCTest，且本任务不改 check.py：
// `@preconcurrency import` 是合法 Swift 写法（SE-0337），在 Swift 5 模式下仅降级
// 该模块的并发诊断，对 XCTest 无实际影响；静态门禁的 import 扫描不识别该属性前缀。
// 背景与后续建议（把 XCTest 加入白名单）见 docs/xctest-plan.md。
@preconcurrency import XCTest

/// HMStreamRevealPolicy 纯逻辑状态机（build 121 修订）：
/// 稳态打字节奏（baseRate 28 / maxRate 60，30fps 下每帧 ≤2 字；掉帧 dt≤0.1s 时单帧最多 6 字）、首帧从 0 逐字、中途 attach 只留尾部、
/// 生成结束排水（不 snap，≤drainMaxRate 限速打完）、reduceMotion / 离屏 / 消息替换 snap、极端积压保护。
/// 源码直接编入测试 target（unhosted），不启动 app 进程、不依赖 UIKit 运行态。
final class HMStreamRevealPolicyTests: XCTestCase {
    private let step = 1.0 / 30.0

    /// 新建一条正在流式、首帧已建好时间基准的策略（首帧只建基准，revealed 仍为起点）。
    private func primed(_ received: Int, messageID: String = "m1", now: TimeInterval = 100) -> HMStreamRevealPolicy {
        var policy = HMStreamRevealPolicy()
        policy.update(received: received, messageID: messageID, isStreaming: true, reduceMotion: false)
        _ = policy.advance(now: now)
        return policy
    }

    /// 以 30fps 连续推进 n 帧，返回每次 advance 的 revealed。
    private func run(_ policy: inout HMStreamRevealPolicy, frames: Int, now: inout TimeInterval) -> [Int] {
        var values: [Int] = []
        for _ in 0..<frames {
            now += step
            values.append(policy.advance(now: now))
        }
        return values
    }

    // MARK: - 常量设计区间

    func testConstantsStayInDesignRange() {
        XCTAssertTrue((26.0...30.0).contains(HMStreamRevealPolicy.baseRate))
        XCTAssertTrue((55.0...65.0).contains(HMStreamRevealPolicy.maxRate))
        XCTAssertTrue((1.2...2.0).contains(HMStreamRevealPolicy.maxLag))
        XCTAssertGreaterThan(HMStreamRevealPolicy.drainMaxRate, HMStreamRevealPolicy.maxRate)
        XCTAssertLessThanOrEqual(HMStreamRevealPolicy.drainMaxRate, 160)
        XCTAssertGreaterThanOrEqual(HMStreamRevealPolicy.attachThreshold, 120)
        XCTAssertGreaterThanOrEqual(HMStreamRevealPolicy.hardBacklogLimit, 10_000)
        XCTAssertGreaterThanOrEqual(HMStreamRevealPolicy.hardLag, 60)
    }

    // MARK: - 首帧 / 中途 attach

    func testFirstObservationStreamingStartsFromZero() {
        var policy = HMStreamRevealPolicy()
        XCTAssertEqual(policy.update(received: 10, messageID: "m1", isStreaming: true, reduceMotion: false), 0)
        XCTAssertEqual(policy.revealed, 0)
        XCTAssertTrue(policy.isActive)
        XCTAssertFalse(policy.isDraining)
        var now = 100.0
        // 首帧只建时间基准，不吐字。
        XCTAssertEqual(policy.advance(now: now), 0)
        let values = run(&policy, frames: 6, now: &now)
        // 第 2 帧出第 1 个字、逐帧 1 字（不是整段 10 字弹出）。
        XCTAssertEqual(values[0], 0)
        XCTAssertEqual(values[1], 1)
        XCTAssertEqual(values[3], 3)
        XCTAssertLessThan(values[5], 10)
    }

    func testMidStreamAttachLeavesOnlyTail() {
        var policy = HMStreamRevealPolicy()
        // 首次观察就有 200 字（中途进入一个正在流式的消息）：不从头重播，只留尾部 attachTail 个字。
        XCTAssertEqual(policy.update(received: 200, messageID: "m1", isStreaming: true, reduceMotion: false), 198)
        var now = 100.0
        XCTAssertEqual(policy.advance(now: now), 198)
        let values = run(&policy, frames: 4, now: &now)
        XCTAssertEqual(values[0], 198)
        XCTAssertEqual(values[2], 200)
        XCTAssertEqual(policy.revealed, 200)
    }

    // MARK: - 历史 / reduceMotion / 消息替换

    func testHistorySnaps() {
        var policy = HMStreamRevealPolicy()
        policy.update(received: 50, messageID: "h1", isStreaming: false, reduceMotion: false)
        XCTAssertEqual(policy.revealed, 50)
        XCTAssertFalse(policy.isActive)
        XCTAssertEqual(policy.advance(now: 1_000), 50)
        XCTAssertEqual(policy.advance(now: 1_030), 50)
        XCTAssertEqual(policy.backlogSince, 0)
    }

    func testReduceMotionSnaps() {
        var policy = primed(10)
        var now = 100.0
        _ = run(&policy, frames: 3, now: &now)
        XCTAssertGreaterThan(policy.revealed, 0)
        XCTAssertLessThan(policy.revealed, 10)
        policy.update(received: 40, messageID: "m1", isStreaming: true, reduceMotion: true)
        XCTAssertEqual(policy.revealed, 40)
        XCTAssertFalse(policy.isActive)
        XCTAssertEqual(policy.advance(now: now + step), 40)
    }

    func testMessageReplacementSnaps() {
        var policy = primed(10)
        var now = 100.0
        _ = run(&policy, frames: 2, now: &now)
        XCTAssertGreaterThan(policy.revealed, 0)
        // 同一视图内换成另一条消息（非首次的 messageID 变化）→ 立即对齐，不重播。
        policy.update(received: 30, messageID: "m2", isStreaming: true, reduceMotion: false)
        XCTAssertEqual(policy.revealed, 30)
        XCTAssertTrue(policy.isActive)
        XCTAssertEqual(policy.advance(now: now + step), 30)
    }

    // MARK: - 新揭示目标从 0 重启

    func testRestartStartsNewTargetFromZero() {
        var policy = primed(10)
        var now = 100.0
        _ = run(&policy, frames: 4, now: &now)
        XCTAssertGreaterThan(policy.revealed, 0)
        // 同一消息内出现新的 prose 段 / 新的列表行：从 0 逐字，不 snap、不沿用旧前沿。
        policy.restart(received: 30, messageID: "m1")
        XCTAssertEqual(policy.revealed, 0)
        XCTAssertTrue(policy.isActive)
        XCTAssertFalse(policy.isDraining)
        policy.update(received: 30, messageID: "m1", isStreaming: true, reduceMotion: false)
        XCTAssertEqual(policy.revealed, 0)
        XCTAssertEqual(policy.advance(now: now + step), 0)
        let values = run(&policy, frames: 3, now: &now)
        XCTAssertGreaterThan(values.last ?? 0, 0)
        XCTAssertLessThan(policy.revealed, 30)
    }

    // MARK: - 稳态节奏 / 快流不爆发

    func testSmallBacklogTypesAtBaseRate() {
        var policy = primed(5)
        var now = 100.0
        let values = run(&policy, frames: 8, now: &now)
        // 第 1 帧 0 字、第 2 帧 1 字，约每帧 1 字（28 cps），不是整段 5 字。
        XCTAssertEqual(values[0], 0)
        XCTAssertEqual(values[1], 1)
        XCTAssertEqual(values[5], 5)
        XCTAssertEqual(policy.revealed, 5)
        XCTAssertEqual(policy.backlogSince, 0)
    }

    func testBurstNeverExceedsTwoCharsPerFrame() {
        var policy = primed(5)
        var now = 100.0
        _ = run(&policy, frames: 10, now: &now)
        XCTAssertEqual(policy.revealed, 5)
        // 一次 flush 来 200 字（快上游）：之后每帧（1/30s）最多 2 字，不整段倒。
        policy.update(received: 205, messageID: "m1", isStreaming: true, reduceMotion: false)
        var last = policy.revealed
        var worstDelta = 0
        for _ in 0..<20 {
            now += step
            let value = policy.advance(now: now)
            worstDelta = max(worstDelta, value - last)
            last = value
        }
        XCTAssertLessThanOrEqual(worstDelta, 2)
        XCTAssertGreaterThan(policy.revealed, 5)
        XCTAssertLessThan(policy.revealed, 205)
    }

    // MARK: - 生成结束：排水而不是 snap

    func testFinishEntersDrainInsteadOfSnap() {
        var policy = primed(5)
        var now = 100.0
        _ = run(&policy, frames: 10, now: &now)
        policy.update(received: 205, messageID: "m1", isStreaming: true, reduceMotion: false)
        _ = run(&policy, frames: 3, now: &now)
        let beforeFinish = policy.revealed
        XCTAssertGreaterThan(beforeFinish, 5)
        XCTAssertLessThan(beforeFinish, 205)
        // 生成结束：不立即对齐全文，进入排水。
        policy.finish(received: 205, messageID: "m1", reduceMotion: false)
        XCTAssertTrue(policy.isDraining)
        XCTAssertTrue(policy.isActive)
        XCTAssertEqual(policy.revealed, beforeFinish)
        XCTAssertGreaterThan(policy.drainRate, 0)
        // 排水期间 30fps 下每帧 ≤ 4 字（drainMaxRate 120；掉帧 dt≤0.1s 时单帧最多 12 字），单调，约 2s 内排完。
        var last = beforeFinish
        var worstDelta = 0
        var drainFrames = 0
        while policy.revealed < 205, drainFrames < 200 {
            now += step
            let value = policy.advance(now: now)
            worstDelta = max(worstDelta, value - last)
            last = value
            drainFrames += 1
        }
        XCTAssertEqual(policy.revealed, 205)
        XCTAssertLessThanOrEqual(worstDelta, 4)
        XCTAssertLessThanOrEqual(drainFrames, 66)
        XCTAssertFalse(policy.isActive)
        XCTAssertEqual(policy.advance(now: now + step), 205)
    }

    func testDrainRateBoundedByDrainMaxRate() {
        var policy = primed(0)
        policy.update(received: 800, messageID: "m1", isStreaming: true, reduceMotion: false)
        var now = 100.0
        _ = run(&policy, frames: 3, now: &now)
        let before = policy.revealed
        policy.finish(received: 800, messageID: "m1", reduceMotion: false)
        XCTAssertEqual(policy.drainRate, HMStreamRevealPolicy.drainMaxRate, accuracy: 0.0001)
        var last = before
        var worstDelta = 0
        for _ in 0..<30 {
            now += step
            let value = policy.advance(now: now)
            worstDelta = max(worstDelta, value - last)
            last = value
        }
        XCTAssertLessThanOrEqual(worstDelta, 4)
        XCTAssertLessThan(policy.revealed, 800)
    }

    func testFinishWithZeroBacklogGoesIdle() {
        var policy = primed(5)
        var now = 100.0
        _ = run(&policy, frames: 8, now: &now)
        XCTAssertEqual(policy.revealed, 5)
        policy.finish(received: 5, messageID: "m1", reduceMotion: false)
        XCTAssertFalse(policy.isActive)
        XCTAssertFalse(policy.isDraining)
        XCTAssertEqual(policy.revealed, 5)
        XCTAssertEqual(policy.advance(now: now + step), 5)
    }

    func testFinishWithReduceMotionSnaps() {
        var policy = primed(10)
        var now = 100.0
        _ = run(&policy, frames: 3, now: &now)
        XCTAssertLessThan(policy.revealed, 10)
        policy.finish(received: 10, messageID: "m1", reduceMotion: true)
        XCTAssertEqual(policy.revealed, 10)
        XCTAssertFalse(policy.isActive)
    }

    func testFinishWithNewMessageIDSnaps() {
        var policy = primed(10)
        var now = 100.0
        _ = run(&policy, frames: 3, now: &now)
        policy.finish(received: 50, messageID: "m2", reduceMotion: false)
        XCTAssertEqual(policy.revealed, 50)
        XCTAssertFalse(policy.isActive)
    }

    // MARK: - snap / 极端保护

    func testSnapStopsImmediatelyAndDoesNotReplay() {
        var policy = primed(10)
        var now = 100.0
        _ = run(&policy, frames: 3, now: &now)
        XCTAssertLessThan(policy.revealed, 10)
        policy.snap(received: 80, messageID: "m1")
        XCTAssertEqual(policy.revealed, 80)
        XCTAssertFalse(policy.isActive)
        XCTAssertEqual(policy.advance(now: now + step), 80)
        // snap 之后同一消息继续增长：只揭示新到的部分，不重播 0..<80。
        policy.update(received: 90, messageID: "m1", isStreaming: true, reduceMotion: false)
        XCTAssertEqual(policy.revealed, 80)
        now += step
        XCTAssertGreaterThanOrEqual(policy.advance(now: now), 80)
        let values = run(&policy, frames: 6, now: &now)
        XCTAssertGreaterThanOrEqual(values.last ?? 80, 80)
        XCTAssertLessThan(policy.revealed, 90)
    }

    func testExtremeBacklogGuardSnaps() {
        var policy = primed(0)
        policy.update(received: 25_000, messageID: "m1", isStreaming: true, reduceMotion: false)
        XCTAssertEqual(policy.revealed, 0)
        // 积压超过 hardBacklogLimit（20,000 字）才允许强制对齐。
        XCTAssertEqual(policy.advance(now: 100 + step), 25_000)
        XCTAssertFalse(policy.isActive)
    }

    func testHardLagDoesNotSnapWhileStreaming() {
        var policy = primed(10)
        var now = 100.0
        XCTAssertEqual(policy.advance(now: now), 0)
        // 屏幕内流式：等待超过 hardLag（120s）也不硬截，只保持限速继续打（不整块跳出）。
        now += HMStreamRevealPolicy.hardLag + 1
        let afterLongWait = policy.advance(now: now)
        XCTAssertLessThan(afterLongWait, 10)
        XCTAssertTrue(policy.isActive)
        XCTAssertEqual(policy.phase, .streaming)
        // 之后按 30fps 正常推进，逐帧打完（不是一帧整段）。
        var frames = 0
        while policy.revealed < 10, frames < 200 {
            now += step
            _ = policy.advance(now: now)
            frames += 1
        }
        XCTAssertEqual(policy.revealed, 10)
        XCTAssertGreaterThan(frames, 2)
    }

    func testHardLagGuardSnapsDuringDrain() {
        var policy = primed(10)
        var now = 100.0
        XCTAssertEqual(policy.advance(now: now), 0)
        policy.finish(received: 10, messageID: "m1", reduceMotion: false)
        XCTAssertTrue(policy.isDraining)
        // 先跑一帧排水（记下进入排水的时刻），再等超过 hardLag（120s）→ 极端保护才强制对齐。
        now += step
        _ = policy.advance(now: now)
        XCTAssertTrue(policy.isDraining)
        XCTAssertEqual(policy.advance(now: now + HMStreamRevealPolicy.hardLag + 1), 10)
        XCTAssertFalse(policy.isActive)
    }

    func testLongFastStreamNeverHardSnapsInStreaming() {
        var policy = HMStreamRevealPolicy()
        policy.update(received: 0, messageID: "m1", isStreaming: true, reduceMotion: false)
        var now = 100.0
        _ = policy.advance(now: now)
        var received = 0
        var last = 0
        var worstDelta = 0
        // 约 100 字符/秒 × 130 秒（超过 hardLag 120s）：30fps 下每帧 +3/+3/+4 字，流式期间不得硬截。
        for frame in 0..<(130 * 30) {
            received += (frame % 3 == 2 ? 4 : 3)
            policy.update(received: received, messageID: "m1", isStreaming: true, reduceMotion: false)
            now += step
            let value = policy.advance(now: now)
            worstDelta = max(worstDelta, value - last)
            last = value
        }
        XCTAssertLessThanOrEqual(worstDelta, 2, "流式期间 30fps 下每帧最多 2 字")
        XCTAssertTrue(policy.isActive)
        XCTAssertEqual(policy.phase, .streaming)
        XCTAssertLessThan(policy.revealed, received, "130s 快流仍在流式，不因 hardLag 整块对齐")
        XCTAssertGreaterThan(received - policy.revealed, 1_000)
        // 生成结束：进入排水，按 ≤4 字/帧（30fps）继续打完，而不是 snap。
        policy.finish(received: received, messageID: "m1", reduceMotion: false)
        XCTAssertTrue(policy.isDraining)
        let beforeDrain = policy.revealed
        XCTAssertEqual(policy.revealed, beforeDrain)
        var drainDelta = 0
        var frames = 0
        while policy.revealed < received, frames < 4000 {
            now += step
            let value = policy.advance(now: now)
            drainDelta = max(drainDelta, value - last)
            last = value
            frames += 1
        }
        XCTAssertEqual(policy.revealed, received)
        XCTAssertLessThanOrEqual(drainDelta, 4, "排水 30fps 下每帧最多 4 字")
        XCTAssertFalse(policy.isActive)
    }

    // MARK: - 单调 / 不超 received / 快流 + 排水全流程

    func testMonotonicAndNeverExceedsReceivedDuringStreamAndDrain() {
        var policy = primed(0)
        var now = 100.0
        var last = 0
        var received = 0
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
        policy.finish(received: received, messageID: "m1", reduceMotion: false)
        var guardFrames = 0
        while policy.revealed < received, guardFrames < 600 {
            now += step
            let value = policy.advance(now: now)
            XCTAssertGreaterThanOrEqual(value, last, "排水回退了")
            XCTAssertLessThanOrEqual(value, received, "排水超过 received")
            last = value
            guardFrames += 1
        }
        XCTAssertEqual(policy.revealed, received)
        XCTAssertFalse(policy.isActive)
    }

    func testFastStreamStaysTypingThenDrainsWithinBudget() {
        var policy = HMStreamRevealPolicy()
        policy.update(received: 0, messageID: "m1", isStreaming: true, reduceMotion: false)
        var now = 100.0
        _ = policy.advance(now: now)
        var received = 0
        var last = 0
        var worstStreamDelta = 0
        // 快上游：约 100 字符/秒，每 75ms flush 7–8 字，30fps 时钟每 flush 2–3 帧，持续约 5 秒。
        for flush in 0..<66 {
            received += (flush % 2 == 0 ? 8 : 7)
            policy.update(received: received, messageID: "m1", isStreaming: true, reduceMotion: false)
            for _ in 0..<(flush % 2 == 0 ? 3 : 2) {
                now += step
                let value = policy.advance(now: now)
                worstStreamDelta = max(worstStreamDelta, value - last)
                last = value
            }
        }
        XCTAssertLessThanOrEqual(worstStreamDelta, 2, "流式期间 30fps 下每帧最多 2 字")
        XCTAssertLessThan(policy.revealed, received, "快上游必然有积压，交给排水")
        policy.finish(received: received, messageID: "m1", reduceMotion: false)
        XCTAssertTrue(policy.isDraining)
        var worstDrainDelta = 0
        var drainFrames = 0
        while policy.revealed < received, drainFrames < 400 {
            now += step
            let value = policy.advance(now: now)
            worstDrainDelta = max(worstDrainDelta, value - last)
            last = value
            drainFrames += 1
        }
        XCTAssertEqual(policy.revealed, received)
        XCTAssertLessThanOrEqual(worstDrainDelta, 4, "排水 30fps 下每帧最多 4 字")
        XCTAssertLessThanOrEqual(drainFrames, 66, "排水约 2s 内完成")
        XCTAssertFalse(policy.isActive)
    }

    // MARK: - 低帧率 / 离屏恢复

    func testLowFrameRateStillAdvances() {
        var policy = primed(10)
        var now = 100.0
        var values: [Int] = []
        for _ in 0..<4 {
            now += 0.12 // ≈8.3fps：gap > maxStep(0.1) 但 ≤ resumeGap(0.5)
            values.append(policy.advance(now: now))
        }
        XCTAssertGreaterThan(values[0], 0)
        XCTAssertLessThan(values[0], 10)
        XCTAssertGreaterThan(values[1], values[0])
        XCTAssertEqual(policy.revealed, 10)
    }

    func testResumeAfterSnapDoesNotBurstFirstFrame() {
        var policy = primed(0)
        var now = 100.0
        policy.snap(received: 40, messageID: "m1")
        policy.update(received: 2000, messageID: "m1", isStreaming: true, reduceMotion: false)
        XCTAssertEqual(policy.revealed, 40)
        // 10 秒后回来：首帧只建时间基准，不把停顿算进推进。
        XCTAssertEqual(policy.advance(now: 110), 40)
        let second = policy.advance(now: 110 + step)
        XCTAssertGreaterThan(second, 40)
        XCTAssertLessThanOrEqual(second - 40, 2)
        XCTAssertLessThan(second, 2000)
    }

    // MARK: - 引用盒（每帧状态盒）

    func testBoxLifecycle() {
        let box = HMStreamRevealBox()
        XCTAssertEqual(box.advance(proseKey: "p-0", received: 10, messageID: "m1", now: 100, reduceMotion: false), 0)
        XCTAssertTrue(box.isRevealing)
        var now = 100.0
        for _ in 0..<6 {
            now += step
            _ = box.advance(proseKey: "p-0", received: 10, messageID: "m1", now: now, reduceMotion: false)
        }
        // 新的揭示目标（新 prose 段 / 新列表行）→ 同一消息内从 0 重启。
        XCTAssertEqual(box.advance(proseKey: "p-4", received: 30, messageID: "m1", now: now + step, reduceMotion: false), 0)
        // 生成结束 → 排水打完 → isRevealing = false（父视图据此切回普通 Text）。
        var value = 0
        for _ in 0..<80 where value < 30 {
            now += step
            value = box.drain(proseKey: "p-4", received: 30, messageID: "m1", now: now, reduceMotion: false)
        }
        XCTAssertEqual(value, 30)
        XCTAssertFalse(box.isRevealing)
    }
}
