import Foundation
// 与现有纯逻辑测试一致：check.py 的 import 白名单不含 XCTest。
@preconcurrency import XCTest

/// HMNativeTimelineGeometry 纯几何测试（unhosted；不创建 UIWindow/UITableView）。
/// 依赖闭包：HMNativeTimelineGeometry.swift + HMNativeRowModel.swift + HMNativeMarkdownLayout.swift
/// + HMMarkdownParser.swift（HMNativeRowID 定义在 RowModel；后两者是 RowModel 的类型依赖）。
final class HMNativeTimelineGeometryTests: XCTestCase {
    private struct LCG {
        var state: UInt64 = 0x9E3779B97F4A7C15
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
        mutating func unit() -> CGFloat {
            CGFloat(Double(next() >> 11) / Double(UInt64(1) << 53))
        }
        mutating func int(_ range: ClosedRange<Int>) -> Int {
            let span = range.upperBound - range.lowerBound + 1
            return range.lowerBound + Int(next() % UInt64(span))
        }
    }

    private func ids(_ count: Int, prefix: String = "row") -> [HMNativeRowID] {
        (0..<count).map { HMNativeRowID(rawValue: "\(prefix)-\($0)") }
    }

    private func geo(_ heights: [CGFloat]) -> HMNativeTimelineGeometry {
        HMNativeTimelineGeometry(items: ids(heights.count), heights: heights)
    }

    // MARK: - 前缀和 / 行边界 / 非法输入

    func testPrefixSumsAndLocalBoundaries() {
        let g = HMNativeTimelineGeometry(items: ids(4), heights: [10, 20.5, 0, 30.25])
        XCTAssertEqual(g.items.count, 4)
        XCTAssertEqual(g.heights, [10, 20.5, 0, 30.25])
        XCTAssertEqual(g.prefixHeights.count, 5)
        XCTAssertEqual(g.prefixHeights[0], 0)
        XCTAssertEqual(g.prefixHeights, [0, 10, 30.5, 30.5, 60.75])
        XCTAssertEqual(g.totalHeight, 60.75, accuracy: 1e-12)
        XCTAssertFalse(g.isEmpty)
        for row in 0..<g.items.count {
            XCTAssertEqual(g.localTopBoundary(ofRow: row), g.prefixHeights[row + 1], accuracy: 0)
            XCTAssertEqual(g.height(at: row), g.heights[row], accuracy: 0.0001)
            XCTAssertEqual(g.index(of: g.items[row]), row)
        }
        XCTAssertEqual(g.localTopBoundary(ofRow: -1), 0)
        XCTAssertEqual(g.localTopBoundary(ofRow: 4), 0)
        XCTAssertEqual(g.height(at: -1), 0)
        XCTAssertEqual(g.height(at: 4), 0)
        XCTAssertEqual(g.index(of: HMNativeRowID(rawValue: "missing")), nil)
    }

    func testNegativeHeightsClampedAndMismatchedInputsTruncated() {
        let g = HMNativeTimelineGeometry(items: ids(4), heights: [-10, 20, 5])
        XCTAssertEqual(g.items.count, 3)
        XCTAssertEqual(g.heights.count, 3)
        XCTAssertEqual(g.heights[0], 0)
        XCTAssertEqual(g.prefixHeights, [0, 0, 20, 25])
        // 重复 ID 只建立第一个 index，但高度数组仍完整保留。
        let dup = HMNativeTimelineGeometry(
            items: [HMNativeRowID(rawValue: "same"), HMNativeRowID(rawValue: "same")],
            heights: [12, 13]
        )
        XCTAssertEqual(dup.items.count, 2)
        XCTAssertEqual(dup.totalHeight, 25)
        XCTAssertEqual(dup.index(of: HMNativeRowID(rawValue: "same")), 0)
    }

    func testEmptyGeometry() {
        let g = HMNativeTimelineGeometry.empty
        XCTAssertTrue(g.isEmpty)
        XCTAssertEqual(g.totalHeight, 0)
        XCTAssertEqual(g.prefixHeights, [0])
        XCTAssertEqual(g.localTopBoundary(ofRow: 0), 0)
        XCTAssertEqual(g.index(of: HMNativeRowID(rawValue: "anything")), nil)
    }

    // MARK: - screenY 翻转式与独立参考实现

    func testScreenYMatchesIndependentFlippedReference() {
        let g = HMNativeTimelineGeometry(
            items: ids(5),
            heights: [120, 80.5, 300, 44, 67.25]
        )
        let offset: CGFloat = 123.5
        let constantC: CGFloat = 700
        let boundsH: CGFloat = 852
        for row in 0..<g.items.count {
            // 独立参考：视觉顶边 = offset + boundsH - prefix[row+1]（C=boundsH 时）。
            let ref = offset + boundsH - g.prefixHeights[row + 1]
            let actual = HMNativeTimelineGeometry.screenY(
                offsetY: offset, constantC: boundsH, localY: g.localTopBoundary(ofRow: row)
            )
            XCTAssertEqual(actual, ref, accuracy: 1e-12)
            XCTAssertEqual(actual, offset + constantC - g.prefixHeights[row + 1], accuracy: 1e-12)
        }
        // 随 offset 增大，屏幕 y 同向增大（翻转表视觉顶更靠下），不是旧非翻转的 −Δ。
        let before = HMNativeTimelineGeometry.screenY(offsetY: 100, constantC: boundsH, localY: 200)
        let after = HMNativeTimelineGeometry.screenY(offsetY: 137, constantC: boundsH, localY: 200)
        XCTAssertEqual(after - before, 37, accuracy: 1e-12)
        // 同一个屏幕行在两个不同 offset 下的 y 差等于 offset 差。
        let another = HMNativeTimelineGeometry.screenY(offsetY: offset + 55, constantC: boundsH,
                                                       localY: g.localTopBoundary(ofRow: 3))
        let original = HMNativeTimelineGeometry.screenY(offsetY: offset, constantC: boundsH,
                                                        localY: g.localTopBoundary(ofRow: 3))
        XCTAssertEqual(another - original, 55, accuracy: 1e-12)
    }

    // MARK: - 锚补偿随机 500 组 + 与旧 anchorRestoredOffset 对照

    func testCompensatedOffsetRandomizedMatchesOldAnchorFormula() {
        var rng = LCG()
        var nonClampedCases = 0
        var clampedCases = 0
        let boundsH: CGFloat = 800
        let insetTop: CGFloat = 98
        let insetBottom: CGFloat = 60

        for iteration in 0..<500 {
            let oldCount = rng.int(8...20)
            var oldHeights = (0..<oldCount).map { _ in CGFloat(rng.int(50...300)) }
            let oldItems = ids(oldCount, prefix: "iter-\(iteration)-old")
            let old = HMNativeTimelineGeometry(items: oldItems, heights: oldHeights)

            // 旧行全部保留；在两端插新行，并随机改 0...3 个旧行的高度。
            let prependCount = rng.int(0...2)
            let appendCount = rng.int(0...2)
            let prepend = ids(prependCount, prefix: "iter-\(iteration)-pre")
            let append = ids(appendCount, prefix: "iter-\(iteration)-app")
            let newItems = prepend + oldItems + append
            var newOldHeights = oldHeights
            for _ in 0..<rng.int(0...3) {
                let idx = rng.int(0...(oldCount - 1))
                newOldHeights[idx] = CGFloat(rng.int(40...360))
            }
            let newHeights = (prepend.map { _ in CGFloat(rng.int(40...160)) }
                              + newOldHeights
                              + append.map { _ in CGFloat(rng.int(40...160)) })
            let new = HMNativeTimelineGeometry(items: newItems, heights: newHeights)

            let anchorOld = rng.int(0...(oldCount - 1))
            guard let anchorNew = new.index(of: oldItems[anchorOld]) else {
                XCTFail("anchor lost in geometry fixture")
                continue
            }
            let oldAnchorTop = old.localTopBoundary(ofRow: anchorOld)
            let newAnchorTop = new.localTopBoundary(ofRow: anchorNew)

            let oldMin = HMNativeGeometryTransactionPlanner.bottomOffsetY(insetTop: insetTop)
            let oldMax = HMNativeGeometryTransactionPlanner.maxOffsetY(
                contentHeight: old.totalHeight, boundsHeight: boundsH,
                insetTop: insetTop, insetBottom: insetBottom
            )
            // 选在区间中部，尽量覆盖非 clamp 与 clamp 两类。
            let oldOffset = rng.unit() * max(0, oldMax - oldMin) + oldMin
            let newMin = HMNativeGeometryTransactionPlanner.bottomOffsetY(insetTop: insetTop)
            let newMax = HMNativeGeometryTransactionPlanner.maxOffsetY(
                contentHeight: new.totalHeight, boundsHeight: boundsH,
                insetTop: insetTop, insetBottom: insetBottom
            )

            let raw = HMNativeGeometryTransactionPlanner.compensatedOffset(
                old: old, new: new, anchorRowInOld: anchorOld, offsetBefore: oldOffset
            )
            // 独立参考：只按锚点前缀变化补偿。
            XCTAssertEqual(raw, oldOffset + (newAnchorTop - oldAnchorTop), accuracy: 1e-9)

            let newAfter = HMNativeGeometryTransactionPlanner.clampedOffset(
                raw, contentHeight: new.totalHeight, boundsHeight: boundsH,
                insetTop: insetTop, insetBottom: insetBottom
            )
            // 对照旧 HMChatScrollPolicy：把翻转坐标换回它接受的 old/new screenMinY 语义。
            let oldScreen = HMNativeTimelineGeometry.screenY(offsetY: oldOffset, constantC: boundsH, localY: oldAnchorTop)
            let newScreenAtOldOffset = HMNativeTimelineGeometry.screenY(offsetY: oldOffset, constantC: boundsH,
                                                                        localY: newAnchorTop)
            let oldAPI = HMChatScrollPolicy.anchorRestoredOffset(
                offsetBefore: oldOffset, oldScreenMinY: oldScreen, newScreenMinY: newScreenAtOldOffset,
                contentHeight: new.totalHeight, boundsHeight: boundsH,
                insetTop: insetTop, insetBottom: insetBottom
            )
            XCTAssertEqual(newAfter, oldAPI, accuracy: 1e-9, "iteration \(iteration)")

            let isClamped = raw < newMin - 1e-9 || raw > newMax + 1e-9
            if isClamped {
                clampedCases += 1
                XCTAssertEqual(newAfter, min(max(raw, newMin), max(newMin, newMax)), accuracy: 1e-9)
            } else {
                nonClampedCases += 1
                let screenBefore = HMNativeTimelineGeometry.screenY(offsetY: oldOffset, constantC: boundsH,
                                                                     localY: oldAnchorTop)
                let screenAfter = HMNativeTimelineGeometry.screenY(offsetY: newAfter, constantC: boundsH,
                                                                    localY: newAnchorTop)
                XCTAssertLessThan(abs(screenAfter - screenBefore), 1e-9, "iteration \(iteration)")
                XCTAssertEqual(newAfter, raw, accuracy: 1e-9)
            }
        }
        XCTAssertGreaterThan(nonClampedCases, 0, "随机样本必须覆盖非 clamp 锚点漂移断言")
        XCTAssertEqual(nonClampedCases + clampedCases, 500)
    }

    // MARK: - 纯尾部 append：浏览 offset 不变

    func testPureOlderHistoryTailAppendLeavesBrowsingOffsetUnchanged() {
        let oldItems = ids(5, prefix: "m")
        let old = HMNativeTimelineGeometry(items: oldItems, heights: [800, 1200, 600, 2000, 900])
        let older = ids(3, prefix: "older")
        let newItems = oldItems + older
        let newHeights = old.heights + [700, 1100, 500]
        let offsetBefore: CGFloat = 743
        let anchorOld = 2

        let plan = HMNativeGeometryTransactionPlanner.plan(
            old: old, newItems: newItems, newHeights: newHeights,
            offsetBefore: offsetBefore, contentWidthChanged: false, isInitial: false,
            mode: .browsing, anchorRowInOld: anchorOld,
            insetTop: 98, insetBottom: 60, boundsHeight: 800
        )
        XCTAssertEqual(plan.newGeometry.items, newItems)
        XCTAssertEqual(plan.offsetCompensationDelta, 0, accuracy: 1e-12)
        XCTAssertNil(plan.proposedOffsetY, "纯尾部 append 且已有行前缀不变时不应写 offset")
        XCTAssertEqual(plan.newGeometry.localTopBoundary(ofRow: anchorOld),
                       old.localTopBoundary(ofRow: anchorOld), accuracy: 0)
        guard case .structural(let anchorNew) = plan.kind else {
            return XCTFail("tail append should be a structural transaction")
        }
        XCTAssertEqual(anchorNew, anchorOld)
        // 新追加的更早行位于视觉更上方（更大 prefix），不能在它们加载时改变阅读位置。
        XCTAssertGreaterThan(plan.newGeometry.totalHeight, old.totalHeight)
    }

    // MARK: - 底部插入/删除

    func testBottomInsertFollowingPinsAndBrowsingCompensates() {
        let oldItems = ids(3, prefix: "m")
        let old = HMNativeTimelineGeometry(items: oldItems, heights: [600, 900, 700])
        let inserted = HMNativeRowID(rawValue: "new-at-bottom")
        let newItems = [inserted] + oldItems
        let newHeights: [CGFloat] = [77, 600, 900, 700]
        let offsetBefore: CGFloat = 500

        let following = HMNativeGeometryTransactionPlanner.plan(
            old: old, newItems: newItems, newHeights: newHeights,
            offsetBefore: offsetBefore, contentWidthChanged: false, isInitial: false,
            mode: .following, anchorRowInOld: 1,
            insetTop: 98, insetBottom: 60, boundsHeight: 800
        )
        XCTAssertNotNil(following.proposedOffsetY)
        XCTAssertEqual(following.proposedOffsetY ?? CGFloat.greatestFiniteMagnitude,
                       HMNativeGeometryTransactionPlanner.bottomOffsetY(insetTop: 98), accuracy: 1e-9)
        guard case .structural = following.kind else { return XCTFail("expected structural insert") }

        let browsing = HMNativeGeometryTransactionPlanner.plan(
            old: old, newItems: newItems, newHeights: newHeights,
            offsetBefore: offsetBefore, contentWidthChanged: false, isInitial: false,
            mode: .browsing, anchorRowInOld: 1,
            insetTop: 98, insetBottom: 60, boundsHeight: 800
        )
        // old m1 在 new index 2；其前缀增加新底行 77，offset 应同增 77。
        XCTAssertEqual(browsing.offsetCompensationDelta, 77, accuracy: 1e-9)
        let before = HMNativeTimelineGeometry.screenY(
            offsetY: offsetBefore, constantC: 800, localY: old.localTopBoundary(ofRow: 1)
        )
        let after = HMNativeTimelineGeometry.screenY(
            offsetY: offsetBefore + 77, constantC: 800,
            localY: browsing.newGeometry.localTopBoundary(ofRow: 2)
        )
        XCTAssertEqual(before, after, accuracy: 1e-9)
        guard case .structural(let anchorNew) = browsing.kind else { return XCTFail("expected structural insert") }
        XCTAssertEqual(anchorNew, 2)
    }

    func testBottomDeleteFollowingPinsAndBrowsingCompensates() {
        let oldItems = ids(4, prefix: "m")
        let old = HMNativeTimelineGeometry(items: oldItems, heights: [690, 900, 700, 650])
        let newItems = Array(oldItems.dropFirst())
        let newHeights: [CGFloat] = [900, 700, 650]
        let offsetBefore: CGFloat = 620

        let following = HMNativeGeometryTransactionPlanner.plan(
            old: old, newItems: newItems, newHeights: newHeights,
            offsetBefore: offsetBefore, contentWidthChanged: false, isInitial: false,
            mode: .following, anchorRowInOld: 2,
            insetTop: 98, insetBottom: 60, boundsHeight: 800
        )
        XCTAssertNotNil(following.proposedOffsetY)
        XCTAssertEqual(following.proposedOffsetY ?? CGFloat.greatestFiniteMagnitude,
                       HMNativeGeometryTransactionPlanner.bottomOffsetY(insetTop: 98), accuracy: 1e-9)

        let browsing = HMNativeGeometryTransactionPlanner.plan(
            old: old, newItems: newItems, newHeights: newHeights,
            offsetBefore: offsetBefore, contentWidthChanged: false, isInitial: false,
            mode: .browsing, anchorRowInOld: 2,
            insetTop: 98, insetBottom: 60, boundsHeight: 800
        )
        guard case .structural(let anchorNew) = browsing.kind else { return XCTFail("expected structural delete") }
        XCTAssertEqual(anchorNew, 1)
        XCTAssertEqual(browsing.offsetCompensationDelta, -690, accuracy: 1e-9)
        let before = HMNativeTimelineGeometry.screenY(
            offsetY: offsetBefore, constantC: 800, localY: old.localTopBoundary(ofRow: 2)
        )
        let after = HMNativeTimelineGeometry.screenY(
            offsetY: offsetBefore - 690, constantC: 800,
            localY: browsing.newGeometry.localTopBoundary(ofRow: 1)
        )
        XCTAssertEqual(before, after, accuracy: 1e-9)
    }

    func testDeletedAnchorFallsBackToUnchangedOffset() {
        let oldItems = ids(3, prefix: "m")
        let old = HMNativeTimelineGeometry(items: oldItems, heights: [900, 1200, 800])
        let newItems = [oldItems[0], oldItems[2]]
        let browsing = HMNativeGeometryTransactionPlanner.plan(
            old: old, newItems: newItems, newHeights: [900, 800],
            offsetBefore: 400, contentWidthChanged: false, isInitial: false,
            mode: .browsing, anchorRowInOld: 1,
            insetTop: 98, insetBottom: 60, boundsHeight: 800
        )
        XCTAssertEqual(browsing.offsetCompensationDelta, 0, accuracy: 1e-9)
        XCTAssertNil(browsing.proposedOffsetY)
        guard case .structural(let anchorNew) = browsing.kind else { return XCTFail("expected structural delete") }
        XCTAssertNil(anchorNew)
    }

    // MARK: - 短内容 / 空态 / inset / initial

    func testShortContentHasNoScrollableRangeAndClampsToBottom() {
        let boundsH: CGFloat = 800
        let insetTop: CGFloat = 120
        let insetBottom: CGFloat = 68
        let bottom = HMNativeGeometryTransactionPlanner.bottomOffsetY(insetTop: insetTop)
        XCTAssertEqual(bottom, -121, accuracy: 1e-9)
        for contentH in [CGFloat(0), 1, 200, 400, 611] {
            let maxY = HMNativeGeometryTransactionPlanner.maxOffsetY(
                contentHeight: contentH, boundsHeight: boundsH,
                insetTop: insetTop, insetBottom: insetBottom
            )
            // 内容高 + header < 视口时，最大 offset 收敛到贴底 offset，没有可滚区间。
            XCTAssertEqual(maxY, bottom, accuracy: 1e-9, "contentHeight \(contentH)")
            XCTAssertEqual(HMNativeGeometryTransactionPlanner.clampedOffset(
                9999, contentHeight: contentH, boundsHeight: boundsH,
                insetTop: insetTop, insetBottom: insetBottom
            ), bottom, accuracy: 1e-9)
            XCTAssertEqual(HMNativeGeometryTransactionPlanner.clampedOffset(
                -9999, contentHeight: contentH, boundsHeight: boundsH,
                insetTop: insetTop, insetBottom: insetBottom
            ), bottom, accuracy: 1e-9)
        }
        // 内容稍大于视口 − insets 时开始有滚动区间。
        let tall = HMNativeGeometryTransactionPlanner.maxOffsetY(
            contentHeight: 900, boundsHeight: boundsH, insetTop: insetTop, insetBottom: insetBottom
        )
        XCTAssertEqual(tall, -121 + (900 - (boundsH - insetTop - insetBottom)), accuracy: 1e-9)
        XCTAssertGreaterThan(tall, bottom)
    }

    func testInitialLandingFollowingAndBrowsing() {
        let old = HMNativeTimelineGeometry.empty
        let following = HMNativeGeometryTransactionPlanner.plan(
            old: old, newItems: ids(3), newHeights: [1000, 2000, 3000],
            offsetBefore: 0, contentWidthChanged: false, isInitial: true,
            mode: .following, anchorRowInOld: nil,
            insetTop: 98, insetBottom: 54, boundsHeight: 852
        )
        XCTAssertEqual(following.kind, .initial)
        XCTAssertNotNil(following.proposedOffsetY)
        XCTAssertEqual(following.proposedOffsetY ?? CGFloat.greatestFiniteMagnitude, -99, accuracy: 1e-9)
        XCTAssertEqual(following.offsetCompensationDelta, -99, accuracy: 1e-9)

        let browsing = HMNativeGeometryTransactionPlanner.plan(
            old: old, newItems: ids(3), newHeights: [1000, 2000, 3000],
            offsetBefore: 123, contentWidthChanged: false, isInitial: true,
            mode: .browsing, anchorRowInOld: nil,
            insetTop: 98, insetBottom: 54, boundsHeight: 852
        )
        XCTAssertNotNil(browsing.proposedOffsetY)
        XCTAssertEqual(browsing.proposedOffsetY ?? CGFloat.greatestFiniteMagnitude, 123, accuracy: 1e-9)
        XCTAssertEqual(browsing.offsetCompensationDelta, 0, accuracy: 1e-9)
    }

    func testInsetBoundaryChangesAndSameGeometryTransaction() {
        let g = HMNativeTimelineGeometry(items: ids(3), heights: [400, 500, 600])
        // insetTop 变化时贴底 offset 按 −Δ 移动；clamp 边界同步变化。
        XCTAssertEqual(HMNativeGeometryTransactionPlanner.bottomOffsetY(insetTop: 0), -1)
        XCTAssertEqual(HMNativeGeometryTransactionPlanner.bottomOffsetY(insetTop: 44), -45)
        XCTAssertEqual(HMNativeGeometryTransactionPlanner.bottomOffsetY(insetTop: 336), -337)
        XCTAssertEqual(HMNativeGeometryTransactionPlanner.bottomOffsetY(insetTop: -10), -1)
        let short = HMNativeTimelineGeometry(items: ids(1), heights: [100])
        let shortTop0 = HMNativeGeometryTransactionPlanner.maxOffsetY(
            contentHeight: short.totalHeight, boundsHeight: 852, insetTop: 0, insetBottom: 54
        )
        let shortTop98 = HMNativeGeometryTransactionPlanner.maxOffsetY(
            contentHeight: short.totalHeight, boundsHeight: 852, insetTop: 98, insetBottom: 54
        )
        XCTAssertEqual(shortTop0, -1, accuracy: 1e-9)
        XCTAssertEqual(shortTop98, -99, accuracy: 1e-9)
        XCTAssertEqual(shortTop98 - shortTop0, -98, accuracy: 1e-9)
        let top0 = HMNativeGeometryTransactionPlanner.maxOffsetY(
            contentHeight: g.totalHeight, boundsHeight: 852, insetTop: 0, insetBottom: 54
        )
        let top98 = HMNativeGeometryTransactionPlanner.maxOffsetY(
            contentHeight: g.totalHeight, boundsHeight: 852, insetTop: 98, insetBottom: 54
        )
        XCTAssertEqual(top98, top0, accuracy: 1e-9)
        XCTAssertEqual(HMNativeGeometryTransactionPlanner.clampedOffset(
            top0 + 1000, contentHeight: g.totalHeight, boundsHeight: 852,
            insetTop: 98, insetBottom: 54
        ), top98, accuracy: 1e-9)

        // 同 items 同 heights：事务应识别为 insetsOnly，不提议写 offset（调用方负责 inset 策略）。
        let plan = HMNativeGeometryTransactionPlanner.plan(
            old: g, newItems: g.items, newHeights: g.heights,
            offsetBefore: 500, contentWidthChanged: false, isInitial: false,
            mode: .browsing, anchorRowInOld: 1,
            insetTop: 98, insetBottom: 54, boundsHeight: 852
        )
        XCTAssertEqual(plan.kind, .insetsOnly)
        XCTAssertNil(plan.proposedOffsetY)
        XCTAssertEqual(plan.offsetCompensationDelta, 0)
    }

    // MARK: - 跳转公式/边界（产品 jump 在控制器；这里验证同一纯公式与边界）

    func testJumpFormulaAndBoundsUsingPlannerClamp() {
        let g = HMNativeTimelineGeometry(items: ids(5), heights: [1000, 2000, 3000, 1500, 800])
        let boundsH: CGFloat = 852
        let insetTop: CGFloat = 98
        let insetBottom: CGFloat = 54
        let headroom: CGFloat = 10
        let targetVisualTop = insetBottom + headroom // 视觉顶相对视口上方：header + 10pt

        func jumpOffset(currentOffset: CGFloat, targetRow: Int) -> CGFloat {
            let localTop = g.localTopBoundary(ofRow: targetRow)
            // 由 screenY = offset + C - localY 反解：offset = targetScreenY - C + localY。
            // 这里使用 C=boundsH；目标 screenY = targetVisualTop。
            let proposed = currentOffset + (targetVisualTop - HMNativeTimelineGeometry.screenY(
                offsetY: currentOffset, constantC: boundsH, localY: localTop
            ))
            return HMNativeGeometryTransactionPlanner.clampedOffset(
                proposed, contentHeight: g.totalHeight, boundsHeight: boundsH,
                insetTop: insetTop, insetBottom: insetBottom
            )
        }

        for row in 0..<g.items.count {
            let offset = jumpOffset(currentOffset: 500, targetRow: row)
            let screen = HMNativeTimelineGeometry.screenY(
                offsetY: offset, constantC: boundsH, localY: g.localTopBoundary(ofRow: row)
            )
            let minY = HMNativeGeometryTransactionPlanner.bottomOffsetY(insetTop: insetTop)
            let maxY = HMNativeGeometryTransactionPlanner.maxOffsetY(
                contentHeight: g.totalHeight, boundsHeight: boundsH,
                insetTop: insetTop, insetBottom: insetBottom
            )
            let proposedTop = screen
            let wasClamped = offset == minY || offset == maxY
            if !wasClamped {
                XCTAssertEqual(proposedTop, targetVisualTop, accuracy: 0.5, "row \(row) should land at header+headroom")
            } else {
                XCTAssertGreaterThanOrEqual(offset, minY)
                XCTAssertLessThanOrEqual(offset, maxY)
            }
        }
        // 两端夹紧。
        let first = jumpOffset(currentOffset: -99999, targetRow: 0)
        let last = jumpOffset(currentOffset: 99999, targetRow: g.items.count - 1)
        XCTAssertGreaterThanOrEqual(first, HMNativeGeometryTransactionPlanner.bottomOffsetY(insetTop: insetTop))
        XCTAssertLessThanOrEqual(first, HMNativeGeometryTransactionPlanner.maxOffsetY(
            contentHeight: g.totalHeight, boundsHeight: boundsH, insetTop: insetTop, insetBottom: insetBottom
        ))
        XCTAssertGreaterThanOrEqual(last, HMNativeGeometryTransactionPlanner.bottomOffsetY(insetTop: insetTop))
        XCTAssertLessThanOrEqual(last, HMNativeGeometryTransactionPlanner.maxOffsetY(
            contentHeight: g.totalHeight, boundsHeight: boundsH, insetTop: insetTop, insetBottom: insetBottom
        ))
    }
}
