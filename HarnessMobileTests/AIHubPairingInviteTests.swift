import Foundation
// XCTest 不在 check.py import 白名单内；@preconcurrency import 为合法 Swift 写法，
// 在 Swift 5 模式下无实际语义影响。详见 docs/xctest-plan.md。
@preconcurrency import XCTest

/// AIHubDirectAddress 基址规范化 + AIHubPairingInvite 配对邀请解析：
/// dshpair://v1 链接 / 原始 JSON、票据校验、候选线路优先级与去重、错误分类。
final class AIHubPairingInviteTests: XCTestCase {
    /// base64url(0xAB * 32) 的固定向量（本地用 Python base64 复核过，43 字符）。
    private static let ticket = "q6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6s"

    private func jsonString(_ payload: JSONObject) -> String {
        let data = try! JSONSerialization.data(withJSONObject: payload)
        return String(data: data, encoding: .utf8)!
    }

    private func validPayload() -> JSONObject {
        [
            "type": "dsh-pair",
            "version": 1,
            "proto": 2,
            "instanceId": "inst-123456",
            "ticket": Self.ticket,
            "name": "  My PC  ",
            "lanUrls": ["http://192.168.1.5:8080", "http://192.168.1.5:8080/", "http://mac.local:8080"],
            "directUrl": "https://direct.example.com",
            "ipv6Candidates": ["http://[fe80::1]:8080"],
            "relayUrls": ["https://relay.example.com"],
            "routes": [
                ["url": "https://cf.trycloudflare.com", "transport": "http", "name": "Cloudflare Tunnel"],
                ["url": "https://other.example.com", "transport": "http", "name": "ZeroNews"],
                ["url": "tcp://host:1", "transport": "tcp", "name": "tcp line"],
            ],
        ]
    }

    private func assertParseError(_ raw: String,
                                  _ expected: AIHubPairingInviteError,
                                  file: StaticString = #filePath,
                                  line: UInt = #line) {
        XCTAssertThrowsError(try AIHubPairingInvite.parse(raw), file: file, line: line) { error in
            XCTAssertEqual(error as? AIHubPairingInviteError, expected, file: file, line: line)
        }
    }

    // MARK: - AIHubDirectAddress.normalizedBaseURL

    func testNormalizedBaseURLTrimsAndStripsTrailingSlashes() {
        let url = AIHubDirectAddress.normalizedBaseURL(from: "  http://192.168.1.5:8080/  ")
        XCTAssertEqual(url?.absoluteString, "http://192.168.1.5:8080")
    }

    func testNormalizedBaseURLKeepsDeploymentPrefix() {
        let url = AIHubDirectAddress.normalizedBaseURL(from: "https://example.com/prefix///")
        XCTAssertEqual(url?.absoluteString, "https://example.com/prefix")
    }

    func testNormalizedBaseURLLowercasesScheme() {
        let url = AIHubDirectAddress.normalizedBaseURL(from: "HTTP://Example.com")
        XCTAssertEqual(url?.scheme, "http")
        XCTAssertEqual(url?.absoluteString, "http://Example.com")
    }

    func testNormalizedBaseURLRejectsInvalidInput() {
        XCTAssertNil(AIHubDirectAddress.normalizedBaseURL(from: ""))
        XCTAssertNil(AIHubDirectAddress.normalizedBaseURL(from: "   "))
        XCTAssertNil(AIHubDirectAddress.normalizedBaseURL(from: "ftp://host"))
        XCTAssertNil(AIHubDirectAddress.normalizedBaseURL(from: "http://"))
        XCTAssertNil(AIHubDirectAddress.normalizedBaseURL(from: "http://user:pass@host"))
        XCTAssertNil(AIHubDirectAddress.normalizedBaseURL(from: "http://host/path?q=1"))
        XCTAssertNil(AIHubDirectAddress.normalizedBaseURL(from: "http://host#frag"))
    }

    func testHostPortDisplay() {
        XCTAssertEqual(AIHubDirectAddress.hostPortDisplay(for: URL(string: "http://192.168.1.5:8080")!),
                       "192.168.1.5:8080")
        XCTAssertEqual(AIHubDirectAddress.hostPortDisplay(for: URL(string: "https://example.com")!),
                       "example.com")
        // URL.host 去掉 IPv6 方括号，展示时补回。
        XCTAssertEqual(AIHubDirectAddress.hostPortDisplay(for: URL(string: "http://[fe80::1]:8080")!),
                       "[fe80::1]:8080")
    }

    // MARK: - AIHubPairingInvite.parse 成功路径

    func testParseValidInviteCandidateOrderAndDedup() throws {
        let invite = try AIHubPairingInvite.parse(jsonString(validPayload()))
        XCTAssertEqual(invite.name, "My PC")
        XCTAssertEqual(invite.instanceId, "inst-123456")
        XCTAssertEqual(invite.maskedInstanceId, "inst…56")
        XCTAssertEqual(invite.proto, 2)
        XCTAssertEqual(invite.ticket, Self.ticket)
        XCTAssertEqual(invite.candidates.map(\.kind),
                       [.lan, .lan, .direct, .ipv6, .relay, .cloudflare])
        XCTAssertEqual(invite.candidates.map(\.urlString),
                       ["http://192.168.1.5:8080",
                        "http://mac.local:8080",
                        "https://direct.example.com",
                        "http://[fe80::1]:8080",
                        "https://relay.example.com",
                        "https://cf.trycloudflare.com"])
        XCTAssertEqual(invite.candidates[0].label, "局域网直连")
        XCTAssertEqual(invite.candidates[1].label, "局域网直连（mDNS）")
        XCTAssertEqual(invite.candidates[5].label, "Cloudflare 兜底隧道")
    }

    func testParseDshpairURLMatchesRawJSON() throws {
        var components = URLComponents()
        components.scheme = "dshpair"
        components.host = "v1"
        components.queryItems = [URLQueryItem(name: "data", value: jsonString(validPayload()))]
        let fromURL = try AIHubPairingInvite.parse(components.url!.absoluteString)
        let fromRaw = try AIHubPairingInvite.parse(jsonString(validPayload()))
        XCTAssertEqual(fromURL, fromRaw)
    }

    func testParseDefaults() throws {
        var payload = validPayload()
        payload.removeValue(forKey: "name")
        payload.removeValue(forKey: "version")
        payload["directUrl"] = "   "
        let invite = try AIHubPairingInvite.parse(jsonString(payload))
        XCTAssertEqual(invite.name, "远程电脑")
        XCTAssertNil(invite.directUrl)
    }

    func testParseRelayURLSingularTakesPriority() throws {
        var payload = validPayload()
        payload["relayUrl"] = "https://relay0.example.com"
        let invite = try AIHubPairingInvite.parse(jsonString(payload))
        let relayURLs = invite.candidates.filter { $0.kind == .relay }.map(\.urlString)
        XCTAssertEqual(relayURLs, ["https://relay0.example.com", "https://relay.example.com"])
    }

    func testDescriptionMasksTicketAndInstanceId() throws {
        let invite = try AIHubPairingInvite.parse(jsonString(validPayload()))
        XCTAssertFalse(invite.description.contains(invite.ticket))
        XCTAssertFalse(invite.description.contains(invite.instanceId))
        XCTAssertTrue(invite.description.contains(invite.maskedInstanceId))
        XCTAssertEqual(invite.debugDescription, invite.description)
    }

    // MARK: - AIHubPairingInvite.parse 错误分类

    func testParseEmptyInput() {
        assertParseError("", .emptyInput)
        assertParseError("   \n ", .emptyInput)
    }

    func testParseInvalidFormat() {
        assertParseError("garbage", .invalidFormat)
        assertParseError("dshpair://v2?data=x", .invalidFormat)
        assertParseError("dshpair://v1", .invalidFormat)
        assertParseError("dshpair://v1?data=", .invalidFormat)
    }

    func testParseInvalidJSON() {
        assertParseError("{not json", .invalidJSON)
    }

    func testParseUnsupportedTypeAndProtocol() {
        var payload = validPayload()
        payload["type"] = "other"
        assertParseError(jsonString(payload), .unsupportedType)

        payload = validPayload()
        payload["version"] = 2
        assertParseError(jsonString(payload), .unsupportedProtocol)

        payload = validPayload()
        payload["proto"] = 1
        assertParseError(jsonString(payload), .unsupportedProtocol)
    }

    func testParseMissingInstanceId() {
        var payload = validPayload()
        payload.removeValue(forKey: "instanceId")
        assertParseError(jsonString(payload), .missingInstanceId)

        payload = validPayload()
        payload["instanceId"] = "   "
        assertParseError(jsonString(payload), .missingInstanceId)
    }

    func testParseInvalidTicket() {
        var payload = validPayload()
        payload["ticket"] = "short"
        assertParseError(jsonString(payload), .invalidTicket)

        payload = validPayload()
        payload["ticket"] = String(repeating: "A", count: 44)
        assertParseError(jsonString(payload), .invalidTicket)

        payload = validPayload()
        payload["ticket"] = String(repeating: "A", count: 42) + "+"
        assertParseError(jsonString(payload), .invalidTicket)
    }

    func testParseNoDirectCandidates() {
        var payload = validPayload()
        payload["lanUrls"] = []
        payload["ipv6Candidates"] = []
        payload["relayUrls"] = []
        payload["routes"] = []
        payload.removeValue(forKey: "directUrl")
        assertParseError(jsonString(payload), .noDirectCandidates)
    }
}