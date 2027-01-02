import Foundation
// XCTest 不在 check.py import 白名单内；@preconcurrency import 为合法 Swift 写法。
@preconcurrency import XCTest

/// build 135 远程 Goal/Todo 投影：projection values 解析、整帧/seq 单调、stats 基线竞态、动作体、错误码分类、游标排除。
/// 纯 Foundation，不依赖 UI/URLSession。
final class AIHubGoalRulesTests: XCTestCase {

    // MARK: - fixtures

    private func goalValues(goal: Any? = nil,
                            todos: Any? = nil,
                            includeGoalKey: Bool = true,
                            includeTodosKey: Bool = true) -> JSONObject {
        var values: JSONObject = [:]
        if includeGoalKey { values["goal"] = goal ?? NSNull() }
        if includeTodosKey { values["todos"] = todos ?? NSNull() }
        return values
    }

    private func projectionFrame(sessionId: String = "s1", seq: Any? = 7, values: JSONObject) -> JSONObject {
        var payload: JSONObject = ["type": "session/projection", "sessionId": sessionId, "values": values]
        if let seq { payload["seq"] = seq }
        return payload
    }

    private func nestedGoal(id: String = "g1", revision: Int = 2, objective: String = "修复 bug", phase: String = "active", blockedMessage: String? = nil) -> JSONObject {
        var goal: JSONObject = ["id": id, "revision": revision, "objective": objective, "phase": phase]
        if let blockedMessage { goal["blockedReason"] = ["code": "x", "message": blockedMessage] }
        return ["goal": goal, "roundsStarted": 1, "createdAt": 1_700_000_000_000, "updatedAt": 1_700_000_001_000]
    }

    // MARK: - 投影 values 解析

    func testParseGoalNestedProjectionShape() {
        let values = goalValues(goal: nestedGoal(revision: 4, objective: "完成迁移", phase: "blocked", blockedMessage: "等审批"))
        let goal = AIHubGoalRules.parseGoal(values)
        XCTAssertEqual(goal?.id, "g1")
        XCTAssertEqual(goal?.revision, 4)
        XCTAssertEqual(goal?.objective, "完成迁移")
        XCTAssertEqual(goal?.phase, "blocked")
        XCTAssertEqual(goal?.blockedMessage, "等审批")
    }

    func testParseGoalReturnsNilForNullMissingCompleteOrBadFields() {
        let missingObjective: JSONObject = ["goal": ["id": "g1", "phase": "active"]]
        let emptyID: JSONObject = ["goal": ["id": "", "objective": "x", "phase": "active"]]
        let emptyObjective: JSONObject = ["goal": ["id": "g1", "objective": "", "phase": "active"]]
        XCTAssertNil(AIHubGoalRules.parseGoal(goalValues(goal: NSNull())))
        XCTAssertNil(AIHubGoalRules.parseGoal([:]))
        XCTAssertNil(AIHubGoalRules.parseGoal(goalValues(goal: nestedGoal(phase: "complete"))))
        XCTAssertNil(AIHubGoalRules.parseGoal(goalValues(goal: missingObjective)))
        XCTAssertNil(AIHubGoalRules.parseGoal(goalValues(goal: emptyID)))
        XCTAssertNil(AIHubGoalRules.parseGoal(goalValues(goal: emptyObjective)))
        XCTAssertNil(AIHubGoalRules.parseGoal(goalValues(goal: "oops")))
    }

    func testParseGoalAcceptsFlatGoalViewShape() {
        // 动作成功响应的 GoalView 是扁平的（无 goal 包装）；同样口径解析。
        let raw: JSONObject = ["id": "g9", "revision": 3, "objective": "跑测试", "phase": "paused", "ok": true, "maxGoalRounds": 5]
        let goal = AIHubGoalRules.parseGoalSummary(raw)
        XCTAssertEqual(goal?.id, "g9")
        XCTAssertEqual(goal?.revision, 3)
        XCTAssertEqual(goal?.phase, "paused")
        XCTAssertNil(goal?.blockedMessage)
        XCTAssertEqual(goal?.objective, "跑测试")
    }

    func testNestedGoalRoundsAndTimestampsMatchFlatActionReceipt() throws {
        let inner: JSONObject = ["id": "g", "revision": 3, "objective": "发布", "phase": "paused", "maxGoalRounds": 8]
        let wrapper: JSONObject = ["goal": inner, "roundsStarted": 2, "createdAt": 1_700_000_000_000,
                                   "updatedAt": 1_700_000_001_000]
        let goal = try XCTUnwrap(AIHubGoalRules.parseGoal(goalValues(goal: wrapper)))
        XCTAssertEqual(goal.roundsStarted, 2)
        XCTAssertEqual(goal.maxGoalRounds, 8)
        XCTAssertEqual(goal.roundText, "第 2/8 轮")
        XCTAssertEqual(goal.createdAt, 1_700_000_000_000)
        XCTAssertEqual(goal.updatedAt, 1_700_000_001_000)
        var flat = inner
        flat["roundsStarted"] = 2
        flat["createdAt"] = 1_700_000_000_000
        flat["updatedAt"] = 1_700_000_001_000
        XCTAssertEqual(AIHubGoalRules.parseActionGoalResponse(flat, action: .pause), .goal(goal))
        XCTAssertEqual(AIHubGoalRules.parseActionGoalResponse(wrapper, action: .pause), .goal(goal))
    }

    func testGoalMetadataIsOptionalAndRejectsBadNumbers() throws {
        var raw: JSONObject = ["id": "g", "revision": 1, "objective": "测试", "phase": "active"]
        let sparse = try XCTUnwrap(AIHubGoalRules.parseGoalSummary(raw))
        XCTAssertNil(sparse.roundText)
        XCTAssertNil(sparse.maxGoalRounds)
        XCTAssertNil(sparse.createdAt)
        XCTAssertNil(sparse.updatedAt)
        raw["roundsStarted"] = true
        raw["maxGoalRounds"] = 0
        raw["createdAt"] = -1
        raw["updatedAt"] = 1.5
        XCTAssertEqual(AIHubGoalRules.parseGoalSummary(raw), sparse)
        raw["roundsStarted"] = 0
        XCTAssertEqual(AIHubGoalRules.parseGoalSummary(raw)?.roundText, "已启动 0 轮")
        raw["roundsStarted"] = 3
        XCTAssertEqual(AIHubGoalRules.parseGoalSummary(raw)?.roundText, "第 3 轮")
    }

    // MARK: - 真实 agentTeam 投影 / 任务板可用性

    private func teamValues(_ team: JSONObject) -> JSONObject { ["agentTeam": team] }

    func testSharedTasksParseDetailsWarningsAndFailure() throws {
        let task: JSONObject = ["id": "a", "revision": 4, "subject": " 实现列表 ", "description": " 第一行\n第二行 ",
                                "status": "pending", "ownerId": "worker-1", "ownerName": "开发者", "ready": false,
                                "blockedBy": ["b", "c"], "writeScopes": ["Sources/", "Tests/"],
                                "writeScopeWarnings": ["范围重合", ["message": "冲突"]] as [Any]]
        let values = teamValues(["enabled": true, "tasks": [task], "failure": "部分数据不可用"])
        let team = try XCTUnwrap(AIHubGoalRules.parseAgentTeam(values))
        XCTAssertEqual(team.enabled, true)
        XCTAssertEqual(team.board?.failure, "部分数据不可用")
        let item = try XCTUnwrap(team.board?.tasks.first)
        XCTAssertEqual(item.id, "a")
        XCTAssertEqual(item.revision, 4)
        XCTAssertEqual(item.subject, "实现列表")
        XCTAssertEqual(item.description, "第一行\n第二行")
        XCTAssertEqual(item.status.title, "待处理")
        XCTAssertEqual(item.ownerID, "worker-1")
        XCTAssertEqual(item.ownerLabel, "开发者")
        XCTAssertEqual(item.ready, false)
        XCTAssertEqual(item.readinessLabel, "被依赖阻塞")
        XCTAssertEqual(item.blockedBy, ["b", "c"])
        XCTAssertEqual(item.writeScopes, ["Sources/", "Tests/"])
        XCTAssertEqual(item.writeScopeWarnings, ["范围重合", "冲突"])
    }

    func testSharedTasksLegacyMembersAndStatuses() throws {
        let tasks: [JSONObject] = [
            ["id": 1, "subject": "一", "status": "pending", "ready": true],
            ["id": 2, "subject": "二", "status": "in_progress", "ready": false, "ownerId": "a"],
            ["id": 3, "subject": "三", "status": "completed", "ready": false],
            ["id": 4, "subject": "四", "status": "deleted"]
        ]
        let values = teamValues(["members": [["id": "a"]], "tasks": tasks])
        let team = try XCTUnwrap(AIHubGoalRules.parseAgentTeam(values))
        XCTAssertNil(team.enabled)
        let rows = try XCTUnwrap(team.board?.tasks)
        XCTAssertEqual(rows.map(\.id), ["1", "2", "3"])
        XCTAssertEqual(rows.map { $0.status.title }, ["待处理", "进行中", "已完成"])
        XCTAssertEqual(rows.map(\.ownerLabel), ["未分配", "a", "未分配"])
        XCTAssertEqual(rows.map(\.readinessLabel), ["可开始", "已阻塞", nil])
    }

    func testSharedTasksSkipBadRowsAndDoNotGuessReadiness() throws {
        let mixed: [Any] = [NSNull(), "bad", ["subject": "无 ID"], ["id": "empty", "subject": " "],
                            ["id": "1", "subject": "保留", "ready": 1, "status": "new-state", "ownerName": " ",
                             "blockedBy": [1, " ", false] as [Any], "writeScopes": [1, "lib/"] as [Any],
                             "writeScopeWarnings": [NSNull()], "revision": -4] as JSONObject,
                            ["id": "2", "subject": "缺可选字段"]]
        let board = AIHubGoalRules.parseAgentTeam(teamValues(["enabled": true, "tasks": mixed]))?.board
        let item = try XCTUnwrap(board?.tasks.first)
        XCTAssertEqual(board?.tasks.count, 2)
        XCTAssertEqual(item.status.title, "状态未知")
        XCTAssertNil(item.ready)
        XCTAssertNil(item.readinessLabel)
        XCTAssertNil(item.revision)
        XCTAssertNil(item.description)
        XCTAssertEqual(item.ownerLabel, "未分配")
        XCTAssertEqual(item.blockedBy, ["1"])
        XCTAssertEqual(item.writeScopes, ["lib/"])
        XCTAssertEqual(item.writeScopeWarnings, [])
        XCTAssertNil(board?.tasks.last?.ready)
    }

    func testSharedTasksNewestRevisionWinsIncludingDeletion() {
        let tasks: [JSONObject] = [
            ["id": "x", "subject": "旧", "revision": 1], ["id": "y", "subject": "新", "revision": 3],
            ["id": "x", "status": "deleted", "revision": 2], ["id": "y", "subject": "迟到", "revision": 2]
        ]
        let board = AIHubGoalRules.parseAgentTeam(teamValues(["enabled": true, "tasks": tasks]))?.board
        XCTAssertEqual(board?.tasks.map(\.subject), ["新"])
    }

    func testSharedTasksAvailabilityDistinguishesDisabledLegacyAndEmpty() {
        XCTAssertNil(AIHubGoalRules.parseAgentTeam([:]))
        XCTAssertNil(AIHubGoalRules.parseAgentTeam(["agentTeam": NSNull()]))
        XCTAssertNil(AIHubGoalRules.parseAgentTeam(teamValues(["enabled": 1, "tasks": []])))
        XCTAssertNil(AIHubGoalRules.parseAgentTeam(teamValues(["members": [], "tasks": []]))?.board)
        XCTAssertNil(AIHubGoalRules.parseAgentTeam(teamValues(["enabled": true]))?.board)
        XCTAssertNil(AIHubGoalRules.parseAgentTeam(teamValues(["enabled": true, "tasks": "bad"]))?.board)
        XCTAssertNil(AIHubGoalRules.parseAgentTeam(teamValues(["enabled": true, "tasks": ["bad"]]))?.board)
        let off = AIHubGoalRules.parseAgentTeam(teamValues(["enabled": false, "tasks": [["id": "x", "subject": "旧"]]]))
        XCTAssertEqual(off?.enabled, false)
        XCTAssertNil(off?.board)
        let empty = AIHubGoalRules.parseAgentTeam(teamValues(["enabled": true, "tasks": []]))
        XCTAssertEqual(empty?.board, SharedTaskBoard(tasks: [], failure: nil))
        let failure = AIHubGoalRules.parseAgentTeam(teamValues(["enabled": true, "failure": "团队读取失败"]))
        XCTAssertEqual(failure?.board?.failure, "团队读取失败")
    }

    func testTeamUsesWholeFrameAndSameSequenceGuardAsGoal() {
        var state = AIHubGoalProjectionState()
        let on = teamValues(["enabled": true, "tasks": [["id": "a", "subject": "测试"]]])
        let off = teamValues(["enabled": false, "tasks": []])
        state.applyStatsBaseline(sessionID: "s1", values: on, seqAtRequestStart: nil)
        XCTAssertEqual(state.agentTeam?.board?.tasks.first?.id, "a")
        state.applyStreamFrame(projectionFrame(seq: 9, values: off), expectedSessionID: "s1")
        XCTAssertEqual(state.agentTeam?.enabled, false)
        XCTAssertNil(state.agentTeam?.board)
        let version = state.projectionVersion
        state.applyStatsBaseline(sessionID: "s1", values: on, seqAtRequestStart: nil)
        state.applyStreamFrame(projectionFrame(seq: 8, values: on), expectedSessionID: "s1")
        state.applyStreamFrame(projectionFrame(sessionId: "other", seq: 10, values: on), expectedSessionID: "s1")
        XCTAssertEqual(state.agentTeam?.enabled, false)
        XCTAssertEqual(state.projectionVersion, version)
        state.applyStreamFrame(projectionFrame(seq: 9, values: on), expectedSessionID: "s1")
        XCTAssertNotEqual(state.projectionVersion, version)
        XCTAssertNotNil(state.agentTeam?.board)
        state.applyActionResponse(sessionID: "s1", goal: nil, seqAtRequestStart: 9)
        XCTAssertNotNil(state.agentTeam?.board)
        state.applyStreamFrame(projectionFrame(seq: 10, values: [:]), expectedSessionID: "s1")
        XCTAssertNil(state.agentTeam)
        XCTAssertEqual(state.lastSeq, 10)
        XCTAssertNil(AIHubGoalRules.cursorAdvancingSeq(type: "session/projection", payloadSeq: state.lastSeq))
    }

    // MARK: - 单会话目标观察记录

    func testGoalObservationsDeduplicateBaselineActionAndStream() throws {
        var state = AIHubGoalProjectionState()
        let active = goalValues(goal: nestedGoal(revision: 1))
        let paused = goalValues(goal: nestedGoal(revision: 2, phase: "paused"))
        state.applyStatsBaseline(sessionID: "s1", values: active, seqAtRequestStart: nil)
        let reply = try XCTUnwrap(AIHubGoalRules.parseGoal(paused))
        state.applyActionResponse(sessionID: "s1", goal: reply, seqAtRequestStart: nil)
        state.applyStreamFrame(projectionFrame(seq: 3, values: paused), expectedSessionID: "s1")
        state.applyStatsBaseline(sessionID: "s1", values: paused, seqAtRequestStart: 3)
        XCTAssertEqual(state.observations.entries.map { $0.goal.phase }, ["paused", "active"])
        var moreRounds = nestedGoal(revision: 2, phase: "paused")
        moreRounds["roundsStarted"] = 3
        state.applyStreamFrame(projectionFrame(seq: 4, values: goalValues(goal: moreRounds)), expectedSessionID: "s1")
        XCTAssertEqual(state.observations.entries.count, 2)
        XCTAssertEqual(state.observations.entries.first?.goal.roundsStarted, 3)
    }

    func testGoalObservationsIgnoreOlderVersionsAndLateSnapshotsAfterClear() {
        var state = AIHubGoalProjectionState()
        let active = goalValues(goal: nestedGoal(revision: 5))
        state.applyStreamFrame(projectionFrame(seq: 8, values: active), expectedSessionID: "s1")
        state.applyStreamFrame(projectionFrame(seq: 7, values: goalValues()), expectedSessionID: "s1")
        state.applyStreamFrame(projectionFrame(seq: 8, values: goalValues(goal: nestedGoal(revision: 3))), expectedSessionID: "s1")
        state.applyActionResponse(sessionID: "s1", goal: nil, seqAtRequestStart: 7)
        XCTAssertEqual(state.goal?.revision, 5)
        XCTAssertEqual(state.observations.entries.count, 1)
        state.applyActionResponse(sessionID: "s1", goal: nil, seqAtRequestStart: 8)
        state.applyStreamFrame(projectionFrame(seq: 9, values: goalValues()), expectedSessionID: "s1")
        state.applyStatsBaseline(sessionID: "s1", values: active, seqAtRequestStart: 9)
        XCTAssertNil(state.goal)
        XCTAssertEqual(state.observations.entries.map(\.isClear), [true, false])
        let next = goalValues(goal: nestedGoal(id: "g2", revision: 5))
        state.applyStreamFrame(projectionFrame(seq: 10, values: next), expectedSessionID: "s1")
        XCTAssertEqual(state.observations.entries.map { $0.goal.id }, ["g2", "g1", "g1"])
        XCTAssertEqual(Set(state.observations.entries.map(\.id)).count, 3)

        // 清除后复用同一 id：clear 之前的同/低 revision 仍被拒绝，不改变当前目标与历史。
        state.applyStreamFrame(projectionFrame(seq: 11, values: goalValues(goal: nestedGoal(id: "g1", revision: 5))), expectedSessionID: "s1")
        state.applyStreamFrame(projectionFrame(seq: 12, values: goalValues(goal: nestedGoal(id: "g1", revision: 4))), expectedSessionID: "s1")
        XCTAssertEqual(state.goal?.id, "g2")
        XCTAssertEqual(state.goal?.revision, 5)
        XCTAssertEqual(state.observations.entries.count, 3)

        // 清除后同 id 更高 revision 视为新目标：越过 clear 历史条成为当前目标，clear 与旧快照仍保留。
        state.applyStreamFrame(projectionFrame(seq: 13, values: goalValues(goal: nestedGoal(id: "g1", revision: 6, objective: "重建目标"))), expectedSessionID: "s1")
        XCTAssertEqual(state.goal?.id, "g1")
        XCTAssertEqual(state.goal?.revision, 6)
        XCTAssertEqual(state.goal?.objective, "重建目标")
        XCTAssertEqual(state.observations.entries.map { $0.goal.id }, ["g1", "g2", "g1", "g1"])
        XCTAssertEqual(state.observations.entries.map(\.isClear), [false, false, true, false])
        XCTAssertEqual(Set(state.observations.entries.map(\.id)).count, 4)

        // 同 revision 重复帧就地去重；连续更高 revision 正常追加且不重复。
        state.applyStreamFrame(projectionFrame(seq: 14, values: goalValues(goal: nestedGoal(id: "g1", revision: 6, objective: "重建目标"))), expectedSessionID: "s1")
        XCTAssertEqual(state.observations.entries.count, 4)
        XCTAssertEqual(state.goal?.revision, 6)
        state.applyStreamFrame(projectionFrame(seq: 15, values: goalValues(goal: nestedGoal(id: "g1", revision: 7, objective: "继续"))), expectedSessionID: "s1")
        XCTAssertEqual(state.goal?.revision, 7)
        XCTAssertEqual(state.goal?.objective, "继续")
        XCTAssertEqual(state.observations.entries.map { $0.goal.id }, ["g1", "g1", "g2", "g1", "g1"])
        XCTAssertEqual(state.observations.entries.map(\.isClear), [false, false, false, true, false])
        XCTAssertEqual(Set(state.observations.entries.map(\.id)).count, 5)
        state.applyStreamFrame(projectionFrame(seq: 16, values: goalValues(goal: nestedGoal(id: "g1", revision: 7, objective: "继续"))), expectedSessionID: "s1")
        XCTAssertEqual(state.observations.entries.count, 5)
        // 低于当前快照的 revision 仍被拒绝。
        state.applyStreamFrame(projectionFrame(seq: 17, values: goalValues(goal: nestedGoal(id: "g1", revision: 6, objective: "迟到"))), expectedSessionID: "s1")
        XCTAssertEqual(state.goal?.revision, 7)
        XCTAssertEqual(state.goal?.objective, "继续")
        XCTAssertEqual(state.observations.entries.count, 5)

        // clear 仍在最新位时：同/低 revision 被拒；更高 revision 追加在其前，clear 保留为历史条。
        var reopened = AIHubGoalProjectionState()
        reopened.applyStreamFrame(projectionFrame(seq: 1, values: goalValues(goal: nestedGoal(id: "g1", revision: 5, objective: "旧目标"))), expectedSessionID: "s1")
        reopened.applyStreamFrame(projectionFrame(seq: 2, values: goalValues()), expectedSessionID: "s1")
        XCTAssertNil(reopened.goal)
        XCTAssertEqual(reopened.observations.entries.map(\.isClear), [true, false])
        reopened.applyStreamFrame(projectionFrame(seq: 3, values: goalValues(goal: nestedGoal(id: "g1", revision: 5))), expectedSessionID: "s1")
        reopened.applyStreamFrame(projectionFrame(seq: 4, values: goalValues(goal: nestedGoal(id: "g1", revision: 4))), expectedSessionID: "s1")
        XCTAssertNil(reopened.goal)
        XCTAssertEqual(reopened.observations.entries.map(\.isClear), [true, false])
        reopened.applyStreamFrame(projectionFrame(seq: 5, values: goalValues(goal: nestedGoal(id: "g1", revision: 6, objective: "新目标"))), expectedSessionID: "s1")
        XCTAssertEqual(reopened.goal?.revision, 6)
        XCTAssertEqual(reopened.goal?.objective, "新目标")
        XCTAssertEqual(reopened.observations.entries.map(\.isClear), [false, true, false])
        XCTAssertEqual(reopened.observations.entries.map { $0.goal.revision }, [6, 5, 5])
        XCTAssertEqual(Set(reopened.observations.entries.map(\.id)).count, 3)
        // complete 仍是可观察记录，但不展示为当前可操作目标。
        reopened.applyStreamFrame(projectionFrame(seq: 6, values: goalValues(goal: nestedGoal(id: "g1", revision: 7, phase: "complete"))), expectedSessionID: "s1")
        XCTAssertNil(reopened.goal)
        XCTAssertEqual(reopened.observations.entries.first?.goal.phase, "complete")
        XCTAssertEqual(reopened.observations.entries.first?.isClear, false)
    }

    func testGoalObservationOnlyExplicitNullClearsAndCompleteIsNotClear() {
        var state = AIHubGoalProjectionState()
        state.applyStatsBaseline(sessionID: "s1", values: goalValues(), seqAtRequestStart: nil)
        XCTAssertTrue(state.observations.entries.isEmpty)
        state.applyStatsBaseline(sessionID: "s1", values: goalValues(goal: nestedGoal()), seqAtRequestStart: nil)
        state.applyStatsBaseline(sessionID: "s1", values: [:], seqAtRequestStart: nil)
        state.applyStatsBaseline(sessionID: "s1", values: ["goal": "bad"], seqAtRequestStart: nil)
        XCTAssertNil(state.goal)
        XCTAssertEqual(state.observations.entries.count, 1)
        state.applyStatsBaseline(sessionID: "s1", values: goalValues(), seqAtRequestStart: nil)
        XCTAssertEqual(state.observations.entries.first?.isClear, true)
        let finished = goalValues(goal: nestedGoal(id: "done", phase: "complete"))
        state.applyStatsBaseline(sessionID: "s1", values: finished, seqAtRequestStart: nil)
        XCTAssertNil(state.goal)
        XCTAssertEqual(state.observations.entries.first?.goal.phase, "complete")
        XCTAssertEqual(state.observations.entries.first?.isClear, false)
        XCTAssertEqual(state.observations.entries.count, 3)
    }

    func testGoalObservationLimitIncludesClearAndRetainsNewestFirst() {
        var state = AIHubGoalProjectionState()
        for revision in 1...60 {
            let values = goalValues(goal: nestedGoal(revision: revision))
            state.applyStreamFrame(projectionFrame(seq: revision, values: values), expectedSessionID: "s1")
        }
        state.applyStreamFrame(projectionFrame(seq: 61, values: goalValues()), expectedSessionID: "s1")
        XCTAssertEqual(state.observations.entries.count, 50)
        XCTAssertEqual(state.observations.entries.first?.isClear, true)
        XCTAssertEqual(state.observations.entries.first?.goal.revision, 60)
        XCTAssertEqual(state.observations.entries.last?.goal.revision, 12)

        // clear 之后同 id 更高 revision 仍可作为新目标；clear 保留为历史并随 50 条上限淘汰最旧快照。
        state.applyStreamFrame(projectionFrame(seq: 62, values: goalValues(goal: nestedGoal(revision: 61))), expectedSessionID: "s1")
        XCTAssertEqual(state.goal?.revision, 61)
        XCTAssertEqual(state.observations.entries.count, 50)
        XCTAssertEqual(state.observations.entries.prefix(2).map(\.isClear), [false, true])
        XCTAssertEqual(state.observations.entries.prefix(3).map { $0.goal.revision }, [61, 60, 60])
        XCTAssertEqual(state.observations.entries.last?.goal.revision, 13)
    }

    func testTeamAndObservationLifetimeAcrossReconnectSwitchAndReset() {
        var state = AIHubGoalProjectionState()
        var values = teamValues(["enabled": true, "tasks": []])
        values["goal"] = nestedGoal(id: "old")
        state.applyStreamFrame(projectionFrame(seq: 100, values: values), expectedSessionID: "s1")
        state.invalidateTeam()
        XCTAssertNil(state.agentTeam)
        XCTAssertEqual(state.lastSeq, 100)
        XCTAssertEqual(state.goal?.id, "old")
        state.reset(sessionID: "s1", preservingObservations: true)
        XCTAssertNil(state.goal)
        XCTAssertNil(state.lastSeq)
        XCTAssertEqual(state.observations.entries.count, 1)
        state.applyStatsBaseline(sessionID: "s1", values: values, seqAtRequestStart: nil)
        XCTAssertEqual(state.observations.entries.count, 1)
        XCTAssertNotNil(state.agentTeam?.board)
        let other = goalValues(goal: nestedGoal(id: "new", revision: 1))
        state.applyStreamFrame(projectionFrame(sessionId: "s2", seq: 1, values: other), expectedSessionID: "s2")
        XCTAssertNil(state.agentTeam)
        XCTAssertEqual(state.observations.entries.map { $0.goal.id }, ["new"])
        state.reset(sessionID: "s3", preservingObservations: true)
        XCTAssertTrue(state.observations.entries.isEmpty)
        state.applyStatsBaseline(sessionID: "s3", values: values, seqAtRequestStart: nil)
        state.reset()
        XCTAssertTrue(state.observations.entries.isEmpty)
        XCTAssertNil(state.agentTeam)
    }

    func testParseTodosFiltersInvalidItemsAndHandlesNull() {
        let todos: [JSONObject] = [
            ["content": "第一步", "status": "completed"],
            ["content": "第二步", "status": "in_progress"],
            ["content": "第三步", "status": "pending"],
            ["content": "坏状态", "status": "done"],
            ["content": "", "status": "pending"],
            ["status": "pending"],
        ]
        let parsed = AIHubGoalRules.parseTodos(goalValues(todos: todos))
        XCTAssertEqual(parsed.map(\.content), ["第一步", "第二步", "第三步"])
        XCTAssertEqual(parsed.map(\.status), ["completed", "in_progress", "pending"])
        XCTAssertEqual(AIHubGoalRules.parseTodos(goalValues(todos: NSNull())), [])
        XCTAssertEqual(AIHubGoalRules.parseTodos([:]), [])
        XCTAssertEqual(AIHubGoalRules.parseTodos(goalValues(todos: ["oops"])), [])
    }

    func testParseActionGoalResponseNormalizesGoalViewClearAndComplete() {
        let paused: JSONObject = ["ok": true, "id": "g1", "revision": 2, "objective": "跑测试", "phase": "paused"]
        XCTAssertEqual(AIHubGoalRules.parseActionGoalResponse(paused, action: .pause),
                       .goal(AIHubGoalSummary(id: "g1", revision: 2, objective: "跑测试", phase: "paused", blockedMessage: nil)))
        let complete: JSONObject = ["ok": true, "id": "g1", "revision": 3, "objective": "跑测试", "phase": "complete"]
        XCTAssertEqual(AIHubGoalRules.parseActionGoalResponse(complete, action: .edit), .cleared)
        let tombstone: JSONObject = ["ok": true, "id": "g1", "revision": 4]
        XCTAssertEqual(AIHubGoalRules.parseActionGoalResponse(tombstone, action: .clear), .cleared)
        XCTAssertEqual(AIHubGoalRules.parseActionGoalResponse(["ok": true], action: .resume), .invalid)
        XCTAssertEqual(AIHubGoalRules.parseActionGoalResponse([:], action: .edit), .invalid)
    }

    // MARK: - session/projection 帧解析

    func testParseProjectionFrameKeepsSeqAndWholeValues() {
        let payload = projectionFrame(seq: 12, values: goalValues(goal: nestedGoal(), todos: [["content": "a", "status": "pending"]]))
        let frame = AIHubGoalRules.parseProjectionFrame(payload)
        XCTAssertEqual(frame?.sessionID, "s1")
        XCTAssertEqual(frame?.seq, 12)
        XCTAssertEqual(frame?.goal?.id, "g1")
        XCTAssertEqual(frame?.todos, [AIHubGoalTodo(content: "a", status: "pending")])
    }

    func testParseProjectionFrameRejectsMalformedAndNegativeSeq() {
        XCTAssertNil(AIHubGoalRules.parseProjectionFrame(["type": "session/queue", "sessionId": "s1", "seq": 1, "values": [:]]))
        XCTAssertNil(AIHubGoalRules.parseProjectionFrame(["type": "session/projection", "sessionId": "", "seq": 1, "values": [:]]))
        XCTAssertNil(AIHubGoalRules.parseProjectionFrame(["type": "session/projection", "sessionId": "s1", "seq": 1]))
        XCTAssertNil(AIHubGoalRules.parseProjectionFrame(["type": "session/projection", "sessionId": "s1", "seq": 1, "values": "oops"]))
        let negative = AIHubGoalRules.parseProjectionFrame(projectionFrame(seq: -3, values: [:]))
        XCTAssertNotNil(negative)
        XCTAssertNil(negative?.seq)
        let missingSeq = AIHubGoalRules.parseProjectionFrame(projectionFrame(seq: nil, values: [:]))
        XCTAssertNotNil(missingSeq)
        XCTAssertNil(missingSeq?.seq)
    }

    // MARK: - reducer：实时整帧 / seq 单调 / null 覆盖

    func testStreamFrameAppliesWholeValuesAndOverwritesWithNull() {
        var state = AIHubGoalProjectionState()
        let first = state.applyStreamFrame(projectionFrame(seq: 5, values: goalValues(goal: nestedGoal(), todos: [["content": "a", "status": "pending"]])), expectedSessionID: "s1")
        XCTAssertEqual(first, .applied(goalChanged: true, todosChanged: true))
        XCTAssertEqual(state.goal?.id, "g1")
        XCTAssertEqual(state.todos.count, 1)
        XCTAssertEqual(state.lastSeq, 5)

        // 整帧覆盖：goal/todos 都变成 null → nil/空。
        let second = state.applyStreamFrame(projectionFrame(seq: 6, values: goalValues(goal: NSNull(), todos: NSNull())), expectedSessionID: "s1")
        XCTAssertEqual(second, .applied(goalChanged: true, todosChanged: true))
        XCTAssertNil(state.goal)
        XCTAssertTrue(state.todos.isEmpty)
        XCTAssertEqual(state.lastSeq, 6)
    }

    func testStreamFrameDropsStaleSeqAndAllowsEqualSeqIdempotently() {
        var state = AIHubGoalProjectionState()
        _ = state.applyStreamFrame(projectionFrame(seq: 8, values: goalValues(goal: nestedGoal(revision: 8))), expectedSessionID: "s1")
        let stale = state.applyStreamFrame(projectionFrame(seq: 7, values: goalValues(goal: nestedGoal(revision: 7))), expectedSessionID: "s1")
        XCTAssertEqual(stale, .ignored(.staleSeq))
        XCTAssertEqual(state.goal?.revision, 8)
        XCTAssertEqual(state.lastSeq, 8)

        let same = state.applyStreamFrame(projectionFrame(seq: 8, values: goalValues(goal: nestedGoal(revision: 8))), expectedSessionID: "s1")
        XCTAssertEqual(same, .applied(goalChanged: false, todosChanged: false))
        XCTAssertEqual(state.lastSeq, 8)
    }

    func testStreamFrameIgnoresOtherSessionAndMalformed() {
        var state = AIHubGoalProjectionState()
        _ = state.applyStreamFrame(projectionFrame(seq: 3, values: goalValues(goal: nestedGoal())), expectedSessionID: "s1")
        let other = state.applyStreamFrame(projectionFrame(sessionId: "s2", seq: 99, values: goalValues(goal: nestedGoal(id: "g2"))), expectedSessionID: "s1")
        XCTAssertEqual(other, .ignored(.sessionMismatch))
        XCTAssertEqual(state.goal?.id, "g1")
        XCTAssertEqual(state.lastSeq, 3)

        let malformed = state.applyStreamFrame(["type": "session/projection", "sessionId": "s1"], expectedSessionID: "s1")
        XCTAssertEqual(malformed, .ignored(.malformed))
        XCTAssertEqual(state.goal?.id, "g1")
    }

    func testSwitchingSessionResetsOldProjection() {
        var state = AIHubGoalProjectionState()
        _ = state.applyStreamFrame(projectionFrame(seq: 20, values: goalValues(goal: nestedGoal(id: "old"), todos: [["content": "old", "status": "pending"]])), expectedSessionID: "s1")
        XCTAssertEqual(state.goal?.id, "old")
        let switched = state.applyStreamFrame(projectionFrame(sessionId: "s2", seq: 1, values: goalValues(goal: NSNull(), todos: NSNull())), expectedSessionID: "s2")
        XCTAssertEqual(switched, .applied(goalChanged: true, todosChanged: true))
        XCTAssertNil(state.goal)
        XCTAssertTrue(state.todos.isEmpty)
        XCTAssertEqual(state.sessionID, "s2")
        XCTAssertEqual(state.lastSeq, 1)

        state.reset()
        XCTAssertNil(state.sessionID)
        XCTAssertNil(state.lastSeq)
    }

    func testSwitchingSessionReportsClearedGoalAndTodosForPublishedSync() {
        var state = AIHubGoalProjectionState()
        _ = state.applyStreamFrame(projectionFrame(seq: 20, values: goalValues(goal: nestedGoal(id: "old"), todos: [["content": "old", "status": "pending"]])), expectedSessionID: "s1")
        // 新会话基线为空：即使 reset 后新值也是空，也必须回报变化（否则 @Published 残留旧会话目标）。
        let switched = state.applyStreamFrame(projectionFrame(sessionId: "s2", seq: 1, values: goalValues(goal: NSNull(), todos: NSNull())), expectedSessionID: "s2")
        XCTAssertEqual(switched, .applied(goalChanged: true, todosChanged: true))
        XCTAssertNil(state.goal)
        XCTAssertTrue(state.todos.isEmpty)
        XCTAssertEqual(state.sessionID, "s2")
    }

    // MARK: - reducer：stats 基线先后（防倒退闪烁）

    func testStatsBaselineAppliesWhenNoNewerStreamFrame() {
        var state = AIHubGoalProjectionState()
        let result = state.applyStatsBaseline(sessionID: "s1", values: goalValues(goal: nestedGoal(), todos: [["content": "a", "status": "in_progress"]]), seqAtRequestStart: nil)
        XCTAssertEqual(result, .applied(goalChanged: true, todosChanged: true))
        XCTAssertEqual(state.goal?.id, "g1")
        XCTAssertEqual(state.todos.count, 1)
        XCTAssertNil(state.lastSeq)
    }

    func testStatsBaselineDiscardedWhenStreamAdvancedDuringRequest() {
        var state = AIHubGoalProjectionState()
        let seqAtStart = state.lastSeq
        // 请求期间 SSE 投影帧先到（seq 9）。
        _ = state.applyStreamFrame(projectionFrame(seq: 9, values: goalValues(goal: nestedGoal(revision: 9, objective: "新目标"))), expectedSessionID: "s1")
        let lateBaseline = state.applyStatsBaseline(sessionID: "s1", values: goalValues(goal: nestedGoal(revision: 8, objective: "旧目标")), seqAtRequestStart: seqAtStart)
        XCTAssertEqual(lateBaseline, .ignored(.supersededByStream))
        XCTAssertEqual(state.goal?.revision, 9)
        XCTAssertEqual(state.goal?.objective, "新目标")
        XCTAssertEqual(state.lastSeq, 9)
    }

    func testStatsBaselineAfterStreamFrameAppliesWhenSeqUnchanged() {
        var state = AIHubGoalProjectionState()
        _ = state.applyStreamFrame(projectionFrame(seq: 9, values: goalValues(goal: nestedGoal(revision: 9))), expectedSessionID: "s1")
        let seqAtStart = state.lastSeq
        let baseline = state.applyStatsBaseline(sessionID: "s1", values: goalValues(goal: nestedGoal(revision: 9, objective: "基线同版")), seqAtRequestStart: seqAtStart)
        XCTAssertEqual(baseline, .applied(goalChanged: true, todosChanged: false))
        XCTAssertEqual(state.goal?.objective, "基线同版")
        XCTAssertEqual(state.lastSeq, 9)
    }

    // MARK: - reducer：动作响应 / 令牌

    func testActionResponseAppliesOnlyWithoutNewerProjectionFrame() {
        var state = AIHubGoalProjectionState()
        _ = state.applyStatsBaseline(sessionID: "s1", values: goalValues(goal: nestedGoal(revision: 1), todos: [["content": "a", "status": "pending"]]), seqAtRequestStart: nil)
        let seqAtStart = state.lastSeq
        let paused = AIHubGoalSummary(id: "g1", revision: 2, objective: "修复 bug", phase: "paused", blockedMessage: nil)
        let applied = state.applyActionResponse(sessionID: "s1", goal: paused, seqAtRequestStart: seqAtStart)
        XCTAssertEqual(applied, .applied(goalChanged: true, todosChanged: false))
        XCTAssertEqual(state.goal, paused)
        XCTAssertEqual(state.todos.count, 1)
    }

    func testActionResponseIgnoredWhenStreamFrameArrivedDuringAction() {
        var state = AIHubGoalProjectionState()
        _ = state.applyStreamFrame(projectionFrame(seq: 4, values: goalValues(goal: nestedGoal(revision: 4))), expectedSessionID: "s1")
        let seqAtStart = state.lastSeq
        _ = state.applyStreamFrame(projectionFrame(seq: 5, values: goalValues(goal: nestedGoal(revision: 5, objective: "SSE 最新"))), expectedSessionID: "s1")
        let staleResponse = AIHubGoalSummary(id: "g1", revision: 4, objective: "旧响应", phase: "paused", blockedMessage: nil)
        let applied = state.applyActionResponse(sessionID: "s1", goal: staleResponse, seqAtRequestStart: seqAtStart)
        XCTAssertEqual(applied, .ignored(.supersededByStream))
        XCTAssertEqual(state.goal?.revision, 5)
        XCTAssertEqual(state.goal?.objective, "SSE 最新")
    }

    func testActionResponseClearSetsNilAndInFlightTokenGuards() {
        var state = AIHubGoalProjectionState()
        _ = state.applyStreamFrame(projectionFrame(seq: 2, values: goalValues(goal: nestedGoal())), expectedSessionID: "s1")
        let token = state.beginAction()
        XCTAssertNotNil(token)
        XCTAssertNil(state.beginAction())
        XCTAssertTrue(state.isCurrentAction(token!))
        state.finishAction(token!)
        XCTAssertFalse(state.isCurrentAction(token!))
        XCTAssertNil(state.actionToken)

        let cleared = state.applyActionResponse(sessionID: "s1", goal: nil, seqAtRequestStart: 2)
        XCTAssertEqual(cleared, .applied(goalChanged: true, todosChanged: false))
        XCTAssertNil(state.goal)

        let token2 = state.beginAction()
        state.invalidateAction()
        XCTAssertFalse(state.isCurrentAction(token2!))
        let token3 = state.beginAction()
        XCTAssertNotNil(token3)
        state.reset()
        XCTAssertNil(state.actionToken)
        XCTAssertFalse(state.isCurrentAction(token3!))
    }

    // MARK: - 动作体与本地校验

    func testActionBodiesForPauseResumeClear() throws {
        let ref = AIHubGoalRef(id: "g1", revision: 3)
        for action in [AIHubGoalAction.pause, .resume, .clear] {
            let body = try AIHubGoalRules.actionBody(sessionId: " s1 ", action: action, ref: ref, objective: nil)
            XCTAssertEqual(body["sessionId"] as? String, "s1")
            XCTAssertEqual(body["action"] as? String, action.rawValue)
            let refBody = body["ref"] as? JSONObject
            XCTAssertEqual(refBody?["id"] as? String, "g1")
            XCTAssertEqual(refBody?["revision"] as? Int, 3)
            XCTAssertNil(body["objective"])
        }
    }

    func testEditActionBodyTrimsObjective() throws {
        let body = try AIHubGoalRules.actionBody(sessionId: "s1", action: .edit, ref: AIHubGoalRef(id: "g1", revision: 1), objective: "  新目标  \n")
        XCTAssertEqual(body["action"] as? String, "edit")
        XCTAssertEqual(body["objective"] as? String, "新目标")
        let refBody = body["ref"] as? JSONObject
        XCTAssertEqual(refBody?["revision"] as? Int, 1)
    }

    func testActionBodyValidationRejectsBadInput() {
        let ref = AIHubGoalRef(id: "g1", revision: 1)
        XCTAssertThrowsError(try AIHubGoalRules.actionBody(sessionId: "  ", action: .pause, ref: ref, objective: nil)) { error in
            XCTAssertEqual(error as? AIHubGoalValidationError, .emptySessionID)
        }
        XCTAssertThrowsError(try AIHubGoalRules.actionBody(sessionId: "s1", action: .pause, ref: AIHubGoalRef(id: "  ", revision: 1), objective: nil)) { error in
            XCTAssertEqual(error as? AIHubGoalValidationError, .emptyGoalID)
        }
        XCTAssertThrowsError(try AIHubGoalRules.actionBody(sessionId: "s1", action: .pause, ref: AIHubGoalRef(id: "g1", revision: 0), objective: nil)) { error in
            XCTAssertEqual(error as? AIHubGoalValidationError, .invalidRevision(0))
        }
        XCTAssertThrowsError(try AIHubGoalRules.actionBody(sessionId: "s1", action: .edit, ref: ref, objective: "   ")) { error in
            XCTAssertEqual(error as? AIHubGoalValidationError, .emptyObjective)
            XCTAssertEqual(error.localizedDescription, "目标内容不能为空。")
        }
        XCTAssertThrowsError(try AIHubGoalRules.actionBody(sessionId: "s1", action: .edit, ref: ref, objective: nil)) { error in
            XCTAssertEqual(error as? AIHubGoalValidationError, .emptyObjective)
        }
    }

    // MARK: - 错误码分类 / 文案 / 是否刷新

    func testFailureKindByErrorCode() {
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 400, code: "GOAL_STALE_REVISION"), .staleRevision)
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 400, code: "GOAL_NOT_FOUND"), .goalNotFound)
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 400, code: "GOAL_INVALID_TRANSITION"), .invalidTransition)
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 400, code: "GOAL_AGENT_NOT_LIVE"), .agentNotLive)
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 400, code: "GOAL_INVALID_OBJECTIVE"), .invalidObjective)
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 400, code: "GOAL_INVALID_EDIT"), .invalidObjective)
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 400, code: "GOAL_INVALID_MAX_ROUNDS"), .invalidObjective)
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 400, code: "GOAL_ALREADY_EXISTS"), .alreadyExists)
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 400, code: "GOAL_STATE_CORRUPT"), .stateCorrupt)
        // 小写/空白 code 归一化。
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 400, code: " goal_stale_revision "), .staleRevision)
    }

    func testFailureKindByStatusFallback() {
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 403, code: nil), .permissionDenied)
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 403, code: "forbidden"), .permissionDenied)
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 400, code: "permission-denied"), .permissionDenied)
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 404, code: nil), .sessionNotFound)
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 404, code: "session-not-found"), .sessionNotFound)
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 408, code: nil), .notConfirmed)
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 500, code: nil), .notConfirmed)
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 502, code: "bad-gateway"), .notConfirmed)
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 400, code: "bad-request"), .badRequest)
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 409, code: nil), .badRequest)
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: 429, code: nil), .other)
        XCTAssertEqual(AIHubGoalRules.failureKind(statusCode: nil, code: nil), .other)
    }

    func testFailureKindForErrorValues() {
        let stale = AIHubDirectError.http(statusCode: 400, code: "GOAL_STALE_REVISION", message: "stale", retryAfter: nil)
        XCTAssertEqual(AIHubGoalRules.failureKind(for: stale), .staleRevision)
        XCTAssertEqual(AIHubGoalRules.failureKind(for: AIHubDirectError.permissionDenied(required: "input", granted: ["view"], message: nil)), .permissionDenied)
        XCTAssertEqual(AIHubGoalRules.failureKind(for: AIHubDirectError.network("offline")), .notConfirmed)
        XCTAssertEqual(AIHubGoalRules.failureKind(for: AIHubDirectError.invalidResponse), .notConfirmed)
        XCTAssertEqual(AIHubGoalRules.failureKind(for: AIHubDirectError.invalidRequest("x")), .other)
        XCTAssertEqual(AIHubGoalRules.failureKind(for: AIHubGoalValidationError.emptyObjective), .invalidObjective)
        XCTAssertEqual(AIHubGoalRules.failureKind(for: AIHubGoalValidationError.emptySessionID), .badRequest)
        XCTAssertEqual(AIHubGoalRules.failureKind(for: AIHubGoalActionError(kind: .other, message: "x")), .other)
    }

    func testActionErrorMessageByKindAndRefreshPolicy() {
        XCTAssertTrue(AIHubGoalRules.shouldRefreshProjection(after: .staleRevision))
        XCTAssertTrue(AIHubGoalRules.shouldRefreshProjection(after: .goalNotFound))
        XCTAssertTrue(AIHubGoalRules.shouldRefreshProjection(after: .invalidTransition))
        XCTAssertFalse(AIHubGoalRules.shouldRefreshProjection(after: .agentNotLive))
        XCTAssertFalse(AIHubGoalRules.shouldRefreshProjection(after: .permissionDenied))
        XCTAssertFalse(AIHubGoalRules.shouldRefreshProjection(after: .notConfirmed))

        let stale = AIHubGoalRules.actionError(for: AIHubDirectError.http(statusCode: 400, code: "GOAL_STALE_REVISION", message: "stale", retryAfter: nil), action: .pause)
        XCTAssertEqual(stale.kind, .staleRevision)
        XCTAssertTrue(stale.message.contains("暂停目标失败"))
        XCTAssertTrue(stale.message.contains("版本已变化"))
        XCTAssertEqual(stale.errorDescription, stale.message)

        let notLive = AIHubGoalRules.actionError(for: AIHubDirectError.http(statusCode: 400, code: "GOAL_AGENT_NOT_LIVE", message: "not live", retryAfter: nil), action: .edit)
        XCTAssertEqual(notLive.kind, .agentNotLive)
        XCTAssertTrue(notLive.message.contains("编辑目标失败"))
        XCTAssertTrue(notLive.message.contains("没有活动 Agent"))

        let forbidden = AIHubGoalRules.actionError(for: AIHubDirectError.permissionDenied(required: "input", granted: [], message: "需要 input"), action: .clear)
        XCTAssertEqual(forbidden.kind, .permissionDenied)
        XCTAssertTrue(forbidden.message.contains("清除目标失败"))
        XCTAssertTrue(forbidden.message.contains("需要 input"))

        let notConfirmed = AIHubGoalRules.actionError(for: AIHubDirectError.network("offline"), action: .resume)
        XCTAssertEqual(notConfirmed.kind, .notConfirmed)
        XCTAssertTrue(notConfirmed.message.contains("恢复目标结果尚未确认"))

        // 400 业务码以外的服务端原文保留。
        let bad = AIHubGoalRules.actionError(for: AIHubDirectError.http(statusCode: 400, code: "bad-request", message: "edit 需要非空 objective", retryAfter: nil), action: .edit)
        XCTAssertEqual(bad.kind, .badRequest)
        XCTAssertTrue(bad.message.contains("edit 需要非空 objective"))
    }

    // MARK: - SSE 游标排除

    func testCursorAdvancingSeqExcludesSessionProjection() {
        XCTAssertNil(AIHubGoalRules.cursorAdvancingSeq(type: "session/projection", payloadSeq: 42))
        XCTAssertEqual(AIHubGoalRules.cursorAdvancingSeq(type: "session/event", payloadSeq: 42), 42)
        XCTAssertEqual(AIHubGoalRules.cursorAdvancingSeq(type: "turn/end", payloadSeq: 7), 7)
        XCTAssertNil(AIHubGoalRules.cursorAdvancingSeq(type: "session/queue", payloadSeq: nil))
        XCTAssertNil(AIHubGoalRules.cursorAdvancingSeq(type: "session/heartbeat", payloadSeq: 0))
        XCTAssertNil(AIHubGoalRules.cursorAdvancingSeq(type: nil, payloadSeq: 5))
        XCTAssertNil(AIHubGoalRules.cursorAdvancingSeq(type: "", payloadSeq: 5))
        XCTAssertNil(AIHubGoalRules.cursorAdvancingSeq(type: "assistant/chunk", payloadSeq: -1))
    }
}
