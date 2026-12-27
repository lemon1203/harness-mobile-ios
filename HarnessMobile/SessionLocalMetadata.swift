import Combine
import Foundation

struct SessionLocalScopeData: Codable, Equatable {
    var tagsBySession: [String: [String]] = [:]
    var pinnedWorkspaceIDs: [String] = []
}

/// 仅保存在本机的会话元数据（标签、置顶工作区项目）：
/// UserDefaults JSON，按数据源 scope 隔离；绝不进入会话缓存/正文/日志，也不写远程。
@MainActor
final class SessionLocalMetadataStore: ObservableObject {
    private static let storageKey = "harness-mobile.session-local-metadata.v1"

    @Published private var scopes: [String: SessionLocalScopeData] = [:]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        guard let data = defaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([String: SessionLocalScopeData].self, from: data) else {
            return
        }
        scopes = Self.sanitized(decoded)
    }

    // MARK: - 会话本地标签

    func tags(scope: String, sessionID: String) -> [String] {
        guard !sessionID.isEmpty else { return [] }
        return scopes[scope]?.tagsBySession[sessionID] ?? []
    }

    /// 保存解析后的标签；空数组清除该会话标签。超过上限拒绝保存（不静默截断）。
    @discardableResult
    func setTags(_ rawTags: [String], scope: String, sessionID: String) -> Bool {
        guard !sessionID.isEmpty else { return false }
        let tags = SessionTagRules.normalize(rawTags)
        guard tags.count <= SessionTagRules.maxCount else { return false }
        var data = scopes[scope] ?? SessionLocalScopeData()
        if tags.isEmpty {
            data.tagsBySession.removeValue(forKey: sessionID)
        } else {
            data.tagsBySession[sessionID] = tags
        }
        update(data, scope: scope)
        return true
    }

    // MARK: - 本地置顶工作区项目

    func pinnedWorkspaceIDs(scope: String) -> [String] {
        scopes[scope]?.pinnedWorkspaceIDs ?? []
    }

    func isPinned(workspaceID: String, scope: String) -> Bool {
        guard SessionLocalScope.isPinnableWorkspaceID(workspaceID) else { return false }
        return scopes[scope]?.pinnedWorkspaceIDs.contains(workspaceID) ?? false
    }

    func togglePinned(workspaceID: String, scope: String) {
        guard SessionLocalScope.isPinnableWorkspaceID(workspaceID) else { return }
        var data = scopes[scope] ?? SessionLocalScopeData()
        if let index = data.pinnedWorkspaceIDs.firstIndex(of: workspaceID) {
            data.pinnedWorkspaceIDs.remove(at: index)
        } else {
            data.pinnedWorkspaceIDs.append(workspaceID)
        }
        update(data, scope: scope)
    }

    // MARK: - 持久化

    private func update(_ data: SessionLocalScopeData, scope: String) {
        var next = scopes
        if data.tagsBySession.isEmpty && data.pinnedWorkspaceIDs.isEmpty {
            next.removeValue(forKey: scope)
        } else {
            next[scope] = data
        }
        guard next != scopes else { return }
        scopes = next
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(scopes) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    private static func sanitized(_ raw: [String: SessionLocalScopeData]) -> [String: SessionLocalScopeData] {
        var result: [String: SessionLocalScopeData] = [:]
        for (scope, data) in raw where !scope.isEmpty {
            var tagsBySession: [String: [String]] = [:]
            for (sessionID, tags) in data.tagsBySession where !sessionID.isEmpty {
                let normalized = SessionTagRules.normalize(tags)
                guard !normalized.isEmpty, normalized.count <= SessionTagRules.maxCount else { continue }
                tagsBySession[sessionID] = normalized
            }
            var pinned: [String] = []
            var seen = Set<String>()
            for id in data.pinnedWorkspaceIDs where SessionLocalScope.isPinnableWorkspaceID(id) {
                if seen.insert(id).inserted { pinned.append(id) }
            }
            if !tagsBySession.isEmpty || !pinned.isEmpty {
                result[scope] = SessionLocalScopeData(tagsBySession: tagsBySession, pinnedWorkspaceIDs: pinned)
            }
        }
        return result
    }
}
