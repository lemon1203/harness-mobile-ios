// HMStreamRevealBoxTests：每帧状态盒（settled 边沿 / 离屏只 snap 当前单元 / snapAll）与已揭示前缀 helper。
import Foundation
// check.py 的 import 扫描不识别属性前缀（白名单不含 XCTest，见 docs/xctest-plan.md）。
@preconcurrency import XCTest

/// HMStreamRevealBox 层（build 125 / 128）：body 级 snap 的 settled 边沿 / 离屏只 snap 当前单元 / snapAll。
/// 节奏沿用 build 134 全程匀速（baseRate 18、每帧 ≤1 字），断言只依赖单调推进与边沿语义。
final class HMStreamRevealBoxTests: XCTestCase {
    private let step = 1.0 / 30.0

    private func boxUnits(_ count: Int) -> [HMStreamRevealUnit] {
        [HMStreamRevealUnit(id: "prose-0", isRevealable: true, charCount: count)]
    }

    // MARK: - 生命周期（单目标兼容 API）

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
        // 生成结束 → 排水打完（18cps 匀速约 52 帧）→ isRevealing = false（父视图据此切回普通 Text）。
        var value = 0
        for _ in 0..<80 where value < 30 {
            now += step
            value = box.drain(proseKey: "p-4", received: 30, messageID: "m1", now: now, reduceMotion: false)
        }
        XCTAssertEqual(value, 30)
        XCTAssertFalse(box.isRevealing)
    }

    // MARK: - Box 层：body 级 snap 的 settled 边沿 / 离屏只 snap 当前单元（P1-1）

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

    // MARK: - build 135：Box 运行时档位速率（默认 18 / 慢 12 / 快 26）

    func testBoxSyncAppliesRuntimeRateAndDefaultsToStandard() {
        let units = boxUnits(60)
        let slow = HMStreamRevealBox()
        let standard = HMStreamRevealBox()
        let explicitStandard = HMStreamRevealBox()
        let fast = HMStreamRevealBox()
        slow.sync(units: units, revealID: "m1", isStreaming: true, reduceMotion: false, isTail: true,
                  rate: TypewriterSpeed.slow.revealRate)
        standard.sync(units: units, revealID: "m1", isStreaming: true, reduceMotion: false, isTail: true)
        explicitStandard.sync(units: units, revealID: "m1", isStreaming: true, reduceMotion: false, isTail: true,
                              rate: TypewriterSpeed.standard.revealRate)
        fast.sync(units: units, revealID: "m1", isStreaming: true, reduceMotion: false, isTail: true,
                  rate: TypewriterSpeed.fast.revealRate)
        XCTAssertEqual(slow.rate, 12, accuracy: 0.0001)
        XCTAssertEqual(standard.rate, HMStreamRevealPolicy.baseRate, accuracy: 0.0001, "默认参数 = 18（旧调用不变）")
        XCTAssertEqual(fast.rate, 26, accuracy: 0.0001)
        func run(_ box: HMStreamRevealBox) -> [Int] {
            var now = 100.0
            _ = box.frame(unitID: "prose-0", now: now, isStreaming: true, isTail: true,
                          onBoundary: {}, onFinished: {})
            var values: [Int] = []
            for _ in 0..<30 {
                now += step
                values.append(box.frame(unitID: "prose-0", now: now, isStreaming: true, isTail: true,
                                        onBoundary: {}, onFinished: {}))
            }
            return values
        }
        let slowValues = run(slow)
        let standardValues = run(standard)
        let explicitValues = run(explicitStandard)
        let fastValues = run(fast)
        XCTAssertEqual(standardValues, explicitValues, "默认速率与显式标准档 18 逐帧一致")
        for values in [slowValues, standardValues, fastValues] {
            var previous = 0
            for value in values {
                let delta = value - previous
                XCTAssertTrue(delta == 0 || delta == 1, "每帧 delta ∈ {0,1}（30fps 单帧 ≤1 字）")
                previous = value
            }
        }
        XCTAssertLessThan(slowValues.last ?? 0, standardValues.last ?? 0)
        XCTAssertLessThan(standardValues.last ?? 0, fastValues.last ?? 0)
        XCTAssertTrue((10...14).contains(slowValues.last ?? -1), "慢档 1s ≈ 12 字，实际 \(slowValues.last ?? -1)")
        XCTAssertTrue((16...20).contains(standardValues.last ?? -1), "标准档 1s ≈ 18 字")
        XCTAssertTrue((24...28).contains(fastValues.last ?? -1), "快档 1s ≈ 26 字")
    }

    func testBoxLegacySingleTargetAPIUsesRuntimeAndDefaultRate() {
        let slow = HMStreamRevealBox()
        let standard = HMStreamRevealBox()
        let fast = HMStreamRevealBox()
        XCTAssertEqual(slow.advance(proseKey: "p-0", received: 60, messageID: "m1", now: 100,
                                    reduceMotion: false, rate: TypewriterSpeed.slow.revealRate), 0)
        XCTAssertEqual(standard.advance(proseKey: "p-0", received: 60, messageID: "m1", now: 100,
                                        reduceMotion: false), 0)
        XCTAssertEqual(fast.advance(proseKey: "p-0", received: 60, messageID: "m1", now: 100,
                                    reduceMotion: false, rate: TypewriterSpeed.fast.revealRate), 0)
        var now = 100.0
        for _ in 0..<30 {
            now += step
            _ = slow.advance(proseKey: "p-0", received: 60, messageID: "m1", now: now,
                             reduceMotion: false, rate: TypewriterSpeed.slow.revealRate)
            _ = standard.advance(proseKey: "p-0", received: 60, messageID: "m1", now: now,
                                 reduceMotion: false)
            _ = fast.advance(proseKey: "p-0", received: 60, messageID: "m1", now: now,
                             reduceMotion: false, rate: TypewriterSpeed.fast.revealRate)
        }
        XCTAssertEqual(standard.rate, HMStreamRevealPolicy.baseRate, accuracy: 0.0001, "默认参数 = 18")
        XCTAssertTrue((10...14).contains(slow.revealed), "慢档 1s ≈ 12 字，实际 \(slow.revealed)")
        XCTAssertTrue((16...20).contains(standard.revealed), "默认 18：1s ≈ 18 字，实际 \(standard.revealed)")
        XCTAssertTrue((24...28).contains(fast.revealed), "快档 1s ≈ 26 字，实际 \(fast.revealed)")
        // 排水也走传入档位速率：快档转慢档后匀速收尾（每帧 ≤1 字）。
        let beforeDrain = fast.revealed
        var last = beforeDrain
        var deltas: [Int] = []
        for _ in 0..<20 {
            now += step
            let value = fast.drain(proseKey: "p-0", received: 60, messageID: "m1", now: now,
                                   reduceMotion: false, rate: TypewriterSpeed.slow.revealRate)
            deltas.append(value - last)
            last = value
        }
        XCTAssertTrue(deltas.allSatisfy { $0 == 0 || $0 == 1 }, "单目标排水每帧 delta ∈ {0,1}")
        XCTAssertTrue((6...10).contains(last - beforeDrain), "慢档排水 20 帧 ≈ 8 字，实际 \(last - beforeDrain)")
    }

    func testBoxDirectDisplayUsesReduceMotionSnapWithoutTyping() {
        let units = boxUnits(80)
        // HMMarkdownText 在「直接显示」档把 effectiveReduceMotion = true 传给 sync（rate 回退 18 仅占位）：
        // 等价 reduceMotion → 立即全文对齐，不逐字、不排水、不需要任何 frame / 时钟推进。
        let box = HMStreamRevealBox()
        box.sync(units: units, revealID: "m1", isStreaming: true, reduceMotion: true, isTail: true,
                 rate: TypewriterSpeed.instant.revealRate)
        XCTAssertEqual(box.revealed, 80, "直接显示：sync 当拍即全文（不等逐字）")
        XCTAssertFalse(box.isRevealing)
        XCTAssertNil(box.activeUnitID)
        XCTAssertEqual(box.progress(of: "prose-0"), .complete)
        XCTAssertFalse(box.consumeSettledEdge(), "本来就是落定态：无 settled 边沿")
        // 后续帧调用（若旧揭示视图尚未卸载）不退回逐字、不减少已揭示字符。
        let value = box.frame(unitID: "prose-0", now: 100, isStreaming: true, isTail: true,
                              onBoundary: {}, onFinished: {})
        XCTAssertEqual(value, 80)
        XCTAssertEqual(box.revealed, 80)

        // 流式逐字中途切到「直接显示」：立即对齐全文，并留下一次 settled 边沿
        // （body 级 snap 没有 isStreaming 变化 / revealTick，父视图据此补 onRevealSettled）。
        let typing = HMStreamRevealBox()
        typing.sync(units: units, revealID: "m2", isStreaming: true, reduceMotion: false, isTail: true,
                    rate: TypewriterSpeed.slow.revealRate)
        _ = typing.frame(unitID: "prose-0", now: 100, isStreaming: true, isTail: true,
                         onBoundary: {}, onFinished: {})
        var now = 100.0
        for _ in 0..<4 {
            now += step
            _ = typing.frame(unitID: "prose-0", now: now, isStreaming: true, isTail: true,
                             onBoundary: {}, onFinished: {})
        }
        XCTAssertTrue(typing.isRevealing)
        XCTAssertGreaterThan(typing.revealed, 0)
        XCTAssertLessThan(typing.revealed, 80)
        XCTAssertFalse(typing.consumeSettledEdge())
        typing.sync(units: units, revealID: "m2", isStreaming: true, reduceMotion: true, isTail: true,
                    rate: TypewriterSpeed.instant.revealRate)
        XCTAssertEqual(typing.revealed, 80)
        XCTAssertFalse(typing.isRevealing)
        XCTAssertTrue(typing.consumeSettledEdge(), "逐字 → 直接显示：body 级 snap 留下 settled 边沿")
        XCTAssertFalse(typing.consumeSettledEdge(), "边沿只消费一次")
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
