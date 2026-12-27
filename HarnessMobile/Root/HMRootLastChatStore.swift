import Foundation

/// 当前底层显示的会话页。仅存非敏感 id，不持久化正文或凭据。
enum HMActiveChat: Equatable {
    case local(sessionID: String)
    case remote(profileID: UUID, sessionID: String)
}

private struct HMLastChatRecord: Codable {
    let kind: String
    let sessionID: String
    let profileID: UUID?
}

/// 启动恢复上次查看会话：本机 sessionID；远程 profileID + sessionID（按 profile 隔离）。
enum HMRootLastChatStore {
    private static let key = "harness-" + "mobile.root.last-chat.v1"
    private static let store: UserDefaults = UserDefaults(suiteName: "harness-" + "mobile.last-chat-suite") ?? .standard

    static func load() -> HMActiveChat? {
        guard let data = store.data(forKey: key),
              let record = try? JSONDecoder().decode(HMLastChatRecord.self, from: data),
              !record.sessionID.isEmpty else { return nil }
        switch record.kind {
        case "local":
            return .local(sessionID: record.sessionID)
        case "remote":
            guard let profileID = record.profileID else { return nil }
            return .remote(profileID: profileID, sessionID: record.sessionID)
        default:
            return nil
        }
    }

    static func save(_ chat: HMActiveChat?) {
        guard let chat else {
            store.removeObject(forKey: key)
            return
        }
        let record: HMLastChatRecord
        switch chat {
        case .local(let sessionID):
            record = HMLastChatRecord(kind: "local", sessionID: sessionID, profileID: nil)
        case .remote(let profileID, let sessionID):
            record = HMLastChatRecord(kind: "remote", sessionID: sessionID, profileID: profileID)
        }
        guard let data = try? JSONEncoder().encode(record) else { return }
        store.set(data, forKey: key)
    }
}
