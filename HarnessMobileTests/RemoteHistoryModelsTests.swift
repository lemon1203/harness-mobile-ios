import Foundation
// XCTest 不在 check.py import 白名单内；@preconcurrency import 为合法 Swift 写法，
// 在 Swift 5 模式下无实际语义影响。详见 docs/xctest-plan.md。
@preconcurrency import XCTest

/// RemoteHistoryJSON / RemoteHistoryItem / RemoteHistoryPage / RemoteHistoryMerge /
/// RemoteHistoryPresentation：远程只读历史的容错解析、按 id 去重合并、toolResults
/// 补丁与「每轮最后一条正文助手行」展示口径。全部为纯 JSON → 值类型计算。
final class RemoteHistoryModelsTests: XCTestCase {
    private func item(_ raw: JSONObject) throws -> RemoteHistoryItem {
        try XCTUnwrap(RemoteHistoryItem.parse(raw))
    }

    private func message(id: String,
                         seq: Int,
                         role: String = "assistant",
                         text: String = "",
                         turn: Int? = nil) throws -> RemoteHistoryItem {
        var raw: JSONObject = ["id": id, "seq": seq, "role": role, "text": text]
        if let turn { raw["turn"] = turn }
        return try item(raw)
    }

    // MARK: - RemoteHistoryJSON

    func testJSONString() {
        XCTAssertEqual(RemoteHistoryJSON.string("s"), "s")
        XCTAssertEqual(RemoteHistoryJSON.string(NSNumber(value: 42)), "42")
        XCTAssertNil(RemoteHistoryJSON.string(nil))
        XCTAssertNil(RemoteHistoryJSON.string(NSNull()))
    }

    func testJSONIntRoundsAndRejectsNonFinite() {
        XCTAssertEqual(RemoteHistoryJSON.int(NSNumber(value: 2.6)), 3)
        XCTAssertEqual(RemoteHistoryJSON.int("12"), 12)
        XCTAssertNil(RemoteHistoryJSON.int("abc"))
        XCTAssertNil(RemoteHistoryJSON.int(NSNumber(value: Double.nan)))
        XCTAssertNil(RemoteHistoryJSON.int(nil))
    }

    func testJSONDoubleAndBool() {
        XCTAssertEqual(RemoteHistoryJSON.double("1.5"), 1.5)
        XCTAssertEqual(RemoteHistoryJSON.double(NSNumber(value: 2.5)), 2.5)
        XCTAssertNil(RemoteHistoryJSON.double("x"))
        XCTAssertEqual(RemoteHistoryJSON.bool(NSNumber(value: 1)), true)
        XCTAssertEqual(RemoteHistoryJSON.bool(NSNumber(value: 0)), false)
        XCTAssertEqual(RemoteHistoryJSON.bool(true), true)
        XCTAssertNil(RemoteHistoryJSON.bool("true"))
    }

    func testJSONDictArrayDisplayText() {
        XCTAssertNotNil(RemoteHistoryJSON.dict(["a": 1]))
        XCTAssertNil(RemoteHistoryJSON.dict("x"))
        XCTAssertEqual(RemoteHistoryJSON.array(nil).count, 0)
        XCTAssertNil(RemoteHistoryJSON.displayText(nil))
        XCTAssertNil(RemoteHistoryJSON.displayText(NSNull()))
        XCTAssertEqual(RemoteHistoryJSON.displayText("s"), "s")
        XCTAssertEqual(RemoteHistoryJSON.displayText(NSNumber(value: 5)), "5")
        XCTAssertEqual(RemoteHistoryJSON.displayText(["b": 2, "a": 1]), "{\"a\":1,\"b\":2}")
    }

    // MARK: - RemoteSessionDetail

    func testSessionDetailParse() throws {
        let detail = try XCTUnwrap(RemoteSessionDetail.parse(
            ["session": ["sessionId": "s1", "title": "T", "blank": true, "lastSeq": 9]]))
        XCTAssertEqual(detail.sessionId, "s1")
        XCTAssertEqual(detail.title, "T")
        XCTAssertTrue(detail.blank)
        XCTAssertEqual(detail.lastSeq, 9)
        XCTAssertNil(detail.cwd)
        XCTAssertNil(detail.agentPreset)
        XCTAssertNil(RemoteSessionDetail.parse([:]))
        XCTAssertNil(RemoteSessionDetail.parse(["session": ["sessionId": ""]]))
    }

    // MARK: - RemoteHistoryItem.parse

    func testItemRequiresIdAndSeq() {
        XCTAssertNil(RemoteHistoryItem.parse(["id": "a"]))
        XCTAssertNil(RemoteHistoryItem.parse(["seq": 1]))
        XCTAssertNil(RemoteHistoryItem.parse(["id": "", "seq": 1]))
    }

    func testItemTextFallsBackToJoinedTextBlocks() throws {
        let parsed = try item(["id": "a", "seq": 1,
                               "blocks": [["type": "text", "text": "one"],
                                          ["type": "text", "text": "two"]]])
        XCTAssertEqual(parsed.text, "one\n\ntwo")
        XCTAssertEqual(parsed.blocks, [.text("one"), .text("two")])
        XCTAssertEqual(parsed.blockTexts, ["one", "two"])
    }

    func testItemExplicitTextWinsAndEmptyTextBlockDropped() throws {
        let parsed = try item(["id": "a", "seq": 1, "text": "top",
                               "blocks": [["type": "text", "text": "ignored"]]])
        XCTAssertEqual(parsed.text, "top")
        let empty = try item(["id": "a", "seq": 1, "blocks": [["type": "text", "text": ""]]])
        XCTAssertEqual(empty.text, "")
        XCTAssertTrue(empty.blocks.isEmpty)
    }

    func testItemUnknownBlockPreserved() throws {
        let parsed = try item(["id": "a", "seq": 1,
                               "blocks": [["type": "weird", "summary": "s"]]])
        XCTAssertEqual(parsed.blocks, [.unknown(type: "weird", text: "s")])
        XCTAssertEqual(parsed.unknownBlocks.count, 1)
    }

    func testItemToolCallBlockWithStructuredPhase() throws {
        let parsed = try item(["id": "a", "seq": 1,
                               "blocks": [["type": "tool-call",
                                           "callId": "c1",
                                           "name": "read",
                                           "state": "running",
                                           "phase": ["index": 1, "total": 3, "label": "Read"],
                                           "argsRaw": ["path": "x"]]]])
        let calls = parsed.toolCalls
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls[0].callId, "c1")
        XCTAssertEqual(calls[0].name, "read")
        XCTAssertEqual(calls[0].state, "running")
        XCTAssertEqual(calls[0].phase?.displayText, "1/3 · Read")
        XCTAssertEqual(calls[0].argsRaw, "{\"path\":\"x\"}")
    }

    func testItemToolCallPhaseStringFallback() throws {
        let parsed = try item(["id": "a", "seq": 1,
                               "blocks": [["type": "tool-call", "callId": "c1", "phase": "Reading"]]])
        XCTAssertEqual(parsed.toolCalls[0].phase?.displayText, "Reading")
        XCTAssertNil(parsed.toolCalls[0].phase?.index)
    }

    func testItemImageInlineData() throws {
        let parsed = try item(["id": "a", "seq": 1,
                               "blocks": [["type": "image", "data": "aGVsbG8=", "mediaType": "image/png"]]])
        let images = parsed.blockImages
        XCTAssertEqual(images.count, 1)
        XCTAssertTrue(images[0].hasInlineData)
        XCTAssertEqual(images[0].inlineData, Data("hello".utf8))
        XCTAssertEqual(images[0].mediaType, "image/png")

        let empty = try item(["id": "a", "seq": 1, "blocks": [["type": "image", "data": ""]]])
        XCTAssertFalse(empty.blockImages[0].hasInlineData)
        XCTAssertNil(empty.blockImages[0].inlineData)
    }

    // MARK: - RemoteHistoryPage.parse

    func testPageParseSkipsInvalidRows() throws {
        let page = try RemoteHistoryPage.parse(
            ["items": [["id": "a", "seq": 1], ["id": "b", "seq": 2], "garbage", ["id": "", "seq": 3]],
             "hasMore": true,
             "lastSeq": 2,
             "oldestSeq": 1,
             "toolResults": [["callId": "c1", "state": "done"]]])
        XCTAssertEqual(page.items.map(\.id), ["a", "b"])
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.lastSeq, 2)
        XCTAssertEqual(page.oldestSeq, 1)
        XCTAssertFalse(page.resyncRequired)
        XCTAssertEqual(page.toolResults.count, 1)
    }

    func testPageParseRequiresItemsArray() {
        XCTAssertThrowsError(try RemoteHistoryPage.parse([:])) { error in
            XCTAssertEqual(error as? AIHubDirectError, .invalidResponse)
        }
    }

    func testPageParseDefaults() throws {
        let page = try RemoteHistoryPage.parse(["items": []])
        XCTAssertFalse(page.hasMore)
        XCTAssertNil(page.lastSeq)
        XCTAssertFalse(page.resyncRequired)
        XCTAssertTrue(page.toolResults.isEmpty)
    }

    // MARK: - RemoteHistoryMerge

    func testMergePreferIncoming() throws {
        let existing = [try message(id: "a", seq: 2, text: "old"),
                        try message(id: "b", seq: 1, text: "b")]
        let incoming = [try message(id: "a", seq: 2, text: "new"),
                        try message(id: "c", seq: 3, text: "c")]
        let merged = RemoteHistoryMerge.merge(existing: existing, incoming: incoming, preferIncoming: true)
        XCTAssertEqual(merged.map(\.id), ["b", "a", "c"])
        XCTAssertEqual(merged[1].text, "new")
        try verifyPartialSnapshotKeepsLoadedWindow()
        try verifyBridgePreservesOldPageAndAppliesLatestToolResult()
        try verifyAuthoritativeCoverageAndBoundaryErrors()
        try verifyBridgeBudgetAndRollback()
    }

    func testMergeKeepsExistingWhenNotPreferred() throws {
        let existing = [try message(id: "a", seq: 2, text: "old")]
        let incoming = [try message(id: "a", seq: 2, text: "new"),
                        try message(id: "c", seq: 3, text: "c")]
        let merged = RemoteHistoryMerge.merge(existing: existing, incoming: incoming, preferIncoming: false)
        XCTAssertEqual(merged.map(\.id), ["a", "c"])
        XCTAssertEqual(merged[0].text, "old")
    }

    func testMergeOlderNeverRegressesTerminalState() async throws {
        let existing = [try message(id: "a", seq: 2, text: "done")]
        let incoming = [try message(id: "a", seq: 2, text: "running"),
                        try message(id: "older", seq: 1, text: "o")]
        let merged = RemoteHistoryMerge.mergeOlder(existing: existing, incoming: incoming)
        XCTAssertEqual(merged.map(\.id), ["older", "a"])
        XCTAssertEqual(merged[1].text, "done")
        try verifySparseHistoryBatch()
        try verifyHistoryPagingStopsAndRetries()
        try verifyCursorOnlyProgressAndPolicy()
        try verifyLocalPageAndCancellation()
        await Self.verifyDeferredReceipt()
    }

    private func page(_ items: [RemoteHistoryItem], oldest: Int?, more: Bool = true,
                      patches: [RemoteToolResultPatch] = []) -> RemoteHistoryPage {
        RemoteHistoryPage(items: items, hasMore: more, lastSeq: items.last?.seq,
                          oldestSeq: oldest, resyncRequired: false, toolResults: patches)
    }

    private func verifyPartialSnapshotKeepsLoadedWindow() throws {
        let loaded = try (1...350).map { try message(id: "row-\($0)", seq: $0, text: "body") }
        let one = try message(id: "row-350", seq: 350, text: "updated")
        let batch = RemoteHistoryBatch(before: 349)
        let refreshed = batch.snapshot(page([one], oldest: 349), preserving: loaded)
        // 349 在权威覆盖区间内但已被折叠；1...348 仍是用户前翻过的完整旧页。
        XCTAssertEqual(refreshed.map(\.id), loaded.filter { $0.seq != 349 }.map(\.id))
        XCTAssertEqual(refreshed.last?.text, "updated")
        XCTAssertEqual(batch.snapshot(page([one], oldest: 349), preserving: refreshed), refreshed)
        let tail = RemoteHistoryBoundary(oldestSeq: 349, nextBefore: nil, hasMore: true)
        let complete = RemoteHistoryBoundary(oldestSeq: 0, nextBefore: 0, hasMore: false)
        let older = RemoteHistoryBoundary(oldestSeq: 32, nextBefore: 32, hasMore: true)
        XCTAssertEqual(complete.extending(with: tail, firstSeq: 1, tailFirstSeq: 350), complete)
        XCTAssertEqual(older.extending(with: tail, firstSeq: 78, tailFirstSeq: 350), older)
        XCTAssertEqual(older.extending(with: complete, firstSeq: 78, tailFirstSeq: 1), complete)
        XCTAssertEqual(older.before(firstSeq: 78), 32)
        XCTAssertEqual(tail.before(firstSeq: 350), 350)
    }

    private func verifyBridgePreservesOldPageAndAppliesLatestToolResult() throws {
        let old = try message(id: "old", seq: 0, role: "user", text: "old")
        let tail = try message(id: "new", seq: 251, text: "answer")
        let result = try XCTUnwrap(RemoteToolResultPatch.parse(["callId": "c1", "state": "done", "output": "ok"]))
        var bridge = RemoteHistoryBatch(before: 251)
        XCTAssertTrue(bridge.hasGap(after: 0))
        bridge.append(page([], oldest: 151))
        bridge.append(page([], oldest: 51))
        XCTAssertTrue(bridge.hasGap(after: 0))
        bridge.append(page([try toolItem()], oldest: 1))
        XCTAssertFalse(bridge.hasGap(after: 0))
        let merged = bridge.snapshot(page([tail], oldest: 251, patches: [result]), preserving: [old])
        XCTAssertEqual(merged.map(\.seq), [0, 1, 251])
        XCTAssertEqual(merged[1].toolCalls.first?.output, "ok")
        XCTAssertEqual(merged[1].turnProcess?.steps.first?.state, "done")
    }

    private func verifyAuthoritativeCoverageAndBoundaryErrors() throws {
        let keep = try message(id: "keep", seq: 10, text: "older page")
        let gone = try message(id: "X", seq: 20, text: "folded")
        let stale = try message(id: "same", seq: 22, text: "old")
        let latest = try message(id: "same", seq: 22, text: "new")
        let tail = page([latest], oldest: 20)
        let old = RemoteHistoryWindow(items: [keep, gone, stale], lastSeq: 22,
            boundary: .init(oldestSeq: 8, nextBefore: 8, hasMore: true), olderError: "retry at 8")
        let next = try old.replacingTail(tail, batch: .init(before: 20), cold: false, fillError: nil)
        XCTAssertEqual(next.items, [keep, latest])
        XCTAssertEqual(next.boundary, old.boundary)
        XCTAssertEqual(next.olderError, old.olderError)
        let removedAll = try RemoteHistoryPage.parse(["items": [], "hasMore": true, "oldestSeq": 20, "lastSeq": 22],
                                                      requireCompleteItems: true)
        let emptyTail = try old.replacingTail(removedAll, batch: .init(before: 20), cold: false, fillError: nil)
        XCTAssertEqual(emptyTail.items, [keep])
        XCTAssertFalse(page([], oldest: nil).hasCoverage)
        XCTAssertThrowsError(try RemoteHistoryPage.parse(["items": [["seq": 20]]], requireCompleteItems: true))
        let expanded = try next.replacingTail(page([keep, latest], oldest: 5), batch: .init(before: 5),
                                              cold: false, fillError: nil)
        XCTAssertEqual(expanded.boundary.nextBefore, 5)
        XCTAssertNil(expanded.olderError)
        let implicit = RemoteHistoryWindow(items: [gone, stale], lastSeq: 22,
            boundary: .init(oldestSeq: 19, nextBefore: nil, hasMore: true), olderError: nil)
        let folded = try implicit.replacingTail(tail, batch: .init(before: 20), cold: false, fillError: nil)
        XCTAssertEqual(folded.boundary.before(firstSeq: folded.items.first?.seq), 20)
        let opening = RemoteHistoryWindow(items: [], lastSeq: 0,
            boundary: .init(oldestSeq: nil, nextBefore: nil, hasMore: false), olderError: nil)
        let partial = try opening.replacingTail(tail, batch: .init(before: 22), cold: true, fillError: "fill failed")
        XCTAssertEqual(partial.olderError, "fill failed")
        XCTAssertEqual(partial.boundary.before(firstSeq: partial.items.first?.seq), 22)

        // 覆盖下界必须扩展到最新一轮桥接的最后一页；桥接中的同 id 更新优先于旧窗。
        var bridge = RemoteHistoryBatch(before: 121)
        bridge.append(page([latest], oldest: 20))
        let newest = try message(id: "tail", seq: 130, text: "answer")
        let stitched = try old.replacingTail(page([newest], oldest: 121), batch: bridge, cold: false, fillError: nil)
        XCTAssertEqual(stitched.items, [keep, latest, newest])
        XCTAssertEqual(stitched.lastSeq, 130)
        XCTAssertEqual(stitched.boundary.nextBefore, 8)
    }

    private func verifyBridgeBudgetAndRollback() throws {
        let start = ContinuousClock().now
        var budget = HistoryBridgeBudget(start: start)
        let stable = RemoteHistoryWindow(items: [try message(id: "old", seq: 7)], lastSeq: 10,
            boundary: .init(oldestSeq: 3, nextBefore: 3, hasMore: true), olderError: "retry")
        let tail = page([try message(id: "new", seq: 4000)], oldest: 3900)
        var batch = RemoteHistoryBatch(before: 3900)
        var published = stable
        for _ in 0..<HistoryBridgeBudget.maxRequests {
            try budget.beginRequest(at: start)
            batch.append(page([], oldest: batch.before - 100))
        }
        XCTAssertEqual(budget.requests, 32)
        XCTAssertThrowsError(try budget.beginRequest(at: start))
        XCTAssertThrowsError(try budget.checkTime(at: start.advanced(by: .seconds(12))))
        XCTAssertTrue(batch.hasGap(after: stable.lastSeq))
        XCTAssertThrowsError(published = try stable.replacingTail(tail, batch: batch, cold: false, fillError: nil))
        XCTAssertEqual(published, stable)
        batch.append(page([], oldest: batch.before))
        XCTAssertTrue(batch.stalled)
        XCTAssertThrowsError(published = try stable.replacingTail(tail, batch: batch, cold: false, fillError: nil))
        XCTAssertEqual(published, stable)
    }

    private func verifySparseHistoryBatch() throws {
        let user = try message(id: "u", seq: 301, role: "user", text: "question", turn: 3)
        var batch = RemoteHistoryBatch(before: 301, seed: [user])
        let pure = try message(id: "tool", seq: 250, text: "  ", turn: 2)
        let a = try message(id: "a2", seq: 220, text: "final", turn: 2)
        let b = try message(id: "a1", seq: 201, text: "mid", turn: 2)
        batch.append(page([pure, a, b, b], oldest: 201))
        XCTAssertEqual(batch.readability.rows, 2)
        XCTAssertTrue(batch.wantsMoreContent)
        batch.append(page([], oldest: 101))
        XCTAssertEqual(batch.nextCursor, 101)
        XCTAssertTrue(batch.wantsMoreContent)
        batch.append(page([try message(id: "a0", seq: 20, text: "answer", turn: 1),
                           try message(id: "u0", seq: 1, role: "user", text: "question", turn: 1)], oldest: 1))
        XCTAssertFalse(batch.wantsMoreContent)
        XCTAssertTrue(batch.hasMore)
        XCTAssertEqual(batch.merged(into: [user]).map(\.id), ["u0", "a0", "a1", "a2", "tool", "u"])
        var crossTurn = RemoteHistoryBatch(before: 301, excludingAssistantTurn: 2)
        crossTurn.append(page([a, b], oldest: 201))
        XCTAssertEqual(crossTurn.readability.rows, 0)
    }

    private func verifyHistoryPagingStopsAndRetries() throws {
        var batch = RemoteHistoryBatch(before: 500)
        for cursor in [400, 300, 200, 100] { batch.append(page([], oldest: cursor)) }
        XCTAssertTrue(batch.wantsMoreContent)
        XCTAssertTrue(batch.hasMore)
        XCTAssertEqual(batch.nextCursor, 100)
        var retry = RemoteHistoryBatch(before: 100)
        retry.append(page([try message(id: "valid", seq: 70)], oldest: 50))
        retry.append(page([try message(id: "invalid", seq: 49)], oldest: 50))
        XCTAssertTrue(retry.stalled)
        XCTAssertTrue(retry.hasMore)
        XCTAssertFalse(retry.wantsMoreContent)
        XCTAssertEqual(retry.nextCursor, 50)
        XCTAssertEqual(retry.merged(into: []).map(\.id), ["valid"])
        var missing = RemoteHistoryBatch(before: 50)
        missing.append(page([], oldest: nil))
        XCTAssertTrue(missing.stalled)
        XCTAssertNil(missing.nextCursor)
        var end = RemoteHistoryBatch(before: 50)
        end.append(page([], oldest: nil, more: false))
        XCTAssertFalse(end.stalled)
        XCTAssertFalse(end.hasMore)
        XCTAssertFalse(end.wantsMoreContent)
        XCTAssertTrue(end.progressed)
    }

    private func verifyCursorOnlyProgressAndPolicy() throws {
        let tail = try message(id: "turn9", seq: 20000, text: "answer", turn: 9)
        var cursor = tail.seq
        var policy = HMChatScrollPolicy()
        var metrics = HMChatScrollPolicy.Metrics(offsetY: 300, contentHeight: 1200, boundsHeight: 600, now: 1)
        policy.handleDragBegan(metrics)
        policy.noteUserScrolledTowardTop()
        // 三批共 4800 个原始事件；同 turn 的正文不新增可读行，纯游标页甚至不改变 items。
        for index in 0..<3 {
            XCTAssertEqual(policy.takePrefetchCommand(metrics), .requestOlderHistory)
            var batch = RemoteHistoryBatch(before: cursor, excludingAssistantTurn: 9)
            for _ in 0..<16 {
                XCTAssertTrue(batch.wantsMoreContent)
                let repeated = try message(id: "turn9", seq: cursor - 1, text: "mid", turn: 9)
                batch.append(page(index == 0 ? [repeated] : [], oldest: cursor - 100))
                cursor -= 100
                XCTAssertEqual(batch.nextCursor, cursor)
            }
            XCTAssertFalse(batch.wantsMoreContent)
            XCTAssertTrue(batch.hasMore)
            XCTAssertEqual(batch.readability.rows, 0)
            XCTAssertEqual(batch.merged(into: [tail]), [tail])
            let progress = try XCTUnwrap(HistoryLoadContext.policyProgress(progressed: batch.progressed,
                                                                          addedRows: false, deferred: false))
            XCTAssertTrue(progress)
            policy.notePrefetchCompleted(addedRows: progress, hasError: false, hasMore: true, now: metrics.now)
            XCTAssertEqual(policy.completedHistoryPages, index + 1)
            XCTAssertEqual(policy.emptyStreak, 0)
            XCTAssertTrue(policy.canAutoPrefetch)
            metrics.now += 0.25
        }
        XCTAssertNil(HistoryLoadContext.policyProgress(progressed: false, addedRows: false, deferred: true))
        XCTAssertNil(HistoryLoadContext.policyProgress(progressed: false, addedRows: true, deferred: true))
        XCTAssertEqual(HistoryLoadContext.policyProgress(progressed: true, addedRows: false, deferred: true), true)
        let empty = try XCTUnwrap(HistoryLoadContext.policyProgress(progressed: false, addedRows: false, deferred: false))
        XCTAssertFalse(empty)
        for _ in 0..<2 { policy.notePrefetchCompleted(addedRows: empty, hasError: false, hasMore: true, now: metrics.now) }
        XCTAssertEqual(policy.emptyStreak, 2)
        XCTAssertFalse(policy.canAutoPrefetch)
    }

    private func verifyLocalPageAndCancellation() throws {
        func record(_ seq: Int) -> JSONObject {
            ["event": ["seq": seq, "type": "assistant/message", "data": ["turn": 7, "message": ["content": "mid"]]]]
        }
        var batch = LocalHistoryBatch(before: 50, excludingAssistantTurn: 7)
        XCTAssertThrowsError(try batch.append(["records": [], "hasMore": true])) { error in
            XCTAssertTrue(error.localizedDescription.contains("本机历史页"))
        }
        XCTAssertFalse(batch.progressed)
        XCTAssertTrue(batch.more)
        XCTAssertEqual(batch.before, 50)
        for lower in [40, 30, 20, 10] {
            XCTAssertTrue(batch.wantsMoreContent)
            try batch.append(["records": [record(lower + 1), record(lower), record(lower), record(50)], "hasMore": true])
            XCTAssertEqual(batch.before, lower)
        }
        XCTAssertFalse(batch.wantsMoreContent)
        XCTAssertTrue(batch.progressed)
        XCTAssertEqual(batch.readability.rows, 0)
        XCTAssertThrowsError(try batch.append(["records": [record(10)], "hasMore": true]))
        XCTAssertTrue(batch.more)
        XCTAssertEqual(batch.before, 10)
        let seqs = batch.pages.reversed().flatMap { $0 }.compactMap { $0["seq"] as? Int }
        XCTAssertEqual(seqs, [10, 11, 20, 21, 30, 31, 40, 41])
        var terminal = LocalHistoryBatch(before: 10)
        try terminal.append(["records": [], "hasMore": false])
        XCTAssertTrue(terminal.progressed)
        XCTAssertFalse(terminal.more)

        let owner = LocalHistoryRequest(sessionID: "s", generation: 7, before: 50, subscription: nil)
        func accepts(_ id: UUID?, session: String = "s", generation: Int = 7, first: Int = 50,
                     subscription: UUID? = nil, cancelled: Bool = false, busy: Bool = false) -> Bool {
            owner.accepts(token: id, session: session, generation: generation, first: first, subscription: subscription,
                          cancelled: cancelled, busy: busy)
        }
        XCTAssertTrue(accepts(owner.id))
        XCTAssertFalse(accepts(owner.id, cancelled: true))
        XCTAssertFalse(accepts(nil))
        XCTAssertFalse(accepts(UUID()))
        XCTAssertFalse(accepts(owner.id, generation: 8))
        XCTAssertFalse(accepts(owner.id, session: "next"))
        XCTAssertFalse(accepts(owner.id, first: 40))
        XCTAssertFalse(accepts(owner.id, subscription: UUID()))
        XCTAssertFalse(accepts(owner.id, busy: true))
        var active: UUID? = owner.id
        XCTAssertTrue(owner.releaseIfCurrent(&active))
        XCTAssertNil(active)
        let retry = UUID()
        active = retry
        XCTAssertFalse(owner.releaseIfCurrent(&active))
        XCTAssertEqual(active, retry)
    }

    @MainActor private static func verifyDeferredReceipt() async {
        let receipt = HistoryLoadContext.Receipt()
        let progressed = await HistoryLoadContext.$receipt.withValue(receipt) {
            await Task.yield() // 模拟等待期间被新快照取代；即使返回时已经空闲，回执仍标明未执行。
            return HistoryLoadContext.deferRequest()
        }
        XCTAssertFalse(progressed)
        XCTAssertTrue(receipt.deferred)
        XCTAssertNil(HistoryLoadContext.receipt)
        XCTAssertNil(HistoryLoadContext.policyProgress(progressed: progressed, addedRows: false, deferred: receipt.deferred))
        XCTAssertFalse(HistoryLoadContext.Receipt().deferred)
    }

    func testMergeSortsBySeqThenId() throws {
        let existing = [try message(id: "b", seq: 1), try message(id: "a", seq: 1)]
        let merged = RemoteHistoryMerge.merge(existing: existing, incoming: [], preferIncoming: true)
        XCTAssertEqual(merged.map(\.id), ["a", "b"])
    }

    func testMergeIdempotent() throws {
        let existing = [try message(id: "a", seq: 1)]
        let merged = RemoteHistoryMerge.merge(existing: existing, incoming: [], preferIncoming: true)
        XCTAssertEqual(RemoteHistoryMerge.merge(existing: merged, incoming: [], preferIncoming: true), merged)
    }

    // MARK: - applyToolPatches

    private func toolItem() throws -> RemoteHistoryItem {
        try item(["id": "a", "seq": 1,
                  "blocks": [["type": "tool-call", "callId": "c1", "state": "running"]],
                  "turnProcess": ["count": 1,
                                  "steps": [["kind": "tool", "callId": "c1", "state": "running"]]]])
    }

    func testApplyToolPatchesUpdatesBlocksAndProcessSteps() throws {
        let patch = try XCTUnwrap(RemoteToolResultPatch.parse(["callId": "c1", "state": "done", "output": "ok"]))
        var items = [try toolItem()]
        let changed = RemoteHistoryMerge.applyToolPatches([patch], to: &items)
        XCTAssertEqual(changed, ["a"])
        XCTAssertEqual(items[0].toolCalls[0].state, "done")
        XCTAssertEqual(items[0].toolCalls[0].output, "ok")
        XCTAssertEqual(items[0].turnProcess?.steps[0].state, "done")
    }

    func testApplyToolPatchesIdempotentAndNoOpCases() throws {
        let patch = try XCTUnwrap(RemoteToolResultPatch.parse(["callId": "c1", "state": "done"]))
        var items = [try toolItem()]
        XCTAssertEqual(RemoteHistoryMerge.applyToolPatches([patch], to: &items), ["a"])
        let snapshot = items
        XCTAssertEqual(RemoteHistoryMerge.applyToolPatches([patch], to: &items), [])
        XCTAssertEqual(items, snapshot)
        XCTAssertEqual(RemoteHistoryMerge.applyToolPatches([], to: &items), [])
        let unknown = try XCTUnwrap(RemoteToolResultPatch.parse(["callId": "nope", "state": "done"]))
        XCTAssertEqual(RemoteHistoryMerge.applyToolPatches([unknown], to: &items), [])
        XCTAssertEqual(items, snapshot)
    }

    func testApplyToolPatchesImages() throws {
        let patch = try XCTUnwrap(RemoteToolResultPatch.parse(
            ["callId": "c1", "images": [["mediaType": "image/png"]]]))
        var items = [try toolItem()]
        XCTAssertEqual(RemoteHistoryMerge.applyToolPatches([patch], to: &items), ["a"])
        XCTAssertEqual(items[0].toolCalls[0].images.count, 1)
        // state 未提供时保持原值。
        XCTAssertEqual(items[0].toolCalls[0].state, "running")
    }

    func testToolResultPatchRequiresCallId() {
        XCTAssertNil(RemoteToolResultPatch.parse(["callId": ""]))
        XCTAssertNil(RemoteToolResultPatch.parse([:]))
    }

    // MARK: - RemoteHistoryPresentation

    func testMetadataRowIDsLatestAssistantTextPerTurn() throws {
        let items = [try message(id: "mid", seq: 1, text: "mid", turn: 1),
                     try message(id: "final", seq: 2, text: "final", turn: 1),
                     try message(id: "empty", seq: 3, text: "", turn: 2),
                     try message(id: "untagged", seq: 4, text: "u"),
                     try message(id: "user", seq: 5, role: "user", text: "u", turn: 1)]
        XCTAssertEqual(RemoteHistoryPresentation.metadataRowIDs(in: items), Set(["final", "untagged"]))
    }

    func testMetadataRowIDsIndependentOfInputOrder() throws {
        let items = [try message(id: "final", seq: 2, text: "final", turn: 1),
                     try message(id: "mid", seq: 1, text: "mid", turn: 1)]
        XCTAssertEqual(RemoteHistoryPresentation.metadataRowIDs(in: items), Set(["final"]))
    }
}
