// HMStreamRevealQueueTests：整条流式消息的全局顺序揭示队列（跨块顺序 / 原子块 / 重分类锚定 / 排水 / snap）。
import Foundation
// check.py 的 import 扫描不识别属性前缀（白名单不含 XCTest，见 docs/xctest-plan.md）。
@preconcurrency import XCTest

/// HMStreamRevealQueue（build 125；build 134 全程匀速）：整条流式消息的全局顺序揭示队列。
/// 覆盖：跨块顺序揭示（多 prose / 列表逐行 / 引用 / 原子块轮到才出现）、新块到达不 snap、
/// 跨块排水（build 134：统一 baseRate 18、每帧 ≤1 字）与全局 backlog、reduceMotion / 非尾条 / 历史 /
/// 消息切换 / 极端积压 snap。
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
    // MARK: - 生成结束：跨块排水（build 134 统一 baseRate 18、每帧 ≤1 字）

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
        // 完成帧：进入排水；build 134 全程匀速——drainRate 固定 baseRate，不冲 60。
        queue.sync(units: units, revealID: "m1", isStreaming: false, reduceMotion: false, isTail: true)
        XCTAssertTrue(queue.isDraining)
        XCTAssertTrue(queue.isRevealing)
        XCTAssertEqual(queue.policy.drainRate, HMStreamRevealPolicy.baseRate, accuracy: 0.0001, "drainRate == baseRate")
        let rate = queue.policy.drainRate
        var last = before
        var worstDelta = 0
        var frames = 0
        var sawMiddleBlocksInOrder = false
        var deltas: [Int] = []
        while queue.revealed < 60, frames < 400 {
            now += step
            let value = queue.advance(isStreaming: false, now: now)
            deltas.append(value - last)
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
                // 排水阶段速率不因跨块 / 分母变小而重算（线性匀速打完）。
                XCTAssertEqual(queue.policy.drainRate, rate, accuracy: 0.0001)
            }
        }
        XCTAssertEqual(queue.revealed, 60)
        XCTAssertTrue(sawMiddleBlocksInOrder)
        XCTAssertLessThanOrEqual(worstDelta, 1, "排水 30fps 下每帧最多 1 字（build 134 硬约束）")
        XCTAssertTrue(deltas.allSatisfy { $0 == 0 || $0 == 1 }, "排水每帧 delta ∈ {0,1}")
        let expectedFrames = Int(ceil(Double(60 - before) / rate * 30.0)) + 4
        XCTAssertLessThanOrEqual(frames, expectedFrames, "整条消息排水按 baseRate 18 匀速打完")
        XCTAssertEqual(frames, 95, "57 字积压 × 18cps ≈ 95 帧（不再有 60cps 加速段）")
        XCTAssertFalse(queue.isRevealing)
        XCTAssertFalse(queue.isDraining)
        XCTAssertNil(queue.activeUnitID)
        let final = queue.advance(isStreaming: false, now: now + step)
        XCTAssertEqual(final, 60)
    }

    func testBacklogDrainsAtConstantBaseRateAcrossBlocks() {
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
        XCTAssertTrue(queue.isDraining)
        // build 134：不再按全局 backlog 定速提速，drainRate 恒为 baseRate。
        XCTAssertEqual(queue.policy.drainRate, HMStreamRevealPolicy.baseRate, accuracy: 0.0001)
        XCTAssertLessThanOrEqual(queue.policy.drainRate, HMStreamRevealPolicy.baseRate, "不得再有追赶加速段")
        var last = revealed
        var worst = 0
        var frames = 0
        var deltas: [Int] = []
        while queue.revealed < 204, frames < 600 {
            now += step
            let value = queue.advance(isStreaming: false, now: now)
            deltas.append(value - last)
            worst = max(worst, value - last)
            last = value
            frames += 1
        }
        XCTAssertEqual(queue.revealed, 204)
        XCTAssertLessThanOrEqual(worst, 1, "跨块 204 字排水每帧 ≤1 字")
        XCTAssertTrue(deltas.allSatisfy { $0 == 0 || $0 == 1 }, "跨块排水每帧 delta ∈ {0,1}")
        XCTAssertEqual(frames, 339, "203 字积压按 18cps 匀速 ≈ 339 帧")
        XCTAssertFalse(queue.isRevealing)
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
        XCTAssertGreaterThan(frames, 250, "baseRate 18 下 200 字需约 333 帧逐帧推进")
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
        XCTAssertEqual(queue.policy.drainRate, HMStreamRevealPolicy.baseRate, accuracy: 0.0001, "排水统一 baseRate 18")
        var last = queue.revealed
        var worst = 0
        var frames = 0
        var deltas: [Int] = []
        while queue.revealed < 26, frames < 100 {
            now += step
            let value = queue.advance(isStreaming: false, now: now)
            deltas.append(value - last)
            worst = max(worst, value - last)
            last = value
            frames += 1
        }
        XCTAssertEqual(queue.revealed, 26)
        XCTAssertLessThanOrEqual(worst, 1, "排水 30fps 每帧 ≤1 字")
        XCTAssertTrue(deltas.allSatisfy { $0 == 0 || $0 == 1 }, "排水每帧 delta ∈ {0,1}")
        XCTAssertEqual(frames, 27, "16 字按 18cps 匀速 ≈ 27 帧")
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
        XCTAssertEqual(queue.policy.drainRate, HMStreamRevealPolicy.baseRate, accuracy: 0.0001, "两拍 sync 排水也统一 baseRate 18")
        var last = queue.revealed
        var worst = 0
        var frames = 0
        var deltas: [Int] = []
        while queue.revealed < 26, frames < 100 {
            now += step
            let value = queue.advance(isStreaming: false, now: now)
            deltas.append(value - last)
            worst = max(worst, value - last)
            last = value
            frames += 1
        }
        XCTAssertEqual(queue.revealed, 26)
        XCTAssertLessThanOrEqual(worst, 1, "排水 30fps 每帧 ≤1 字")
        XCTAssertTrue(deltas.allSatisfy { $0 == 0 || $0 == 1 }, "排水每帧 delta ∈ {0,1}")
        XCTAssertEqual(frames, 27, "16 字按 18cps 匀速 ≈ 27 帧")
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
        XCTAssertEqual(values, [0, 1, 1, 2, 2, 3], "baseRate 18 下 6 帧逐字推进 [0,1,1,2,2,3]")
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
}
