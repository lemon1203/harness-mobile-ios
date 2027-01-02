import Foundation
// XCTest 不在 check.py import 白名单内；@preconcurrency import 为合法 Swift 写法。
@preconcurrency import XCTest

/// build 152：只读子会话页纯规则（地址/模式资格、可见行过滤、初始/增量/向前游标、
/// SSE 事件→刷新策略、续传水位与重连退避）。被测代码位于 `SubagentConversationRules.swift`，
/// 依赖均已在 unhosted 测试闭包内（AIHubDirectModels / RemoteHistoryModels / AIHubGoalRules）。
final class SubagentConversationTests: XCTestCase {

    // MARK: - 构造助手

    private func entry(id: String, mode: String, label: String? = nil, name: String? = nil) throws -> AIHubSubagentEntry {
        var obj: JSONObject = ["kind": "child", "id": id, "mode": mode]
        if let label { obj["label"] = label }
        if let name { obj["name"] = name }
        return try XCTUnwrap(AIHubSubagentEntry.parse(obj))
    }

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

    private func page(_ items: [RemoteHistoryItem],
                      oldest: Int?,
                      more: Bool,
                      lastSeq: Int?,
                      patches: [RemoteToolResultPatch] = []) -> RemoteHistoryPage {
        RemoteHistoryPage(items: items, hasMore: more, lastSeq: lastSeq,
                          oldestSeq: oldest, resyncRequired: false, toolResults: patches)
    }

    // MARK: - 地址/模式资格

    func testMakeTargetAcceptsOnlyOneShotAndContinuableWithValidParentAndChild() throws {
        let continuable = try entry(id: " child-1 ", mode: "continuable", label: "任务")
        let oneShot = try entry(id: "child-2", mode: "one-shot", name: "worker")
        let external = try entry(id: "child-3", mode: "external", name: "ext")
        let unknown = try entry(id: "child-4", mode: "unknown", name: "unk")

        let target = try XCTUnwrap(SubagentConversationRules.makeTarget(parentSessionID: " parent-1 ", entry: continuable))
        XCTAssertEqual(target.parentSessionID, "parent-1")
        XCTAssertEqual(target.childSessionID, "child-1")
        XCTAssertEqual(target.mode, .continuable)
        XCTAssertEqual(target.modeParameter, "continuable")
        XCTAssertEqual(target.title, "任务")

        let second = try XCTUnwrap(SubagentConversationRules.makeTarget(parentSessionID: "parent-1", entry: oneShot))
        XCTAssertEqual(second.mode, .oneShot)
        XCTAssertEqual(second.modeParameter, "one-shot")
        XCTAssertEqual(second.title, "worker")
        XCTAssertNotEqual(target.id, second.id)

        XCTAssertTrue(SubagentConversationRules.isOpenable(.oneShot))
        XCTAssertTrue(SubagentConversationRules.isOpenable(.continuable))
        XCTAssertFalse(SubagentConversationRules.isOpenable(.external))
        XCTAssertFalse(SubagentConversationRules.isOpenable(.unknown))

        // 外部任务 / 未知模式 / 缺父会话 / 父 ID 空白 / 子=父：一律不产生目标（绝不发请求）。
        XCTAssertNil(SubagentConversationRules.makeTarget(parentSessionID: "parent-1", entry: external))
        XCTAssertNil(SubagentConversationRules.makeTarget(parentSessionID: "parent-1", entry: unknown))
        XCTAssertNil(SubagentConversationRules.makeTarget(parentSessionID: nil, entry: continuable))
        XCTAssertNil(SubagentConversationRules.makeTarget(parentSessionID: "   ", entry: continuable))
        let selfChild = try entry(id: "parent-1", mode: "one-shot")
        XCTAssertNil(SubagentConversationRules.makeTarget(parentSessionID: "parent-1", entry: selfChild))

        let left = try entry(id: "b|c", mode: "continuable")
        let right = try entry(id: "c", mode: "continuable")
        XCTAssertNotEqual(SubagentConversationRules.makeTarget(parentSessionID: "a", entry: left)?.id,
                          SubagentConversationRules.makeTarget(parentSessionID: "a|b", entry: right)?.id)
        let valid: JSONObject = ["ok": true, "hasMore": false, "items": [], "sessionId": "child-1"]
        XCTAssertNoThrow(try SubagentConversationRules.historyPage(valid, target: target))
        for invalid in [["ok": false], ["sessionId": "other"], ["hasMore": NSNull()],
                        ["items": [["not": "a message"]]]] as [JSONObject] {
            let reply = valid.merging(invalid) { _, new in new }
            XCTAssertThrowsError(try SubagentConversationRules.historyPage(reply, target: target))
        }
        XCTAssertTrue(SubagentConversationRules.matchesSession([:], childID: "c"))
        XCTAssertFalse(SubagentConversationRules.matchesSession(["sessionId": "parent"], childID: "c"))
    }

    func testTargetTitleFallsBackToChildIDAndIsTrimmed() throws {
        let labeled = try entry(id: "c1", mode: "one-shot", label: "  审查登录  ", name: "reviewer")
        let named = try entry(id: "c2", mode: "one-shot", name: "  reviewer  ")
        let blankLabel = try entry(id: "c4", mode: "one-shot", label: "   ", name: "n4")
        let bare = try entry(id: "c3", mode: "one-shot")

        XCTAssertEqual(SubagentConversationRules.makeTarget(parentSessionID: "p", entry: labeled)?.title, "审查登录")
        XCTAssertEqual(SubagentConversationRules.makeTarget(parentSessionID: "p", entry: named)?.title, "reviewer")
        XCTAssertEqual(SubagentConversationRules.makeTarget(parentSessionID: "p", entry: blankLabel)?.title, "n4")
        XCTAssertEqual(SubagentConversationRules.makeTarget(parentSessionID: "p", entry: bare)?.title, "c3")
    }

    // MARK: - 可见行过滤与元数据

    func testVisibleItemsHideInternalPermissionCommandsAndKeepEverythingElse() throws {
        let commandPermission = try item(["id": "cmd-1", "seq": 1, "kind": "command", "name": "permission", "text": "output"])
        let commandPresetText = try item(["id": "cmd-2", "seq": 2, "kind": "command", "text": "current preset danger"])
        let commandPresetPrefix = try item(["id": "cmd-3", "seq": 3, "kind": "command", "text": "preset full-access"])
        let commandUnknownPreset = try item(["id": "cmd-4", "seq": 4, "kind": "command", "text": "unknown preset x"])
        let commandCompact = try item(["id": "cmd-5", "seq": 5, "kind": "command", "name": "compact", "text": "compacted"])
        let commandWithRole = try item(["id": "cmd-6", "seq": 6, "kind": "command", "role": "user",
                                        "name": "permission", "text": "preset x"])
        let unknownKind = try item(["id": "cmd-7", "seq": 7, "kind": "future-kind", "text": "future"])
        let user = try message(id: "m1", seq: 8, role: "user", text: "hello")
        let assistant = try message(id: "m2", seq: 9, role: "assistant", text: "world")

        let hiddenIDs: Set<String> = ["cmd-1", "cmd-2", "cmd-3", "cmd-4"]
        let all = [commandPermission, commandPresetText, commandPresetPrefix, commandUnknownPreset,
                   commandCompact, commandWithRole, unknownKind, user, assistant]
        let visible = SubagentConversationRules.visibleItems(all)
        XCTAssertEqual(visible.map(\.id), all.map(\.id).filter { !hiddenIDs.contains($0) })

        XCTAssertTrue(SubagentConversationRules.isHiddenCommand(commandPermission))
        XCTAssertFalse(SubagentConversationRules.isHiddenCommand(commandCompact))
        XCTAssertFalse(SubagentConversationRules.isHiddenCommand(commandWithRole))
        XCTAssertFalse(SubagentConversationRules.isHiddenCommand(unknownKind))
        XCTAssertFalse(SubagentConversationRules.isHiddenCommand(user))
    }

    func testMetadataRowIDsMarksOnlyLatestAssistantTextPerTurn() throws {
        let early = try message(id: "a1", seq: 1, text: "part 1", turn: 3)
        let late = try message(id: "a2", seq: 2, text: "part 2", turn: 3)
        let toolOnly = try item(["id": "a3", "seq": 3, "role": "assistant", "turn": 3,
                                 "blocks": [["type": "tool-call", "callId": "call-1", "name": "read", "state": "running"]]])
        let untagged = try message(id: "a4", seq: 4, text: "no turn")
        let otherTurn = try message(id: "a5", seq: 5, text: "turn 4", turn: 4)

        let ids = SubagentConversationRules.metadataRowIDs(in: [early, late, toolOnly, untagged, otherTurn])
        XCTAssertEqual(ids, ["a2", "a4", "a5"])
    }

    // MARK: - 初始水位 / 初始游标

    func testInitialLastSeqUsesServerWatermarkAndFallsBackToNewestItem() throws {
        let items = [try message(id: "x", seq: 7, text: "a"), try message(id: "y", seq: 9, text: "b")]
        XCTAssertEqual(SubagentConversationRules.initialLastSeq(page(items, oldest: 7, more: false, lastSeq: 42)), 42)
        XCTAssertEqual(SubagentConversationRules.initialLastSeq(page(items, oldest: 7, more: true, lastSeq: nil)), 9)
        XCTAssertEqual(SubagentConversationRules.initialLastSeq(page([], oldest: nil, more: false, lastSeq: nil)), 0)
        XCTAssertEqual(SubagentConversationRules.initialLastSeq(page([], oldest: nil, more: false, lastSeq: 0)), 0)
        XCTAssertEqual(SubagentConversationRules.initialLastSeq(page([], oldest: nil, more: true, lastSeq: 12)), 12)
        XCTAssertEqual(SubagentConversationRules.initialLastSeq(page([], oldest: nil, more: true, lastSeq: -5)), 0)

        let current = page(items, oldest: 7, more: true, lastSeq: 12)
        XCTAssertTrue(SubagentConversationRules.acceptsAuthority(current, replacing: 12))
        XCTAssertFalse(SubagentConversationRules.acceptsAuthority(current, replacing: 13))
        XCTAssertFalse(SubagentConversationRules.acceptsAuthority(page(items, oldest: 7, more: true, lastSeq: 8),
                                                                 replacing: nil))
        XCTAssertFalse(SubagentConversationRules.acceptsAuthority(page([], oldest: nil, more: false, lastSeq: 13),
                                                                 replacing: 12))
        XCTAssertTrue(SubagentConversationRules.acceptsAuthority(page([], oldest: 8, more: true, lastSeq: 13),
                                                                replacing: 12))
        XCTAssertTrue(SubagentConversationRules.acceptsAuthority(page([], oldest: nil, more: false, lastSeq: 0),
                                                                replacing: nil))
    }

    func testInitialCursorUsesLowerOfOldestSeqAndFirstItemAndRejectsMissing() throws {
        let items = [try message(id: "x", seq: 10, text: "a"), try message(id: "y", seq: 12, text: "b")]
        XCTAssertEqual(SubagentConversationRules.initialCursor(for: page(items, oldest: 7, more: true, lastSeq: 12)), 7)
        XCTAssertEqual(SubagentConversationRules.initialCursor(for: page(items, oldest: 11, more: true, lastSeq: 12)), 10)
        XCTAssertEqual(SubagentConversationRules.initialCursor(for: page(items, oldest: nil, more: true, lastSeq: 12)), 10)
        XCTAssertEqual(SubagentConversationRules.initialCursor(for: page([], oldest: 5, more: true, lastSeq: 5)), 5)
        XCTAssertNil(SubagentConversationRules.initialCursor(for: page([], oldest: nil, more: true, lastSeq: 0)))
        XCTAssertEqual(SubagentConversationRules.initialCursor(for: page(items, oldest: -2, more: true, lastSeq: 12)), 10)
    }

    // MARK: - 向前翻页（beforeSeq 严格向前、失败/无进展不误判到头）

    func testOlderStepAdvancesCursorMergesFrontAndAppliesToolPatches() throws {
        let existing = [
            try item(["id": "tool-1", "seq": 12, "role": "assistant",
                      "blocks": [["type": "tool-call", "callId": "call-7", "name": "read", "state": "running"]]]),
            try message(id: "a-10", seq: 10, text: "newer terminal text")
        ]
        let older = [
            try message(id: "u-8", seq: 8, role: "user", text: "older question"),
            try message(id: "a-10", seq: 10, text: "older copy")
        ]
        let patch = try XCTUnwrap(RemoteToolResultPatch.parse(["callId": "call-7", "state": "done"]))
        let step = SubagentConversationRules.olderStep(existing: existing,
                                                       page: page(older, oldest: 8, more: true, lastSeq: 10, patches: [patch]),
                                                       requestedBefore: 10)
        XCTAssertEqual(step.items.map(\.id), ["u-8", "a-10", "tool-1"])
        XCTAssertEqual(step.items.first(where: { $0.id == "a-10" })?.text, "newer terminal text")
        XCTAssertEqual(step.items.first(where: { $0.id == "tool-1" })?.toolCalls.first?.state, "done")
        XCTAssertEqual(step.nextCursor, 8)
        XCTAssertTrue(step.hasMore)
        XCTAssertNil(step.errorMessage)
    }

    func testOlderStepWithHasMoreButNoForwardCursorKeepsHasMoreAndReportsError() throws {
        let existing = [try message(id: "a-10", seq: 10, text: "existing")]
        let stalePage = page([try message(id: "a-10", seq: 10, text: "dup")], oldest: 10, more: true, lastSeq: 10)
        let stalled = SubagentConversationRules.olderStep(existing: existing, page: stalePage, requestedBefore: 10)
        XCTAssertEqual(stalled.items, existing)
        XCTAssertTrue(stalled.hasMore)
        XCTAssertNil(stalled.nextCursor)
        XCTAssertEqual(stalled.errorMessage, SubagentConversationRules.noProgressMessage)

        let noCursor = page([], oldest: nil, more: true, lastSeq: 10)
        let missing = SubagentConversationRules.olderStep(existing: existing, page: noCursor, requestedBefore: 10)
        XCTAssertEqual(missing.items, existing)
        XCTAssertTrue(missing.hasMore)
        XCTAssertNil(missing.nextCursor)
        XCTAssertEqual(missing.errorMessage, SubagentConversationRules.noProgressMessage)

        // 服务端返回比 beforeSeq 更新（或相等）的条目：被开区间过滤，不算进展。
        let regressed = page([try message(id: "a-12", seq: 12, text: "newer")], oldest: 12, more: true, lastSeq: 12)
        let forward = SubagentConversationRules.olderStep(existing: existing, page: regressed, requestedBefore: 10)
        XCTAssertEqual(forward.items, existing)
        XCTAssertTrue(forward.hasMore)
        XCTAssertNil(forward.nextCursor)
        XCTAssertEqual(forward.errorMessage, SubagentConversationRules.noProgressMessage)

        let terminal = try item(["id": "t", "seq": 12, "role": "assistant",
                                 "blocks": [["type": "tool-call", "callId": "c", "name": "read", "state": "done"]]])
        let late = try XCTUnwrap(RemoteToolResultPatch.parse(["callId": "c", "state": "running"]))
        let stalledPatch = page([], oldest: 10, more: true, lastSeq: 12, patches: [late])
        XCTAssertEqual(SubagentConversationRules.olderStep(existing: [terminal], page: stalledPatch,
                                                           requestedBefore: 10).items, [terminal])
        let validOlder = page([try message(id: "old", seq: 6, text: "earlier")], oldest: 6, more: true,
                              lastSeq: 6, patches: [late])
        let protected = SubagentConversationRules.olderStep(existing: [terminal], page: validOlder, requestedBefore: 10)
        XCTAssertEqual(protected.items.last, terminal)
        XCTAssertEqual(protected.nextCursor, 6)
    }

    func testOlderStepReachesEarliestOnlyWhenServerSaysNoMore() throws {
        let existing = [try message(id: "a-10", seq: 10, text: "existing")]
        let older = [try message(id: "u-4", seq: 4, role: "user", text: "first")]
        let step = SubagentConversationRules.olderStep(existing: existing,
                                                       page: page(older, oldest: 4, more: false, lastSeq: 10),
                                                       requestedBefore: 10)
        XCTAssertEqual(step.items.map(\.id), ["u-4", "a-10"])
        XCTAssertFalse(step.hasMore)
        XCTAssertEqual(step.nextCursor, 4)
        XCTAssertNil(step.errorMessage)

        let empty = SubagentConversationRules.olderStep(existing: existing,
                                                        page: page([], oldest: nil, more: false, lastSeq: 10),
                                                        requestedBefore: 10)
        XCTAssertEqual(empty.items, existing)
        XCTAssertFalse(empty.hasMore)
        XCTAssertNil(empty.nextCursor)
        XCTAssertNil(empty.errorMessage)
    }

    // MARK: - 增量刷新（afterSeq）

    func testIncrementalMergePrefersIncomingAppliesPatchesAndNeverRegressesLastSeq() throws {
        let existing = [
            try item(["id": "tool-1", "seq": 1, "role": "assistant",
                      "blocks": [["type": "tool-call", "callId": "call-3", "name": "bash", "state": "running"]]]),
            try message(id: "u-2", seq: 2, role: "user", text: "hello")
        ]
        let incoming = [
            try message(id: "u-2", seq: 2, role: "user", text: "hello updated"),
            try message(id: "a-3", seq: 3, text: "answer")
        ]
        let patch = try XCTUnwrap(RemoteToolResultPatch.parse(["callId": "call-3", "state": "done"]))

        let accepted = SubagentConversationRules.incrementalMerge(
            existing: existing,
            page: page(incoming, oldest: 2, more: false, lastSeq: 5, patches: [patch]),
            currentLastSeq: 2)
        XCTAssertEqual(accepted.items.map(\.id), ["tool-1", "u-2", "a-3"])
        XCTAssertEqual(accepted.items.first(where: { $0.id == "u-2" })?.text, "hello updated")
        XCTAssertEqual(accepted.items.first(where: { $0.id == "tool-1" })?.toolCalls.first?.state, "done")
        XCTAssertEqual(accepted.lastSeq, 5)
        XCTAssertTrue(accepted.changed)

        let late = try XCTUnwrap(RemoteToolResultPatch.parse(["callId": "call-3", "state": "running"]))
        let regressive = SubagentConversationRules.incrementalMerge(
            existing: accepted.items,
            page: page(existing, oldest: 1, more: false, lastSeq: 3, patches: [late]),
            currentLastSeq: 5)
        XCTAssertEqual(regressive.items, accepted.items)
        XCTAssertEqual(regressive.lastSeq, 5)
        XCTAssertFalse(regressive.changed)
        let gap = RemoteHistoryPage(items: existing, hasMore: true, lastSeq: 5, oldestSeq: 1,
                                    resyncRequired: true, toolResults: [late])
        XCTAssertEqual(SubagentConversationRules.incrementalMerge(existing: accepted.items, page: gap,
                                                                  currentLastSeq: 5).items, accepted.items)
        let fallback = SubagentConversationRules.incrementalMerge(
            existing: existing, page: page(incoming, oldest: 2, more: false, lastSeq: nil), currentLastSeq: 2)
        XCTAssertEqual(fallback.lastSeq, 3)
        XCTAssertFalse(SubagentConversationRules.acceptsIncremental(page(incoming, oldest: 2, more: false, lastSeq: nil),
                                                                   after: 5))
        XCTAssertFalse(SubagentConversationRules.acceptsIncremental(page(incoming, oldest: 2, more: false, lastSeq: 2),
                                                                   after: 2))

        let noOp = SubagentConversationRules.incrementalMerge(
            existing: regressive.items,
            page: page([], oldest: nil, more: false, lastSeq: 3),
            currentLastSeq: 5)
        XCTAssertFalse(noOp.changed)
        XCTAssertEqual(noOp.items, regressive.items)
        XCTAssertEqual(noOp.lastSeq, 5)

        let advanced = SubagentConversationRules.incrementalMerge(
            existing: regressive.items,
            page: page([], oldest: nil, more: false, lastSeq: 9),
            currentLastSeq: 5)
        XCTAssertTrue(advanced.changed)
        XCTAssertEqual(advanced.lastSeq, 9)
    }

    // MARK: - SSE 事件→刷新策略、续传水位与重连退避

    func testStreamActionCoalescesChunksAndRefreshesOnFinalizedEvents() {
        for type in ["assistant/message", "user/message", "turn/end", "tool/result", "deliverables/presented"] {
            XCTAssertEqual(SubagentConversationRules.streamAction(type: type), .refreshNow, type)
        }
        for type in ["assistant/chunk", "compaction/end", "command/start", "llm/retry-started"] {
            XCTAssertEqual(SubagentConversationRules.streamAction(type: type),
                           .refreshCoalesced(delayMilliseconds: 250), type)
        }
        // 10 先于 8 到达：只有真正提交了水位 8 的历史才能让 8 去重。
        XCTAssertEqual(SubagentConversationRules.streamAction(type: "turn/end", eventSeq: 10, committedThrough: 7), .refreshNow)
        XCTAssertEqual(SubagentConversationRules.streamAction(type: "turn/end", eventSeq: 8, committedThrough: 7), .refreshNow)
        XCTAssertEqual(SubagentConversationRules.streamAction(type: "turn/end", eventSeq: 8, committedThrough: 8), .ignore)
        XCTAssertEqual(SubagentConversationRules.streamAction(type: "session/resync-required", eventSeq: 3,
                                                             committedThrough: 8), .resync)
        XCTAssertEqual(SubagentConversationRules.coalescedRefreshDelayMilliseconds, 250)
        XCTAssertEqual(SubagentConversationRules.maxStreamReconnectDelayMilliseconds, 15000)
    }

    func testStreamActionHandlesResyncFinalAndIgnoresControlFrames() {
        XCTAssertEqual(SubagentConversationRules.streamAction(type: "session/resync-required", resyncIsFinal: false), .resync)
        XCTAssertEqual(SubagentConversationRules.streamAction(type: "session/resync-required", resyncIsFinal: true), .reconnect)
        for type in ["session/projection", "session/heartbeat", "session/live-steps", "session/queue",
                     "turn/start", "step/start", "approval/requested", "", nil] as [String?] {
            XCTAssertEqual(SubagentConversationRules.streamAction(type: type), .ignore, type ?? "nil")
        }
    }

    func testFinalResyncFlagReadsTopLevelAndDataShapes() {
        XCTAssertTrue(SubagentConversationRules.isFinalResync(payload: ["final": true]))
        XCTAssertTrue(SubagentConversationRules.isFinalResync(payload: ["final": 1]))
        XCTAssertTrue(SubagentConversationRules.isFinalResync(payload: ["final": "1"]))
        XCTAssertTrue(SubagentConversationRules.isFinalResync(payload: ["data": ["final": true] as JSONObject]))
        XCTAssertFalse(SubagentConversationRules.isFinalResync(payload: ["final": false]))
        XCTAssertFalse(SubagentConversationRules.isFinalResync(payload: ["data": ["final": 0] as JSONObject]))
        XCTAssertFalse(SubagentConversationRules.isFinalResync(payload: [:]))
        XCTAssertFalse(SubagentConversationRules.isFinalResync(payload: ["data": "not-an-object"]))
        XCTAssertFalse(SubagentConversationRules.isFinalResync(payload: ["final": "nan"]))
        XCTAssertFalse(SubagentConversationRules.isFinalResync(payload: ["final": "infinity"]))
        XCTAssertFalse(SubagentConversationRules.isFinalResync(payload: ["final": NSNull(), "data": ["final": true] as JSONObject]))
    }

    func testCursorAdvancingSeqSkipsProjectionAndNonPositive() {
        XCTAssertEqual(SubagentConversationRules.cursorAdvancingSeq(type: "assistant/message", payloadSeq: 5), 5)
        XCTAssertEqual(SubagentConversationRules.cursorAdvancingSeq(type: "turn/end", payloadSeq: 1), 1)
        XCTAssertNil(SubagentConversationRules.cursorAdvancingSeq(type: "session/projection", payloadSeq: 99))
        for type in ["session/heartbeat", "session/resync-required", "session/live-steps", "session/queue", "session/turn-facts"] {
            XCTAssertNil(SubagentConversationRules.cursorAdvancingSeq(type: type, payloadSeq: 100), type)
        }
        XCTAssertNil(SubagentConversationRules.cursorAdvancingSeq(type: "session/heartbeat", payloadSeq: nil))
        XCTAssertNil(SubagentConversationRules.cursorAdvancingSeq(type: "turn/end", payloadSeq: 0))
        XCTAssertNil(SubagentConversationRules.cursorAdvancingSeq(type: nil, payloadSeq: 4))
        XCTAssertNil(SubagentConversationRules.cursorAdvancingSeq(type: "", payloadSeq: 4))
        XCTAssertNil(SubagentConversationRules.cursorAdvancingSeq(type: "assistant/chunk", payloadSeq: -1))
    }

    func testReconnectDelayBacksOffAndCaps() {
        XCTAssertEqual((0..<4).map { SubagentConversationRules.catchUpDelayMilliseconds(attempt: $0) },
                       [250, 500, 1000, nil])
        XCTAssertNil(SubagentConversationRules.catchUpDelayMilliseconds(attempt: -1))
        XCTAssertEqual(SubagentConversationRules.reconnectDelayMilliseconds(consecutiveFailures: 0, serverRetryMs: nil), 1000)
        XCTAssertEqual(SubagentConversationRules.reconnectDelayMilliseconds(consecutiveFailures: 1, serverRetryMs: nil), 2000)
        XCTAssertEqual(SubagentConversationRules.reconnectDelayMilliseconds(consecutiveFailures: 2, serverRetryMs: nil), 4000)
        XCTAssertEqual(SubagentConversationRules.reconnectDelayMilliseconds(consecutiveFailures: 3, serverRetryMs: nil), 8000)
        XCTAssertEqual(SubagentConversationRules.reconnectDelayMilliseconds(consecutiveFailures: 4, serverRetryMs: nil), 15000)
        XCTAssertEqual(SubagentConversationRules.reconnectDelayMilliseconds(consecutiveFailures: 9, serverRetryMs: nil), 15000)
        XCTAssertEqual(SubagentConversationRules.reconnectDelayMilliseconds(consecutiveFailures: 0, serverRetryMs: 3000), 3000)
        XCTAssertEqual(SubagentConversationRules.reconnectDelayMilliseconds(consecutiveFailures: 1, serverRetryMs: 3000), 6000)
        XCTAssertEqual(SubagentConversationRules.reconnectDelayMilliseconds(consecutiveFailures: 0, serverRetryMs: 60000), 15000)
        XCTAssertEqual(SubagentConversationRules.reconnectDelayMilliseconds(consecutiveFailures: 0, serverRetryMs: 0), 500)
        XCTAssertEqual(SubagentConversationRules.reconnectDelayMilliseconds(consecutiveFailures: -3, serverRetryMs: nil), 1000)
    }
}
