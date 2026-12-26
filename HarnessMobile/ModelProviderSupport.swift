import Foundation

/// 容量字段（上下文窗口 / 最大输出 token 数）解析、格式化与正数校验。
/// 口径对齐官方 Fish `parseCapacity` / `formatCapacity`：K = 1000，M = 1_000_000。
enum ModelCapacity {
    enum ParseResult: Equatable {
        case empty
        case valid(Int)
        case invalid

        var value: Int? {
            if case .valid(let value) = self { return value }
            return nil
        }
    }

    static func format(_ value: Int) -> String {
        guard value > 0 else { return String(value) }
        if value % 1_000_000 == 0 { return "\(value / 1_000_000)M" }
        if value % 1_000 == 0 { return "\(value / 1_000)K" }
        return String(value)
    }

    /// 空字符串 → `.empty`（不覆盖引擎默认）；支持 `131072` / `256K` / `1M`（小数可用，但最终须为正整数）。
    static func parse(_ text: String) -> ParseResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        guard trimmed.range(of: #"^\d+(?:\.\d+)?[kKmM]?$"#, options: .regularExpression) != nil else {
            return .invalid
        }
        var digits = trimmed
        var multiplier = 1.0
        if let suffix = trimmed.last, "kKmM".contains(suffix) {
            digits = String(trimmed.dropLast())
            multiplier = (suffix == "k" || suffix == "K") ? 1_000 : 1_000_000
        }
        guard let base = Double(digits), base.isFinite else { return .invalid }
        let scaled = base * multiplier
        guard scaled.isFinite, scaled > 0 else { return .invalid }
        let rounded = scaled.rounded()
        guard abs(scaled - rounded) < 1e-6, rounded >= 1, rounded < 9_223_372_036_854_775_808.0 else { return .invalid }
        return .valid(Int(rounded))
    }

    /// 从历史/发现响应里的 JSON 值解析正整数（容忍 NSNumber 与数字字符串；0 / 负数 / 小数 / 非数字为 nil）。
    static func positiveInt(from raw: Any?) -> Int? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let number = raw as? NSNumber {
            let double = number.doubleValue
            guard double.isFinite, double > 0,
                  double < 9_223_372_036_854_775_808.0,
                  double.rounded() == double else { return nil }
            return Int(double)
        }
        if let text = raw as? String {
            if case .valid(let value) = parse(text) { return value }
        }
        return nil
    }
}

/// 推理档位的有序草稿条目：`level` 是导出到 settings 的 key（off/minimal/low/...），
/// `apiValue` 是写成该档位 wire 参数的值；`off` 固定写 NSNull（草稿保存为 nil）。
struct ReasoningEffortDraft: Identifiable, Equatable {
    let id: UUID
    var level: String
    var apiValue: String?

    init(id: UUID = UUID(), level: String, apiValue: String? = nil) {
        self.id = id
        self.level = level
        self.apiValue = apiValue
    }

    static func == (lhs: ReasoningEffortDraft, rhs: ReasoningEffortDraft) -> Bool {
        lhs.level == rhs.level && lhs.apiValue == rhs.apiValue
    }
}

/// 获取模型 RPC 返回的候选模型（只读）。
struct DiscoveredModel: Identifiable, Equatable {
    let id: String
    let name: String?
    let contextWindow: Int?
    let maxTokens: Int?
    let inputModalities: [String]?

    var displayName: String? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return name
    }
}

/// 官方 `settings/describe` 的 `llm-pi-ai` schema 中 `reasoningEfforts` 允许档位解析，
/// 以及协议级推理限制与会话模型行校验（与官方 Fish `reasoningLevelChoices` / `protocolReasoning` / M-08 对齐）。
enum ProviderModelSchema {
    /// 官方当前档位顺序；未知/新增档位排在后面按字母序。
    static let canonicalEffortOrder = ["off", "minimal", "low", "medium", "high", "xhigh", "max"]
    /// schema 暂不可得（老引擎/读取失败）时的完整兜底，不是只三档。
    static let fallbackReasoningLevels = canonicalEffortOrder

    static func orderedEffortKeys(_ keys: [String]) -> [String] {
        let set = Set(keys)
        let known = canonicalEffortOrder.filter { set.contains($0) }
        let unknown = set.subtracting(canonicalEffortOrder).sorted()
        return known + unknown
    }

    /// 从 `settings/describe` 的 namespace `schema` 解析允许档位；失败时返回 canonical 兜底。
    static func reasoningLevels(from schema: Any?) -> [String] {
        guard let parsed = parseReasoningLevels(from: schema), !parsed.isEmpty else {
            return fallbackReasoningLevels
        }
        return orderedEffortKeys(parsed)
    }

    private static func parseReasoningLevels(from schema: Any?) -> [String]? {
        guard let rawSchema = schema as? [String: Any] else { return nil }
        let graph = SchemaGraph(rawSchema)
        guard let node = graph.node(at: ["providers", "\0probe", "models", "0", "reasoningEfforts"]) else {
            return nil
        }
        let dictNode: [String: Any]?
        if (node["type"] as? String) == "dict" {
            dictNode = node
        } else {
            dictNode = graph.list(node).first { ($0["type"] as? String) == "dict" }
        }
        guard let dictNode, let keyNode = graph.resolve(dictNode["sKey"]) else { return nil }
        let levels = graph.list(keyNode).compactMap { $0["value"] as? String }.filter { !$0.isEmpty }
        return levels.isEmpty ? nil : levels
    }

    /// 精简版 schemastery schema 图（`{uid, refs}`）：只负责路径导航、dict/array 内层与 union/intersect 分支。
    private struct SchemaGraph {
        let refs: [String: Any]
        let root: [String: Any]?

        init(_ raw: [String: Any]) {
            let refs = raw["refs"] as? [String: Any] ?? [:]
            self.refs = refs
            self.root = Self.resolveReference(raw["uid"], refs: refs) ?? raw
        }

        private static func referenceKey(_ ref: Any?) -> String? {
            if let number = ref as? NSNumber { return number.stringValue }
            if let text = ref as? String { return text }
            return nil
        }

        private static func resolveReference(_ ref: Any?, refs: [String: Any]) -> [String: Any]? {
            if let key = referenceKey(ref), let node = refs[key] as? [String: Any] { return node }
            if let inline = ref as? [String: Any] { return inline }
            return nil
        }

        func resolve(_ ref: Any?) -> [String: Any]? {
            guard var node = Self.resolveReference(ref, refs: refs) else { return nil }
            var hops = 0
            while let type = node["type"] as? String, type == "lazy" || type == "transform", hops < 8 {
                guard let next = Self.resolveReference(node["inner"], refs: refs) else { break }
                node = next
                hops += 1
            }
            return node
        }

        func list(_ node: [String: Any]) -> [[String: Any]] {
            (node["list"] as? [Any] ?? []).compactMap { resolve($0) }
        }

        func inner(_ node: [String: Any]) -> [String: Any]? {
            resolve(node["inner"])
        }

        func fields(_ node: [String: Any]) -> [(key: String, node: [String: Any])] {
            switch node["type"] as? String ?? "" {
            case "object":
                let dict = node["dict"] as? [String: Any] ?? [:]
                return dict.keys.sorted().compactMap { key in
                    guard let child = resolve(dict[key]) else { return nil }
                    return (key, child)
                }
            case "intersect":
                var seen = Set<String>()
                var result: [(key: String, node: [String: Any])] = []
                for branch in list(node) {
                    let type = branch["type"] as? String ?? ""
                    guard type == "object" || type == "intersect" else { continue }
                    for field in fields(branch) where seen.insert(field.key).inserted {
                        result.append(field)
                    }
                }
                return result
            default:
                return []
            }
        }

        func step(_ node: [String: Any], _ key: String) -> [String: Any]? {
            let type = node["type"] as? String ?? ""
            switch type {
            case "object":
                return fields(node).first(where: { $0.key == key })?.node
            case "intersect":
                if let field = fields(node).first(where: { $0.key == key }) { return field.node }
                for branch in list(node) {
                    let branchType = branch["type"] as? String ?? ""
                    guard branchType != "object" && branchType != "intersect" else { continue }
                    if let found = step(branch, key) { return found }
                }
                return nil
            case "dict", "array":
                return inner(node)
            case "tuple":
                guard let index = Int(key), let elements = node["list"] as? [Any],
                      elements.indices.contains(index) else { return nil }
                return resolve(elements[index])
            case "union":
                for branch in list(node) {
                    if let found = step(branch, key) { return found }
                }
                return nil
            default:
                return nil
            }
        }

        func node(at path: [String]) -> [String: Any]? {
            guard var current = root else { return nil }
            for key in path {
                guard let next = step(current, key) else { return nil }
                current = next
            }
            return current
        }
    }
}

/// 推理档位的协议限制与保存前校验（官方 M-08 语义）。
enum ModelProviderSupport {
    static let geminiProtocol = "google-generative-ai"
    static let geminiLevels = ["minimal", "low", "medium", "high"]
    static let levelsOnlyNotice = "此 API 协议仅接受 minimal、low、medium 和 high 档位，且每个档位的 API 参数值须与档位名称相同。请修改或删除其他档位。"
    static let noNonOffLevelNotice = "至少添加一个 Off 以外的档位；不需要思考请关闭推理等级。"
    static let missingWireNotice = "Off 以外的档位都需要填写 API 参数值，且参数值不能为空字符串。"
    static let duplicateLevelNotice = "档位不能重复，请为每一行选择不同的档位。"
    static let emptyLevelNotice = "档位名称不能为空。"

    /// Gemini 协议只允许 minimal/low/medium/high 且 API 值锁定同名（无 Off）；其它协议允许 schema 全部档位。
    static func protocolReasoning(api: String?, levels: [String]) -> (levels: [String], only: Bool) {
        let trimmed = api?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard trimmed == geminiProtocol else { return (levels, false) }
        let narrowed = levels.filter { geminiLevels.contains($0) }
        return (narrowed.isEmpty ? geminiLevels : narrowed, true)
    }

    /// 返回 nil 表示可保存；关闭推理等级时不做档位校验（保存时由调用方显式写 `false`）。
    static func reasoningError(api: String, efforts: [ReasoningEffortDraft], enabled: Bool) -> String? {
        guard enabled else { return nil }
        let trimmedAPI = api.trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<String>()
        var hasNonOff = false
        for entry in efforts {
            let level = entry.level.trimmingCharacters(in: .whitespacesAndNewlines)
            if level.isEmpty { return emptyLevelNotice }
            if !seen.insert(level).inserted { return duplicateLevelNotice }
            let wire = entry.apiValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedAPI == geminiProtocol {
                if !geminiLevels.contains(level) || wire != level { return levelsOnlyNotice }
                hasNonOff = true
                continue
            }
            if level == "off" { continue }
            hasNonOff = true
            guard let wire, !wire.isEmpty else { return missingWireNotice }
        }
        if !hasNonOff { return noNonOffLevelNotice }
        return nil
    }
}
