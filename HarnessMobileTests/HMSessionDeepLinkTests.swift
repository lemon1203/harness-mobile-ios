import Foundation
// XCTest 不在 check.py import 白名单内；@preconcurrency import 为合法 Swift 写法。
@preconcurrency import XCTest

/// build 134 App 深链 `HMSessionDeepLink`：`harnessmobile://session?id=<sessionID>` 的解析/构造（Bark 通知点击直达会话）。
/// 纯 Foundation；覆盖合法 / percent-encoded / 空 id / 缺 id / 其它 scheme / 其它 host / 子路径 / 大小写 / makeURL roundtrip。
final class HMSessionDeepLinkTests: XCTestCase {

    // MARK: - helpers

    /// 构造 URL 并解析；URL 本身无法构造时按 nil 处理（正例期望非 nil 仍会失败，负例期望 nil）。
    private func parse(_ raw: String) -> String? {
        guard let url = URL(string: raw) else { return nil }
        return HMSessionDeepLink.sessionID(from: url)
    }

    // MARK: - 合法链接

    func testParsesPlainSessionID() {
        XCTAssertEqual(parse("harnessmobile://session?id=abc-123"), "abc-123")
    }

    func testParsesUUIDLikeSessionID() {
        let id = "3F2504E0-4F89-11D3-9A0C-0305E82C3301"
        XCTAssertEqual(parse("harnessmobile://session?id=\(id)"), id)
    }

    func testParsesPercentEncodedQueryValue() {
        XCTAssertEqual(parse("harnessmobile://session?id=abc%2D123"), "abc-123")
        XCTAssertEqual(parse("harnessmobile://session?id=a%2Bb"), "a+b")
        XCTAssertEqual(parse("harnessmobile://session?id=a%26b%3Dc"), "a&b=c")
        XCTAssertEqual(parse("harnessmobile://session?id=a%2Fb"), "a/b")
    }

    func testParsesUTF8PercentEncodedSessionID() {
        XCTAssertEqual(parse("harnessmobile://session?id=%E4%BC%9A%E8%AF%9D-1"), "会话-1")
    }

    func testTrimsSurroundingWhitespace() {
        XCTAssertEqual(parse("harnessmobile://session?id=%20abc%20"), "abc")
        XCTAssertEqual(parse("harnessmobile://session?id=%0Aabc%09"), "abc")
    }

    // MARK: - 非法/缺失

    func testEmptyIDReturnsNil() {
        XCTAssertNil(parse("harnessmobile://session?id="))
        XCTAssertNil(parse("harnessmobile://session?id=%20%20"))
        XCTAssertNil(parse("harnessmobile://session?id=%0A"))
    }

    func testMissingIDReturnsNil() {
        XCTAssertNil(parse("harnessmobile://session"))
        XCTAssertNil(parse("harnessmobile://session?foo=bar"))
    }

    func testIDWithoutEqualsReturnsNil() {
        XCTAssertNil(parse("harnessmobile://session?id"))
    }

    func testOtherSchemeReturnsNil() {
        XCTAssertNil(parse("https://session?id=abc"))
        XCTAssertNil(parse("http://session?id=abc"))
        XCTAssertNil(parse("harnessmobile2://session?id=abc"))
        XCTAssertNil(parse("other://session?id=abc"))
        XCTAssertNil(parse("harnessmobile:session?id=abc"))
    }

    func testOtherHostReturnsNil() {
        XCTAssertNil(parse("harnessmobile://other?id=abc"))
        XCTAssertNil(parse("harnessmobile://sessions?id=abc"))
        XCTAssertNil(parse("harnessmobile://?id=abc"))
        XCTAssertNil(parse("harnessmobile://evil/session?id=abc"))
        XCTAssertNil(parse("harnessmobile:///session?id=abc"))
    }

    func testSubpathUnderSessionReturnsNil() {
        XCTAssertNil(parse("harnessmobile://session/settings?id=abc"))
        XCTAssertNil(parse("harnessmobile://session/abc?id=abc"))
        // 尾斜杠等同路由本身。
        XCTAssertEqual(parse("harnessmobile://session/?id=abc"), "abc")
    }

    // MARK: - 大小写

    func testSchemeAndHostAreCaseInsensitive() {
        XCTAssertEqual(parse("HARNESSMOBILE://SESSION?id=abc"), "abc")
        XCTAssertEqual(parse("HarnessMobile://Session?id=AbC"), "AbC")
    }

    func testSessionIDCaseIsPreserved() {
        XCTAssertEqual(parse("harnessmobile://session?id=AbC-123"), "AbC-123")
    }

    func testQueryNameIsCaseSensitive() {
        XCTAssertNil(parse("harnessmobile://session?ID=abc"))
        XCTAssertNil(parse("harnessmobile://session?Id=abc"))
    }

    // MARK: - 其它 query / fragment

    func testExtraQueryItemsAreIgnored() {
        XCTAssertEqual(parse("harnessmobile://session?foo=1&id=abc&bar=2"), "abc")
        XCTAssertEqual(parse("harnessmobile://session?id=abc&foo=1"), "abc")
    }

    func testFragmentIsIgnored() {
        XCTAssertEqual(parse("harnessmobile://session?id=abc#section"), "abc")
    }

    func testFirstIDQueryItemWins() {
        XCTAssertEqual(parse("harnessmobile://session?id=first&id=second"), "first")
    }

    func testPlusSignIsLiteralNotSpace() {
        XCTAssertEqual(parse("harnessmobile://session?id=a+b"), "a+b")
    }

    // MARK: - makeURL

    func testMakeURLProducesCanonicalLink() {
        let url = HMSessionDeepLink.makeURL(sessionID: "abc-123")
        XCTAssertEqual(url?.absoluteString, "harnessmobile://session?id=abc-123")
        XCTAssertEqual(url.flatMap { HMSessionDeepLink.sessionID(from: $0) }, "abc-123")
    }

    func testMakeURLPercentEncodesReservedAndNonASCII() {
        XCTAssertEqual(HMSessionDeepLink.makeURL(sessionID: "a b&c=d+e")?.absoluteString,
                       "harnessmobile://session?id=a%20b%26c%3Dd%2Be")
        XCTAssertEqual(HMSessionDeepLink.makeURL(sessionID: "x/y?z#w")?.absoluteString,
                       "harnessmobile://session?id=x%2Fy%3Fz%23w")
        XCTAssertEqual(HMSessionDeepLink.makeURL(sessionID: "100%")?.absoluteString,
                       "harnessmobile://session?id=100%25")
        XCTAssertEqual(HMSessionDeepLink.makeURL(sessionID: "会话-1")?.absoluteString,
                       "harnessmobile://session?id=%E4%BC%9A%E8%AF%9D-1")
    }

    func testMakeURLRoundtripForTrickyIDs() {
        let ids = [
            "abc-123",
            "AbC",
            "3F2504E0-4F89-11D3-9A0C-0305E82C3301",
            "session with spaces",
            "a+b&c=d",
            "x/y?z#w",
            "100%",
            "会话-1",
            "emoji-🙂",
            "tilde~dash-dot.",
        ]
        for id in ids {
            guard let url = HMSessionDeepLink.makeURL(sessionID: id) else {
                XCTFail("makeURL 不应为 nil：\(id)")
                continue
            }
            XCTAssertEqual(HMSessionDeepLink.sessionID(from: url), id, "roundtrip 失败：\(id)")
        }
    }

    func testMakeURLTrimsAndRejectsBlank() {
        XCTAssertEqual(HMSessionDeepLink.makeURL(sessionID: "  abc  ")?.absoluteString,
                       "harnessmobile://session?id=abc")
        XCTAssertNil(HMSessionDeepLink.makeURL(sessionID: ""))
        XCTAssertNil(HMSessionDeepLink.makeURL(sessionID: "   "))
        XCTAssertNil(HMSessionDeepLink.makeURL(sessionID: "\n\t"))
    }

    // MARK: - 桥端契约常量

    func testConstantsMatchBridgeContract() {
        XCTAssertEqual(HMSessionDeepLink.scheme, "harnessmobile")
        XCTAssertEqual(HMSessionDeepLink.host, "session")
        XCTAssertEqual(HMSessionDeepLink.idQueryName, "id")
        XCTAssertEqual(parse("\(HMSessionDeepLink.scheme)://\(HMSessionDeepLink.host)?\(HMSessionDeepLink.idQueryName)=abc"), "abc")
    }
}
