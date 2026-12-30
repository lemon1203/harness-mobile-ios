import Foundation
// XCTest 不在 check.py import 白名单内；@preconcurrency import 为合法 Swift 写法，
// 在 Swift 5 模式下无实际语义影响。详见 docs/xctest-plan.md。
@preconcurrency import XCTest

/// SessionLocalScope / SessionTagRules / SessionSearchQuery：
/// 作用域命名、标签解析去重、根列表搜索（#标签 AND + 自由词 AND）。
final class SessionSearchRulesTests: XCTestCase {
    // MARK: - SessionLocalScope

    func testRemoteScopeFormat() {
        let profileID = UUID(uuidString: "12345678-1234-1234-1234-123456789ABC")!
        XCTAssertEqual(SessionLocalScope.remote(profileID: profileID),
                       "remote:12345678-1234-1234-1234-123456789ABC")
        XCTAssertEqual(SessionLocalScope.local, "local")
    }

    func testIsPinnableWorkspaceID() {
        XCTAssertFalse(SessionLocalScope.isPinnableWorkspaceID(""))
        XCTAssertFalse(SessionLocalScope.isPinnableWorkspaceID(SessionLocalScope.ungroupedWorkspaceID))
        XCTAssertFalse(SessionLocalScope.isPinnableWorkspaceID(SessionLocalScope.orphanGroupID))
        XCTAssertTrue(SessionLocalScope.isPinnableWorkspaceID("ws-1"))
    }

    // MARK: - SessionTagRules

    func testParseMixedSeparators() {
        XCTAssertEqual(SessionTagRules.parse("a, b，c\n#d\te"), ["a", "b", "c", "d", "e"])
    }

    func testParseStripsLeadingHashesAndTrims() {
        XCTAssertEqual(SessionTagRules.parse("##bug,  #ui "), ["bug", "ui"])
        XCTAssertEqual(SessionTagRules.parse("#"), [])
    }

    func testParseDeduplicatesCaseInsensitivelyKeepingFirstSpelling() {
        XCTAssertEqual(SessionTagRules.parse("Foo,foo,FOO,#foo"), ["Foo"])
    }

    func testParseEmptyAndBlankInput() {
        XCTAssertEqual(SessionTagRules.parse(""), [])
        XCTAssertEqual(SessionTagRules.parse("  , ， \n "), [])
    }

    func testNormalize() {
        XCTAssertEqual(SessionTagRules.normalize(["#a", "a", " b ", "", "  "]), ["a", "b"])
        XCTAssertEqual(SessionTagRules.normalize([]), [])
    }

    func testNormalizeIsIdempotent() {
        let once = SessionTagRules.parse("#Bug, bug，UI")
        XCTAssertEqual(SessionTagRules.normalize(once), once)
    }

    // MARK: - SessionSearchQuery 解析

    func testEmptyQuery() {
        let query = SessionSearchQuery(rawQuery: "   ")
        XCTAssertTrue(query.isEmpty)
        XCTAssertFalse(query.hasTagFilter)
        XCTAssertTrue(query.matches(title: "anything", tags: []))
    }

    func testTagTokensDeduplicateCaseInsensitively() {
        let query = SessionSearchQuery(rawQuery: "#Bug #bug #UI")
        XCTAssertEqual(query.requiredTags, ["Bug", "UI"])
        XCTAssertTrue(query.freeTerms.isEmpty)
        XCTAssertTrue(query.hasTagFilter)
    }

    func testBareHashIgnoredAndFreeTermsDeduplicated() {
        let query = SessionSearchQuery(rawQuery: "# hello Hello world")
        XCTAssertTrue(query.requiredTags.isEmpty)
        XCTAssertEqual(query.freeTerms, ["hello", "world"])
    }

    // MARK: - SessionSearchQuery 匹配

    func testTagFilterIsCaseInsensitiveAndRequired() {
        let query = SessionSearchQuery(rawQuery: "#bug")
        XCTAssertTrue(query.matches(title: "T", tags: ["BUG"]))
        XCTAssertFalse(query.matches(title: "T", tags: ["ui"]))
        XCTAssertFalse(query.matches(title: "T", tags: []))
    }

    func testMultipleTagsAreAnd() {
        let query = SessionSearchQuery(rawQuery: "#bug #ui")
        XCTAssertTrue(query.matches(title: "T", tags: ["bug", "ui"]))
        XCTAssertFalse(query.matches(title: "T", tags: ["bug"]))
    }

    func testFreeTermsSearchAllFieldsCaseInsensitively() {
        let query = SessionSearchQuery(rawQuery: "hello")
        XCTAssertTrue(query.matches(title: "Hello World", tags: []))
        XCTAssertTrue(query.matches(title: "T", preview: "say HELLO", tags: []))
        XCTAssertTrue(query.matches(title: "T", workspaceTitle: "hello-ws", tags: []))
        XCTAssertTrue(query.matches(title: "T", tags: ["Hello"]))
        XCTAssertFalse(query.matches(title: "T", preview: "bye", tags: []))
    }

    func testFreeTermsAreAnd() {
        let query = SessionSearchQuery(rawQuery: "hello world")
        XCTAssertTrue(query.matches(title: "Hello World", tags: []))
        XCTAssertFalse(query.matches(title: "Hello", tags: []))
    }

    func testTagAndFreeTermCombine() {
        let query = SessionSearchQuery(rawQuery: "#bug crash")
        XCTAssertTrue(query.matches(title: "Crash report", tags: ["bug"]))
        XCTAssertFalse(query.matches(title: "Crash report", tags: ["ui"]))
        XCTAssertFalse(query.matches(title: "Normal", tags: ["bug"]))
    }
}