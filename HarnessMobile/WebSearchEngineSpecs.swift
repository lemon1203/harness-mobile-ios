import Foundation

/// 手机内置 `dsh-web-search-free` 的五个自建引擎规格（顺序与桌面面板一致）。
enum WebSearchEngineSpecs {
    struct Spec: Identifiable, Equatable {
        let id: String
        let title: String
        let keyField: String
        let supportsFetch: Bool
        let helper: String

        var capabilityBadge: String { supportsFetch ? "搜索 · 抓取" : "仅搜索" }
        var keyPlaceholder: String { "粘贴 \(title) API Key" }
    }

    static let defaultOrder: [String] = ["tinyfish", "keenable", "anysearch", "baidu", "searxng"]

    static let all: [Spec] = [
        Spec(id: "tinyfish", title: "TinyFish", keyField: "tinyfishApiKey",
             supportsFetch: true, helper: "免费搜索 / 抓取"),
        Spec(id: "keenable", title: "Keenable", keyField: "keenableApiKey",
             supportsFetch: true, helper: "每月免费额度"),
        Spec(id: "anysearch", title: "AnySearch", keyField: "anysearchApiKey",
             supportsFetch: true, helper: "每日免费额度"),
        Spec(id: "baidu", title: "Baidu Qianfan", keyField: "baiduApiKey",
             supportsFetch: false, helper: "每日免费额度，以控制台为准"),
        Spec(id: "searxng", title: "SearXNG", keyField: "searxngApiKey",
             supportsFetch: false, helper: "自建实例，免费不限量"),
    ]

    static func spec(_ engine: String) -> Spec? {
        return all.first(where: { $0.id == engine })
    }

    static func title(for engine: String) -> String {
        return spec(engine)?.title ?? engine
    }

    static func keyField(for engine: String) -> String? {
        return spec(engine)?.keyField
    }

    static func keyFieldsByEngine() -> [String: String] {
        var result: [String: String] = [:]
        for item in all { result[item.id] = item.keyField }
        return result
    }

    /// 保留已保存的顺序（含旧版只含 searxng/tinyfish 的配置），按默认顺序补齐缺少的引擎并去重。
    static func normalizedOrder(_ raw: [String]?) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for engine in raw ?? [] where defaultOrder.contains(engine) && seen.insert(engine).inserted {
            result.append(engine)
        }
        for engine in defaultOrder where !seen.contains(engine) {
            result.append(engine)
        }
        return result
    }
}
