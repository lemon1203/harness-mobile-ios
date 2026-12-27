import Foundation

/// 轻量抽屉首帧缓存：仅 id/title/updatedAt/真实状态/pinned。
/// 使用独立 suite，不污染主 UserDefaults；可注入 store 供测试隔离。
enum HMDrawerSnapshotCache {
    private static let storageKey = "drawer.snapshot.entries.v1"
    private static let maxRowsPerScope = 200
    /// OpenCode `lastKnownActivityLifetime`：重连/重启后易变状态最多可信 2 分钟。
    private static let statusTTL: TimeInterval = 120

    static func defaultStore() -> UserDefaults {
        UserDefaults(suiteName: "harness-mobile.drawer-cache") ?? .standard
    }

    static func load(scope: String,
                     now: Date = Date(),
                     store: UserDefaults = HMDrawerSnapshotCache.defaultStore()) -> [HMDrawerSnapshotEntry] {
        guard let data = store.data(forKey: storageKey),
              let all = try? JSONDecoder().decode([String: [HMDrawerSnapshotEntry]].self, from: data),
              let entries = all[scope] else { return [] }
        return Array(entries.prefix(maxRowsPerScope).map { entry in
            guard entry.status.isTransient, now.timeIntervalSince(entry.capturedAt) > statusTTL else { return entry }
            return HMDrawerSnapshotEntry(id: entry.id,
                                         title: entry.title,
                                         updatedAt: entry.updatedAt,
                                         status: .none,
                                         pinned: entry.pinned,
                                         capturedAt: entry.capturedAt)
        })
    }

    /// 用权威快照覆盖该 scope：被删除/归档的 id 自然剔除。
    static func save(scope: String, entries: [HMDrawerSnapshotEntry], store: UserDefaults = HMDrawerSnapshotCache.defaultStore()) {
        var all: [String: [HMDrawerSnapshotEntry]] = [:]
        if let data = store.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([String: [HMDrawerSnapshotEntry]].self, from: data) {
            all = decoded
        }
        all[scope] = Array(entries.prefix(maxRowsPerScope))
        guard let encoded = try? JSONEncoder().encode(all) else { return }
        store.set(encoded, forKey: storageKey)
    }

    static func clear(scope: String, store: UserDefaults = HMDrawerSnapshotCache.defaultStore()) {
        guard let data = store.data(forKey: storageKey),
              var all = try? JSONDecoder().decode([String: [HMDrawerSnapshotEntry]].self, from: data) else { return }
        all.removeValue(forKey: scope)
        guard let encoded = try? JSONEncoder().encode(all) else { return }
        store.set(encoded, forKey: storageKey)
    }
}
