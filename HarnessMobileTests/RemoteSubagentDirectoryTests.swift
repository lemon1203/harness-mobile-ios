import Foundation
// XCTest 不在 check.py import 白名单内；@preconcurrency import 为合法 Swift 写法。
@preconcurrency import XCTest

/// build 150：`GET /subagents` 只读目录的容错解析、文案映射与「空/失败/非远程不渲染」纯规则。
/// 被测代码位于已在 unhosted 闭包内的 `AIHubDirectModels.swift`，纯 Foundation，不依赖 UI/网络。
final class RemoteSubagentDirectoryTests: XCTestCase {

    private func childEntry(id: String,
                            mode: Any? = "continuable",
                            activity: Any? = "running",
                            label: Any? = nil,
                            name: Any? = nil,
                            extra: [String: Any] = [:]) -> JSONObject {
        var obj: JSONObject = ["kind": "child", "id": id]
        if let mode { obj["mode"] = mode }
        if let activity { obj["activity"] = activity }
        if let label { obj["label"] = label }
        if let name { obj["name"] = name }
        for (key, value) in extra { obj[key] = value }
        return obj
    }

    // MARK: - 完整与可选字段解析

    func testParseFullEntriesAndTopLevelMetadata() throws {
        let reply: JSONObject = [
            "ok": true,
            "entries": [
                childEntry(id: "c1", mode: "one-shot", activity: "inactive",
                           label: "审查登录模块", name: "reviewer",
                           extra: ["hasChildren": false, "parentSessionId": "p1", "depth": 1, "targetAvailable": false]),
                childEntry(id: "c2", mode: "external", activity: "running",
                           name: "external-task", extra: ["hasChildren": true, "parentId": "p0", "depth": 2])
            ],
            "parentAvailable": true,
            "rootSessionId": "root-1",
            "capabilities": ["images": true, "delivery": false, "queue": true, "steer": NSNull()]
        ]
        let dir = try XCTUnwrap(AIHubSubagentDirectory.parse(reply))
        XCTAssertEqual(dir.entries.count, 2)
        let first = dir.entries[0]
        XCTAssertEqual(first.id, "c1")
        XCTAssertEqual(first.mode, .oneShot)
        XCTAssertEqual(first.activity, "inactive")
        XCTAssertEqual(first.title, "审查登录模块")
        XCTAssertEqual(first.name, "reviewer")
        XCTAssertEqual(first.hasChildren, false)
        XCTAssertEqual(first.parentSessionId, "p1")
        XCTAssertEqual(first.depth, 1)
        XCTAssertEqual(first.targetAvailable, false)
        let second = dir.entries[1]
        XCTAssertEqual(second.title, "external-task")
        XCTAssertEqual(second.parentSessionId, "p0")
        XCTAssertEqual(second.hasChildren, true)
        XCTAssertEqual(dir.parentAvailable, true)
        XCTAssertEqual(dir.rootSessionId, "root-1")
        XCTAssertEqual(dir.capabilities?.images, true)
        XCTAssertEqual(dir.capabilities?.delivery, false)
        XCTAssertEqual(dir.capabilities?.queue, true)
        XCTAssertNil(dir.capabilities?.steer)
    }

    func testParseMissingOptionalFieldsAndPartialCapabilities() throws {
        let reply: JSONObject = [
            "entries": [["kind": "child", "id": " bare-id "]],
            "capabilities": ["images": false]
        ]
        let dir = try XCTUnwrap(AIHubSubagentDirectory.parse(reply))
        let entry = try XCTUnwrap(dir.entries.first)
        XCTAssertEqual(entry.id, "bare-id")
        XCTAssertEqual(entry.mode, .unknown)
        XCTAssertNil(entry.activity)
        XCTAssertNil(entry.label)
        XCTAssertNil(entry.name)
        XCTAssertEqual(entry.title, "bare-id")
        XCTAssertNil(entry.hasChildren)
        XCTAssertNil(entry.parentSessionId)
        XCTAssertNil(entry.depth)
        XCTAssertNil(entry.targetAvailable)
        XCTAssertEqual(entry.subtitle, "未知")
        XCTAssertNil(dir.parentAvailable)
        XCTAssertNil(dir.rootSessionId)
        XCTAssertEqual(dir.capabilities?.images, false)
        XCTAssertNil(dir.capabilities?.delivery)
        XCTAssertNil(dir.capabilities?.queue)
        XCTAssertNil(dir.capabilities?.steer)
    }

    // MARK: - label / name 回退与文案映射

    func testTitleFallbackLabelThenNameThenID() throws {
        let reply: JSONObject = [
            "entries": [
                childEntry(id: "a", label: "  任务说明  ", name: "短名"),
                childEntry(id: "b", label: "   ", name: " 短名B "),
                childEntry(id: "c", label: NSNull(), name: 123),
                childEntry(id: "d", label: "", name: "")
            ]
        ]
        let dir = try XCTUnwrap(AIHubSubagentDirectory.parse(reply))
        XCTAssertEqual(dir.entries.map(\.title), ["任务说明", "短名B", "c", "d"])
    }

    func testModeAndActivityTextMappings() {
        XCTAssertEqual(AIHubSubagentMode.oneShot.displayName, "一次性")
        XCTAssertEqual(AIHubSubagentMode.continuable.displayName, "可继续")
        XCTAssertEqual(AIHubSubagentMode.external.displayName, "外部任务")
        XCTAssertEqual(AIHubSubagentMode.unknown.displayName, "未知")

        let running = AIHubSubagentEntry.parse(childEntry(id: "1", mode: "continuable", activity: "running"))
        XCTAssertEqual(running?.activityText, "运行中")
        XCTAssertEqual(running?.subtitle, "可继续 · 运行中")

        let idle = AIHubSubagentEntry.parse(childEntry(id: "2", mode: "one-shot", activity: "inactive"))
        XCTAssertEqual(idle?.activityText, "空闲")
        XCTAssertEqual(idle?.subtitle, "一次性 · 空闲")

        let externalMissingActivity = AIHubSubagentEntry.parse(childEntry(id: "3", mode: "external", activity: nil))
        XCTAssertEqual(externalMissingActivity?.subtitle, "外部任务")
    }

    func testUnknownModeAndUnknownOrBadActivityAreNotFabricated() throws {
        let reply: JSONObject = [
            "entries": [
                childEntry(id: "u1", mode: "future-mode", activity: "paused"),
                childEntry(id: "u2", mode: "unknown", activity: NSNull()),
                childEntry(id: "u3", mode: 42, activity: 99)
            ]
        ]
        let dir = try XCTUnwrap(AIHubSubagentDirectory.parse(reply))
        XCTAssertEqual(dir.entries.map(\.mode), [.unknown, .unknown, .unknown])
        for entry in dir.entries {
            XCTAssertNil(entry.activity)
            XCTAssertNil(entry.activityText)
            XCTAssertEqual(entry.subtitle, "未知")
            XCTAssertFalse(entry.subtitle.contains("paused"))
        }
    }

    func testInvalidOptionalFieldTypesDoNotCrashOrLeak() throws {
        let reply: JSONObject = [
            "entries": [
                childEntry(id: "bad-opt", extra: [
                    "hasChildren": "yes", "depth": true, "targetAvailable": "false",
                    "parentSessionId": 123, "parentId": NSNull()
                ]),
                childEntry(id: "zero-depth", extra: ["depth": 0])
            ],
            "parentAvailable": "true",
            "rootSessionId": "   ",
            "capabilities": "not-a-dict"
        ]
        let dir = try XCTUnwrap(AIHubSubagentDirectory.parse(reply))
        XCTAssertEqual(dir.entries.count, 2)
        XCTAssertNil(dir.entries[0].hasChildren)
        XCTAssertNil(dir.entries[0].depth)
        XCTAssertNil(dir.entries[0].targetAvailable)
        XCTAssertNil(dir.entries[0].parentSessionId)
        XCTAssertNil(dir.entries[1].depth)
        XCTAssertNil(dir.parentAvailable)
        XCTAssertNil(dir.rootSessionId)
        XCTAssertNil(dir.capabilities)
    }

    // MARK: - 坏条目 / 去重 / 旧宿主 / 空目录

    func testBadEntriesSkippedAndDuplicateIDsKeepFirst() throws {
        let valid = childEntry(id: "keep", label: "首个")
        let duplicate = childEntry(id: "keep", label: "重复")
        let rawList: [Any] = [
            "oops", 7, NSNull(), [],
            ["kind": "diagnostic", "id": "diag", "reason": "unsupported"],
            ["kind": "other", "id": "other"],
            ["id": "no-kind"],
            ["kind": "child", "id": "   "],
            ["kind": "child", "id": 99],
            valid, duplicate
        ]
        let reply: JSONObject = ["entries": rawList]
        let dir = try XCTUnwrap(AIHubSubagentDirectory.parse(reply))
        XCTAssertEqual(dir.entries.count, 1)
        XCTAssertEqual(dir.entries[0].id, "keep")
        XCTAssertEqual(dir.entries[0].title, "首个")
    }

    func testLegacyMissingOrBadEntriesReturnsNil() {
        XCTAssertNil(AIHubSubagentDirectory.parse([:]))
        XCTAssertNil(AIHubSubagentDirectory.parse(["ok": true]))
        XCTAssertNil(AIHubSubagentDirectory.parse(["entries": NSNull()]))
        XCTAssertNil(AIHubSubagentDirectory.parse(["entries": "bad"]))
        XCTAssertNil(AIHubSubagentDirectory.parse(["entries": [:]]))
        XCTAssertNil(AIHubSubagentDirectory.parse(["ok": false, "entries": []]))
    }

    func testEmptyEntriesProducesNoDisplayRowsOrSection() throws {
        let dir = try XCTUnwrap(AIHubSubagentDirectory.parse(["entries": []]))
        XCTAssertTrue(dir.entries.isEmpty)
        XCTAssertTrue(AIHubSubagentDirectory.displayEntries(from: dir).isEmpty)
        XCTAssertFalse(AIHubSubagentDirectory.shouldRenderSection(isRemoteSession: true,
                                                                 entries: dir.entries))
    }

    func testOnlyDiagnosticEntriesYieldsEmptyDirectoryAndHiddenSection() throws {
        let reply: JSONObject = [
            "entries": [
                ["kind": "diagnostic", "id": "d1", "reason": "corrupt"],
                ["kind": "diagnostic", "id": "d2", "reason": "unavailable"]
            ]
        ]
        let dir = try XCTUnwrap(AIHubSubagentDirectory.parse(reply))
        XCTAssertTrue(dir.entries.isEmpty)
        XCTAssertFalse(AIHubSubagentDirectory.shouldRenderSection(isRemoteSession: true,
                                                                 entries: AIHubSubagentDirectory.displayEntries(from: dir)))
    }

    // MARK: - 「不渲染」与父会话身份门控

    func testFailureNilAndParentIsSubagentDoNotRenderSection() {
        let validEntry = AIHubSubagentEntry.parse(childEntry(id: "v1"))
        let validDir = AIHubSubagentDirectory(entries: [validEntry].compactMap { $0 })

        XCTAssertTrue(AIHubSubagentDirectory.displayEntries(from: nil).isEmpty)
        XCTAssertTrue(AIHubSubagentDirectory.displayEntries(from: validDir, parentIsSubagent: true).isEmpty)

        let rows = AIHubSubagentDirectory.displayEntries(from: validDir)
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(AIHubSubagentDirectory.shouldRenderSection(isRemoteSession: true, entries: rows))
        XCTAssertFalse(AIHubSubagentDirectory.shouldRenderSection(isRemoteSession: false, entries: rows))
        XCTAssertFalse(AIHubSubagentDirectory.shouldRenderSection(isRemoteSession: true,
                                                                 parentIsSubagent: true,
                                                                 entries: rows))
        XCTAssertFalse(AIHubSubagentDirectory.shouldRenderSection(isRemoteSession: true, entries: []))
    }

    func testDirectoryModelIsEquatableForSwiftUIChangeDetection() throws {
        let entryA = try XCTUnwrap(AIHubSubagentEntry.parse(childEntry(id: "x")))
        let entryB = try XCTUnwrap(AIHubSubagentEntry.parse(childEntry(id: "x")))
        let a = AIHubSubagentDirectory(entries: [entryA],
                                       parentAvailable: true, rootSessionId: "r",
                                       capabilities: AIHubSubagentCapabilities(queue: true))
        let b = AIHubSubagentDirectory(entries: [entryB],
                                       parentAvailable: true, rootSessionId: "r",
                                       capabilities: AIHubSubagentCapabilities(queue: true))
        XCTAssertEqual(a, b)
    }
}
