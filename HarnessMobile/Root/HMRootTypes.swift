import Foundation

/// 统一根的数据源：本机或某台已配对电脑。
enum HMRootSource: Equatable {
    case local
    case remote(profileID: UUID)
}

/// 归档筛选偏好：对齐桌面 ViewOptionsMenu 三态，纯本机显示偏好，不写服务器。
enum HMRootArchivedFilter: String, CaseIterable, Identifiable {
    case hidden
    case showAll
    case onlyArchived

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hidden: return "隐藏已归档"
        case .showAll: return "全部对话（显示已归档）"
        case .onlyArchived: return "仅显示已归档"
        }
    }

    private static let key = "harness-" + "mobile.root.archived-filter.v1"

    static func load() -> HMRootArchivedFilter {
        guard let raw = UserDefaults.standard.string(forKey: key),
              let filter = HMRootArchivedFilter(rawValue: raw) else { return .hidden }
        return filter
    }

    static func save(_ filter: HMRootArchivedFilter) {
        UserDefaults.standard.set(filter.rawValue, forKey: key)
    }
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
