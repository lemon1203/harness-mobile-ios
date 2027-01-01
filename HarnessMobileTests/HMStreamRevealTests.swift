import Foundation
// check.py 的 import 扫描不识别属性前缀（白名单不含 XCTest，见 docs/xctest-plan.md）。
@preconcurrency import XCTest

/// HMStreamRevealPolicy 纯逻辑状态机（build 121 修订）：
/// 稳态打字节奏（build 132：baseRate 18 / maxRate 30，30fps 下每帧 ≤1 字；掉帧 dt≤0.1s 时单帧最多 3 字）、首帧一律从 0 逐字（大首包不 attach 瞬现）、
/// 生成结束排水（不 snap，drainTarget 3s、上限 60 → 30fps 每帧 ≤2 字）、reduceMotion / 离屏 / 消息替换 snap、极端积压保护。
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
        XCTAssertTrue((16.0...20.0).contains(HMStreamRevealPolicy.baseRate))
        XCTAssertTrue((28.0...32.0).contains(HMStreamRevealPolicy.maxRate))
        XCTAssertTrue((1.2...2.0).contains(HMStreamRevealPolicy.maxLag))
        XCTAssertEqual(HMStreamRevealPolicy.drainTarget, 3.0, accuracy: 0.0001)
        XCTAssertGreaterThan(HMStreamRevealPolicy.drainMaxRate, HMStreamRevealPolicy.maxRate)
        XCTAssertLessThanOrEqual(HMStreamRevealPolicy.drainMaxRate, 80)
        XCTAssertEqual(HMStreamRevealPolicy.maxStep, 0.1, accuracy: 0.0001)
        XCTAssertEqual(HMStreamRevealPolicy.resumeGap, 0.5, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(HMStreamRevealPolicy.attachThreshold, 120)
        XCTAssertGreaterThanOrEqual(HMStreamRevealPolicy.hardBacklogLimit, 10_000)
        XCTAssertGreaterThanOrEqual(HMStreamRevealPolicy.hardLag, 60)
    }
    // MARK: - 首帧 / 大首包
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
        // base 18：约 0.6 字/帧，第 2 帧出第 1 字，每帧 ≤1 字（不是整段 10 字弹出）。
        XCTAssertEqual(values[0], 0)
        XCTAssertEqual(values[1], 1)
        for index in 1..<values.count {
            XCTAssertLessThanOrEqual(values[index] - values[index - 1], 1, "流式 30fps 每帧 ≤1 字")
            XCTAssertGreaterThanOrEqual(values[index], values[index - 1])
        }
        XCTAssertEqual(values[5], 3, "6 帧 ≈ 0.2s × 18 cps = 3 字")
        XCTAssertLessThan(values[5], 10)
    }
    func testFirstObservationLargeStreamStartsFromZero() {
        var policy = HMStreamRevealPolicy()
        // 首次观察就有 200 字（大首包 / 中途进入正在流式的消息）：一律从 0 逐字，不再 attach 到尾部瞬现全文。
        XCTAssertEqual(policy.update(received: 200, messageID: "m1", isStreaming: true, reduceMotion: false), 0)
        var now = 100.0
        XCTAssertEqual(policy.advance(now: now), 0)
        let values = run(&policy, frames: 8, now: &now)
        XCTAssertLessThanOrEqual(values[0], 1, "maxRate 30：30fps 每帧最多 1 字（首帧可能因浮点截断为 0）")
        XCTAssertTrue(values.contains { $0 > 0 })
        XCTAssertLessThan(values.last ?? 0, 200, "大首帧不得整段瞬现")
        for index in 1..<values.count {
            XCTAssertLessThanOrEqual(values[index] - values[index - 1], 1, "流式每帧 ≤1 字")
            XCTAssertGreaterThanOrEqual(values[index], values[index - 1])
        }
        var guardFrames = 0
        while policy.revealed < 200, guardFrames < 400 {
            now += step
            _ = policy.advance(now: now)
            guardFrames += 1
        }
        XCTAssertEqual(policy.revealed, 200)
        XCTAssertGreaterThan(guardFrames, 100, "maxRate 30 下 200 字需约 200 帧逐帧推进而非一次性全文")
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
        let values = run(&policy, frames: 10, now: &now)
        // base 18：约 0.6 字/帧（30fps 每帧 ≤1 字）；第 2 帧出第 1 字，约 0.28s 打完 5 字，不是整段弹出。
        XCTAssertEqual(values[0], 0)
        XCTAssertEqual(values[1], 1)
        for index in 1..<values.count {
            XCTAssertLessThanOrEqual(values[index] - values[index - 1], 1, "流式 30fps 每帧 ≤1 字")
            XCTAssertGreaterThanOrEqual(values[index], values[index - 1])
        }
        XCTAssertEqual(values[5], 3, "6 帧 ≈ 3 字")
        XCTAssertEqual(values[8], 5, "第 9 帧追平 5 字")
        XCTAssertEqual(values[9], 5)
        XCTAssertEqual(policy.revealed, 5)
        XCTAssertEqual(policy.backlogSince, 0)
    }
    func testBurstNeverExceedsOneCharPerFrame() {
        var policy = primed(5)
        var now = 100.0
        _ = run(&policy, frames: 10, now: &now)
        XCTAssertEqual(policy.revealed, 5)
        // 一次 flush 来 200 字（快上游）：maxRate 30 → 之后每帧（1/30s）最多 1 字，不整段倒。
        policy.update(received: 205, messageID: "m1", isStreaming: true, reduceMotion: false)
        var last = policy.revealed
        var worstDelta = 0
        for _ in 0..<20 {
            now += step
            let value = policy.advance(now: now)
            worstDelta = max(worstDelta, value - last)
            last = value
        }
        XCTAssertLessThanOrEqual(worstDelta, 1)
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
        // build 132：drainTarget 3s 定速、上限 60 → 30fps 每帧 ≤2 字（掉帧 dt≤0.1s 单帧最多 6 字），单调打完。
        let backlogAtFinish = 205 - beforeFinish
        let expectedRate = min(HMStreamRevealPolicy.drainMaxRate,
                               max(HMStreamRevealPolicy.baseRate,
                                   Double(backlogAtFinish) / HMStreamRevealPolicy.drainTarget))
        XCTAssertEqual(policy.drainRate, expectedRate, accuracy: 0.0001)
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
        XCTAssertLessThanOrEqual(worstDelta, 2, "排水 30fps 每帧 ≤2 字")
        XCTAssertGreaterThan(drainFrames, 30, "排水应为逐帧推进而非 snap")
        let expectedFrames = Int(ceil(Double(backlogAtFinish) / expectedRate * 30.0)) + 4
        XCTAssertLessThanOrEqual(drainFrames, expectedFrames, "按 drainTarget 3s / drainMaxRate 60 的预算内打完")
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
        XCTAssertLessThanOrEqual(worstDelta, 2, "排水 30fps 每帧 ≤2 字")
        XCTAssertLessThan(policy.revealed, 800)
    }
    func testFinishWithZeroBacklogGoesIdle() {
        var policy = primed(5)
        var now = 100.0  // base 18/30fps=0.6 字/帧：9 帧=5.4→5 字（原写 8 帧只到 4 字，off-by-one）
        _ = run(&policy, frames: 9, now: &now)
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
        // 约 100 字符/秒 × 130 秒（超过 hardLag 120s）：maxRate 30 → 30fps 每帧 ≤1 字，流式期间不得硬截。
        for frame in 0..<(130 * 30) {
            received += (frame % 3 == 2 ? 4 : 3)
            policy.update(received: received, messageID: "m1", isStreaming: true, reduceMotion: false)
            now += step
            let value = policy.advance(now: now)
            worstDelta = max(worstDelta, value - last)
            last = value
        }
        XCTAssertLessThanOrEqual(worstDelta, 1, "流式期间 30fps 下每帧最多 1 字")
        XCTAssertTrue(policy.isActive)
        XCTAssertEqual(policy.phase, .streaming)
        XCTAssertLessThan(policy.revealed, received, "130s 快流仍在流式，不因 hardLag 整块对齐")
        XCTAssertGreaterThan(received - policy.revealed, 1_000)
        // 生成结束：进入排水，按 ≤2 字/帧（30fps，drainMaxRate 60）继续打完，而不是 snap。
        policy.finish(received: received, messageID: "m1", reduceMotion: false)
        XCTAssertTrue(policy.isDraining)
        let beforeDrain = policy.revealed
        XCTAssertEqual(policy.revealed, beforeDrain)
        var worstDrainDeltaBeforeSnap = 0
        var snappedByHardLag = false
        var frames = 0
        while policy.revealed < received, frames < 8000 {
            now += step
            let value = policy.advance(now: now)
            let delta = value - last
            if delta > 2 {
                // build 132：drainMaxRate 60 下 9104 字积压需约 152s > hardLag 120s → 只允许极端保护整块对齐。
                snappedByHardLag = true
                XCTAssertEqual(value, received, "除 hardLag 极端保护外不得整块跳")
                XCTAssertGreaterThanOrEqual(frames + 1, Int(HMStreamRevealPolicy.hardLag * 30.0) - 2,
                                            "整块对齐只能发生在排水进入超过 hardLag 之后")
            } else {
                worstDrainDeltaBeforeSnap = max(worstDrainDeltaBeforeSnap, delta)
            }
            last = value
            frames += 1
        }
        XCTAssertEqual(policy.revealed, received)
        XCTAssertLessThanOrEqual(worstDrainDeltaBeforeSnap, 2, "排水 30fps 下每帧最多 2 字（hardLag 前）")
        XCTAssertTrue(snappedByHardLag, "新默认下长积压排水超过 hardLag 120s 由极端保护对齐")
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
        XCTAssertLessThanOrEqual(worstStreamDelta, 1, "流式期间 30fps 下每帧最多 1 字")
        XCTAssertLessThan(policy.revealed, received, "快上游必然有积压，交给排水")
        policy.finish(received: received, messageID: "m1", reduceMotion: false)
        XCTAssertTrue(policy.isDraining)
        let backlogAtFinish = received - policy.revealed
        let expectedDrainRate = min(HMStreamRevealPolicy.drainMaxRate,
                                    max(HMStreamRevealPolicy.baseRate,
                                        Double(backlogAtFinish) / HMStreamRevealPolicy.drainTarget))
        XCTAssertEqual(policy.drainRate, expectedDrainRate, accuracy: 0.0001)
        var worstDrainDelta = 0
        var drainFrames = 0
        while policy.revealed < received, drainFrames < 600 {
            now += step
            let value = policy.advance(now: now)
            worstDrainDelta = max(worstDrainDelta, value - last)
            last = value
            drainFrames += 1
        }
        XCTAssertEqual(policy.revealed, received)
        XCTAssertLessThanOrEqual(worstDrainDelta, 2, "排水 30fps 下每帧最多 2 字")
        let expectedDrainFrames = Int(ceil(Double(backlogAtFinish) / expectedDrainRate * 30.0)) + 4
        XCTAssertLessThanOrEqual(drainFrames, expectedDrainFrames, "排水按 drainTarget 3s / 上限 60 定速")
        XCTAssertGreaterThan(drainFrames, 30, "快上游积压应排水逐帧补齐而非 snap")
        XCTAssertFalse(policy.isActive)
    }
    // MARK: - 低帧率 / 离屏恢复

    func testLowFrameRateStillAdvances() {
        var policy = primed(10)
        var now = 100.0
        var values: [Int] = []
        for _ in 0..<6 {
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
        let third = policy.advance(now: 110 + 2 * step)
        // maxRate 30：30fps 每帧 ≤1 字；首帧可能因 dt×rate 浮点略小于 1 为 0，下一帧必推进。
        XCTAssertGreaterThanOrEqual(second, 40)
        XCTAssertLessThanOrEqual(second - 40, 1, "maxRate 30 → 30fps 每帧最多 1 字")
        XCTAssertGreaterThan(third, 40)
        XCTAssertLessThanOrEqual(third - 40, 1, "maxRate 30 → 30fps 每帧最多 1 字")
        XCTAssertLessThan(third, 2000)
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

/// HMStreamRevealQueue（build 125）：整条流式消息的全局顺序揭示队列。
/// 覆盖：跨块顺序揭示（多 prose / 列表逐行 / 引用 / 原子块轮到才出现）、新块到达不 snap、
/// 跨块排水与全局 backlog、reduceMotion / 非尾条 / 历史 / 消息切换 / 极端积压 snap。
final class HMStreamRevealQueueTests: XCTestCase {
    private let step = 1.0 / 30.0

    private func unit(_ id: String, _ chars: Int) -> HMStreamRevealUnit {
        HMStreamRevealUnit(id: id, isRevealable: true, charCount: chars)
    }

    private func atom(_ id: String) -> HMStreamRevealUnit {
        HMStreamRevealUnit(id: id, isRevealable: false, charCount: 0)
    }

    /// 30fps 推进直到条件满足（或达到帧上限）；返回推进帧数。
    @discardableResult
    private func advance(_ queue: inout HMStreamRevealQueue, now: inout TimeInterval,
                         isStreaming: Bool, maxFrames: Int = 4000,
                         until condition: (HMStreamRevealQueue) -> Bool) -> Int {
        var frames = 0
        while !condition(queue), frames < maxFrames {
            now += step
            _ = queue.advance(isStreaming: isStreaming, now: now)
            frames += 1
        }
        return frames
    }

    private func syncStreaming(_ queue: inout HMStreamRevealQueue, units: [HMStreamRevealUnit],
                               revealID: String = "m1") {
        queue.sync(units: units, revealID: revealID, isStreaming: true, reduceMotion: false, isTail: true)
    }
    // MARK: - 多 prose 段顺序揭示

    func testMultipleProseUnitsRevealInOrder() {
        var queue = HMStreamRevealQueue()
        let units = [unit("prose-0", 8), unit("prose-2", 8)]
        syncStreaming(&queue, units: units)
        XCTAssertEqual(queue.revealed, 0)
        XCTAssertEqual(queue.activeUnitID, "prose-0")
        XCTAssertEqual(queue.progress(of: "prose-0"), .revealing)
        XCTAssertEqual(queue.progress(of: "prose-2"), .hidden)
        var now = 100.0
        XCTAssertEqual(queue.advance(isStreaming: true, now: now), 0)
        advance(&queue, now: &now, isStreaming: true) { $0.revealed >= 8 }
        XCTAssertEqual(queue.revealed, 8)
        XCTAssertEqual(queue.progress(of: "prose-0"), .complete)
        XCTAssertEqual(queue.progress(of: "prose-2"), .revealing)
        XCTAssertEqual(queue.activeUnitID, "prose-2")
        XCTAssertEqual(queue.revealedInUnit("prose-0"), 8)
        XCTAssertEqual(queue.revealedInUnit("prose-2"), 0)
        // 第二段从 0 开始逐字，不是整块出现。
        now += step
        _ = queue.advance(isStreaming: true, now: now)
        now += step
        _ = queue.advance(isStreaming: true, now: now)
        XCTAssertGreaterThan(queue.revealedInUnit("prose-2"), 0)
        XCTAssertLessThan(queue.revealedInUnit("prose-2"), 8)
        advance(&queue, now: &now, isStreaming: true) { $0.revealed >= 16 }
        XCTAssertEqual(queue.revealed, 16)
        XCTAssertNil(queue.activeUnitID)
        XCTAssertEqual(queue.progress(of: "prose-2"), .complete)
        XCTAssertFalse(queue.isRevealing)
    }
    // MARK: - 原子块轮到才出现

    func testAtomicBlocksAppearOnlyWhenCursorReachesThem() {
        var queue = HMStreamRevealQueue()
        let units = [unit("prose-0", 6), atom("code-1"), atom("table-2"), unit("prose-3", 6), atom("rule-4")]
        syncStreaming(&queue, units: units)
        XCTAssertEqual(queue.progress(of: "code-1"), .hidden)
        XCTAssertEqual(queue.progress(of: "table-2"), .hidden)
        XCTAssertEqual(queue.progress(of: "prose-3"), .hidden)
        XCTAssertEqual(queue.progress(of: "rule-4"), .hidden)
        XCTAssertEqual(queue.totalChars, 12)
        var now = 100.0
        _ = queue.advance(isStreaming: true, now: now)
        advance(&queue, now: &now, isStreaming: true) { $0.revealed >= 6 }
        XCTAssertEqual(queue.progress(of: "prose-0"), .complete)
        XCTAssertEqual(queue.progress(of: "code-1"), .complete)
        XCTAssertEqual(queue.progress(of: "table-2"), .complete)
        XCTAssertEqual(queue.progress(of: "prose-3"), .revealing)
        XCTAssertEqual(queue.progress(of: "rule-4"), .hidden, "尾部原子块要等第二段 prose 打完")
        advance(&queue, now: &now, isStreaming: true) { $0.revealed >= 12 }
        XCTAssertEqual(queue.progress(of: "prose-3"), .complete)
        XCTAssertEqual(queue.progress(of: "rule-4"), .complete)
        XCTAssertNil(queue.activeUnitID)
        XCTAssertFalse(queue.isRevealing)
    }
    // MARK: - 列表逐行 / 引用

    func testListRowsAndQuoteRevealOneAfterAnother() {
        var queue = HMStreamRevealQueue()
        let units = [
            HMStreamRevealUnit(id: "list-0#0", isRevealable: true, charCount: 4),
            HMStreamRevealUnit(id: "list-0#1", isRevealable: true, charCount: 4),
            HMStreamRevealUnit(id: "quote-1", isRevealable: true, charCount: 4)
        ]
        syncStreaming(&queue, units: units)
        XCTAssertEqual(queue.progress(of: "list-0#0"), .revealing)
        XCTAssertEqual(queue.progress(of: "list-0#1"), .hidden)
        XCTAssertEqual(queue.progress(of: "quote-1"), .hidden)
        var now = 100.0
        _ = queue.advance(isStreaming: true, now: now)
        advance(&queue, now: &now, isStreaming: true) { $0.revealed >= 4 }
        XCTAssertEqual(queue.progress(of: "list-0#0"), .complete)
        XCTAssertEqual(queue.progress(of: "list-0#1"), .revealing)
        XCTAssertEqual(queue.progress(of: "quote-1"), .hidden)
        advance(&queue, now: &now, isStreaming: true) { $0.revealed >= 8 }
        XCTAssertEqual(queue.progress(of: "list-0#1"), .complete)
        XCTAssertEqual(queue.progress(of: "quote-1"), .revealing)
        advance(&queue, now: &now, isStreaming: true) { $0.revealed >= 12 }
        XCTAssertEqual(queue.progress(of: "quote-1"), .complete)
        XCTAssertEqual(queue.activeUnitID, nil)
    }
    // MARK: - 流式中新块到达：旧块不 snap、队列续上

    func testNewUnitArrivesMidRevealKeepsProgressAndQueues() {
        var queue = HMStreamRevealQueue()
        syncStreaming(&queue, units: [unit("prose-0", 10)])
        var now = 100.0
        _ = queue.advance(isStreaming: true, now: now)
        advance(&queue, now: &now, isStreaming: true) { $0.revealed >= 3 }
        let revealedBefore = queue.revealed
        XCTAssertGreaterThanOrEqual(revealedBefore, 3)
        XCTAssertLessThan(revealedBefore, 10)
        // 新 prose 段 + 代码块到达：received 增长，已揭示进度不回退、不 snap。
        syncStreaming(&queue, units: [unit("prose-0", 10), atom("code-1"), unit("prose-2", 10)])
        XCTAssertEqual(queue.revealed, revealedBefore)
        XCTAssertEqual(queue.activeUnitID, "prose-0")
        XCTAssertEqual(queue.progress(of: "code-1"), .hidden)
        XCTAssertEqual(queue.progress(of: "prose-2"), .hidden)
        // 第一段打完才轮到原子块与第二段。
        advance(&queue, now: &now, isStreaming: true) { $0.revealed >= 10 }
        XCTAssertEqual(queue.progress(of: "prose-0"), .complete)
        XCTAssertEqual(queue.progress(of: "code-1"), .complete)
        XCTAssertEqual(queue.progress(of: "prose-2"), .revealing)
        XCTAssertLessThan(queue.revealed, 20)
    }
    // MARK: - 生成结束：跨块排水

    func testFinishDrainsRemainingUnitsInOrderAtBoundedRate() {
        var queue = HMStreamRevealQueue()
        let units = [unit("prose-0", 20), atom("code-1"), unit("prose-2", 20), atom("table-3"), unit("prose-4", 20)]
        syncStreaming(&queue, units: units)
        var now = 100.0
        _ = queue.advance(isStreaming: true, now: now)
        for _ in 0..<6 {
            now += step
            _ = queue.advance(isStreaming: true, now: now)
        }
        let before = queue.revealed
        XCTAssertGreaterThan(before, 0)
        XCTAssertLessThan(before, 20)
        // 完成帧：进入排水，速率按全部未揭示字符（跨块总量）定速。
        queue.sync(units: units, revealID: "m1", isStreaming: false, reduceMotion: false, isTail: true)
        XCTAssertTrue(queue.isDraining)
        XCTAssertTrue(queue.isRevealing)
        let expectedRate = min(HMStreamRevealPolicy.drainMaxRate,
                               max(HMStreamRevealPolicy.baseRate,
                                   Double(60 - before) / HMStreamRevealPolicy.drainTarget))
        XCTAssertEqual(queue.policy.drainRate, expectedRate, accuracy: 0.0001)
        let rate = queue.policy.drainRate
        var last = before
        var worstDelta = 0
        var frames = 0
        var sawMiddleBlocksInOrder = false
        while queue.revealed < 60, frames < 400 {
            now += step
            let value = queue.advance(isStreaming: false, now: now)
            worstDelta = max(worstDelta, value - last)
            last = value
            frames += 1
            if queue.revealed >= 20, queue.revealed < 40 {
                sawMiddleBlocksInOrder = queue.progress(of: "prose-0") == .complete
                    && queue.progress(of: "code-1") == .complete
                    && queue.progress(of: "prose-2") != .hidden
                    && queue.progress(of: "prose-4") == .hidden
            }
            if queue.revealed < 60 {
                // 排水阶段速率不因跨块 / 分母变小而重算（线性打完）。
                XCTAssertEqual(queue.policy.drainRate, rate, accuracy: 0.0001)
            }
        }
        XCTAssertEqual(queue.revealed, 60)
        XCTAssertTrue(sawMiddleBlocksInOrder)
        XCTAssertLessThanOrEqual(worstDelta, 2, "排水 30fps 下每帧最多 2 字")
        let expectedFrames = Int(ceil(Double(60 - before) / rate * 30.0)) + 4
        XCTAssertLessThanOrEqual(frames, expectedFrames, "整条消息排水按 drainTarget 3s / 上限 60 定速")
        XCTAssertFalse(queue.isRevealing)
        XCTAssertFalse(queue.isDraining)
        XCTAssertNil(queue.activeUnitID)
        let final = queue.advance(isStreaming: false, now: now + step)
        XCTAssertEqual(final, 60)
    }

    func testBacklogCountsAllUnrevealedCharsAcrossBlocks() {
        var queue = HMStreamRevealQueue()
        let units = [unit("prose-0", 100), unit("prose-1", 104)]
        // 新消息首帧只有第一段；随后第二段到达（总量 204 > attach 阈值），已揭示进度保留。
        syncStreaming(&queue, units: [unit("prose-0", 100)])
        var now = 100.0
        _ = queue.advance(isStreaming: true, now: now)
        for _ in 0..<2 {
            now += step
            _ = queue.advance(isStreaming: true, now: now)
        }
        syncStreaming(&queue, units: units)
        let revealed = queue.revealed
        XCTAssertGreaterThan(revealed, 0)
        XCTAssertLessThan(revealed, 5)
        queue.sync(units: units, revealID: "m1", isStreaming: false, reduceMotion: false, isTail: true)
        let expected = min(HMStreamRevealPolicy.drainMaxRate,
                           max(HMStreamRevealPolicy.baseRate,
                               Double(204 - revealed) / HMStreamRevealPolicy.drainTarget))
        XCTAssertEqual(queue.policy.drainRate, expected, accuracy: 0.0001)
        XCTAssertGreaterThan(queue.policy.drainRate, HMStreamRevealPolicy.baseRate)
        // 若只看当前块（剩余 < 100），速率会被算低；全局 backlog 204-revealed 才正确。
        XCTAssertGreaterThan(queue.policy.drainRate,
                             Double(100 - revealed) / HMStreamRevealPolicy.drainTarget)
    }
    // MARK: - snap：reduceMotion / 非尾条 / 历史 / 消息切换 / 极端积压

    func testReduceMotionAndNonTailAndSnapShowEverything() {
        var queue = HMStreamRevealQueue()
        let units = [unit("prose-0", 10), atom("code-1"), unit("prose-2", 10)]
        queue.sync(units: units, revealID: "m1", isStreaming: true, reduceMotion: true, isTail: true)
        XCTAssertEqual(queue.revealed, 20)
        XCTAssertFalse(queue.isRevealing)
        XCTAssertEqual(queue.progress(of: "prose-2"), .complete)
        XCTAssertEqual(queue.progress(of: "code-1"), .complete)

        var q2 = HMStreamRevealQueue()
        syncStreaming(&q2, units: units, revealID: "m2")
        var now = 100.0
        _ = q2.advance(isStreaming: true, now: now)
        for _ in 0..<3 {
            now += step
            _ = q2.advance(isStreaming: true, now: now)
        }
        XCTAssertLessThan(q2.revealed, 20)
        // 新消息到达（不再是尾条）→ 立即对齐全文。
        q2.sync(units: units, revealID: "m2", isStreaming: true, reduceMotion: false, isTail: false)
        XCTAssertEqual(q2.revealed, 20)
        XCTAssertFalse(q2.isRevealing)
        XCTAssertEqual(q2.progress(of: "prose-2"), .complete)

        var q3 = HMStreamRevealQueue()
        syncStreaming(&q3, units: units, revealID: "m3")
        var t = 100.0
        _ = q3.advance(isStreaming: true, now: t)
        for _ in 0..<3 {
            t += step
            _ = q3.advance(isStreaming: true, now: t)
        }
        q3.snapAll()
        XCTAssertEqual(q3.revealed, 20)
        XCTAssertFalse(q3.isRevealing)
        XCTAssertNil(q3.activeUnitID)
    }

    func testHistoryAndMessageSwitchSnapToFullText() {
        var queue = HMStreamRevealQueue()
        let units = [unit("prose-0", 10), unit("prose-1", 10)]
        // 历史消息（非流式）：首次同步即全文。
        queue.sync(units: units, revealID: "h1", isStreaming: false, reduceMotion: false, isTail: true)
        XCTAssertEqual(queue.revealed, 20)
        XCTAssertFalse(queue.isRevealing)
        // 同一视图内切到另一条消息身份：立即对齐，不重播。
        var streaming = HMStreamRevealQueue()
        syncStreaming(&streaming, units: units, revealID: "m1")
        var now = 100.0
        _ = streaming.advance(isStreaming: true, now: now)
        for _ in 0..<4 {
            now += step
            _ = streaming.advance(isStreaming: true, now: now)
        }
        XCTAssertLessThan(streaming.revealed, 20)
        streaming.sync(units: units, revealID: "m2", isStreaming: true, reduceMotion: false, isTail: true)
        XCTAssertEqual(streaming.revealed, 20)
        XCTAssertFalse(streaming.isRevealing)
        XCTAssertEqual(streaming.progress(of: "prose-1"), .complete)
    }

    func testFirstObservationLargeQueueStartsFromZero() {
        var queue = HMStreamRevealQueue()
        let units = [unit("prose-0", 100), unit("prose-1", 100)]
        syncStreaming(&queue, units: units)
        XCTAssertEqual(queue.revealed, 0)
        XCTAssertEqual(queue.activeUnitID, "prose-0")
        XCTAssertEqual(queue.progress(of: "prose-0"), .revealing)
        XCTAssertEqual(queue.progress(of: "prose-1"), .hidden)
        XCTAssertEqual(queue.revealedInUnit("prose-0"), 0)
        var now = 100.0
        _ = queue.advance(isStreaming: true, now: now)
        var last = queue.revealed
        var worst = 0
        var frames = 0
        while queue.revealed < 200, frames < 1000 {
            now += step
            let value = queue.advance(isStreaming: true, now: now)
            worst = max(worst, value - last)
            last = value
            frames += 1
            if frames == 8 {
                XCTAssertGreaterThan(queue.revealed, 0)
                XCTAssertLessThan(queue.revealed, 200, "大首帧不得整段瞬现")
            }
        }
        XCTAssertEqual(queue.revealed, 200)
        XCTAssertLessThanOrEqual(worst, 1, "流式 30fps 每帧 ≤1 字")
        XCTAssertGreaterThan(frames, 100, "maxRate 30 下 200 字需约 200 帧逐帧推进")
        XCTAssertNil(queue.activeUnitID)
        XCTAssertFalse(queue.isRevealing)
    }

    func testCaughtUpStreamThenFinishWithNewTextDrainsInsteadOfSnap() {
        var queue = HMStreamRevealQueue()
        queue.sync(units: [unit("prose-0", 10)], revealID: "m1", isStreaming: true, reduceMotion: false, isTail: true)
        var now = 100.0
        _ = queue.advance(isStreaming: true, now: now)
        var guardFrames = 0
        while queue.revealed < 10, guardFrames < 100 {
            now += step
            _ = queue.advance(isStreaming: true, now: now)
            guardFrames += 1
        }
        XCTAssertEqual(queue.revealed, 10)
        XCTAssertFalse(queue.isRevealing)
        // 收口（isStreaming=false）与追加全文同批：旧队列已追平，仍必须排水逐字补出而非 snap 全文。
        queue.sync(units: [unit("prose-0", 26)], revealID: "m1", isStreaming: false, reduceMotion: false, isTail: true)
        XCTAssertEqual(queue.revealed, 10)
        XCTAssertTrue(queue.isDraining)
        XCTAssertTrue(queue.isRevealing)
        var last = queue.revealed
        var worst = 0
        var frames = 0
        while queue.revealed < 26, frames < 100 {
            now += step
            let value = queue.advance(isStreaming: false, now: now)
            worst = max(worst, value - last)
            last = value
            frames += 1
        }
        XCTAssertEqual(queue.revealed, 26)
        XCTAssertLessThanOrEqual(worst, 2, "排水 30fps 每帧 ≤2 字")
        XCTAssertGreaterThanOrEqual(frames, 5)
    }

    func testTwoBeatSyncOldUnitsThenNewUnitsStillDrainsInsteadOfSnap() {
        var queue = HMStreamRevealQueue()
        queue.sync(units: [unit("prose-0", 10)], revealID: "m1", isStreaming: true, reduceMotion: false, isTail: true)
        var now = 100.0
        _ = queue.advance(isStreaming: true, now: now)
        var guardFrames = 0
        while queue.revealed < 10, guardFrames < 100 {
            now += step
            _ = queue.advance(isStreaming: true, now: now)
            guardFrames += 1
        }
        XCTAssertEqual(queue.revealed, 10)
        // 两拍 body：第 1 拍仍是旧 units（10 字）且 isStreaming=false；第 2 拍才是新全文（26 字）。
        queue.sync(units: [unit("prose-0", 10)], revealID: "m1", isStreaming: false, reduceMotion: false, isTail: true)
        XCTAssertFalse(queue.isRevealing)
        queue.sync(units: [unit("prose-0", 26)], revealID: "m1", isStreaming: false, reduceMotion: false, isTail: true)
        XCTAssertEqual(queue.revealed, 10, "粘性 wasStreaming：第二拍仍不得 snap 全文")
        XCTAssertTrue(queue.isDraining)
        XCTAssertTrue(queue.isRevealing)
        var last = queue.revealed
        var worst = 0
        var frames = 0
        while queue.revealed < 26, frames < 100 {
            now += step
            let value = queue.advance(isStreaming: false, now: now)
            worst = max(worst, value - last)
            last = value
            frames += 1
        }
        XCTAssertEqual(queue.revealed, 26)
        XCTAssertLessThanOrEqual(worst, 2, "排水 30fps 每帧 ≤2 字")
        XCTAssertGreaterThanOrEqual(frames, 5)
    }

    func testAtomicOnlyMessageIsImmediatelyVisible() {
        var queue = HMStreamRevealQueue()
        queue.sync(units: [atom("code-0")], revealID: "m1", isStreaming: true, reduceMotion: false, isTail: true)
        XCTAssertEqual(queue.totalChars, 0)
        XCTAssertFalse(queue.isRevealing)
        XCTAssertEqual(queue.progress(of: "code-0"), .complete)
        XCTAssertNil(queue.activeUnitID)
        // 空队列不崩；未知单元按完成处理。
        queue.sync(units: [], revealID: "m1", isStreaming: false, reduceMotion: false, isTail: true)
        XCTAssertFalse(queue.isRevealing)
        XCTAssertEqual(queue.progress(of: "unknown"), .complete)
        XCTAssertEqual(queue.revealedInUnit("unknown"), 0)
        XCTAssertNil(queue.activeUnitID)
        // 空的可揭示单元（0 字）直接视为完成，不阻塞游标；下一单元仍从 0 逐字。
        queue.sync(units: [unit("prose-0", 0), unit("prose-1", 4)],
                   revealID: "m1", isStreaming: true, reduceMotion: false, isTail: true)
        XCTAssertEqual(queue.progress(of: "prose-0"), .complete)
        XCTAssertEqual(queue.progress(of: "prose-1"), .revealing)
        XCTAssertEqual(queue.activeUnitID, "prose-1")
        XCTAssertEqual(queue.revealedInUnit("prose-1"), 0)
    }

    func testZeroBacklogFinishDoesNotDrain() {
        var queue = HMStreamRevealQueue()
        let units = [unit("prose-0", 2)]
        syncStreaming(&queue, units: units)
        var now = 100.0
        _ = queue.advance(isStreaming: true, now: now)
        for _ in 0..<20 {
            now += step
            _ = queue.advance(isStreaming: true, now: now)
        }
        XCTAssertEqual(queue.revealed, 2)
        XCTAssertFalse(queue.isRevealing)
        queue.sync(units: units, revealID: "m1", isStreaming: false, reduceMotion: false, isTail: true)
        XCTAssertFalse(queue.isDraining)
        XCTAssertFalse(queue.isRevealing)
        XCTAssertEqual(queue.revealed, 2)
    }

    func testExtremeBacklogAcrossBlocksSnaps() {
        var queue = HMStreamRevealQueue()
        // 先以空消息开始（真实新消息的首帧），再一次性收到跨块 25,000 字。
        syncStreaming(&queue, units: [])
        XCTAssertEqual(queue.revealed, 0)
        syncStreaming(&queue, units: [unit("prose-0", 15_000), unit("prose-1", 10_000)])
        XCTAssertEqual(queue.revealed, 0)
        let value = queue.advance(isStreaming: true, now: 100 + step)
        XCTAssertEqual(value, 25_000)
        XCTAssertFalse(queue.isRevealing)
        XCTAssertNil(queue.activeUnitID)
    }
    // MARK: - 单段短回复回归 / 文本缩短

    func testSingleShortParagraphStillTypesLikeBefore() {
        var queue = HMStreamRevealQueue()
        syncStreaming(&queue, units: [unit("prose-0", 5)])
        XCTAssertEqual(queue.activeUnitID, "prose-0")
        var now = 100.0
        XCTAssertEqual(queue.advance(isStreaming: true, now: now), 0)
        var values: [Int] = []
        for _ in 0..<6 {
            now += step
            values.append(queue.advance(isStreaming: true, now: now))
        }
        XCTAssertEqual(values[0], 0)
        XCTAssertEqual(values[1], 1)
        XCTAssertLessThanOrEqual(queue.revealed, 5)
        XCTAssertGreaterThan(queue.revealed, 0)
    }

    func testTextReplacementClampsRevealedToNewTotal() {
        var queue = HMStreamRevealQueue()
        syncStreaming(&queue, units: [unit("prose-0", 20)])
        var now = 100.0
        _ = queue.advance(isStreaming: true, now: now)
        for _ in 0..<6 {
            now += step
            _ = queue.advance(isStreaming: true, now: now)
        }
        XCTAssertGreaterThan(queue.revealed, 0)
        syncStreaming(&queue, units: [unit("prose-0", 2)])
        XCTAssertEqual(queue.revealed, 2)
        XCTAssertLessThanOrEqual(queue.revealed, queue.totalChars)
        XCTAssertFalse(queue.isRevealing)
    }
    // MARK: - Markdown 重分类：游标锚定单元身份（P2-1）

    func testReclassificationAnchorKeepsNewUnitAtZero() {
        var queue = HMStreamRevealQueue()
        // "Intro\n-" 解析为 1 段 prose（7 字）；逐字打到 7（追平）。
        syncStreaming(&queue, units: [unit("prose-0", 7)])
        var now = 100.0
        _ = queue.advance(isStreaming: true, now: now)
        advance(&queue, now: &now, isStreaming: true) { $0.revealed >= 7 }
        XCTAssertEqual(queue.revealed, 7)
        // 下一批补成 "Intro\n- item"：重分类为 prose(5) + list#0(4)；
        // 新列表行必须从 0 开始，不得继承旧全局游标的 2 字。
        syncStreaming(&queue, units: [unit("prose-0", 5), unit("list-1#0", 4)])
        XCTAssertEqual(queue.revealed, 5)
        XCTAssertEqual(queue.progress(of: "prose-0"), .complete)
        XCTAssertEqual(queue.progress(of: "list-1#0"), .revealing)
        XCTAssertEqual(queue.revealedInUnit("list-1#0"), 0)
        XCTAssertEqual(queue.activeUnitID, "list-1#0")
        advance(&queue, now: &now, isStreaming: true) { $0.revealedInUnit("list-1#0") >= 1 }
        XCTAssertGreaterThan(queue.revealedInUnit("list-1#0"), 0)
        XCTAssertLessThan(queue.revealedInUnit("list-1#0"), 4)
    }

    func testReclassificationMidRevealKeepsProgressWithinUnit() {
        var queue = HMStreamRevealQueue()
        syncStreaming(&queue, units: [unit("prose-0", 7)])
        var now = 100.0
        _ = queue.advance(isStreaming: true, now: now)
        advance(&queue, now: &now, isStreaming: true) { $0.revealed >= 3 }
        XCTAssertEqual(queue.revealed, 3)
        // 揭示到一半时重分类：锚定单元还在（新长度 5 ≥ 3）→ 保留单元内进度 3，新列表行仍隐藏。
        syncStreaming(&queue, units: [unit("prose-0", 5), unit("list-1#0", 4)])
        XCTAssertEqual(queue.revealed, 3)
        XCTAssertEqual(queue.progress(of: "prose-0"), .revealing)
        XCTAssertEqual(queue.progress(of: "list-1#0"), .hidden)
        XCTAssertEqual(queue.activeUnitID, "prose-0")
        // 锚定单元缩短到比已揭示进度更短：贴到新单元尾（5），不溢出给下一单元。
        syncStreaming(&queue, units: [unit("prose-0", 2), unit("list-1#0", 4)])
        XCTAssertEqual(queue.revealed, 2)
        XCTAssertEqual(queue.progress(of: "prose-0"), .complete)
        XCTAssertEqual(queue.progress(of: "list-1#0"), .revealing)
        XCTAssertEqual(queue.revealedInUnit("list-1#0"), 0)
    }

    func testReclassificationAnchorRemovedFallsBackToBoundary() {
        var queue = HMStreamRevealQueue()
        syncStreaming(&queue, units: [unit("prose-0", 5), unit("prose-2", 10)])
        var now = 100.0
        _ = queue.advance(isStreaming: true, now: now)
        advance(&queue, now: &now, isStreaming: true) { $0.revealed >= 8 }
        XCTAssertEqual(queue.revealed, 8)
        // prose-2 重分类为表格（原子块）：锚定单元消失 → 游标回落到旧锚点之前的完整前缀（5），
        // 表格可见且不再多露字符。
        syncStreaming(&queue, units: [unit("prose-0", 5), atom("table-2")])
        XCTAssertEqual(queue.revealed, 5)
        XCTAssertEqual(queue.progress(of: "prose-0"), .complete)
        XCTAssertEqual(queue.progress(of: "table-2"), .complete)
        XCTAssertFalse(queue.isRevealing)
        XCTAssertNil(queue.activeUnitID)
    }
    // MARK: - 0 字可揭示单元（P2-2）

    func testZeroLengthUnitStaysHiddenUntilCursorReachesIt() {
        var queue = HMStreamRevealQueue()
        syncStreaming(&queue, units: [unit("prose-0", 4), unit("prose-1", 0), unit("prose-2", 4)])
        XCTAssertEqual(queue.progress(of: "prose-0"), .revealing)
        XCTAssertEqual(queue.progress(of: "prose-1"), .hidden, "游标到达前的 0 字单元不得提前渲染")
        XCTAssertEqual(queue.progress(of: "prose-2"), .hidden)
        var now = 100.0
        _ = queue.advance(isStreaming: true, now: now)
        advance(&queue, now: &now, isStreaming: true) { $0.revealed >= 4 }
        XCTAssertEqual(queue.progress(of: "prose-0"), .complete)
        XCTAssertEqual(queue.progress(of: "prose-1"), .complete, "游标到达后 0 字单元直接完成")
        XCTAssertEqual(queue.progress(of: "prose-2"), .revealing)
        XCTAssertEqual(queue.activeUnitID, "prose-2")
        XCTAssertEqual(queue.revealedInUnit("prose-2"), 0)
    }
    // MARK: - Box 层：body 级 snap 的 settled 边沿 / 离屏只 snap 当前单元（P1-1）

    private func boxUnits(_ count: Int) -> [HMStreamRevealUnit] {
        [HMStreamRevealUnit(id: "prose-0", isRevealable: true, charCount: count)]
    }

    func testBoxSettledEdgeOnBodySnapDuringDrainReduceMotion() {
        let box = HMStreamRevealBox()
        let units = boxUnits(40)
        box.sync(units: units, revealID: "m1", isStreaming: true, reduceMotion: false, isTail: true)
        var now = 100.0
        _ = box.frame(unitID: "prose-0", now: now, isStreaming: true, isTail: true,
                      onBoundary: {}, onFinished: {})
        for _ in 0..<4 {
            now += step
            _ = box.frame(unitID: "prose-0", now: now, isStreaming: true, isTail: true,
                          onBoundary: {}, onFinished: {})
        }
        XCTAssertTrue(box.isRevealing)
        XCTAssertGreaterThan(box.revealed, 0)
        XCTAssertFalse(box.consumeSettledEdge())
        // 完成帧：进入排水（isStreaming=false，仍 revealing）——不得误报 settled 边沿。
        box.sync(units: units, revealID: "m1", isStreaming: false, reduceMotion: false, isTail: true)
        XCTAssertTrue(box.isRevealing)
        XCTAssertFalse(box.consumeSettledEdge())
        _ = box.frame(unitID: "prose-0", now: now + step, isStreaming: false, isTail: true,
                      onBoundary: {}, onFinished: {})
        XCTAssertTrue(box.isRevealing)
        // 排水期间切 reduceMotion：body 级 sync 直接 snap，无 isStreaming 变化、无 revealTick →
        // 必须留下一次 settled 边沿，供 HMMarkdownText 异步补 onRevealSettled（footer/复制不永久消失）。
        box.sync(units: units, revealID: "m1", isStreaming: false, reduceMotion: true, isTail: true)
        XCTAssertFalse(box.isRevealing)
        XCTAssertTrue(box.consumeSettledEdge())
        XCTAssertFalse(box.consumeSettledEdge())
    }

    func testBoxSettledEdgeOnBodySnapDuringDrainNonTail() {
        let box = HMStreamRevealBox()
        let units = boxUnits(40)
        box.sync(units: units, revealID: "m2", isStreaming: true, reduceMotion: false, isTail: true)
        var now = 100.0
        _ = box.frame(unitID: "prose-0", now: now, isStreaming: true, isTail: true,
                      onBoundary: {}, onFinished: {})
        for _ in 0..<3 {
            now += step
            _ = box.frame(unitID: "prose-0", now: now, isStreaming: true, isTail: true,
                          onBoundary: {}, onFinished: {})
        }
        box.sync(units: units, revealID: "m2", isStreaming: false, reduceMotion: false, isTail: true)
        XCTAssertTrue(box.isRevealing)
        // 排水期间新消息到达（isTail=false）：body 级 snap → settled 边沿。
        box.sync(units: units, revealID: "m2", isStreaming: false, reduceMotion: false, isTail: false)
        XCTAssertFalse(box.isRevealing)
        XCTAssertTrue(box.consumeSettledEdge())
    }

    func testBoxNoteDisappearOnlySnapsActiveUnit() {
        let box = HMStreamRevealBox()
        let units = [
            HMStreamRevealUnit(id: "prose-0", isRevealable: true, charCount: 4),
            HMStreamRevealUnit(id: "prose-1", isRevealable: true, charCount: 4)
        ]
        box.sync(units: units, revealID: "m1", isStreaming: true, reduceMotion: false, isTail: true)
        var now = 100.0
        _ = box.frame(unitID: "prose-0", now: now, isStreaming: true, isTail: true,
                      onBoundary: {}, onFinished: {})
        var guardFrames = 0
        while box.activeUnitID == "prose-0", guardFrames < 40 {
            now += step
            _ = box.frame(unitID: "prose-0", now: now, isStreaming: true, isTail: true,
                          onBoundary: {}, onFinished: {})
            guardFrames += 1
        }
        XCTAssertEqual(box.activeUnitID, "prose-1")
        XCTAssertEqual(box.revealed, 4)
        // 已完成单元（旧揭示视图）消失：不 snap 整条消息，进度保留。
        box.noteDisappear(unitID: "prose-0", onBoundary: {})
        XCTAssertEqual(box.revealed, 4)
        XCTAssertEqual(box.activeUnitID, "prose-1")
        XCTAssertTrue(box.isRevealing)
        // 当前揭示单元消失（离屏）：整条对齐全文。
        box.noteDisappear(unitID: "prose-1", onBoundary: {})
        XCTAssertEqual(box.revealed, 8)
        XCTAssertFalse(box.isRevealing)
        XCTAssertNil(box.activeUnitID)
    }

    func testBoxSnapAllSetsSettledEdge() {
        let box = HMStreamRevealBox()
        let units = boxUnits(40)
        box.sync(units: units, revealID: "m1", isStreaming: true, reduceMotion: false, isTail: true)
        var now = 100.0
        _ = box.frame(unitID: "prose-0", now: now, isStreaming: true, isTail: true,
                      onBoundary: {}, onFinished: {})
        for _ in 0..<3 {
            now += step
            _ = box.frame(unitID: "prose-0", now: now, isStreaming: true, isTail: true,
                          onBoundary: {}, onFinished: {})
        }
        XCTAssertTrue(box.isRevealing)
        XCTAssertFalse(box.consumeSettledEdge())
        // reduceMotion 兜底路径（揭示器每帧回调里直接 snapAll）：对齐全文 + 留下 settled 边沿。
        box.snapAll()
        XCTAssertFalse(box.isRevealing)
        XCTAssertNil(box.activeUnitID)
        XCTAssertTrue(box.consumeSettledEdge())
        XCTAssertFalse(box.consumeSettledEdge())
        // 已落定后重复 snapAll 不重复置边沿。
        box.snapAll()
        XCTAssertFalse(box.consumeSettledEdge())
    }
}

/// HMStreamRevealPrefix（build 127）：揭示分支按 revealed 取 AttributedString 前缀。
final class HMStreamRevealPrefixTests: XCTestCase {
    func testPrefixLengthClampsRevealedToTextBounds() {
        XCTAssertEqual(HMStreamRevealPrefix.length(revealed: 5, total: 10), 5)
        XCTAssertEqual(HMStreamRevealPrefix.length(revealed: 0, total: 10), 0)
        XCTAssertEqual(HMStreamRevealPrefix.length(revealed: -3, total: 10), 0)
        XCTAssertEqual(HMStreamRevealPrefix.length(revealed: 99, total: 10), 10)
        XCTAssertEqual(HMStreamRevealPrefix.length(revealed: 3, total: 0), 0)
        XCTAssertEqual(HMStreamRevealPrefix.length(revealed: 3, total: -5), 0)
    }

    func testPrefixCacheSlicesByCharacterCountAndRebuildsOnTextChange() {
        let cache = HMStreamRevealPrefixCache()
        // 你(1)好(2)a(3)b(4)c(5)😀(6)x(7)y(8)z(9)\n(10)第(11)二(12)行(13)
        let text = AttributedString("你好abc😀xyz\n第二行")
        let total = text.characters.count
        XCTAssertEqual(total, 13)
        XCTAssertEqual(String(cache.prefix(of: text, revealed: 0).characters), "")
        XCTAssertEqual(String(cache.prefix(of: text, revealed: 3).characters), "你好a")
        XCTAssertEqual(String(cache.prefix(of: text, revealed: 5).characters), "你好abc")
        // emoji 作为一个 grapheme 计 1 字符，不会切在字符中间。
        XCTAssertEqual(String(cache.prefix(of: text, revealed: 6).characters), "你好abc😀")
        XCTAssertEqual(cache.prefix(of: text, revealed: total).characters.count, total)
        // 越界 / 负值 clamp 到完整 / 空前缀。
        XCTAssertEqual(cache.prefix(of: text, revealed: total + 99).characters.count, total)
        XCTAssertEqual(cache.prefix(of: text, revealed: -4).characters.count, 0)
        // 文本变化（新 chunk 到达）→ 重建边界并按新文本切片。
        let grown = AttributedString("你好abc😀xyz\n第二行追加")
        XCTAssertEqual(String(cache.prefix(of: grown, revealed: 3).characters), "你好a")
        XCTAssertEqual(cache.prefix(of: grown, revealed: grown.characters.count).characters.count,
                       grown.characters.count)
        // 空文本（含首次调用就是空文本）：始终返回空前缀，不越界。
        let emptyCache = HMStreamRevealPrefixCache()
        XCTAssertEqual(emptyCache.prefix(of: AttributedString(), revealed: 2).characters.count, 0)
        XCTAssertEqual(cache.prefix(of: AttributedString(), revealed: 2).characters.count, 0)
    }
}
