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
    }

    func testMergeKeepsExistingWhenNotPreferred() throws {
        let existing = [try message(id: "a", seq: 2, text: "old")]
        let incoming = [try message(id: "a", seq: 2, text: "new"),
                        try message(id: "c", seq: 3, text: "c")]
        let merged = RemoteHistoryMerge.merge(existing: existing, incoming: incoming, preferIncoming: false)
        XCTAssertEqual(merged.map(\.id), ["a", "c"])
        XCTAssertEqual(merged[0].text, "old")
    }

    func testMergeOlderNeverRegressesTerminalState() throws {
        let existing = [try message(id: "a", seq: 2, text: "done")]
        let incoming = [try message(id: "a", seq: 2, text: "running"),
                        try message(id: "older", seq: 1, text: "o")]
        let merged = RemoteHistoryMerge.mergeOlder(existing: existing, incoming: incoming)
        XCTAssertEqual(merged.map(\.id), ["older", "a"])
        XCTAssertEqual(merged[1].text, "done")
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