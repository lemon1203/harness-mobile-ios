import Foundation
// XCTest 不在 check.py import 白名单内；@preconcurrency import 为合法 Swift 写法，
// 在 Swift 5 模式下无实际语义影响。详见 docs/xctest-plan.md。
@preconcurrency import XCTest

/// AIHubE2EE 纯字节原语：hex / base64 / base64url 严格编解码、HKDF 派生确定性、
/// AES-256-GCM seal/open 与认证失败、规范串 / HMAC 签名。全部离线，不触网、不读 Keychain。
final class AIHubCryptoTests: XCTestCase {
    private func assertE2EEError(_ expected: AIHubE2EEError,
                                 file: StaticString = #filePath,
                                 line: UInt = #line,
                                 _ body: () throws -> Void) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            XCTAssertEqual(error as? AIHubE2EEError, expected, file: file, line: line)
        }
    }

    // MARK: - hex

    func testHexEncode() {
        XCTAssertEqual(AIHubE2EE.hex(Data([0x00, 0x0F, 0xFF])), "000fff")
        XCTAssertEqual(AIHubE2EE.hex(Data()), "")
    }

    func testHexDecodeAcceptsBothCases() throws {
        XCTAssertEqual(try AIHubE2EE.hexDecode("000FFF"), Data([0x00, 0x0F, 0xFF]))
        XCTAssertEqual(try AIHubE2EE.hexDecode(""), Data())
    }

    func testHexDecodeRejectsOddLengthAndInvalidCharacters() {
        assertE2EEError(.invalidHex) { _ = try AIHubE2EE.hexDecode("0") }
        assertE2EEError(.invalidHex) { _ = try AIHubE2EE.hexDecode("zz") }
    }

    // MARK: - base64 / base64url

    func testBase64RoundTrip() throws {
        let bytes = Data([0xFB, 0xFF])
        XCTAssertEqual(AIHubE2EE.base64Encode(bytes), "+/8=")
        XCTAssertEqual(try AIHubE2EE.base64Decode("+/8="), bytes)
        XCTAssertEqual(AIHubE2EE.base64URLEncode(bytes), "-_8")
        XCTAssertEqual(try AIHubE2EE.base64URLDecode("-_8"), bytes)
        // 已有正确 padding 也接受。
        XCTAssertEqual(try AIHubE2EE.base64URLDecode("-_8="), bytes)
    }

    func testBase64DecodeAutoPads() throws {
        XCTAssertEqual(try AIHubE2EE.base64Decode("QQ"), Data("A".utf8))
        XCTAssertEqual(try AIHubE2EE.base64URLDecode("QQ"), Data("A".utf8))
        XCTAssertEqual(try AIHubE2EE.base64URLDecode(""), Data())
    }

    func testBase64RejectsWrongAlphabet() {
        // url-safe 字母表混入标准 base64 的 '+'/'/'。
        assertE2EEError(.invalidBase64URL) { _ = try AIHubE2EE.base64URLDecode("+/8") }
        // 标准 base64 混入 url-safe 的 '-'/'_'。
        assertE2EEError(.invalidBase64) { _ = try AIHubE2EE.base64Decode("-_8") }
    }

    func testBase64RejectsMalformedPaddingAndLength() {
        assertE2EEError(.invalidBase64URL) { _ = try AIHubE2EE.base64URLDecode("A") }
        assertE2EEError(.invalidBase64URL) { _ = try AIHubE2EE.base64URLDecode("====") }
        assertE2EEError(.invalidBase64URL) { _ = try AIHubE2EE.base64URLDecode("AB=CD") }
        // 余 2 需要 2 个 padding，只给 1 个不合法。
        assertE2EEError(.invalidBase64) { _ = try AIHubE2EE.base64Decode("QQ=") }
    }

    // MARK: - HKDF 派生

    func testDerivePairKeyDeterministicAndSaltSensitive() throws {
        let ticket = Data(repeating: 0xAB, count: 32)
        let a = try AIHubE2EE.derivePairKey(ticket: ticket, instanceId: "inst-1")
        let b = try AIHubE2EE.derivePairKey(ticket: ticket, instanceId: "inst-1")
        let c = try AIHubE2EE.derivePairKey(ticket: ticket, instanceId: "inst-2")
        XCTAssertEqual(a.count, 32)
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
    }

    func testDerivePairKeyRejectsWrongTicketLength() {
        assertE2EEError(.badKey) {
            _ = try AIHubE2EE.derivePairKey(ticket: Data(repeating: 0xAB, count: 31), instanceId: "i")
        }
    }

    func testDeriveSessionKeysDistinctAndDeterministic() throws {
        let deviceKey = Data(repeating: 0x55, count: 32)
        let keys = try AIHubE2EE.deriveSessionKeys(deviceKey: deviceKey)
        let again = try AIHubE2EE.deriveSessionKeys(deviceKey: deviceKey)
        XCTAssertEqual(keys, again)
        XCTAssertEqual(keys.up.count, 32)
        XCTAssertEqual(keys.down.count, 32)
        XCTAssertEqual(keys.sig.count, 32)
        XCTAssertNotEqual(keys.up, keys.down)
        XCTAssertNotEqual(keys.up, keys.sig)
        XCTAssertNotEqual(keys.down, keys.sig)
    }

    // MARK: - AES-256-GCM

    func testSealOpenRoundTrip() throws {
        let key = Data(repeating: 0x11, count: 32)
        let nonce = Data(repeating: 0x22, count: 12)
        let plaintext = Data("hello".utf8)
        let aad = Data("aad".utf8)
        let sealed = try AIHubE2EE.seal(key: key, nonce: nonce, plaintext: plaintext, aad: aad)
        XCTAssertEqual(sealed.count, 12 + plaintext.count + 16)
        XCTAssertEqual(try AIHubE2EE.open(key: key, sealed: sealed, aad: aad), plaintext)
    }

    func testOpenRejectsWrongAADAndTampering() throws {
        let key = Data(repeating: 0x11, count: 32)
        let nonce = Data(repeating: 0x22, count: 12)
        let sealed = try AIHubE2EE.seal(key: key,
                                        nonce: nonce,
                                        plaintext: Data("hello".utf8),
                                        aad: Data("aad".utf8))
        assertE2EEError(.authFailed) {
            _ = try AIHubE2EE.open(key: key, sealed: sealed, aad: Data("other".utf8))
        }
        var tampered = sealed
        tampered[tampered.count - 1] ^= 0xFF
        assertE2EEError(.authFailed) {
            _ = try AIHubE2EE.open(key: key, sealed: tampered, aad: Data("aad".utf8))
        }
    }

    func testSealOpenInputValidation() {
        let key = Data(repeating: 0x11, count: 32)
        let nonce = Data(repeating: 0x22, count: 12)
        assertE2EEError(.badKey) {
            _ = try AIHubE2EE.seal(key: Data(repeating: 0x11, count: 31),
                                   nonce: nonce,
                                   plaintext: Data(),
                                   aad: Data())
        }
        assertE2EEError(.badNonce) {
            _ = try AIHubE2EE.seal(key: key,
                                   nonce: Data(repeating: 0x22, count: 11),
                                   plaintext: Data(),
                                   aad: Data())
        }
        assertE2EEError(.tooShort) {
            _ = try AIHubE2EE.open(key: key, sealed: Data(repeating: 0, count: 27), aad: Data())
        }
        assertE2EEError(.badKey) {
            _ = try AIHubE2EE.open(key: Data(repeating: 0x11, count: 31),
                                   sealed: Data(repeating: 0, count: 28),
                                   aad: Data())
        }
    }

    // MARK: - 规范串 / 签名

    func testCanonicalStringFormat() {
        // SHA256("x") 的固定向量（本地用 hashlib 复核过）。
        let digest = "2d711642b726b04401627ca9fbac32f5c8530fb1903cc4db02258717921a4881"
        let canonical = AIHubE2EE.canonicalString(method: "get",
                                                  path: "/p",
                                                  query: "q=1",
                                                  ts: 123,
                                                  nonce: "n",
                                                  body: Data("x".utf8))
        XCTAssertEqual(canonical, "v2\nGET\n/p\nq=1\n123\nn\n" + digest)
    }

    func testSignVerifyRoundTrip() {
        let sigKey = Data(repeating: 0x33, count: 32)
        let canonical = "v2\nGET\n/p\n\n1\nn\nabc"
        let signature = AIHubE2EE.sign(sigKey: sigKey, canonical: canonical)
        XCTAssertEqual(signature.count, 43)
        XCTAssertFalse(signature.contains("="))
        XCTAssertFalse(signature.contains("+"))
        XCTAssertFalse(signature.contains("/"))
        XCTAssertTrue(AIHubE2EE.verifySignature(sigKey: sigKey, canonical: canonical, presented: signature))
    }

    func testVerifySignatureRejectsWrongKeyAndMalformedPresented() {
        let sigKey = Data(repeating: 0x33, count: 32)
        let canonical = "v2\nGET\n/p\n\n1\nn\nabc"
        let signature = AIHubE2EE.sign(sigKey: sigKey, canonical: canonical)
        XCTAssertFalse(AIHubE2EE.verifySignature(sigKey: Data(repeating: 0x44, count: 32),
                                                 canonical: canonical,
                                                 presented: signature))
        // 解码后不足 32 字节。
        XCTAssertFalse(AIHubE2EE.verifySignature(sigKey: sigKey, canonical: canonical, presented: "AAAA"))
        // 非法 base64url 字符。
        XCTAssertFalse(AIHubE2EE.verifySignature(sigKey: sigKey, canonical: canonical, presented: "!!!!"))
        // 篡改 canonical。
        XCTAssertFalse(AIHubE2EE.verifySignature(sigKey: sigKey, canonical: canonical + "x", presented: signature))
    }

    func testUpBodyExactBytes() {
        XCTAssertEqual(AIHubE2EE.upBody(sealedBase64: "abc"),
                       Data("{\"v\":2,\"c\":\"abc\"}".utf8))
    }

    // MARK: - 随机与 AAD

    func testRandomByteCounts() {
        XCTAssertEqual(AIHubE2EE.randomBytes(count: 0), Data())
        XCTAssertEqual(AIHubE2EE.randomBytes(count: 32).count, 32)
        XCTAssertEqual(AIHubE2EE.randomNonce().count, 12)
    }

    func testAADStrings() {
        XCTAssertEqual(AIHubE2EE.pairAAD(instanceId: "i"), "pair|v2|i")
        XCTAssertEqual(AIHubE2EE.upAAD(method: "GET", path: "/p"), "v2|up|GET|/p")
        XCTAssertEqual(AIHubE2EE.downAAD(method: "POST", path: "/p", ts: 5, nonce: "n"), "v2|down|POST|/p|5|n")
        XCTAssertEqual(AIHubE2EE.sseAAD(path: "/p", ts: 5, nonce: "n", seq: 2), "v2|down|sse|/p|5|n|2")
        XCTAssertEqual(AIHubE2EE.fileAAD(path: "/p", nonce: "n", seq: 2), "v2|down|file|/p|n|2")
        XCTAssertEqual(AIHubE2EE.paramsAAD(ts: 5, nonce: "n"), "v2|params|5|n")
    }
}