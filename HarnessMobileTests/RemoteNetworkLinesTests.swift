import Foundation
// XCTest 不在 check.py import 白名单内；@preconcurrency import 为合法 Swift 写法，
// 在 Swift 5 模式下无实际语义影响。详见 docs/xctest-plan.md。
@preconcurrency import XCTest

/// RemoteNetworkLineKind / RemoteNetworkLine / RemoteConnectionInfo：
/// 线路类型语义、档案解码兼容、connection-info 快照解析与候选线路构造（relay 优先级）。
final class RemoteNetworkLinesTests: XCTestCase {
    private func infoReply(overrides: JSONObject = [:]) -> JSONObject {
        var base: JSONObject = [
            "instanceId": " i ",
            "name": "",
            "lanUrls": ["http://a", "   "],
            "lanCandidates": ["http://b"],
            "directUrl": "http://d",
            "ipv6Candidates": [],
            "cloudflareUrl": "http://cf",
            "relayUrl": "http://r",
            "relayUrls": ["http://r2"],
            "relayConfigUrls": ["http://cfg"],
            "remoteEnabled": true,
            "updatedAt": 123.5,
        ]
        for (key, value) in overrides { base[key] = value }
        return base
    }

    // MARK: - 类型语义

    func testLineKindIsDirectish() {
        XCTAssertTrue(RemoteNetworkLineKind.lan.isDirectish)
        XCTAssertTrue(RemoteNetworkLineKind.direct.isDirectish)
        XCTAssertTrue(RemoteNetworkLineKind.ipv6.isDirectish)
        XCTAssertFalse(RemoteNetworkLineKind.cloudflare.isDirectish)
        XCTAssertFalse(RemoteNetworkLineKind.relay.isDirectish)
        XCTAssertFalse(RemoteNetworkLineKind.provider.isDirectish)
        XCTAssertFalse(RemoteNetworkLineKind.unknown.isDirectish)
        XCTAssertNil(RemoteNetworkLineKind.unknown.helperText)
        XCTAssertEqual(RemoteNetworkLineKind.lan.helperText, "局域网直连")
    }

    func testSelectionModeTitles() {
        XCTAssertEqual(RemoteNetworkSelectionMode.automatic.title, "自动")
        XCTAssertEqual(RemoteNetworkSelectionMode.manual.title, "手动")
    }

    func testProbeStateDisplayAndReachability() {
        XCTAssertEqual(RemoteLineProbeState.idle.displayText, "未测速")
        XCTAssertEqual(RemoteLineProbeState.measuring.displayText, "测速中…")
        XCTAssertEqual(RemoteLineProbeState.ok(42).displayText, "42 ms")
        XCTAssertEqual(RemoteLineProbeState.failed("超时").displayText, "超时")
        XCTAssertTrue(RemoteLineProbeState.ok(1).isReachable)
        XCTAssertFalse(RemoteLineProbeState.idle.isReachable)
        XCTAssertFalse(RemoteLineProbeState.measuring.isReachable)
        XCTAssertFalse(RemoteLineProbeState.failed("x").isReachable)
    }

    // MARK: - RemoteNetworkLine

    func testLineNormalizesURLAndDisplayAddress() {
        let line = RemoteNetworkLine(urlString: "http://h:8080/", label: "L", kind: .lan)
        XCTAssertEqual(line.url?.absoluteString, "http://h:8080")
        XCTAssertEqual(line.displayAddress, "h:8080")
        XCTAssertEqual(line.id, "http://h:8080/")
    }

    func testLineInvalidURLDegradesGracefully() {
        let line = RemoteNetworkLine(urlString: "ftp://x", label: "L")
        XCTAssertNil(line.url)
        XCTAssertEqual(line.displayAddress, "地址无效")
        XCTAssertNil(line.kind)
    }

    func testLinesFromCandidatesDeduplicatesNormalizedURLs() {
        let candidates = [
            AIHubPairingCandidate(url: URL(string: "http://h:8080")!,
                                  urlString: "http://h:8080/",
                                  label: "L",
                                  kind: .lan),
            AIHubPairingCandidate(url: URL(string: "http://h:8080")!,
                                  urlString: "http://h:8080",
                                  label: "L2",
                                  kind: .direct),
        ]
        let lines = RemoteNetworkLine.lines(from: candidates)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].urlString, "http://h:8080")
        XCTAssertEqual(lines[0].label, "L")
        XCTAssertEqual(lines[0].kind, .lan)
    }

    // MARK: - RemoteConnectionInfo.parse

    func testParseTrimsAndFiltersBlankStrings() {
        let info = RemoteConnectionInfo.parse(infoReply())
        XCTAssertEqual(info.instanceId, "i")
        XCTAssertNil(info.name)
        XCTAssertEqual(info.lanUrls, ["http://a"])
        XCTAssertEqual(info.directUrl, "http://d")
        XCTAssertTrue(info.remoteEnabled)
        XCTAssertEqual(info.updatedAt, 123.5)
    }

    func testParseFallsBackToLanCandidates() {
        let info = RemoteConnectionInfo.parse(infoReply(overrides: ["lanUrls": []]))
        XCTAssertEqual(info.lanUrls, ["http://b"])
    }

    func testParseDefaults() {
        let info = RemoteConnectionInfo.parse([:])
        XCTAssertNil(info.instanceId)
        XCTAssertTrue(info.lanUrls.isEmpty)
        XCTAssertFalse(info.remoteEnabled)
        XCTAssertNil(info.updatedAt)
    }

    // MARK: - candidateLines

    func testCandidateLinesActiveRelayPriority() {
        let info = RemoteConnectionInfo.parse(infoReply())
        let lines = info.candidateLines()
        XCTAssertEqual(lines.map(\.urlString),
                       ["http://a", "http://d", "http://r", "http://r2", "http://cf"])
        XCTAssertEqual(lines.map(\.kind), [.lan, .direct, .relay, .relay, .cloudflare])
    }

    func testCandidateLinesConfigRelayOnlyWhenEnabledAndNoActiveRelay() {
        let overrides: JSONObject = ["relayUrl": NSNull(), "relayUrls": []]
        let enabled = RemoteConnectionInfo.parse(infoReply(overrides: overrides))
        XCTAssertEqual(enabled.candidateLines().map(\.urlString),
                       ["http://a", "http://d", "http://cfg", "http://cf"])

        var disabledOverrides = overrides
        disabledOverrides["remoteEnabled"] = false
        let disabled = RemoteConnectionInfo.parse(infoReply(overrides: disabledOverrides))
        XCTAssertEqual(disabled.candidateLines().map(\.urlString),
                       ["http://a", "http://d", "http://cf"])
    }

    func testCandidateLinesDeduplicatesAcrossSources() {
        let info = RemoteConnectionInfo.parse(infoReply(overrides: ["directUrl": "http://a"]))
        let lines = info.candidateLines()
        XCTAssertEqual(lines.filter { $0.urlString == "http://a" }.count, 1)
    }
}