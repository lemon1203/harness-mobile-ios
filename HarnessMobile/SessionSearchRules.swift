import Foundation

/// 本地元数据作用域：本机 `local`，远程按电脑 `remote:<profileID>`；标签和置顶项目都按作用域隔离。
enum SessionLocalScope {
    static let local = "local"
    static let ungroupedWorkspaceID = "__ungrouped__"
    static let orphanGroupID = "__orphan__"

    static func remote(profileID: UUID) -> String {
        "remote:\(profileID.uuidString)"
    }

    /// 仅真实工作区可置顶；未分组/孤儿组永远不参与。
    static func isPinnableWorkspaceID(_ id: String) -> Bool {
        !id.isEmpty && id != ungroupedWorkspaceID && id != orphanGroupID
    }
}

/// 本地标签解析：逗号（中英文）或空白分隔，去前导 `#`、去空、去重（不区分大小写）、保留顺序。
enum SessionTagRules {
    static let maxCount = 6

    static func parse(_ rawInput: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，").union(.whitespacesAndNewlines)
        return normalize(rawInput.components(separatedBy: separators))
    }

    static func normalize(_ rawTags: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in rawTags {
            let tag = cleaned(raw)
            guard !tag.isEmpty else { continue }
            let key = tag.lowercased()
            guard seen.insert(key).inserted else { continue }
            result.append(tag)
        }
        return result
    }

    private static func cleaned(_ raw: String) -> String {
        var tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while tag.hasPrefix("#") {
            tag.removeFirst()
            tag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return tag
    }
}

/// 根列表统一搜索解析：
/// - `#标签` token = 精确标签筛选（不区分大小写，多个为 AND），单独 `#` 忽略；
/// - 其余普通词 = 标题/预览/工作区标题/本地标签 contains（词间 AND）。
struct SessionSearchQuery: Equatable {
    let requiredTags: [String]
    let freeTerms: [String]

    var isEmpty: Bool { requiredTags.isEmpty && freeTerms.isEmpty }
    var hasTagFilter: Bool { !requiredTags.isEmpty }

    init(rawQuery: String) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var tags: [String] = []
        var terms: [String] = []
        if !trimmed.isEmpty {
            var seenTags = Set<String>()
            var seenTerms = Set<String>()
            for token in trimmed.split(whereSeparator: { $0.isWhitespace }) {
                let text = String(token)
                if text.hasPrefix("#") {
                    var name = text
                    while name.hasPrefix("#") { name.removeFirst() }
                    name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { continue }
                    let key = name.lowercased()
                    if seenTags.insert(key).inserted { tags.append(name) }
                } else {
                    let key = text.lowercased()
                    if seenTerms.insert(key).inserted { terms.append(text) }
                }
            }
        }
        requiredTags = tags
        freeTerms = terms
    }

    func matches(title: String,
                 preview: String? = nil,
                 workspaceTitle: String? = nil,
                 tags: [String]) -> Bool {
        for required in requiredTags {
            guard tags.contains(where: { $0.lowercased() == required.lowercased() }) else {
                return false
            }
        }
        guard !freeTerms.isEmpty else { return true }
        let fields = [title, preview ?? "", workspaceTitle ?? ""] + tags
        for term in freeTerms {
            guard fields.contains(where: { $0.localizedCaseInsensitiveContains(term) }) else {
                return false
            }
        }
        return true
    }
}
