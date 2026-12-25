import Foundation
import CryptoKit

/// AI Hub 直连协议 v2 的纯字节原语：编码、HKDF-SHA256、AES-256-GCM、HMAC-SHA256 与签名规范串。
/// 不联网、不读写 Keychain、不记录任何密钥或明文；调用方负责凭据存储与业务信封路由。
enum AIHubE2EE {
    static let protoVersion = 2
    static let envelopeVersion = 2
    static let keyByteCount = 32
    static let nonceByteCount = 12
    static let tagByteCount = 16

    struct SessionKeys: Equatable {
        let up: Data
        let down: Data
        let sig: Data
    }

    // MARK: - 编码

    private static let hexAlphabet = Array("0123456789abcdef".utf8)

    /// 原始字节 → 小写十六进制。
    static func hex(_ data: Data) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(data.count * 2)
        for byte in data {
            bytes.append(hexAlphabet[Int(byte >> 4)])
            bytes.append(hexAlphabet[Int(byte & 0x0f)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func hexNibble(_ value: UInt8) -> UInt8? {
        switch value {
        case 48...57: return value - 48       // 0-9
        case 65...70: return value - 55       // A-F
        case 97...102: return value - 87      // a-f
        default: return nil
        }
    }

    /// 十六进制字符串（大小写均可）→ 原始字节；奇数长度或非法字符抛 `invalidHex`。
    static func hexDecode(_ string: String) throws -> Data {
        let characters = Array(string.utf8)
        guard characters.count % 2 == 0 else { throw AIHubE2EEError.invalidHex }
        var data = Data()
        data.reserveCapacity(characters.count / 2)
        var index = 0
        while index < characters.count {
            guard let high = hexNibble(characters[index]),
                  let low = hexNibble(characters[index + 1]) else {
                throw AIHubE2EEError.invalidHex
            }
            data.append((high << 4) | low)
            index += 2
        }
        return data
    }

    /// 标准 Base64（带 `=` padding，无换行）。
    static func base64Encode(_ data: Data) -> String {
        data.base64EncodedString(options: [])
    }

    /// 标准 Base64 解码：严格校验字符集与 padding（允许缺省 padding 自动补齐）；非法输入抛 `invalidBase64`。
    static func base64Decode(_ string: String) throws -> Data {
        try decodeBase64(string, urlSafe: false, error: .invalidBase64)
    }

    /// Base64url（URL-safe `-` `_`，无 `=` padding）。
    static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString(options: [])
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Base64url 解码：允许缺省 padding（自动补齐），也接受正确的已有 padding；非法字符/错误 padding 抛 `invalidBase64URL`。
    static func base64URLDecode(_ string: String) throws -> Data {
        try decodeBase64(string, urlSafe: true, error: .invalidBase64URL)
    }

    private static func decodeBase64(_ string: String, urlSafe: Bool, error: AIHubE2EEError) throws -> Data {
        var bytes = Array(string.utf8)
        guard !bytes.isEmpty else { return Data() }

        var padding = 0
        while bytes.last == 61 { // '='
            bytes.removeLast()
            padding += 1
            if padding > 2 { throw error }
        }
        guard !bytes.contains(61) else { throw error }

        let remainder = bytes.count % 4
        guard remainder != 1 else { throw error }
        let requiredPadding = remainder == 0 ? 0 : 4 - remainder
        if padding > 0 {
            guard padding == requiredPadding else { throw error }
        }
        let totalPadding = padding > 0 ? padding : requiredPadding

        var normalized: [UInt8] = []
        normalized.reserveCapacity(bytes.count + totalPadding)
        for byte in bytes {
            switch byte {
            case 65...90, 97...122, 48...57:
                normalized.append(byte)
            case 43 where !urlSafe: // '+'
                normalized.append(byte)
            case 47 where !urlSafe: // '/'
                normalized.append(byte)
            case 45 where urlSafe: // '-'
                normalized.append(43)
            case 95 where urlSafe: // '_'
                normalized.append(47)
            default:
                throw error
            }
        }
        if totalPadding > 0 {
            normalized.append(contentsOf: [UInt8](repeating: 61, count: totalPadding))
        }
        guard let decoded = Data(base64Encoded: Data(normalized), options: []) else { throw error }
        return decoded
    }

    // MARK: - 随机

    /// 系统密码学安全随机字节（Swift `SystemRandomNumberGenerator`）。
    static func randomBytes(count: Int) -> Data {
        guard count > 0 else { return Data() }
        var generator = SystemRandomNumberGenerator()
        var bytes: [UInt8] = []
        bytes.reserveCapacity(count)
        for _ in 0..<count {
            bytes.append(UInt8.random(in: UInt8.min...UInt8.max, using: &generator))
        }
        return Data(bytes)
    }

    /// 12 字节 AES-GCM nonce。
    static func randomNonce() -> Data {
        randomBytes(count: nonceByteCount)
    }

    // MARK: - HKDF-SHA256

    private static func hkdf32(ikm: Data, salt: Data, info: String) -> Data {
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm),
                                         salt: salt,
                                         info: Data(info.utf8),
                                         outputByteCount: keyByteCount)
        return key.withUnsafeBytes { Data($0) }
    }

    /// 一次性票据派生配对密钥（32 字节）：ikm=ticket、salt=UTF8(instanceId)、info="dsh-pair-v2"。
    static func derivePairKey(ticket: Data, instanceId: String) throws -> Data {
        guard ticket.count == keyByteCount else { throw AIHubE2EEError.badKey }
        return hkdf32(ikm: ticket, salt: Data(instanceId.utf8), info: "dsh-pair-v2")
    }

    /// 设备主密钥 → 上/下行加密密钥与独立签名密钥（均 HKDF-SHA256，空 salt，32 字节）。
    static func deriveSessionKeys(deviceKey: Data) throws -> SessionKeys {
        guard deviceKey.count == keyByteCount else { throw AIHubE2EEError.badKey }
        let emptySalt = Data()
        return SessionKeys(up: hkdf32(ikm: deviceKey, salt: emptySalt, info: "dsh-v2|up"),
                           down: hkdf32(ikm: deviceKey, salt: emptySalt, info: "dsh-v2|down"),
                           sig: hkdf32(ikm: deviceKey, salt: emptySalt, info: "dsh-v2|sig"))
    }

    // MARK: - AES-256-GCM

    /// 加密：返回 `nonce(12) || ciphertext || tag(16)`（CryptoKit `SealedBox.combined` 的布局）。
    static func seal(key: Data, nonce: Data, plaintext: Data, aad: Data) throws -> Data {
        guard key.count == keyByteCount else { throw AIHubE2EEError.badKey }
        guard nonce.count == nonceByteCount else { throw AIHubE2EEError.badNonce }

        let gcmNonce: AES.GCM.Nonce
        do {
            gcmNonce = try AES.GCM.Nonce(data: nonce)
        } catch {
            throw AIHubE2EEError.badNonce
        }
        let box: AES.GCM.SealedBox
        do {
            box = try AES.GCM.seal(plaintext,
                                   using: SymmetricKey(data: key),
                                   nonce: gcmNonce,
                                   authenticating: aad)
        } catch {
            throw AIHubE2EEError.sealFailed
        }
        guard let combined = box.combined,
              combined.count == nonce.count + plaintext.count + tagByteCount else {
            throw AIHubE2EEError.sealFailed
        }
        return combined
    }

    /// 解密 `nonce(12) || ciphertext || tag(16)`；认证失败抛 `authFailed`，不返回任何未认证明文。
    static func open(key: Data, sealed: Data, aad: Data) throws -> Data {
        guard key.count == keyByteCount else { throw AIHubE2EEError.badKey }
        guard sealed.count >= nonceByteCount + tagByteCount else { throw AIHubE2EEError.tooShort }

        let box: AES.GCM.SealedBox
        do {
            box = try AES.GCM.SealedBox(combined: sealed)
        } catch {
            throw AIHubE2EEError.authFailed
        }
        do {
            return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: aad)
        } catch {
            throw AIHubE2EEError.authFailed
        }
    }

    // MARK: - AAD 字符串（调用方以 UTF8 Data 传入 seal/open）

    static func pairAAD(instanceId: String) -> String {
        "pair|v2|\(instanceId)"
    }

    static func upAAD(method: String, path: String) -> String {
        "v2|up|\(method)|\(path)"
    }

    static func downAAD(method: String, path: String, ts: Int, nonce: String) -> String {
        "v2|down|\(method)|\(path)|\(ts)|\(nonce)"
    }

    static func sseAAD(path: String, ts: Int, nonce: String, seq: Int) -> String {
        "v2|down|sse|\(path)|\(ts)|\(nonce)|\(seq)"
    }

    static func fileAAD(path: String, nonce: String, seq: Int) -> String {
        "v2|down|file|\(path)|\(nonce)|\(seq)"
    }

    static func paramsAAD(ts: Int, nonce: String) -> String {
        "v2|params|\(ts)|\(nonce)"
    }

    // MARK: - 规范串与 HMAC 签名

    /// `v2\nMETHOD\nPATH\nQUERY\nTS\nNONCE\nHEX(SHA256(body))`；仅 METHOD 转大写，其余按线上原样，不排序/不规范化。
    static func canonicalString(method: String, path: String, query: String, ts: Int, nonce: String, body: Data) -> String {
        let digest = hex(Data(SHA256.hash(data: body)))
        return ["v2", method.uppercased(), path, query, String(ts), nonce, digest].joined(separator: "\n")
    }

    /// base64url(HMAC-SHA256(sigKey, UTF8(canonical)))，无 padding。
    static func sign(sigKey: Data, canonical: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(canonical.utf8), using: SymmetricKey(data: sigKey))
        let macData = mac.withUnsafeBytes { Data($0) }
        return base64URLEncode(macData)
    }

    /// 严格解码 presented 为 32 字节后与重新计算的 HMAC 做固定长度常量时间比较；任何格式问题返回 false。
    static func verifySignature(sigKey: Data, canonical: String, presented: String) -> Bool {
        guard let presentedData = try? base64URLDecode(presented),
              presentedData.count == keyByteCount else { return false }
        let expectedCode = HMAC<SHA256>.authenticationCode(for: Data(canonical.utf8),
                                                           using: SymmetricKey(data: sigKey))
        let expectedData = expectedCode.withUnsafeBytes { Data($0) }
        let expected = [UInt8](expectedData)
        let actual = [UInt8](presentedData)
        guard expected.count == actual.count else { return false }
        var difference: UInt8 = 0
        for index in 0..<expected.count {
            difference |= expected[index] ^ actual[index]
        }
        return difference == 0
    }

    // MARK: - 上行请求体

    /// 严格无空格的 UTF-8 `{"v":2,"c":"<标准 base64 密文>"}`，字段顺序固定 v、c；可直接用于签名与发送。
    static func upBody(sealedBase64: String) -> Data {
        Data("{\"v\":2,\"c\":\"\(sealedBase64)\"}".utf8)
    }
}

enum AIHubE2EEError: Error, Equatable, LocalizedError {
    case invalidHex
    case invalidBase64
    case invalidBase64URL
    case badKey
    case badNonce
    case tooShort
    case authFailed
    case sealFailed

    var errorDescription: String? {
        switch self {
        case .invalidHex: return "无效的十六进制字符串"
        case .invalidBase64: return "无效的标准 Base64 字符串"
        case .invalidBase64URL: return "无效的 Base64url 字符串"
        case .badKey: return "密钥长度无效，需要 32 字节"
        case .badNonce: return "Nonce 长度无效，需要 12 字节"
        case .tooShort: return "密文长度不足（至少需要 28 字节）"
        case .authFailed: return "密文认证失败"
        case .sealFailed: return "加密失败"
        }
    }
}
