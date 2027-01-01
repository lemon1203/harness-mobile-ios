// HMStreamRevealPolicyTests：流式揭示前沿策略（build 134 全程匀速 / 每帧 ≤1 字 / 首帧 / 排水 / snap / 极端保护；build 135 运行时档位速率）。
import Foundation
// check.py 的 import 扫描不识别属性前缀（白名单不含 XCTest，见 docs/xctest-plan.md）。
@preconcurrency import XCTest

/// HMStreamRevealPolicy 纯逻辑状态机（build 134 修订）：
/// 全程匀速 baseRate 18 字符/秒（流式与收尾排水统一，30fps 下约 0.6 字/帧）、无 backlog/elapsed 追赶加速；
/// 硬约束单次 advance 最多揭示 1 个字符（maxCharsPerFrame=1、carry 封顶 <1），掉帧/低帧率宁可慢也不跳；
/// 首帧只建时间基准不吐字、首次观察流式一律从 0 逐字（大首包不瞬现）、生成结束进入排水（不 snap）、
/// reduceMotion / 离屏 / 消息替换 snap、极端积压（hardBacklogLimit 20,000 / hardLag 600s）才强制对齐。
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
    // MARK: - 常量设计区间（build 134：全程匀速 + 每帧 ≤1 字）
    func testConstantsStayInDesignRange() {
        XCTAssertTrue((16.0...20.0).contains(HMStreamRevealPolicy.baseRate))
        XCTAssertEqual(HMStreamRevealPolicy.baseRate, 18, accuracy: 0.0001, "标准/默认速率保持 18")
        XCTAssertEqual(HMStreamRevealPolicy().rate, HMStreamRevealPolicy.baseRate, accuracy: 0.0001,
                       "build 135：默认运行时速率 = 标准档 18（旧调用 / 旧测试行为不变）")
        XCTAssertEqual(HMStreamRevealPolicy.rateCeiling, 30, accuracy: 0.0001, "速率上限 30（30fps 单帧 ≤1 字）")
        XCTAssertEqual(HMStreamRevealPolicy.maxCharsPerFrame, 1, "硬约束每帧最多揭示 1 字")
        XCTAssertLessThan(HMStreamRevealPolicy.maxCarry, 1, "carry 必须封顶 <1，避免后续帧一次性补吐多字")
        XCTAssertGreaterThan(HMStreamRevealPolicy.maxCarry, 0)
        XCTAssertEqual(HMStreamRevealPolicy.maxStep, 0.1, accuracy: 0.0001)
        XCTAssertEqual(HMStreamRevealPolicy.resumeGap, 0.5, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(HMStreamRevealPolicy.hardBacklogLimit, 10_000)
        XCTAssertEqual(HMStreamRevealPolicy.hardLag, 600, accuracy: 0.0001, "build 134：hardLag 120→600（长积压不提前整块对齐）")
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
        XCTAssertLessThanOrEqual(values[0], 1, "30fps 每帧最多 1 字（首帧可能因浮点截断为 0）")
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
        XCTAssertGreaterThan(guardFrames, 250, "baseRate 18 下 200 字需约 333 帧逐帧推进而非一次性全文")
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
    // MARK: - 稳态节奏 / 快流不爆发（全程匀速 baseRate 18 + 每帧 ≤1 字）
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
        // 一次 flush 来 200 字（快上游）：全程 baseRate 18（无追赶加速）+ 每帧 ≤1 字，不整段倒、不后段变快。
        policy.update(received: 205, messageID: "m1", isStreaming: true, reduceMotion: false)
        var last = policy.revealed
        var worstDelta = 0
        var deltas: [Int] = []
        for _ in 0..<20 {
            now += step
            let value = policy.advance(now: now)
            deltas.append(value - last)
            worstDelta = max(worstDelta, value - last)
            last = value
        }
        XCTAssertLessThanOrEqual(worstDelta, 1)
        XCTAssertTrue(deltas.allSatisfy { $0 == 0 || $0 == 1 }, "快流每帧 delta ∈ {0,1}")
        XCTAssertGreaterThan(policy.revealed, 5)
        XCTAssertLessThan(policy.revealed, 205)
    }
    // MARK: - 生成结束：排水而不是 snap（排水同样 baseRate，不冲 60）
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
        // build 134：全程匀速——drainRate 固定等于 baseRate（不再按 backlog/drainTarget 定速、不冲 60）。
        XCTAssertEqual(policy.drainRate, HMStreamRevealPolicy.baseRate, accuracy: 0.0001, "drainRate == baseRate")
        let backlogAtFinish = 205 - beforeFinish
        var last = beforeFinish
        var worstDelta = 0
        var drainFrames = 0
        var deltas: [Int] = []
        while policy.revealed < 205, drainFrames < 400 {
            now += step
            let value = policy.advance(now: now)
            deltas.append(value - last)
            worstDelta = max(worstDelta, value - last)
            last = value
            drainFrames += 1
        }
        XCTAssertEqual(policy.revealed, 205)
        XCTAssertLessThanOrEqual(worstDelta, 1, "排水 30fps 每帧 ≤1 字（build 134 硬约束）")
        XCTAssertTrue(deltas.allSatisfy { $0 == 0 || $0 == 1 }, "排水每帧 delta ∈ {0,1}")
        XCTAssertGreaterThan(drainFrames, 30, "排水应为逐帧推进而非 snap")
        let expectedFrames = Int(ceil(Double(backlogAtFinish) / HMStreamRevealPolicy.baseRate * 30.0)) + 4
        XCTAssertLessThanOrEqual(drainFrames, expectedFrames, "按 baseRate 18 匀速排完（不再有 60cps 加速段）")
        XCTAssertFalse(policy.isActive)
        XCTAssertEqual(policy.advance(now: now + step), 205)
    }
    func testDrainRateFixedAtBaseRate() {
        var policy = primed(0)
        policy.update(received: 800, messageID: "m1", isStreaming: true, reduceMotion: false)
        var now = 100.0
        _ = run(&policy, frames: 3, now: &now)
        let before = policy.revealed
        policy.finish(received: 800, messageID: "m1", reduceMotion: false)
        // build 134：排水速率固定 baseRate（旧的 drainMaxRate 60 封顶已删除）。
        XCTAssertEqual(policy.drainRate, HMStreamRevealPolicy.baseRate, accuracy: 0.0001)
        XCTAssertLessThan(policy.drainRate, 60, "排水不再冲到 60 字/秒")
        var last = before
        var worstDelta = 0
        var deltas: [Int] = []
        for _ in 0..<30 {
            now += step
            let value = policy.advance(now: now)
            deltas.append(value - last)
            worstDelta = max(worstDelta, value - last)
            last = value
        }
        XCTAssertLessThanOrEqual(worstDelta, 1, "排水 30fps 每帧 ≤1 字")
        XCTAssertTrue(deltas.allSatisfy { $0 == 0 || $0 == 1 }, "排水每帧 delta ∈ {0,1}")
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
        // 屏幕内流式：等待超过 hardLag（600s）也不硬截，只保持 baseRate 继续打（不整块跳出）。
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
        // 先跑一帧排水（记下进入排水的时刻），再等超过 hardLag（600s）→ 极端保护才强制对齐。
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
        // 约 100 字符/秒 × 130 秒（超过旧 hardLag 120s）：全程 baseRate 18 → 30fps 每帧 ≤1 字，无追赶加速、流式不得硬截。
        for frame in 0..<(130 * 30) {
            received += (frame % 3 == 2 ? 4 : 3)
            policy.update(received: received, messageID: "m1", isStreaming: true, reduceMotion: false)
            now += step
            let value = policy.advance(now: now)
            worstDelta = max(worstDelta, value - last)
            last = value
        }
        XCTAssertEqual(received, 13_000)
        XCTAssertLessThanOrEqual(worstDelta, 1, "流式期间 30fps 下每帧最多 1 字（无追赶加速）")
        XCTAssertTrue(policy.isActive)
        XCTAssertEqual(policy.phase, .streaming)
        XCTAssertLessThan(policy.revealed, received, "130s 快流仍在流式，不因 elapsed / hardLag 整块对齐")
        XCTAssertTrue((2_330...2_350).contains(policy.revealed), "130s × 18cps 匀速 ≈ 2339 字（无加速段），实际 \(policy.revealed)")
        XCTAssertGreaterThan(received - policy.revealed, 1_000)
        // 生成结束：进入排水，按 baseRate 18 匀速继续打完，不冲 60、不提前 snap。
        policy.finish(received: received, messageID: "m1", reduceMotion: false)
        XCTAssertTrue(policy.isDraining)
        XCTAssertEqual(policy.drainRate, HMStreamRevealPolicy.baseRate, accuracy: 0.0001)
        let beforeDrain = policy.revealed
        XCTAssertEqual(policy.revealed, beforeDrain)
        var worstDrainDeltaBeforeSnap = 0
        var snappedByHardLag = false
        var frames = 0
        while policy.revealed < received, frames < 20_000 {
            now += step
            let value = policy.advance(now: now)
            let delta = value - last
            if delta > 1 {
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
        XCTAssertLessThanOrEqual(worstDrainDeltaBeforeSnap, 1, "排水 30fps 下每帧最多 1 字（hardLag 前）")
        XCTAssertFalse(snappedByHardLag, "10661 字积压按 18cps 排水约 592s < hardLag 600s，不应提前 snap")
        XCTAssertLessThan(frames, Int(HMStreamRevealPolicy.hardLag * 30.0), "在 hardLag 600s 兜底之前自然排完")
        XCTAssertGreaterThan(frames, 17_000, "长积压按 18cps 匀速逐帧排水（约 17767 帧）")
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
                XCTAssertLessThanOrEqual(value - last, 1, "流式每帧最多 1 字")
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
            XCTAssertLessThanOrEqual(value - last, 1, "排水每帧最多 1 字")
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
        var streamDeltas: [Int] = []
        // 快上游：约 100 字符/秒，每 75ms flush 7–8 字，30fps 时钟每 flush 2–3 帧，持续约 5 秒。
        for flush in 0..<66 {
            received += (flush % 2 == 0 ? 8 : 7)
            policy.update(received: received, messageID: "m1", isStreaming: true, reduceMotion: false)
            for _ in 0..<(flush % 2 == 0 ? 3 : 2) {
                now += step
                let value = policy.advance(now: now)
                streamDeltas.append(value - last)
                worstStreamDelta = max(worstStreamDelta, value - last)
                last = value
            }
        }
        XCTAssertEqual(received, 495)
        XCTAssertLessThanOrEqual(worstStreamDelta, 1, "流式期间 30fps 下每帧最多 1 字（build 134 无追赶加速）")
        XCTAssertTrue(streamDeltas.allSatisfy { $0 == 0 || $0 == 1 }, "快流每帧 delta ∈ {0,1}")
        // 全程匀速：165 帧 × 0.6 ≈ 99 字，不因 backlog 冲到 30cps。
        XCTAssertTrue((90...110).contains(policy.revealed), "快流仍按 baseRate 18 匀速，实际 \(policy.revealed)")
        XCTAssertLessThan(policy.revealed, received, "快上游必然有积压，交给排水")
        policy.finish(received: received, messageID: "m1", reduceMotion: false)
        XCTAssertTrue(policy.isDraining)
        let backlogAtFinish = received - policy.revealed
        // build 134：排水同样 baseRate（不再按 backlog/drainTarget 定速、不冲 60）。
        XCTAssertEqual(policy.drainRate, HMStreamRevealPolicy.baseRate, accuracy: 0.0001)
        var worstDrainDelta = 0
        var drainFrames = 0
        var drainDeltas: [Int] = []
        while policy.revealed < received, drainFrames < 800 {
            now += step
            let value = policy.advance(now: now)
            drainDeltas.append(value - last)
            worstDrainDelta = max(worstDrainDelta, value - last)
            last = value
            drainFrames += 1
        }
        XCTAssertEqual(policy.revealed, received)
        XCTAssertLessThanOrEqual(worstDrainDelta, 1, "排水 30fps 下每帧最多 1 字")
        XCTAssertTrue(drainDeltas.allSatisfy { $0 == 0 || $0 == 1 }, "排水每帧 delta ∈ {0,1}")
        let expectedDrainFrames = Int(ceil(Double(backlogAtFinish) / HMStreamRevealPolicy.baseRate * 30.0)) + 4
        XCTAssertLessThanOrEqual(drainFrames, expectedDrainFrames, "排水按 baseRate 18 匀速（不再有 60cps 加速段）")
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
        // build 134：dt 封顶 0.1s × 18cps = 1.8 → 每帧最多 1 字（carry 封顶 <1，不补吐 2 字）；低帧率宁可慢。
        XCTAssertEqual(values, [1, 2, 3, 4, 5, 6], "低帧率下每帧恰好推进 1 字")
        XCTAssertEqual(policy.revealed, 6)
        XCTAssertLessThan(policy.revealed, 10, "低帧率宁可慢也不跳（不再单帧多字）")
        // 继续按低帧率推进：每帧仍恰好 1 字，逐帧打完。
        for _ in 0..<4 {
            now += 0.12
            values.append(policy.advance(now: now))
        }
        XCTAssertEqual(values, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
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
        // baseRate 18：30fps 每帧 ≤1 字；首帧可能因 dt×rate 浮点略小于 1 为 0，下一帧必推进。
        XCTAssertGreaterThanOrEqual(second, 40)
        XCTAssertLessThanOrEqual(second - 40, 1, "30fps 每帧最多 1 字")
        XCTAssertGreaterThan(third, 40)
        XCTAssertLessThanOrEqual(third - 40, 1, "30fps 每帧最多 1 字")
        XCTAssertLessThan(third, 2000)
    }

    // MARK: - build 135：运行时档位速率（慢 12 / 标准 18 / 快 26；默认 18 与旧行为一致）

    func testTypewriterRateTiersPaceStreamingAndCapOneCharPerFrame() {
        func reveal(rate: Double, frames: Int) -> (value: Int, deltas: [Int]) {
            var policy = HMStreamRevealPolicy(rate: rate)
            policy.update(received: 200, messageID: "m1", isStreaming: true, reduceMotion: false)
            var now = 100.0
            XCTAssertEqual(policy.advance(now: now), 0, "首帧只建基准，不吐字")
            var deltas: [Int] = []
            var last = 0
            for _ in 0..<frames {
                now += step
                let value = policy.advance(now: now)
                deltas.append(value - last)
                last = value
            }
            return (last, deltas)
        }
        let slow = reveal(rate: TypewriterSpeed.slow.revealRate, frames: 60)       // 2s × 12cps ≈ 24
        let standard = reveal(rate: TypewriterSpeed.standard.revealRate, frames: 60) // 2s × 18cps ≈ 36
        let fast = reveal(rate: TypewriterSpeed.fast.revealRate, frames: 60)       // 2s × 26cps ≈ 52
        XCTAssertTrue((22...26).contains(slow.value), "慢档 2s ≈ 24 字，实际 \(slow.value)")
        XCTAssertTrue((34...38).contains(standard.value), "标准档 2s ≈ 36 字，实际 \(standard.value)")
        XCTAssertTrue((50...54).contains(fast.value), "快档 2s ≈ 52 字，实际 \(fast.value)")
        XCTAssertLessThan(slow.value, standard.value)
        XCTAssertLessThan(standard.value, fast.value)
        for (name, deltas) in [("慢", slow.deltas), ("标准", standard.deltas), ("快", fast.deltas)] {
            XCTAssertTrue(deltas.allSatisfy { $0 == 0 || $0 == 1 }, "\(name)档 30fps 每帧 delta 必须 ∈ {0,1}")
        }
    }

    func testStandardRuntimeRateMatchesLegacyDefaultBehavior() {
        var legacy = HMStreamRevealPolicy()
        var explicit = HMStreamRevealPolicy(rate: TypewriterSpeed.standard.revealRate)
        XCTAssertEqual(explicit.rate, 18, accuracy: 0.0001)
        var now = 100.0
        legacy.update(received: 60, messageID: "m1", isStreaming: true, reduceMotion: false)
        explicit.update(received: 60, messageID: "m1", isStreaming: true, reduceMotion: false)
        XCTAssertEqual(legacy.advance(now: now), explicit.advance(now: now))
        for _ in 0..<40 {
            now += step
            XCTAssertEqual(legacy.advance(now: now), explicit.advance(now: now), "标准档 18 与旧默认逐帧完全一致")
        }
        legacy.finish(received: 60, messageID: "m1", reduceMotion: false)
        explicit.finish(received: 60, messageID: "m1", reduceMotion: false)
        XCTAssertEqual(legacy.drainRate, 18, accuracy: 0.0001)
        XCTAssertEqual(explicit.drainRate, legacy.drainRate, accuracy: 0.0001)
        for _ in 0..<20 {
            now += step
            XCTAssertEqual(legacy.advance(now: now), explicit.advance(now: now))
        }
    }

    func testFastRateStillCapsOneCharPerFrameAtLowFrameRate() {
        var fast = HMStreamRevealPolicy(rate: TypewriterSpeed.fast.revealRate)
        fast.update(received: 10, messageID: "m1", isStreaming: true, reduceMotion: false)
        var now = 100.0
        XCTAssertEqual(fast.advance(now: now), 0)
        var values: [Int] = []
        for _ in 0..<6 {
            now += 0.12 // dt 封顶 maxStep=0.1s → 26×0.1=2.6 字，maxCharsPerFrame=1 仍封顶每帧 1 字
            values.append(fast.advance(now: now))
        }
        XCTAssertEqual(values, [1, 2, 3, 4, 5, 6], "快档低帧率下仍每帧恰好 1 字，不补吐多字")
        XCTAssertEqual(fast.revealed, 6)
        XCTAssertEqual(fast.phase, .streaming)
    }

    func testDrainUsesSelectedRuntimeRate() {
        func drainRun(rate: Double) -> (frames: Int, deltas: [Int], drainRate: Double) {
            var policy = HMStreamRevealPolicy(rate: rate)
            policy.update(received: 40, messageID: "m1", isStreaming: true, reduceMotion: false)
            var now = 100.0
            _ = policy.advance(now: now)
            for _ in 0..<3 {
                now += step
                _ = policy.advance(now: now)
            }
            let before = policy.revealed
            XCTAssertGreaterThan(before, 0)
            policy.finish(received: 40, messageID: "m1", reduceMotion: false)
            let drainRate = policy.drainRate
            var frames = 0
            var last = before
            var deltas: [Int] = []
            while policy.revealed < 40, frames < 400 {
                now += step
                let value = policy.advance(now: now)
                deltas.append(value - last)
                last = value
                frames += 1
            }
            XCTAssertEqual(policy.revealed, 40)
            return (frames, deltas, drainRate)
        }
        let slow = drainRun(rate: TypewriterSpeed.slow.revealRate)
        let standard = drainRun(rate: TypewriterSpeed.standard.revealRate)
        let fast = drainRun(rate: TypewriterSpeed.fast.revealRate)
        XCTAssertEqual(slow.drainRate, 12, accuracy: 0.0001, "慢档排水速率 = 12")
        XCTAssertEqual(standard.drainRate, 18, accuracy: 0.0001, "标准档排水速率 = 18")
        XCTAssertEqual(fast.drainRate, 26, accuracy: 0.0001, "快档排水速率 = 26")
        XCTAssertGreaterThan(slow.frames, standard.frames)
        XCTAssertGreaterThan(standard.frames, fast.frames)
        for (name, deltas) in [("慢", slow.deltas), ("标准", standard.deltas), ("快", fast.deltas)] {
            XCTAssertTrue(deltas.allSatisfy { $0 == 0 || $0 == 1 }, "\(name)档排水每帧 delta ∈ {0,1}")
        }
    }

    func testRuntimeRateChangeTakesEffectWithoutJump() {
        var policy = HMStreamRevealPolicy()
        policy.update(received: 160, messageID: "m1", isStreaming: true, reduceMotion: false)
        var now = 100.0
        XCTAssertEqual(policy.advance(now: now), 0)
        var last = 0
        var deltas: [Int] = []
        for _ in 0..<30 { // 1s × 18cps ≈ 18
            now += step
            let value = policy.advance(now: now)
            deltas.append(value - last)
            last = value
        }
        XCTAssertTrue((16...20).contains(last), "标准档 1s ≈ 18，实际 \(last)")
        policy.setRate(TypewriterSpeed.fast.revealRate)
        XCTAssertEqual(policy.rate, 26, accuracy: 0.0001)
        for _ in 0..<30 { // 切快档后 1s × 26cps ≈ 26
            now += step
            let value = policy.advance(now: now)
            deltas.append(value - last)
            last = value
        }
        XCTAssertTrue((42...46).contains(last), "切换快档后累计 ≈ 44，实际 \(last)")
        XCTAssertTrue(deltas.allSatisfy { $0 == 0 || $0 == 1 }, "运行时切档不得一帧补吐多字")
        XCTAssertEqual(policy.phase, .streaming)
        // 排水阶段切档：drainRate 同步到新档速率，仍全程匀速、无跳变。
        policy.finish(received: 160, messageID: "m1", reduceMotion: false)
        XCTAssertEqual(policy.drainRate, 26, accuracy: 0.0001)
        policy.setRate(TypewriterSpeed.slow.revealRate)
        XCTAssertEqual(policy.rate, 12, accuracy: 0.0001)
        XCTAssertEqual(policy.drainRate, 12, accuracy: 0.0001, "排水阶段切档：drainRate 同步到同档速率")
        let before = policy.revealed
        var lastDrain = before
        var drainDeltas: [Int] = []
        for _ in 0..<30 { // 切慢档后 1s × 12cps ≈ 12
            now += step
            let value = policy.advance(now: now)
            drainDeltas.append(value - lastDrain)
            lastDrain = value
        }
        XCTAssertTrue((11...13).contains(lastDrain - before), "排水切慢档后 1s ≈ 12，实际 \(lastDrain - before)")
        XCTAssertTrue(drainDeltas.allSatisfy { $0 == 0 || $0 == 1 }, "排水切档不得一帧补吐多字")
        XCTAssertEqual(policy.phase, .draining)
    }
}
