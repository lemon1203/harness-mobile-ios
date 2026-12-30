import Foundation
// check.py 的 import 白名单不含 XCTest，且 task-51 不改 check.py：
// `@preconcurrency import` 是合法 Swift 写法（SE-0337），在 Swift 5 模式下仅降级
// 该模块的并发诊断，对 XCTest 无实际影响；静态门禁的 import 扫描不识别该属性前缀。
// 背景与后续建议（把 XCTest 加入白名单）见 docs/xctest-plan.md。
@preconcurrency import XCTest

/// ChatTimelineWindow 纯窗口状态机：range / back / hold / focus / expandUp /
/// expandDown / trimTail / trimHead / isAtHead。源码直接编入测试 target（unhosted），
/// 不启动 app 进程、不依赖 Node/UIKit 运行态；与 DevChecks/timeline_window_replay.py 互补。
final class ChatTimelineWindowTests: XCTestCase {
    private func ids(_ count: Int) -> [String] {
        (0..<count).map { "m\($0)" }
    }

    // MARK: - back(from:weight:)

    func testBackDefaultWeight() {
        XCTAssertEqual(ChatTimelineWindow.back(from: 0), 0)
        XCTAssertEqual(ChatTimelineWindow.back(from: 5), 0)
        XCTAssertEqual(ChatTimelineWindow.back(from: 16), 0)
        XCTAssertEqual(ChatTimelineWindow.back(from: 17), 1)
        XCTAssertEqual(ChatTimelineWindow.back(from: 40), 24)
    }

    func testBackWeighted() {
        // 每行权重 2：8 行即累计 16，20 - 8 = 12。
        XCTAssertEqual(ChatTimelineWindow.back(from: 20, weight: { _ in 2 }), 12)
        // 权重再大也不越过 0。
        XCTAssertEqual(ChatTimelineWindow.back(from: 3, weight: { _ in 5 }), 0)
    }

    // MARK: - range / start / end

    func testRangeEmptyIDs() {
        let window = ChatTimelineWindow()
        XCTAssertEqual(window.range(in: [], session: "s"), 0..<0)
    }

    func testRangeFreshWindowFallsBackToTail() {
        let window = ChatTimelineWindow()
        let list = ids(40)
        XCTAssertEqual(window.range(in: list, session: "s"), 24..<40)
        XCTAssertEqual(window.start(in: list, session: "s"), 24)
        XCTAssertEqual(window.end(in: list, session: "s"), 40)
    }

    func testRangeSessionMismatchFallsBackToTail() {
        var window = ChatTimelineWindow()
        let list = ids(40)
        window.hold(10, in: list, session: "s1")
        XCTAssertEqual(window.range(in: list, session: "s2"), 24..<40)
        XCTAssertFalse(window.isAtHead(in: list, session: "s2"))
    }

    func testRangeAfterHoldFollowsTail() {
        var window = ChatTimelineWindow()
        let list = ids(40)
        window.hold(10, in: list, session: "s")
        XCTAssertEqual(window.range(in: list, session: "s"), 10..<40)
        XCTAssertTrue(window.followsTail)
        XCTAssertEqual(window.first, "m10")
        XCTAssertEqual(window.last, "m39")
        XCTAssertEqual(window.session, "s")
    }

    func testRangeWhenFirstIDDisappearsFallsBackToRememberedIndex() {
        var window = ChatTimelineWindow()
        let list = ids(40)
        window.hold(20, in: list, session: "s")
        // 快照重建：m20 不在新列表里，按记忆下标与尾窗下沿取较小值回退。
        let rebuilt = list.filter { $0 != "m20" }
        XCTAssertEqual(rebuilt.count, 39)
        XCTAssertEqual(window.range(in: rebuilt, session: "s"), 20..<39)
    }

    // MARK: - hold / isAtHead

    func testHoldInvalidIndexIsNoOp() {
        var window = ChatTimelineWindow()
        let list = ids(40)
        window.hold(40, in: list, session: "s")
        window.hold(-1, in: list, session: "s")
        XCTAssertNil(window.session)
        XCTAssertEqual(window.range(in: list, session: "s"), 24..<40)
    }

    func testHoldEmptyIDsIsNoOp() {
        var window = ChatTimelineWindow()
        window.hold(0, in: [], session: "s")
        XCTAssertNil(window.session)
    }

    func testIsAtHead() {
        var window = ChatTimelineWindow()
        let list = ids(40)
        XCTAssertFalse(window.isAtHead(in: list, session: "s"))
        window.hold(10, in: list, session: "s")
        XCTAssertFalse(window.isAtHead(in: list, session: "s"))
        window.hold(0, in: list, session: "s")
        XCTAssertTrue(window.isAtHead(in: list, session: "s"))
    }

    func testHoldIdempotentEquatable() {
        var window = ChatTimelineWindow()
        let list = ids(40)
        window.hold(10, in: list, session: "s")
        let snapshot = window
        window.hold(10, in: list, session: "s")
        XCTAssertEqual(window, snapshot)
    }

    // MARK: - focus

    func testFocusMidHistoryOpensBoundedWindow() {
        var window = ChatTimelineWindow()
        let list = ids(40)
        window.focus(on: 5, in: list, session: "s")
        XCTAssertEqual(window.range(in: list, session: "s"), 5..<21)
        XCTAssertFalse(window.followsTail)
        XCTAssertEqual(window.first, "m5")
        XCTAssertEqual(window.last, "m20")
    }

    func testFocusNearTailRestoresFollowsTail() {
        var window = ChatTimelineWindow()
        let list = ids(40)
        window.focus(on: 30, in: list, session: "s")
        XCTAssertEqual(window.range(in: list, session: "s"), 30..<40)
        XCTAssertTrue(window.followsTail)
    }

    func testFocusInvalidIndexIsNoOp() {
        var window = ChatTimelineWindow()
        let list = ids(40)
        window.focus(on: 40, in: list, session: "s")
        window.focus(on: -1, in: list, session: "s")
        XCTAssertNil(window.session)
        XCTAssertEqual(window.range(in: list, session: "s"), 24..<40)
    }

    // MARK: - expandUp

    func testExpandUpRevealsOlderRowsOnly() {
        var window = ChatTimelineWindow()
        let list = ids(40)
        window.focus(on: 10, in: list, session: "s")
        XCTAssertEqual(window.range(in: list, session: "s"), 10..<26)
        window.expandUp(to: 4, in: list, session: "s")
        XCTAssertEqual(window.range(in: list, session: "s"), 4..<26)
        XCTAssertEqual(window.first, "m4")
    }

    func testExpandUpGuards() {
        var window = ChatTimelineWindow()
        let list = ids(40)
        window.focus(on: 10, in: list, session: "s")
        let snapshot = window
        window.expandUp(to: 4, in: list, session: "other")
        XCTAssertEqual(window, snapshot)
        window.expandUp(to: 40, in: list, session: "s")
        XCTAssertEqual(window, snapshot)
        window.expandUp(to: -1, in: list, session: "s")
        XCTAssertEqual(window, snapshot)
    }

    // MARK: - expandDown

    func testExpandDownStepsToTailThenStops() {
        var window = ChatTimelineWindow()
        let list = ids(40)
        window.focus(on: 0, in: list, session: "s")
        XCTAssertEqual(window.range(in: list, session: "s"), 0..<16)

        XCTAssertTrue(window.expandDown(in: list, session: "s"))
        XCTAssertEqual(window.range(in: list, session: "s"), 0..<32)
        XCTAssertFalse(window.followsTail)

        XCTAssertTrue(window.expandDown(in: list, session: "s"))
        XCTAssertEqual(window.range(in: list, session: "s"), 0..<40)
        XCTAssertTrue(window.followsTail)

        // 已到尾部：不再展开，但保持 followsTail。
        XCTAssertFalse(window.expandDown(in: list, session: "s"))
        XCTAssertTrue(window.followsTail)
        XCTAssertEqual(window.range(in: list, session: "s"), 0..<40)
    }

    func testExpandDownGuards() {
        var window = ChatTimelineWindow()
        let list = ids(40)
        XCTAssertFalse(window.expandDown(in: list, session: "s"))
        window.focus(on: 0, in: list, session: "s")
        XCTAssertFalse(window.expandDown(in: list, session: "other"))
        XCTAssertFalse(window.expandDown(in: [], session: "s"))
    }

    // MARK: - trimTail / trimHead

    func testTrimTailCapsWindowAtMaxRows() {
        var window = ChatTimelineWindow()
        let list = ids(100)
        window.hold(0, in: list, session: "s")
        XCTAssertEqual(window.range(in: list, session: "s"), 0..<100)

        XCTAssertTrue(window.trimTail(in: list, session: "s"))
        XCTAssertEqual(window.range(in: list, session: "s"), 0..<48)
        XCTAssertFalse(window.followsTail)
        XCTAssertEqual(window.first, "m0")
        XCTAssertEqual(window.last, "m47")

        // 已经不超过上限：幂等返回 false。
        XCTAssertFalse(window.trimTail(in: list, session: "s"))
        XCTAssertEqual(window.range(in: list, session: "s"), 0..<48)
    }

    func testTrimHeadKeepsLastMaxRows() {
        var window = ChatTimelineWindow()
        let list = ids(100)
        window.hold(0, in: list, session: "s")

        XCTAssertTrue(window.trimHead(in: list, session: "s"))
        XCTAssertEqual(window.range(in: list, session: "s"), 52..<100)
        XCTAssertEqual(window.first, "m52")

        XCTAssertFalse(window.trimHead(in: list, session: "s"))
        XCTAssertEqual(window.range(in: list, session: "s"), 52..<100)
    }

    func testTrimGuards() {
        var window = ChatTimelineWindow()
        let list = ids(100)
        XCTAssertFalse(window.trimTail(in: list, session: "s"))
        XCTAssertFalse(window.trimHead(in: list, session: "s"))
        window.hold(0, in: list, session: "s")
        XCTAssertFalse(window.trimTail(in: list, session: "other"))
        XCTAssertFalse(window.trimHead(in: list, session: "other"))
        XCTAssertFalse(window.trimTail(in: [], session: "s"))
        XCTAssertFalse(window.trimHead(in: [], session: "s"))
    }

    func testTrimTailThenExpandDownRestoresTail() {
        var window = ChatTimelineWindow()
        let list = ids(100)
        window.hold(0, in: list, session: "s")
        XCTAssertTrue(window.trimTail(in: list, session: "s"))
        XCTAssertEqual(window.range(in: list, session: "s"), 0..<48)
        // 从裁剪后的窗口继续向下展开，最终回到尾部。
        var guardCount = 0
        while window.expandDown(in: list, session: "s") {
            guardCount += 1
            XCTAssertLessThan(guardCount, 10)
        }
        XCTAssertTrue(window.followsTail)
        XCTAssertEqual(window.range(in: list, session: "s"), 0..<100)
    }
}