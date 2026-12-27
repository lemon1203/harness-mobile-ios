import Foundation

/// 统一根的数据源：本机或某台已配对电脑。
enum HMRootSource: Equatable {
    case local
    case remote(profileID: UUID)
}

/// 根页内容模式：工作区 / 已归档（本机已归档复用回收站与归档完整能力）。
enum HMRootMode: Equatable {
    case workspaces
    case archived
}

/// 根 NavigationStack 的聊天路由。
enum HMRootRoute: Hashable {
    case localChat
    case remoteChat(profileID: UUID, sessionID: String)
}

/// 仅记忆非敏感的最后选中数据源，随档案变化清理失效 id。
enum HMRootSourcePersistence {
    private static let key = "harness-" + "mobile.root.selected-source.v1"

    static func load(validProfileIDs: Set<UUID>) -> HMRootSource {
        guard let raw = UserDefaults.standard.string(forKey: key) else { return .local }
        if raw == "local" { return .local }
        guard raw.hasPrefix("remote:"),
              let uuid = UUID(uuidString: String(raw.dropFirst("remote:".count))),
              validProfileIDs.contains(uuid) else { return .local }
        return .remote(profileID: uuid)
    }

    static func save(_ source: HMRootSource) {
        switch source {
        case .local:
            UserDefaults.standard.set("local", forKey: key)
        case .remote(let profileID):
            UserDefaults.standard.set("remote:\(profileID.uuidString)", forKey: key)
        }
    }
}
