import Foundation
import SwiftUI
import UIKit

// MARK: - 轻量 Markdown 解析与渲染
//
// 面向聊天回复的可读性，排版与配色对齐 OpenCode iOS Transcript 的 Markdown：
// - 标题、段落、无序 / 有序 / 任务列表（悬挂缩进 + 层级缩进）、引用、分隔线、围栏代码块、管道表格；
// - 行内粗体 / 斜体 / 删除线 / 行内代码 / 链接交给系统的 AttributedString(markdown:) 解析，
//   再由 HMMarkdownInline 统一套用 HMColor 动态色（行内代码 / 文件名强调色 + 浅底、链接强调色、粗斜体字重）；
// - 流式输出时未闭合的代码围栏按代码块处理，直到收到结束围栏。

enum HMMarkdownTaskState: Equatable {
    case open
    case active
    case done
}

enum HMMarkdownBlock: Equatable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case bullet(level: Int, text: String)
    case ordered(level: Int, marker: String, text: String)
    case task(level: Int, state: HMMarkdownTaskState, text: String)
    case quote(String)
    case code(language: String, content: String)
    case table(header: [String], rows: [[String]])
    case rule
}

// MARK: - 样式令牌（对齐 OpenCode MarkdownStyle / ThemePalette）

enum HMMarkdownStyle {
    /// 列表每级缩进（OpenCode MarkdownStyle.listIndent = 20pt）。
    static let listIndent: CGFloat = 20
    /// 列表标记列与正文列间距（OpenCode listItem HStack spacing = 10pt）。
    static let markerSpacing: CGFloat = 10
    /// 列表标记列最小宽度，尾部对齐（OpenCode marker frame minWidth = 20）。
    static let markerMinWidth: CGFloat = 20
    /// 相邻列表项间距（OpenCode listGap = TranscriptMetrics.clustered = 8pt）。
    static let listGap: CGFloat = HMChatMetrics.clustered
    /// 引用块：左缩进 12pt、竖条 3pt 圆角 1.5pt、上下留白 4pt（OpenCode blockquote）。
    static let quoteLeading: CGFloat = HMChatMetrics.standard
    static let quoteBarWidth: CGFloat = 3
    static let quoteBarCornerRadius: CGFloat = 1.5
    static let quoteVertical: CGFloat = HMChatMetrics.compact
    /// 表格：字号 15pt（subheadline）、列距 20pt（TranscriptMetrics.turn）、行距 10pt、单元格最大宽 220pt。
    static let tableFontSize: CGFloat = 15
    static let tableColumnSpacing: CGFloat = 20
    static let tableRowSpacing: CGFloat = 10
    static let tableCellMaxWidth: CGFloat = 220
    static let tableRuleInset: CGFloat = 6

    /// 链接 / 文件名强调色：OpenCode ThemePalette.link（system 主题 tint：浅 #007AFF / 深 #0A84FF）。
    /// 我们的 HMColor.accent 收敛为墨色（与正文同色），无法表达“文件名颜色不同”，
    /// 所以 Markdown 局部按 OpenCode 实际色值定义动态令牌，不改 Theme.swift。
    static let accent: Color = dynamicColor(light: 0x007AFF, dark: 0x0A84FF)
    /// 行内代码 / 文件名浅底：HMColor.surfaceMuted（浅 #ECECEE / 深 #222225），
    /// 对齐 OpenCode inlineCodeFill（tertiarySystemFill，浅 ≈ #EFEFF0 / 深 ≈ #1C1C1F）。
    static let inlineCodeFill: Color = HMColor.surfaceMuted
    /// 行内代码正文字色（OpenCode strongText：正文 92% 之上取全主色）。
    static let codeText: Color = HMColor.textPrimary
    /// 引用块左侧竖条（OpenCode secondaryText @ 50%）。
    static let quoteBar: Color = HMColor.textSecondary.opacity(0.5)

    private static func dynamicColor(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255.0,
                green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0,
                alpha: 1
            )
        })
    }
}

/// 行内渲染样式：决定基础字重、动态前景色与代码/表格的字体细节。
/// 缓存键只用 rawValue + 字号 + 源文本；所有颜色都是动态 Color，不在缓存里固化。
enum HMMarkdownInlineStyle: Int {
    case body = 0
    case headingBold = 1
    case headingSemibold = 2
    case quote = 3
    case listDone = 4
    case tableHeader = 5
    case tableCell = 6

    var baseWeight: Font.Weight {
        switch self {
        case .headingBold: return .bold
        case .headingSemibold, .tableHeader: return .semibold
        case .body, .quote, .listDone, .tableCell: return .regular
        }
    }

    var baseColor: Color {
        switch self {
        case .body: return HMColor.textPrimary.opacity(HMChatMetrics.bodyTone)
        case .headingBold, .headingSemibold, .tableCell: return HMColor.textPrimary
        case .quote, .listDone, .tableHeader: return HMColor.textSecondary
        }
    }

    var codeColor: Color {
        switch self {
        case .listDone: return HMColor.textSecondary
        case .body, .headingBold, .headingSemibold, .quote, .tableHeader, .tableCell: return HMMarkdownStyle.codeText
        }
    }

    var codeWeight: Font.Weight {
        switch self {
        case .headingBold, .headingSemibold, .tableHeader: return .semibold
        case .body, .quote, .listDone, .tableCell: return .regular
        }
    }

    var monospacedDigits: Bool {
        switch self {
        case .tableHeader, .tableCell: return true
        case .body, .headingBold, .headingSemibold, .quote, .listDone: return false
        }
    }
}

enum HMMarkdownParser {
    static func parse(_ source: String) -> [HMMarkdownBlock] {
        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var blocks: [HMMarkdownBlock] = []
        var paragraphLines: [String] = []
        var listMarker: String?
        var listLevel = 0
        var listIndents: [Int] = []
        var index = 0

        func flushParagraph() {
            guard !paragraphLines.isEmpty else { return }
            let text = paragraphLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            paragraphLines.removeAll(keepingCapacity: true)
            defer { listMarker = nil }
            guard !text.isEmpty else { return }
            guard let marker = listMarker else {
                blocks.append(.paragraph(text))
                return
            }
            // 任务项（`- [ ] ...`、`- [~] ...`、`- [x] ...`）把方框当标记。
            if marker == "•", let task = HMMarkdownParser.taskMarker(text) {
                let rest = String(text.dropFirst(task.marker.count)).trimmingCharacters(in: .whitespaces)
                guard !rest.isEmpty else { return }
                blocks.append(.task(level: listLevel, state: task.state, text: rest))
                return
            }
            if marker == "•" {
                blocks.append(.bullet(level: listLevel, text: text))
            } else {
                blocks.append(.ordered(level: listLevel, marker: marker, text: text))
            }
        }

        // 非缩进的普通块结束当前列表层级；缩进续行仍属于当前列表项。
        func endListHierarchyIfUnindented(_ raw: String) {
            if raw.first != " " && raw.first != "\t" {
                listIndents.removeAll()
            }
        }

        while index < lines.count {
            let raw = lines[index]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushParagraph()
                endListHierarchyIfUnindented(raw)
                let fence = String(trimmed.prefix(3))
                let language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                index += 1
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix(fence) {
                        index += 1
                        break
                    }
                    codeLines.append(lines[index])
                    index += 1
                }
                blocks.append(.code(language: language, content: codeLines.joined(separator: "\n")))
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                index += 1
                continue
            }

            if let heading = headingBlock(trimmed) {
                flushParagraph()
                endListHierarchyIfUnindented(raw)
                blocks.append(heading)
                index += 1
                continue
            }

            if isRule(trimmed) {
                flushParagraph()
                endListHierarchyIfUnindented(raw)
                blocks.append(.rule)
                index += 1
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                endListHierarchyIfUnindented(raw)
                var quoteLines: [String] = []
                while index < lines.count {
                    let line = lines[index].trimmingCharacters(in: .whitespaces)
                    guard line.hasPrefix(">") else { break }
                    var content = line.dropFirst()
                    if content.first == " " { content = content.dropFirst() }
                    quoteLines.append(String(content))
                    index += 1
                }
                let quote = quoteLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !quote.isEmpty { blocks.append(.quote(quote)) }
                continue
            }

            if trimmed.hasPrefix("|"), index + 1 < lines.count,
               isTableSeparator(lines[index + 1].trimmingCharacters(in: .whitespaces)) {
                flushParagraph()
                endListHierarchyIfUnindented(raw)
                let header = splitTableCells(trimmed)
                let columnCount = header.count
                var tableRows: [[String]] = []
                index += 2
                while index < lines.count {
                    let rowLine = lines[index].trimmingCharacters(in: .whitespaces)
                    guard rowLine.hasPrefix("|") else { break }
                    var cells = splitTableCells(rowLine)
                    if cells.count < columnCount {
                        cells.append(contentsOf: Array(repeating: "", count: columnCount - cells.count))
                    } else if cells.count > columnCount {
                        cells = Array(cells.prefix(columnCount))
                    }
                    tableRows.append(cells)
                    index += 1
                }
                if columnCount > 0, !header.allSatisfy({ $0.isEmpty }) {
                    blocks.append(.table(header: header, rows: tableRows))
                }
                continue
            }

            if let item = listItem(trimmed) {
                flushParagraph()
                let indent = leadingIndent(raw)
                while let last = listIndents.last, last > indent { listIndents.removeLast() }
                if listIndents.last != indent { listIndents.append(indent) }
                listLevel = min(listIndents.count - 1, 3)
                listMarker = item.marker
                paragraphLines.append(item.text)
                index += 1
                continue
            }

            endListHierarchyIfUnindented(raw)
            paragraphLines.append(raw)
            index += 1
        }

        flushParagraph()
        return blocks
    }

    private static func headingBlock(_ line: String) -> HMMarkdownBlock? {
        var level = 0
        var cursor = line.startIndex
        while cursor < line.endIndex, line[cursor] == "#", level < 6 {
            level += 1
            cursor = line.index(after: cursor)
        }
        guard level > 0, cursor < line.endIndex, (line[cursor] == " " || line[cursor] == "\t") else { return nil }
        let text = String(line[cursor...]).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return .heading(level: level, text: text)
    }

    private static func isRule(_ line: String) -> Bool {
        let compact = line.filter { $0 != " " && $0 != "\t" }
        guard compact.count >= 3 else { return false }
        guard let first = compact.first, first == "-" || first == "*" || first == "_" else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func listItem(_ line: String) -> (marker: String, text: String)? {
        for prefix in ["- ", "* ", "• ", "+ "] where line.hasPrefix(prefix) {
            let text = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { return ("•", text) }
        }
        if let ordered = orderedText(line) { return (ordered.marker, ordered.text) }
        return nil
    }

    private static func orderedText(_ line: String) -> (marker: String, text: String)? {
        var digits = ""
        var cursor = line.startIndex
        while cursor < line.endIndex, line[cursor].isNumber, digits.count < 3 {
            digits.append(line[cursor])
            cursor = line.index(after: cursor)
        }
        guard !digits.isEmpty, cursor < line.endIndex, line[cursor] == "." || line[cursor] == ")" else { return nil }
        let punctuation = line[cursor]
        let afterMarker = line.index(after: cursor)
        guard afterMarker < line.endIndex, line[afterMarker] == " " else { return nil }
        let text = String(line[afterMarker...]).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (digits + String(punctuation), text)
    }

    /// 前导空格计 1、制表符计 4（与 OpenCode 列表缩进层级规则一致）。
    private static func leadingIndent(_ line: String) -> Int {
        var indent = 0
        for character in line {
            if character == " " {
                indent += 1
            } else if character == "\t" {
                indent += 4
            } else {
                break
            }
        }
        return indent
    }

    private static func taskMarker(_ text: String) -> (marker: String, state: HMMarkdownTaskState)? {
        let lower = text.lowercased()
        if lower.hasPrefix("[ ] ") { return ("[ ]", .open) }
        if lower.hasPrefix("[~] ") { return ("[~]", .active) }
        if lower.hasPrefix("[x] ") { return ("[x]", .done) }
        return nil
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        guard line.hasPrefix("|"), line.contains("-") else { return false }
        return line.allSatisfy { "|-: ".contains($0) }
    }

    /// 管道表格行拆分为单元格：闭合成对的反引号代码段与 `\|` 内的竖线不拆列（对齐 OpenCode splitTableCells）。
    private static func splitTableCells(_ line: String) -> [String] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") else { return [trimmed] }
        let characters = Array(trimmed)
        let count = characters.count
        var index = characters.first == "|" ? 1 : 0
        var cells: [String] = []
        var current = ""
        while index < count {
            let character = characters[index]
            if character == "`" {
                var end = index + 1
                while end < count, characters[end] == "`" { end += 1 }
                let run = end - index
                if let close = nextBacktickRun(run, from: end, in: characters) {
                    current.append(contentsOf: characters[index..<end])
                    var inner = end
                    while inner < close {
                        if characters[inner] == "\\", inner + 1 < close, characters[inner + 1] == "|" {
                            current.append("|")
                            inner += 2
                        } else {
                            current.append(characters[inner])
                            inner += 1
                        }
                    }
                    current.append(contentsOf: characters[close..<(close + run)])
                    index = close + run
                } else {
                    current.append(contentsOf: characters[index..<end])
                    index = end
                }
                continue
            }
            if character == "\\" {
                var end = index
                while end < count, characters[end] == "\\" { end += 1 }
                let run = end - index
                if end < count, characters[end] == "|" {
                    if run.isMultiple(of: 2) {
                        // 偶数个反斜杠：`\\` 成对保留，后面的 `|` 是真实列分隔符。
                        current.append(contentsOf: characters[index..<end])
                        index = end
                    } else {
                        // 奇数个反斜杠：最后一个 `\|` 是转义管道，其余成对保留。
                        current.append(contentsOf: characters[index..<(end - 1)])
                        current.append("|")
                        index = end + 1
                    }
                    continue
                }
                // 其他转义序列原样保留，交给行内 Markdown 解析。
                current.append(contentsOf: characters[index..<end])
                index = end
                continue
            }
            if character == "|" {
                if index == count - 1 { break }
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current.removeAll(keepingCapacity: true)
                index += 1
                continue
            }
            current.append(character)
            index += 1
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func nextBacktickRun(_ run: Int, from start: Int, in characters: [Character]) -> Int? {
        var index = start
        while index < characters.count {
            guard characters[index] == "`" else {
                index += 1
                continue
            }
            var end = index + 1
            while end < characters.count, characters[end] == "`" { end += 1 }
            if end - index == run { return index }
            index = end
        }
        return nil
    }
}

enum HMMarkdownInline {
    private struct RunInfo {
        let range: Range<AttributedString.Index>
        let isCode: Bool
        let isStrong: Bool
        let isEmphasized: Bool
        let isStrikethrough: Bool
        let hasLink: Bool
    }

    // OpenCode AgentFileReference 的可识别文件名 / 后缀子集（自动着色用，不产生链接）。
    private static let fileExtensions: Set<String> = [
        "astro", "bash", "c", "cc", "cfg", "cjs", "clj", "conf", "cpp", "cs", "css", "csv", "cts", "dart",
        "diff", "dockerfile", "env", "erl", "ex", "exs", "fish", "go", "gql", "gradle", "graphql", "h", "hpp",
        "hs", "htm", "html", "ini", "java", "jl", "js", "json", "jsonc", "jsonl", "jsx", "kt", "kts", "less",
        "lock", "log", "lua", "m", "markdown", "md", "mdx", "mjs", "ml", "mm", "mts", "nix", "patch", "php",
        "pl", "plist", "properties", "proto", "ps1", "py", "r", "rb", "rs", "sass", "scala", "scss", "sh",
        "sql", "svelte", "swift", "tf", "toml", "ts", "tsv", "tsx", "txt", "vue", "xml", "yaml", "yml", "zig", "zsh",
        "avi", "m4v", "mkv", "mov", "mp4", "ogv", "webm", "aac", "aif", "aiff", "caf", "flac", "m4a", "mp3",
        "oga", "ogg", "opus", "wav", "weba", "bmp", "gif", "heic", "ico", "jpeg", "jpg", "png", "svg", "tif",
        "tiff", "webp", "doc", "docx", "epub", "key", "numbers", "pages", "pdf", "ppt", "pptx", "rtf", "xls",
        "xlsx", "zip"
    ]
    private static let knownFileNames: Set<String> = [
        "brewfile", "changelog", "codeowners", "containerfile", "dockerfile", "gemfile", "justfile", "license",
        "makefile", "podfile", "procfile", "readme", "vagrantfile"
    ]
    private static let memberLikeExtensions: Set<String> = ["env", "json", "lock", "log", "map"]
    private static let forbiddenFileCharacters = CharacterSet(charactersIn: " \t\n\r()[]{}*+=<>|&^\"';,$`")

    /// 把一段行内 Markdown 解析成 AttributedString；解析失败时退回纯文本。
    /// `fontSize` 来自设置里的会话字号（标准 = 17pt 正文）；`style` 决定基准字重与动态色 token。
    static func attributed(_ text: String, fontSize: CGFloat, style: HMMarkdownInlineStyle = .body) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var result = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        let codeSize = max(11, fontSize * 0.92)
        let baseWeight = style.baseWeight
        let baseColor = style.baseColor
        let codeColor = style.codeColor
        let codeWeight = style.codeWeight
        let monospacedDigits = style.monospacedDigits
        // 先收集范围再修改，避免在遍历 runs 时修改同一个 AttributedString。
        let runs: [RunInfo] = result.runs.map { run in
            let intent = run.inlinePresentationIntent ?? []
            return RunInfo(
                range: run.range,
                isCode: intent.contains(.code),
                isStrong: intent.contains(.stronglyEmphasized),
                isEmphasized: intent.contains(.emphasized),
                isStrikethrough: intent.contains(.strikethrough),
                hasLink: run.link != nil
            )
        }
        for run in runs {
            let range = run.range
            if run.isCode {
                let isFile = run.hasLink || looksLikeFileReference(String(result[range].characters))
                result[range].font = Font.system(
                    size: codeSize,
                    weight: run.isStrong ? .bold : codeWeight,
                    design: .monospaced
                )
                result[range].foregroundColor = isFile ? HMMarkdownStyle.accent : codeColor
                result[range].backgroundColor = HMMarkdownStyle.inlineCodeFill
                if run.isStrikethrough { result[range].strikethroughStyle = .single }
                continue
            }
            var font = Font.system(size: fontSize, weight: run.isStrong ? .bold : baseWeight)
            if monospacedDigits { font = font.monospacedDigit() }
            if run.isEmphasized { font = font.italic() }
            result[range].font = font
            // 正文粗体取全主色（OpenCode：正文 92% 上让 bold 更醒目）；其余样式保持各自基准色。
            let strongColor: Color
            switch style {
            case .body:
                strongColor = HMColor.textPrimary
            case .headingBold, .headingSemibold, .quote, .listDone, .tableHeader, .tableCell:
                strongColor = baseColor
            }
            result[range].foregroundColor = run.hasLink ? HMMarkdownStyle.accent : (run.isStrong ? strongColor : baseColor)
            if run.isStrikethrough { result[range].strikethroughStyle = .single }
        }
        return result
    }

    /// 对齐 OpenCode AgentFileReference.fromInlineCode：行内代码看起来像真实文件路径才着色为强调色。
    private static func looksLikeFileReference(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard (2...512).contains(text.count) else { return false }
        guard !text.contains("://") else { return false }
        guard text.rangeOfCharacter(from: forbiddenFileCharacters) == nil else { return false }
        guard !text.hasPrefix("-"), !text.hasPrefix("@") else { return false }
        var path = text
        if let colon = path.lastIndex(of: ":") {
            let suffix = path[path.index(after: colon)...]
            if !suffix.isEmpty, suffix.allSatisfy({ $0.isNumber }) {
                path = String(path[..<colon])
            }
        }
        guard !path.isEmpty, !path.hasSuffix("/") else { return false }
        let name: String
        if let slash = path.lastIndex(of: "/") {
            name = String(path[path.index(after: slash)...])
        } else {
            name = path
        }
        guard !name.isEmpty else { return false }
        let lower = name.lowercased()
        if knownFileNames.contains(lower) { return true }
        var ext = ""
        if let dot = lower.lastIndex(of: "."), dot != lower.startIndex {
            ext = String(lower[lower.index(after: dot)...])
        }
        guard fileExtensions.contains(ext) else { return false }
        // 裸 `Type.member` 这类成员访问保持普通代码（有路径分隔符或首字母非大写时放行）。
        if !path.contains("/"), let first = name.first, first.isUppercase, memberLikeExtensions.contains(ext) {
            return false
        }
        return true
    }
}

final class HMMarkdownBlockCacheBox {
    let blocks: [HMMarkdownBlock]

    init(blocks: [HMMarkdownBlock]) {
        self.blocks = blocks
    }
}

/// Markdown 块解析缓存：`HMMarkdownParser.parse` 的输出只由源文本决定（纯函数），
/// 用源文本作 key 即可保证命中结果与直接 parse 完全一致。
/// NSCache 自带线程安全并在收到内存警告时自动逐出；另限制条数与源字节总成本。
final class HMMarkdownBlockCache: @unchecked Sendable {
    static let shared = HMMarkdownBlockCache()

    private let cache = NSCache<NSString, HMMarkdownBlockCacheBox>()

    private init() {
        cache.countLimit = 2048
        cache.totalCostLimit = 2 * 1024 * 1024
    }

    func blocks(for text: String) -> [HMMarkdownBlock] {
        let key = text as NSString
        if let hit = cache.object(forKey: key) {
            return hit.blocks
        }
        let parsed = HMMarkdownParser.parse(text)
        cache.setObject(HMMarkdownBlockCacheBox(blocks: parsed), forKey: key, cost: text.utf8.count)
        return parsed
    }
}

final class HMMarkdownInlineCacheBox {
    let attributed: AttributedString

    init(attributed: AttributedString) {
        self.attributed = attributed
    }
}

/// 块级行内 Markdown 渲染缓存：键 = 样式 rawValue + 字号 bitPattern + 源字符串。
/// 样式决定基准字重、前景色 token、代码 / 文件名的强调色与浅底；这些颜色均为 `HMColor` /
/// 动态 `UIColor` 令牌（渲染时按 trait 解析），浅 / 深色切换与现算结果一致，不在缓存里固化。
/// NSCache 线程安全、内存警告自动逐出，并限制条数与近似源字节总成本。
final class HMMarkdownInlineCache: @unchecked Sendable {
    static let shared = HMMarkdownInlineCache()

    private let cache = NSCache<NSString, HMMarkdownInlineCacheBox>()

    private init() {
        cache.countLimit = 4096
        cache.totalCostLimit = 4 * 1024 * 1024
    }

    func attributed(source: String, fontSize: CGFloat, style: HMMarkdownInlineStyle) -> AttributedString {
        let key = "\(style.rawValue)|\(Double(fontSize).bitPattern)|\(source)" as NSString
        if let hit = cache.object(forKey: key) {
            return hit.attributed
        }
        let value = HMMarkdownInline.attributed(source, fontSize: fontSize, style: style)
        cache.setObject(HMMarkdownInlineCacheBox(attributed: value), forKey: key, cost: source.utf8.count + 64)
        return value
    }
}

// MARK: - 渲染视图

struct HMMarkdownText: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let text: String
    /// 流式参数：仅最后一段 prose 启用「尾行 hold + glyph 前沿揭示」，新到达块做一次性淡入；
    /// 其余情况（历史 / 已完成）完全走原路径，零额外时钟与渲染开销。
    var isStreaming: Bool = false
    /// 消息 / 文本身份：变化时揭示前沿立即对齐全文（不重播旧动画）。缺省空串由视图身份保证隔离。
    var revealID: String = ""
    /// 解析结果缓存：只在文本真正变化时重新解析；父视图（例如流式输出时的 ChatView）重绘时，
    /// 历史消息不会在每次 token 到达时被重复解析/重新排版，保证长会话 VStack 渲染仍然轻量。
    @State private var blocks: [HMMarkdownBlock]
    /// 流式块级到达记录（引用语义）：只在 isStreaming 时把首次出现的渲染项标为「到达」。
    @State private var arrivals = HMStreamArrivalTracker()

    /// 尾行 hold：6 组 ZWSP + WORD JOINER（零宽）。只追加在最终渲染串尾部，
    /// 不改写 `text` 原文、不进解析 / 行内缓存键（缓存仍按原块源文本）。
    static let lineHoldText = String(repeating: "\u{200B}\u{2060}", count: 6)
    /// 可见字符数扣减量：由 `lineHoldText` 推导（6 组 × 2 个零宽字符 = 12 个 grapheme），不手写常量。
    static let lineHoldCharacterCount = HMMarkdownText.lineHoldText.count

    init(text: String, isStreaming: Bool = false, revealID: String = "") {
        self.text = text
        self.isStreaming = isStreaming
        self.revealID = revealID
        _blocks = State(initialValue: HMMarkdownBlockCache.shared.blocks(for: text))
    }

    private var bodySize: CGFloat { HMChatMetrics.scaled(HMChatMetrics.bodySize, by: settings.chatFontScale) }

    private enum RenderItemKind: String {
        case prose, list, quote, table, code, rule
    }

    /// 连续段落/标题合并成一个可选择的 Text；列表、引用、表格、代码块与分隔线各自成块，
    /// 以便列表用“标记列 + 正文列”实现悬挂缩进（对齐 OpenCode 的结构化行视图）。
    private enum RenderItem {
        case prose([HMMarkdownBlock])
        case list([HMMarkdownBlock])
        case quote(String)
        case table(header: [String], rows: [[String]])
        case code(language: String, content: String)
        case rule

        var kind: RenderItemKind {
            switch self {
            case .prose: return .prose
            case .list: return .list
            case .quote: return .quote
            case .table: return .table
            case .code: return .code
            case .rule: return .rule
            }
        }

        var isProse: Bool {
            if case .prose = self { return true }
            return false
        }
    }

    /// 渲染项身份 = 种类 + 首块在 `blocks` 中的下标：流式追加只改变最后一项的内容，
    /// 已存在项的 id 不变（替代原先 `ForEach(0..<items.count)` 的 index 身份，避免重挂载 / 丢状态）。
    private struct RenderEntry: Identifiable {
        let id: String
        let item: RenderItem
    }

    private var renderItems: [RenderEntry] {
        var items: [RenderEntry] = []
        var prose: [HMMarkdownBlock] = []
        var proseStart = 0
        var list: [HMMarkdownBlock] = []
        var listStart = 0
        func append(_ item: RenderItem, firstBlock: Int) {
            items.append(RenderEntry(id: "\(item.kind.rawValue)-\(firstBlock)", item: item))
        }
        func flushProse() {
            guard !prose.isEmpty else { return }
            append(.prose(prose), firstBlock: proseStart)
            prose.removeAll(keepingCapacity: true)
        }
        func flushList() {
            guard !list.isEmpty else { return }
            append(.list(list), firstBlock: listStart)
            list.removeAll(keepingCapacity: true)
        }
        for (index, block) in blocks.enumerated() {
            switch block {
            case .paragraph(_), .heading(_, _):
                flushList()
                if prose.isEmpty { proseStart = index }
                prose.append(block)
            case .bullet(_, _), .ordered(_, _, _), .task(_, _, _):
                flushProse()
                if list.isEmpty { listStart = index }
                list.append(block)
            case .quote(let content):
                flushProse()
                flushList()
                append(.quote(content), firstBlock: index)
            case .table(let header, let rows):
                flushProse()
                flushList()
                append(.table(header: header, rows: rows), firstBlock: index)
            case .code(let language, let content):
                flushProse()
                flushList()
                append(.code(language: language, content: content), firstBlock: index)
            case .rule:
                flushProse()
                flushList()
                append(.rule, firstBlock: index)
            }
        }
        flushProse()
        flushList()
        return items
    }

    var body: some View {
        let items = renderItems
        // 只有「流式消息的最后一段 prose」做 glyph 前沿揭示；它即使后面已经开始出现
        // 代码块 / 列表，也继续把自己的前沿放完（不因结构变化整段弹出）。
        let streamingProseID: String? = isStreaming ? items.last(where: { $0.item.isProse })?.id : nil
        VStack(alignment: .leading, spacing: HMChatMetrics.paragraphGap) {
            ForEach(items) { entry in
                HMBlockArrivalFade(arriving: arrivals.arrive(entry.id, streaming: isStreaming),
                                   reduceMotion: reduceMotion) {
                    itemView(entry.item, streamingProse: entry.id == streamingProseID)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(HMMarkdownStyle.accent)
        .textSelection(.enabled)
        .onChange(of: text) { newValue in
            blocks = HMMarkdownBlockCache.shared.blocks(for: newValue)
        }
        .onChange(of: isStreaming) { _, streaming in
            if !streaming { arrivals.reset() }
        }
    }

    @ViewBuilder
    private func itemView(_ item: RenderItem, streamingProse: Bool) -> some View {
        switch item {
        case .prose(let textBlocks):
            // 单个 Text 承载整段连续文本：SwiftUI 的 `.textSelection(.enabled)` 只能在同一个
            // Text 内跨行拖动选择；原先每块/每行独立 Text 会把选区截断在单行或单块。
            proseView(textBlocks, streamingProse: streamingProse)
        case .list(let listBlocks):
            VStack(alignment: .leading, spacing: HMMarkdownStyle.listGap) {
                ForEach(0..<listBlocks.count, id: \.self) { rowIndex in
                    HMMarkdownListRow(block: listBlocks[rowIndex], scale: settings.chatFontScale)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .quote(let content):
            HMMarkdownQuoteView(content: content, scale: settings.chatFontScale)
        case .table(let header, let rows):
            HMMarkdownTableBlockView(header: header, rows: rows, scale: settings.chatFontScale)
        case .code(let language, let content):
            HMCodeBlockView(language: language, content: content)
        case .rule:
            HMDivider()
                .padding(.vertical, HMChatMetrics.compact)
        }
    }

    /// 最后一段 prose：流式时走 glyph 前沿揭示（全文照常布局，只改绘制）；其余走原 Text 路径。
    @ViewBuilder
    private func proseView(_ textBlocks: [HMMarkdownBlock], streamingProse: Bool) -> some View {
        let attributed = combinedAttributed(textBlocks, holdsLines: streamingProse)
        if streamingProse {
            HMStreamRevealProse(text: streamingChunkedText(attributed),
                                visibleCount: max(0, attributed.characters.count - Self.lineHoldCharacterCount),
                                revealID: revealID,
                                lineSpacing: HMChatMetrics.bodyLineSpacing(scale: settings.chatFontScale),
                                reduceMotion: reduceMotion)
        } else {
            Text(attributed)
                .lineSpacing(HMChatMetrics.bodyLineSpacing(scale: settings.chatFontScale))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 流式 prose 的 Text：把完整 AttributedString 按 `chunkSize` 个字符切成带自定义
    /// `TextAttribute` 的片段，再平衡拼接成一个 Text。
    /// 目的：让 `TextRenderer` 看到的 run 以 ≤ chunkSize 字符为界 —— 已揭示的 run 一次 `draw(run)`，
    /// 只有前沿所在的小 run 逐 slice 绘制，避免长段落每帧 O(已揭示字符数) 次逐字绘制。
    /// 文本内容与排版属性（字体 / 颜色 / 行内代码底 / 链接）原样保留，零宽 hold 也在末尾。
    private func streamingChunkedText(_ attributed: AttributedString, chunkSize: Int = 32) -> Text {
        let characters = attributed.characters
        guard !characters.isEmpty else { return Text(verbatim: "") }
        var parts: [Text] = []
        parts.reserveCapacity(characters.count / chunkSize + 1)
        var cursor = characters.startIndex
        var chunk = 0
        while cursor < characters.endIndex {
            let next = characters.index(cursor, offsetBy: chunkSize, limitedBy: characters.endIndex) ?? characters.endIndex
            parts.append(Text(AttributedString(attributed[cursor..<next]))
                .customAttribute(HMStreamRevealChunk(index: chunk)))
            cursor = next
            chunk += 1
        }
        return Self.concatenatedText(parts)
    }

    /// 平衡拼接 Text 片段（两两合并）。SwiftUI 的 Text 拼接是嵌套解析的：逐个折叠会形成与片段数
    /// 同深的链，长回复可能压爆主线程 1MB 栈（对齐 OpenCode `Text.concatenated` 的修复）；
    /// 两两合并后深度为 log2(片段数)。
    private static func concatenatedText(_ parts: [Text]) -> Text {
        guard !parts.isEmpty else { return Text(verbatim: "") }
        var level = parts
        while level.count > 1 {
            var next: [Text] = []
            next.reserveCapacity((level.count + 1) / 2)
            var index = level.startIndex
            while index < level.endIndex {
                let after = level.index(after: index)
                if after < level.endIndex {
                    next.append(Text("\(level[index])\(level[after])"))
                } else {
                    next.append(level[index])
                }
                index = level.index(index, offsetBy: 2, limitedBy: level.endIndex) ?? level.endIndex
            }
            level = next
        }
        return level[0]
    }

    /// 把连续的段落/标题拼成单个 AttributedString，保留标题字号/字重与行内粗体、斜体、
    /// 删除线、行内代码（含文件名强调色 + 浅底）与链接样式。
    /// `holdsLines` 只在流式最后 prose 为 true：尾部追加零宽 hold 稳定尾行折行（只影响渲染）。
    private func combinedAttributed(_ textBlocks: [HMMarkdownBlock], holdsLines: Bool = false) -> AttributedString {
        var result = AttributedString()
        for (index, block) in textBlocks.enumerated() {
            if index > 0 {
                var separator = AttributedString("\n\n")
                separator.font = HMChatMetrics.bodyFont(scale: settings.chatFontScale)
                result.append(separator)
            }
            switch block {
            case .paragraph(let content):
                result.append(HMMarkdownInlineCache.shared.attributed(
                    source: content, fontSize: bodySize, style: .body))
            case .heading(let level, let content):
                result.append(HMMarkdownInlineCache.shared.attributed(
                    source: content, fontSize: headingSize(level), style: headingStyle(level)))
            case .bullet(_, _), .ordered(_, _, _), .task(_, _, _), .quote(_),
                 .code(_, _), .table(_, _), .rule:
                continue
            }
        }
        if holdsLines {
            // hold 必须显式用正文同一字体：不设字体时 Text 会退回环境默认 `.body`（17pt 且随 Dynamic Type
            // 缩放），小号字号（chatFontScale 0.92 → 正文 15.64pt）或大号 Dynamic Type 下 hold 会比正文高，
            // 流式尾行被撑高、完成帧移除 hold 后回落。零宽字符不影响字形，只对齐行高度量。
            var hold = AttributedString(Self.lineHoldText)
            hold.font = HMChatMetrics.bodyFont(scale: settings.chatFontScale)
            result.append(hold)
        }
        return result
    }

    private func headingStyle(_ level: Int) -> HMMarkdownInlineStyle {
        level == 1 ? .headingBold : .headingSemibold
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return HMChatMetrics.scaled(HMChatMetrics.h1Size, by: settings.chatFontScale)
        case 2: return HMChatMetrics.scaled(HMChatMetrics.h2Size, by: settings.chatFontScale)
        case 3: return HMChatMetrics.scaled(HMChatMetrics.h3Size, by: settings.chatFontScale)
        default: return bodySize
        }
    }
}

/// 列表行：固定宽度的标记列 + 正文列，换行后与正文起点对齐（悬挂缩进）；
/// 每级再按 `HMMarkdownStyle.listIndent`（20pt）缩进（对齐 OpenCode MarkdownBlockView.listItem）。
struct HMMarkdownListRow: View {
    let block: HMMarkdownBlock
    let scale: CGFloat

    private var fontSize: CGFloat { HMChatMetrics.scaled(HMChatMetrics.bodySize, by: scale) }
    private var bodyFont: Font { Font.system(size: fontSize) }
    private var numberFont: Font { Font.system(size: HMChatMetrics.scaled(13, by: scale)).monospacedDigit() }

    var body: some View {
        switch block {
        case .bullet(let level, let text):
            row(level: level, marker: Text("•"), markerFont: bodyFont, markerColor: HMColor.textSecondary,
                content: content(text, style: .body))
        case .ordered(let level, let marker, let text):
            row(level: level, marker: Text(marker), markerFont: numberFont, markerColor: HMColor.textSecondary,
                content: content(text, style: .body))
        case .task(let level, let state, let text):
            row(level: level, marker: Image(systemName: taskSymbol(state)), markerFont: bodyFont,
                markerColor: state == .active ? HMMarkdownStyle.accent : HMColor.textSecondary,
                content: content(text, style: state == .done ? .listDone : .body))
        default:
            EmptyView()
        }
    }

    private func row<Marker: View>(
        level: Int,
        marker: Marker,
        markerFont: Font,
        markerColor: Color,
        content: AttributedString
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HMMarkdownStyle.markerSpacing) {
            marker
                .font(markerFont)
                .foregroundStyle(markerColor)
                .frame(minWidth: HMMarkdownStyle.markerMinWidth, alignment: .trailing)
            Text(content)
                .lineSpacing(HMChatMetrics.bodyLineSpacing(scale: scale))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, CGFloat(level) * HMMarkdownStyle.listIndent)
    }

    private func content(_ text: String, style: HMMarkdownInlineStyle) -> AttributedString {
        HMMarkdownInlineCache.shared.attributed(source: text, fontSize: fontSize, style: style)
    }

    private func taskSymbol(_ state: HMMarkdownTaskState) -> String {
        switch state {
        case .open: return "square"
        case .active: return "dot.square"
        case .done: return "checkmark.square.fill"
        }
    }
}

/// 引用块：左侧 3pt 半透明竖条 + 12pt 缩进 + 4pt 上下留白（对齐 OpenCode MarkdownBlockView.blockquote）。
struct HMMarkdownQuoteView: View {
    let content: String
    let scale: CGFloat

    private var fontSize: CGFloat { HMChatMetrics.scaled(HMChatMetrics.bodySize, by: scale) }

    var body: some View {
        Text(HMMarkdownInlineCache.shared.attributed(source: content, fontSize: fontSize, style: .quote))
            .lineSpacing(HMChatMetrics.bodyLineSpacing(scale: scale))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, HMMarkdownStyle.quoteLeading)
            .padding(.vertical, HMMarkdownStyle.quoteVertical)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: HMMarkdownStyle.quoteBarCornerRadius, style: .continuous)
                    .fill(HMMarkdownStyle.quoteBar)
                    .frame(width: HMMarkdownStyle.quoteBarWidth)
            }
    }
}

/// 管道表格：横向可滚动 Grid，表头半粗次要色、正文 15pt 等宽数字，行下细分隔线；
/// 单元格最大宽 220pt 换行（对齐 OpenCode MarkdownTable / MarkdownBand）。
struct HMMarkdownTableBlockView: View {
    let header: [String]
    let rows: [[String]]
    let scale: CGFloat

    private var fontSize: CGFloat { HMChatMetrics.scaled(HMMarkdownStyle.tableFontSize, by: scale) }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(
                alignment: .topLeading,
                horizontalSpacing: HMMarkdownStyle.tableColumnSpacing,
                verticalSpacing: HMMarkdownStyle.tableRowSpacing
            ) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { entry in
                        cell(entry.element, style: .tableHeader, showsRule: true)
                    }
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { entry in
                    GridRow {
                        ForEach(Array(entry.element.enumerated()), id: \.offset) { cellEntry in
                            cell(
                                cellEntry.element,
                                style: .tableCell,
                                showsRule: entry.offset < rows.count - 1
                            )
                        }
                    }
                }
            }
            .padding(HMChatMetrics.codePadding)
        }
        .background(HMColor.codeSurface, in: RoundedRectangle(cornerRadius: HMChatMetrics.cardCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: HMChatMetrics.cardCornerRadius, style: .continuous)
                .strokeBorder(HMColor.hairline, lineWidth: 0.8)
        )
    }

    private func cell(_ text: String, style: HMMarkdownInlineStyle, showsRule: Bool) -> some View {
        return Text(HMMarkdownInlineCache.shared.attributed(source: text, fontSize: fontSize, style: style))
            .lineSpacing(HMChatMetrics.codeLineSpacing(scale: scale))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: HMMarkdownStyle.tableCellMaxWidth, alignment: .leading)
            .padding(.bottom, showsRule ? HMMarkdownStyle.tableRuleInset : 0)
            .overlay(alignment: .bottom) {
                if showsRule {
                    Rectangle()
                        .fill(HMColor.hairline)
                        .frame(height: 0.5)
                }
            }
    }
}

/// 代码块：顶部语言标签 + 复制按钮，正文等宽可横向滚动、可选中。
struct HMCodeBlockView: View {
    @EnvironmentObject private var settings: AppSettings
    let language: String
    let content: String
    @State private var copied = false

    private var label: String {
        let trimmed = language.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "代码" : trimmed.uppercased()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Text(label)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button {
                    copy()
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(copied ? HMColor.success : HMColor.textSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HMScaleButtonStyle())
                .accessibilityLabel(copied ? "已复制代码" : "复制代码")
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .padding(.vertical, 0)
            .frame(minHeight: 44)

            HMDivider()

            ScrollView(.horizontal, showsIndicators: false) {
                Text(content.isEmpty ? " " : content)
                    .font(HMChatMetrics.codeFont(scale: settings.chatFontScale))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineSpacing(HMChatMetrics.codeLineSpacing(scale: settings.chatFontScale))
                    .textSelection(.enabled)
                    .padding(HMChatMetrics.codePadding)
                    .fixedSize(horizontal: true, vertical: true)
            }
        }
        .background(HMColor.codeSurface, in: RoundedRectangle(cornerRadius: HMChatMetrics.cardCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: HMChatMetrics.cardCornerRadius, style: .continuous)
                .strokeBorder(HMColor.hairline, lineWidth: 0.8)
        )
    }

    private func copy() {
        UIPasteboard.general.string = content
        HMHaptics.success()
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copied = false
        }
    }
}
