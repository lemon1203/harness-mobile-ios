import Foundation

// HMMarkdownParser.swift — Markdown 块解析纯函数：确定性状态机 + 等价检查点/增量续解析 + 首帧解析策略（Foundation-only，可 unhosted XCTest）

/// 任务列表项状态（`- [ ]` / `- [~]` / `- [x]`）。
enum HMMarkdownTaskState: Equatable, Sendable {
    case open
    case active
    case done
}

/// 块级解析结果（纯值类型，可跨线程传递）。
enum HMMarkdownBlock: Equatable, Sendable {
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

/// 续解析检查点（build 130 B3）：Markdown 块解析是逐行确定性状态机；只在「顶层循环起点且当前段落已 flush」
/// 的行记录状态。之后只要新文本仍以旧文本开头（追加增长），就从该行只重解析尾段：
/// - `lineIndex`：检查点行下标（归一化后的行，0 基）；
/// - `utf8Offset`：该行起点在旧归一化文本中的 UTF-8 偏移（旧文本的前缀块只依赖它之前的行）；
/// - `blocks`：该行之前已确定的块（前缀，直接复用）；
/// - `listIndents` / `listLevel`：解析器跨块状态（列表缩进栈与当前层级，空行不会清列表层级）。
///
/// 检查点行要求「本行之后至少还有一行」（index == 0 或 index < lines.count - 1）：末行可能被追加改写，
/// 若上一块只由末行内容隐式截断（连续引用 / 表格行 / 未闭合围栏），末行改写后会与前缀块合并，
/// 此时不能把前缀块当作已确定。未闭合段落/列表项/围栏/表格/引用一律回退到上一个安全边界重解析。
struct HMMarkdownParseCheckpoint: Equatable, Sendable {
    let lineIndex: Int
    let utf8Offset: Int
    let blocks: [HMMarkdownBlock]
    let listIndents: [Int]
    let listLevel: Int

    static let initial = HMMarkdownParseCheckpoint(
        lineIndex: 0, utf8Offset: 0, blocks: [], listIndents: [], listLevel: 0)
}

/// 解析结果：完整块 + 最新检查点（供下一次追加文本续解析）。
struct HMMarkdownParseResult: Equatable, Sendable {
    let blocks: [HMMarkdownBlock]
    let checkpoint: HMMarkdownParseCheckpoint
}

/// 增量前驱匹配结果（build 130 P2-B）：由 HMMarkdownBlockCache 给出，用于区分「可只解析尾段」与「无前缀收益」。
/// - `none`：最近没有「非空 source 且是本文本精确 UTF-8 字节前缀」的记录（空记录忽略；NFC/NFD 字节不同不算前缀）；
/// - `initial`：前缀记录命中，但检查点仍是初始态（lineIndex == 0）→ 续解析等于整段（无前缀收益），
///   不构成「可增量」；非流式冷长文本仍走后台，流式 / 短文本同步整段；
/// - `resumable`：检查点有实际前缀收益（lineIndex > 0）→ 同步只重解析尾段。
enum HMMarkdownIncrementalMatch: Equatable, Sendable {
    case none
    case initial
    case resumable
}

/// 首帧解析策略（P0-C）：缓存命中 / 有收益的增量续解析一律同步；其余按大小 / 流式状态分流：
/// 冷文本（无缓存、无可续前驱）不超过上限、或流式 + 仅有初始检查点前缀记录 → 主线程同步整段；
/// 冷长文本（非流式，或无前缀记录的流式冷长文本）→ 视图先轻量占位、后台解析（parseInBackground）。
enum HMMarkdownTextPolicy {
    /// 冷文本同步整段解析的文本上限（UTF-8 字节）：首屏常见的短消息 / 短回复保持零延迟即时。
    static let synchronousColdParseLimit = 3_000

    enum ParseMode: Equatable, Sendable {
        /// 全文缓存命中：同步返回。
        case cached
        /// 最近记录的检查点有实际前缀收益（追加增长）：同步只解析新增尾段。
        case incremental
        /// 同步整段：短文本；或流式 + 仅有初始检查点的前缀记录（保证新文本当期进入揭示计划）。
        case synchronousFull
        /// 冷文本且超过同步上限：先轻量占位，后台解析完成后回主线程更新。
        case background
    }

    /// 解析时机决策（纯函数）：
    /// - 缓存命中 → 同步；
    /// - 有收益的增量前驱（`.resumable`：精确 UTF-8 字节前缀 + 检查点 lineIndex > 0）→ 同步只解析尾段；
    /// - 仅初始检查点前缀记录（`.initial`，续解析等于整段、无收益）：流式 → 同步整段（当期进入揭示计划 /
    ///   打字机不停），非流式 → 按冷文本大小分流（冷长文本回退 `.background`，不绕过后台冷解析）；
    /// - 无前缀记录：短文本同步整段；冷长文本 → `.background`（流式冷长文本首解也占位，落地后按首帧从 0 逐字）。
    static func parseMode(isCached: Bool,
                          incrementalMatch: HMMarkdownIncrementalMatch,
                          utf8Count: Int,
                          isStreaming: Bool) -> ParseMode {
        if isCached { return .cached }
        if incrementalMatch == .resumable { return .incremental }
        if incrementalMatch == .initial && isStreaming { return .synchronousFull }
        return allowsSynchronousColdParse(utf8Count: utf8Count) ? .synchronousFull : .background
    }

    static func allowsSynchronousColdParse(utf8Count: Int) -> Bool {
        utf8Count <= synchronousColdParseLimit
    }
}

enum HMMarkdownParser {
    /// CRLF / 孤立 CR → LF（与旧实现一致；增量前缀比较与解析都基于归一化文本）。
    static func normalize(_ source: String) -> String {
        source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    static func parse(_ source: String) -> [HMMarkdownBlock] {
        parseResult(source).blocks
    }

    static func parseResult(_ source: String) -> HMMarkdownParseResult {
        parseResult(normalized: normalize(source), resuming: nil)
    }

    /// 增量续解析：`resuming` 非 nil 时，`source` 必须是归一化文本且以旧文本为前缀（调用方
    /// HMMarkdownBlockCache 校验）；从检查点行起只解析尾段，输出与整段 parse 完全一致。
    /// `resuming == nil` 时即整段解析。
    static func parseResult(normalized source: String,
                            resuming checkpoint: HMMarkdownParseCheckpoint?) -> HMMarkdownParseResult {
        let lines: [String]
        let baseLineIndex: Int
        let baseUTF8Offset: Int
        if let checkpoint {
            let tail = String(decoding: source.utf8.dropFirst(checkpoint.utf8Offset), as: UTF8.self)
            lines = tail.components(separatedBy: "\n")
            baseLineIndex = checkpoint.lineIndex
            baseUTF8Offset = checkpoint.utf8Offset
        } else {
            lines = source.components(separatedBy: "\n")
            baseLineIndex = 0
            baseUTF8Offset = 0
        }
        // 每行起点在尾段内的 UTF-8 偏移（= 行 UTF-8 字节数 + 换行 1 字节；整数累加，不触碰字符）。
        var lineOffsets: [Int] = []
        lineOffsets.reserveCapacity(lines.count)
        var runningOffset = 0
        for line in lines {
            lineOffsets.append(runningOffset)
            runningOffset += line.utf8.count + 1
        }
        var blocks: [HMMarkdownBlock] = checkpoint?.blocks ?? []
        var paragraphLines: [String] = []
        var listMarker: String?
        var listIndents: [Int] = checkpoint?.listIndents ?? []
        var listLevel = checkpoint?.listLevel ?? 0
        var index = 0
        var best = checkpoint ?? HMMarkdownParseCheckpoint.initial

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
            // 检查点：顶层循环起点 + 当前段落已 flush（paragraphLines 为空、无列表标记）+
            // 本行内容在后续追加中不可变（index == 0 的初始状态，或本行之后至少还有一行）。
            // 末行（index == lines.count - 1）可能被追加改写：仅由 EOF 截断的引用 / 表格行 / 围栏
            // 会被新文本续上并与「前缀块」合并，所以末行不能当检查点。
            if paragraphLines.isEmpty, listMarker == nil, index == 0 || index < lines.count - 1 {
                best = HMMarkdownParseCheckpoint(
                    lineIndex: baseLineIndex + index,
                    utf8Offset: baseUTF8Offset + lineOffsets[index],
                    blocks: blocks, listIndents: listIndents, listLevel: listLevel)
            }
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
        return HMMarkdownParseResult(blocks: blocks, checkpoint: best)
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
