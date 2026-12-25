import Foundation
import Security

/// 本机 Keychain 存取（API Key 与茶话间密码只保存在设备上，不写入仓库、日志或 UserDefaults）。
enum KeychainStore {
    static let service = "com.lemon1203.harnessmobile"
    static let teaRoomAccount = "tea-room.password"

    enum StoreError: LocalizedError {
        case unexpectedStatus(OSStatus)

        var errorDescription: String? {
            switch self {
            case .unexpectedStatus(let status):
                return "Keychain 操作失败（\(status)）"
            }
        }
    }

    private static func query(for account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func read(account: String) -> String? {
        var query = query(for: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func save(_ value: String, account: String) throws {
        let base = query(for: account)
        SecItemDelete(base as CFDictionary)
        var query = base
        query[kSecValueData as String] = Data(value.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw StoreError.unexpectedStatus(status) }
    }

    static func readTeaRoomPassword() -> String? {
        return read(account: teaRoomAccount)
    }

    static func saveTeaRoomPassword(_ value: String) throws {
        try save(value, account: teaRoomAccount)
    }

    static func deleteTeaRoomPassword() {
        SecItemDelete(query(for: teaRoomAccount) as CFDictionary)
    }

    private static func providerAccount(for ref: String) -> String {
        "provider-key.\(ref)"
    }

    static func readProviderKey(ref: String) -> String? {
        guard !ref.isEmpty else { return nil }
        return read(account: providerAccount(for: ref))
    }

    static func saveProviderKey(_ value: String, ref: String) throws {
        guard !ref.isEmpty else { return }
        try save(value, account: providerAccount(for: ref))
    }

    static func deleteProviderKey(ref: String) {
        guard !ref.isEmpty else { return }
        SecItemDelete(query(for: providerAccount(for: ref)) as CFDictionary)
    }

    // MARK: - AI Hub 直连设备凭据（按档案 id 隔离；含 deviceKey，只存 Keychain）

    private static func aiHubCredentialAccount(for profileID: String) -> String {
        "aihub.credential.\(profileID)"
    }

    static func saveAIHubCredential(_ value: String, profileID: String) throws {
        guard !profileID.isEmpty else { throw StoreError.unexpectedStatus(errSecParam) }
        try save(value, account: aiHubCredentialAccount(for: profileID))
    }

    static func readAIHubCredential(profileID: String) -> String? {
        guard !profileID.isEmpty else { return nil }
        return read(account: aiHubCredentialAccount(for: profileID))
    }

    static func deleteAIHubCredential(profileID: String) {
        guard !profileID.isEmpty else { return }
        SecItemDelete(query(for: aiHubCredentialAccount(for: profileID)) as CFDictionary)
    }
}
