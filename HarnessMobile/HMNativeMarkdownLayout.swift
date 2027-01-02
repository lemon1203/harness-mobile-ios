import Foundation
import UIKit

// HMNativeMarkdownLayout.swift — 原生 Markdown 布局/测量引擎（原型骨架，默认路径不依赖 SwiftUI）。
// 原则：测量与渲染共用同一份 NSAttributedString + 同一组 TextKit 1 参数（lineFragmentPadding=0 / usesFontLeading=true）；
// 流式揭示保留「全文布局与行高」不动，只裁剪绘制的字符区间（禁止每个打字机 tick 改行高）。
// 本文件只依赖 Foundation/UIKit 与 HMMarkdownBlock（HMMarkdownParser.swift），可直接编入 unhosted HarnessMobileTests。

extension NSAttributedString.Key {
    /// 行内代码浅底标记（值 Bool）；背景圆角矩形由原生文本视图自绘，避免 TextKit backgroundColor 矩形直角差异。
    static let hmInlineCodeFill = NSAttributedString.Key("HMNativeInlineCodeFill")
}

enum HMNativeMarkdownStyle {
    // 对齐 ChatMetrics.swift 与 MarkdownView.swift 数值（间距常量不乘 scale，字号/行距乘 scale）。
    static let bodySize: CGFloat = 17
    static let bodyLeading: CGFloat = 4.5
    static let bodyTone: CGFloat = 0.92
    static let h1Size: CGFloat = 22
    static let h2Size: CGFloat = 20
    static let h3Size: CGFloat = 18
    static let paragraphGap: CGFloat = 16

    static let listIndent: CGFloat = 20
    static let markerSpacing: CGFloat = 10
    static let markerMinWidth: CGFloat = 20
    static let listGap: CGFloat = 8

    static let quoteLeading: CGFloat = 12
    static let quoteBarWidth: CGFloat = 3
    static let quoteBarCornerRadius: CGFloat = 1.5
    static let quoteVertical: CGFloat = 4

    static let codeBlockSize: CGFloat = 15
    static let codeBlockLeading: CGFloat = 3
    static let codePadding: CGFloat = 12
    static let codeHeaderHeight: CGFloat = 44
    static let hairlineHeight: CGFloat = 0.5
    static let cardCornerRadius: CGFloat = 14

    static let tableFontSize: CGFloat = 15
    static let tableColumnSpacing: CGFloat = 20
    static let tableRowSpacing: CGFloat = 10
    static let tableCellMaxWidth: CGFloat = 220
    static let tableMinColumnWidth: CGFloat = 40
    static let tableRuleInset: CGFloat = 6
    static let compact: CGFloat = 4
}

/// 动态 UIColor 令牌：与 Theme.swift HMColor / MarkdownView.swift HMMarkdownStyle 的 hex 一一对应，
/// 不用 SwiftUI Color 转 UIColor，保证后台测量线程安全与动态色 trait 解析一致。
enum HMNativePalette {
    static let textPrimary = dynamic(0x0C0C0D, 0xF2F2F3)
    static let textSecondary = dynamic(0x6B6B72, 0x9A9AA0)
    static let textTertiary = dynamic(0xA3A3AA, 0x6E6E74)
    static let accent = dynamic(0x007AFF, 0x0A84FF)
    static let surface = dynamic(0xF5F5F6, 0x141416)
    static let surfaceMuted = dynamic(0xECECEE, 0x222225)
    static let fillSoft = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.05) : UIColor(white: 0, alpha: 0.035)
    }
    static let fillStrong = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.10) : UIColor(white: 0, alpha: 0.075)
    }
    static let codeSurface = dynamic(0xF3F3F4, 0x1A1A1C)
    static let hairline = dynamic(0xE3E3E6, 0x2E2E32)
    static let success = dynamic(0x12A06A, 0x3DD68C)
    static let warning = dynamic(0xD98A00, 0xF5A524)
    static let danger = UIColor.systemRed

    static func hex(_ hex: UInt32, alpha: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255.0,
                green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0,
                alpha: alpha)
    }

    static func dynamic(_ light: UInt32, _ dark: UInt32) -> UIColor {
        UIColor { traits in hex(traits.userInterfaceStyle == .dark ? dark : light) }
    }
}

enum HMNativeInlineRole: Int {
    case body = 0
    case headingBold = 1
    case headingSemibold = 2
    case quote = 3
    case listDone = 4
    case tableHeader = 5
    case tableCell = 6

    var baseWeight: UIFont.Weight {
        switch self {
        case .headingBold: return .bold
        case .headingSemibold, .tableHeader: return .semibold
        case .body, .quote, .listDone, .tableCell: return .regular
        }
    }

    var baseColor: UIColor {
        switch self {
        case .body: return HMNativePalette.textPrimary.withAlphaComponent(HMNativeMarkdownStyle.bodyTone)
        case .headingBold, .headingSemibold, .tableCell: return HMNativePalette.textPrimary
        case .quote, .listDone, .tableHeader: return HMNativePalette.textSecondary
        }
    }

    var monospacedDigits: Bool {
        self == .tableHeader || self == .tableCell
    }
}

enum HMNativeInlineBuilder {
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

    static func italicFont(_ font: UIFont) -> UIFont {
        let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitItalic))
            ?? font.fontDescriptor
        return UIFont(descriptor: descriptor, size: font.pointSize)
    }

    /// 与 MarkdownView.swift:138-189 HMMarkdownInline.attributed 同源的 NSAttributedString 版本。
    static func attributed(source: String,
                           fontSize: CGFloat,
                           role: HMNativeInlineRole) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let parsed = (try? AttributedString(markdown: source, options: options)) ?? AttributedString(source)
        let codeSize = max(11, fontSize * 0.92)
        let result = NSMutableAttributedString()

        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            guard !text.isEmpty else { continue }
            let intent = run.inlinePresentationIntent ?? []
            let isCode = intent.contains(.code)
            let isStrong = intent.contains(.stronglyEmphasized)
            let isEmphasis = intent.contains(.emphasized)
            let hasLink = run.link != nil

            let font: UIFont
            let color: UIColor
            var attrs: [NSAttributedString.Key: Any] = [:]
            if isCode {
                font = UIFont.monospacedSystemFont(ofSize: codeSize, weight: isStrong ? .bold : role.baseWeight)
                let isFile = hasLink || looksLikeFileReference(text)
                color = isFile ? HMNativePalette.accent : (role == .listDone ? HMNativePalette.textSecondary : HMNativePalette.textPrimary)
                attrs[.hmInlineCodeFill] = true
            } else {
                let weight: UIFont.Weight = isStrong ? .bold : role.baseWeight
                var base = role.monospacedDigits
                    ? UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: weight)
                    : UIFont.systemFont(ofSize: fontSize, weight: weight)
                if isEmphasis { base = italicFont(base) }
                font = base
                color = hasLink ? HMNativePalette.accent : (isStrong && role == .body ? HMNativePalette.textPrimary : role.baseColor)
            }
            attrs[.font] = font
            attrs[.foregroundColor] = color
            if intent.contains(.strikethrough) {
                attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            if let link = run.link {
                attrs[.link] = link
            }
            result.append(NSAttributedString(string: text, attributes: attrs))
        }
        return result.copy() as? NSAttributedString ?? result
    }

    static func looksLikeFileReference(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard (2...512).contains(text.count), !text.contains("://") else { return false }
        guard text.rangeOfCharacter(from: forbiddenFileCharacters) == nil else { return false }
        guard !text.hasPrefix("-"), !text.hasPrefix("@") else { return false }
        var path = text
        if let colon = path.lastIndex(of: ":") {
            let suffix = path[path.index(after: colon)...]
            if !suffix.isEmpty, suffix.allSatisfy({ $0.isNumber }) { path = String(path[..<colon]) }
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
        guard let dot = lower.lastIndex(of: "."), dot != lower.startIndex else { return false }
        let ext = String(lower[lower.index(after: dot)...])
        guard fileExtensions.contains(ext) else { return false }
        if !path.contains("/"), let first = name.first, first.isUppercase, memberLikeExtensions.contains(ext) {
            return false
        }
        return true
    }
}

final class HMNativeInlineCache: @unchecked Sendable {
    static let shared = HMNativeInlineCache()
    private let cache = NSCache<NSString, NSAttributedString>()

    init(countLimit: Int = 4096, totalCostLimit: Int = 4 * 1024 * 1024) {
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
    }

    func attributed(source: String, fontSize: CGFloat, role: HMNativeInlineRole) -> NSAttributedString {
        let key = "\(role.rawValue)|\(Double(fontSize).bitPattern)|\(source)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let value = HMNativeInlineBuilder.attributed(source: source, fontSize: fontSize, role: role)
        cache.setObject(value, forKey: key, cost: source.utf8.count + 64)
        return value
    }
}

/// TextKit 1 测量工具：每次调用创建独立 textStorage/layoutManager/container（可在后台队列并发使用）。
/// 渲染端按同一 attributed + width + lineSpacing 重建同样参数的布局即可逐像素一致。
enum HMNativeTextMeasurer {
    static func makeParagraphStyle(lineSpacing: CGFloat, wrap: Bool = true) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = wrap ? .byWordWrapping : .byClipping
        style.lineSpacing = lineSpacing
        return style
    }

    static func storageWithParagraphStyle(_ attributed: NSAttributedString,
                                          lineSpacing: CGFloat,
                                          wrap: Bool = true) -> NSTextStorage {
        let storage = NSTextStorage(attributedString: attributed)
        let fullRange = NSRange(location: 0, length: storage.length)
        let base = makeParagraphStyle(lineSpacing: lineSpacing, wrap: wrap)
        storage.enumerateAttribute(.paragraphStyle, in: fullRange) { value, range, _ in
            let style: NSMutableParagraphStyle
            if let existing = value as? NSParagraphStyle {
                style = (existing.mutableCopy() as? NSMutableParagraphStyle) ?? base
            } else {
                style = base.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            }
            style.lineSpacing = lineSpacing
            style.lineBreakMode = wrap ? .byWordWrapping : .byClipping
            storage.addAttribute(.paragraphStyle, value: style, range: range)
        }
        return storage
    }

    static func measure(attributed: NSAttributedString,
                        width: CGFloat,
                        lineSpacing: CGFloat,
                        wrap: Bool = true) -> CGSize {
        layout(attributed, width: width, lineSpacing: lineSpacing, wrap: wrap).size
    }

    /// 限行文本只遍历到 maxLines；不限行/普通量高不构造字符区间或行数组。
    static func measure(attributed: NSAttributedString,
                        width: CGFloat,
                        lineSpacing: CGFloat,
                        maxLines: Int) -> CGSize {
        layout(attributed, width: width, lineSpacing: lineSpacing, maxLines: maxLines).size
    }

    /// 与只读 UITextView 使用相同的容器宽度。usedRect 仅用于量高，不把墨迹宽度当作折行宽度。
    static func revealLayout(attributed: NSAttributedString, width: CGFloat, lineSpacing: CGFloat)
        -> (height: CGFloat, fragments: [HMNativeMarkdownLineFragment]) {
        let result = layout(attributed, width: width, lineSpacing: lineSpacing, collectFragments: true)
        return (result.size.height, result.fragments)
    }

    private static func layout(_ attributed: NSAttributedString, width: CGFloat, lineSpacing: CGFloat,
                               wrap: Bool = true, maxLines: Int = 0, collectFragments: Bool = false)
        -> (size: CGSize, fragments: [HMNativeMarkdownLineFragment]) {
        guard attributed.length > 0 else { return (.zero, []) }
        let storage = storageWithParagraphStyle(attributed, lineSpacing: lineSpacing, wrap: wrap)
        let manager = NSLayoutManager()
        manager.usesFontLeading = true
        let containerWidth = wrap ? max(1, width) : CGFloat(1_000_000)
        let container = NSTextContainer(size: CGSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        let full = CGSize(width: ceil(used.width), height: ceil(used.height))
        guard collectFragments || maxLines > 0 else { return (full, []) }
        var fragments: [HMNativeMarkdownLineFragment] = []
        var lineCount = 0
        var bottom: CGFloat = 0
        var glyphIndex = 0
        let totalGlyphs = manager.numberOfGlyphs
        while glyphIndex < totalGlyphs && (maxLines <= 0 || lineCount < maxLines) {
            var effectiveRange = NSRange(location: 0, length: 0)
            let rect = manager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &effectiveRange)
            guard effectiveRange.length > 0, NSMaxRange(effectiveRange) > glyphIndex else { break }
            bottom = rect.maxY
            if collectFragments {
                let range = manager.characterRange(forGlyphRange: effectiveRange, actualGlyphRange: nil)
                if range.length > 0 {
                    fragments.append(HMNativeMarkdownLineFragment(characterRange: range, bottom: bottom))
                }
            }
            lineCount += 1
            glyphIndex = NSMaxRange(effectiveRange)
        }
        guard maxLines > 0 else { return (full, fragments) }
        let cappedHeight = ceil(min(full.height, bottom))
        return (CGSize(width: min(full.width, width), height: max(0, cappedHeight)), fragments)
    }

    /// 与 MarkdownTable.swift:44-61 同口径：按 run 累加 NSString 单行固有宽，保证表格列宽一致。
    static func singleLineRunSumWidth(_ source: String, fontSize: CGFloat, semibold: Bool) -> CGFloat {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let parsed = (try? AttributedString(markdown: source, options: options)) ?? AttributedString(source)
        let baseWeight: UIFont.Weight = semibold ? .semibold : .regular
        let codeSize = max(11, fontSize * 0.92)
        var width: CGFloat = 0
        for run in parsed.runs {
            let piece = String(parsed[run.range].characters)
            guard !piece.isEmpty else { continue }
            let intent = run.inlinePresentationIntent ?? []
            let weight: UIFont.Weight = intent.contains(.stronglyEmphasized) ? .bold : baseWeight
            let font: UIFont = intent.contains(.code)
                ? UIFont.monospacedSystemFont(ofSize: codeSize, weight: weight)
                : UIFont.systemFont(ofSize: fontSize, weight: weight)
            width += (piece as NSString).size(withAttributes: [.font: font]).width
        }
        return width
    }
}

/// 全文布局不动、只裁剪已揭示字符区间绘制的 NSLayoutManager。
/// -1 表示不裁剪（全部绘制）；流式 tick 只写 revealedUTF16Length，不触发重新排版。
final class HMNativeRevealLayoutManager: NSLayoutManager {
    var revealedUTF16Length: Int = -1

    private func clippedGlyphRange(_ range: NSRange) -> NSRange {
        guard revealedUTF16Length >= 0 else { return range }
        let charRange = characterRange(forGlyphRange: range, actualGlyphRange: nil)
        let lower = charRange.location
        let upper = min(NSMaxRange(charRange), revealedUTF16Length)
        guard lower < upper else { return NSRange(location: 0, length: 0) }
        return self.glyphRange(forCharacterRange: NSRange(location: lower, length: upper - lower),
                               actualCharacterRange: nil)
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        let clipped = clippedGlyphRange(glyphsToShow)
        guard clipped.length > 0 else { return }
        super.drawGlyphs(forGlyphRange: clipped, at: origin)
    }

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<CGRect>,
                                          count rectCount: Int,
                                          forCharacterRange charRange: NSRange,
                                          color color: UIColor) {
        super.fillBackgroundRectArray(rectArray, count: rectCount,
                                      forCharacterRange: charRange, color: color)
    }
}

struct HMNativeMarkdownRevealUnit: Equatable {
    let id: String
    let isRevealable: Bool
    let charCount: Int
}

/// 预计算的单个 TextKit line fragment：字符区间 + 相对 textContainer 原点的行底 y（与渲染 `lineFragmentRect.maxY` 一致）。
struct HMNativeMarkdownLineFragment {
    let characterRange: NSRange
    let bottom: CGFloat
}

final class HMNativeTableRowLayout {
    let attributedCells: [NSAttributedString]
    let frame: CGRect
    let showsRule: Bool
    let ruleRect: CGRect

    init(attributedCells: [NSAttributedString], frame: CGRect, showsRule: Bool, ruleRect: CGRect) {
        self.attributedCells = attributedCells
        self.frame = frame
        self.showsRule = showsRule
        self.ruleRect = ruleRect
    }
}

/// 单个已布局 Markdown 渲染项（对应 MarkdownView.RenderItem 的一种；frame 相对 document 原点，内部 rect 相对 item 原点）。
final class HMNativeMarkdownItemLayout {
    enum Kind { case prose, listItem, quote, code, table, rule }

    let kind: Kind
    let id: String
    var frame: CGRect
    /// 揭示单元 id（同一 document 内每个 item 唯一且非 nil；与 revealUnits[i].id 一一对应）。
    let revealUnitID: String?
    /// 原子块（code/table/rule）为 true：揭示字典中值 0 即代表整块显示完成，布局管理器永不裁剪其 glyph。
    let isAtomicRevealBlock: Bool

    // 文本类（prose / listItem / quote / code）共用：attributed + textRect + lineSpacing。
    let attributed: NSAttributedString?
    let textRect: CGRect
    let lineSpacing: CGFloat
    /// 已揭示字符数（grapheme count）→ UTF-16 长度边界表（O(1) 查询，布局时一次构建）。
    let utf16BoundaryOffsets: [Int]
    /// 文本 item（prose/listItem/quote）预计算的 line fragments（文档坐标换算需加 frame.minY + textRect.minY）。
    let lineFragments: [HMNativeMarkdownLineFragment]

    // 列表标记（marker 画在 item 原点 + (markerX, markerY)）。
    let markerText: String
    let markerSymbolName: String?
    let markerFont: UIFont?
    let markerColor: UIColor?
    let markerRect: CGRect

    // 引用竖条（相对 item 原点）。
    let quoteBarRect: CGRect

    // 代码块：语言标签、原文、横向滚动内容尺寸与文本绘制起点。
    let codeLanguageLabel: String
    let rawCodeText: String
    let codeScrollContentSize: CGSize
    let codeTextOrigin: CGPoint

    // 表格：列宽与行布局（坐标相对 table 内部内容原点，含 12pt 内边距）。
    let tableColumnWidths: [CGFloat]
    let tableRows: [HMNativeTableRowLayout]
    let tableContentSize: CGSize

    init(kind: Kind,
         id: String,
         frame: CGRect,
         revealUnitID: String?,
         attributed: NSAttributedString?,
         textRect: CGRect,
         lineSpacing: CGFloat,
         utf16BoundaryOffsets: [Int],
         markerText: String = "",
         markerSymbolName: String? = nil,
         markerFont: UIFont? = nil,
         markerColor: UIColor? = nil,
         markerRect: CGRect = .zero,
         quoteBarRect: CGRect = .zero,
         codeLanguageLabel: String = "",
         rawCodeText: String = "",
         codeScrollContentSize: CGSize = .zero,
         codeTextOrigin: CGPoint = .zero,
         tableColumnWidths: [CGFloat] = [],
         tableRows: [HMNativeTableRowLayout] = [],
         tableContentSize: CGSize = .zero,
         lineFragments: [HMNativeMarkdownLineFragment] = []) {
        self.kind = kind
        self.id = id
        self.frame = frame
        self.revealUnitID = revealUnitID
        switch kind {
        case .code, .table, .rule: self.isAtomicRevealBlock = true
        case .prose, .listItem, .quote: self.isAtomicRevealBlock = false
        }
        self.attributed = attributed
        self.textRect = textRect
        self.lineSpacing = lineSpacing
        self.utf16BoundaryOffsets = utf16BoundaryOffsets
        self.markerText = markerText
        self.markerSymbolName = markerSymbolName
        self.markerFont = markerFont
        self.markerColor = markerColor
        self.markerRect = markerRect
        self.quoteBarRect = quoteBarRect
        self.codeLanguageLabel = codeLanguageLabel
        self.rawCodeText = rawCodeText
        self.codeScrollContentSize = codeScrollContentSize
        self.codeTextOrigin = codeTextOrigin
        self.tableColumnWidths = tableColumnWidths
        self.tableRows = tableRows
        self.tableContentSize = tableContentSize
        self.lineFragments = lineFragments
    }

    func utf16Length(forRevealedCharacters characters: Int) -> Int {
        guard !utf16BoundaryOffsets.isEmpty else { return 0 }
        let clamped = min(max(0, characters), utf16BoundaryOffsets.count - 1)
        return utf16BoundaryOffsets[clamped]
    }

    /// 给 `HMNativeRevealLayoutManager.revealedUTF16Length` 的值：原子块恒返回 -1（全文绘制）。
    func glyphClipUTF16Length(revealedCharacters: Int) -> Int {
        isAtomicRevealBlock ? -1 : utf16Length(forRevealedCharacters: revealedCharacters)
    }

    /// 单一容器按文本序存放非空行。与 [0, end) 相交 ⇔ 行首 < end；恰落在下一行行首仍取上一行。
    func lastRevealedFragment(beforeUTF16 end: Int) -> HMNativeMarkdownLineFragment? {
        var low = 0
        var high = lineFragments.count
        while low < high {
            let mid = low + (high - low) / 2
            if lineFragments[mid].characterRange.location < end { low = mid + 1 }
            else { high = mid }
        }
        return low > 0 ? lineFragments[low - 1] : nil
    }

    /// 只用于更新同一容器时保留未变前缀。不能只看 unitID、尺寸或字符数：同一位置可重分类、
    /// 替换等长文本/链接，或者在代码/表格尚未闭合时追加。逐种比较视图消费的输入。
    func canReuseRendering(of old: HMNativeMarkdownItemLayout) -> Bool {
        guard id == old.id, revealUnitID == old.revealUnitID, kind == old.kind, frame == old.frame,
              textRect == old.textRect, lineSpacing == old.lineSpacing else { return false }
        switch kind {
        case .code:
            guard codeLanguageLabel == old.codeLanguageLabel, codeTextOrigin == old.codeTextOrigin,
                  codeScrollContentSize == old.codeScrollContentSize,
                  rawCodeText.utf8.elementsEqual(old.rawCodeText.utf8) else { return false }
        case .listItem:
            guard markerText == old.markerText, markerSymbolName == old.markerSymbolName,
                  markerFont == old.markerFont, markerColor == old.markerColor, markerRect == old.markerRect else { return false }
        case .quote, .rule:
            guard quoteBarRect == old.quoteBarRect else { return false }
        case .table:
            guard tableColumnWidths == old.tableColumnWidths, tableContentSize == old.tableContentSize,
                  tableRows.count == old.tableRows.count else { return false }
            for (row, previous) in zip(tableRows, old.tableRows) {
                guard row.frame == previous.frame, row.showsRule == previous.showsRule,
                      row.ruleRect == previous.ruleRect, row.attributedCells == previous.attributedCells else { return false }
            }
        case .prose: break
        }
        return attributed?.length == old.attributed?.length && attributed == old.attributed
    }

    static func boundaries(for string: String) -> [Int] {
        var result: [Int] = [0]
        // 避免为 reserveCapacity 先把整串 grapheme 再走一遍；也不按超长 emoji 的字节数无界预留。
        result.reserveCapacity(min(string.utf8.count, 4096) + 1)
        var utf16 = 0
        for character in string {
            utf16 += character.utf16.count
            result.append(utf16)
        }
        return result
    }
}

/// 一份 Markdown 文本的完整固定布局：全文一次排版，item 位置固定，流式揭示只改绘制区间/alpha。
/// 冻结揭示契约（与 HMNativeMarkdownContainerView.configure(layout:reveal:) / applyReveal(_:) 一致）：
/// - `reveal == nil`：全部 item alpha=1 完整显示（文本 layoutManager.revealedUTF16Length = -1）。
/// - `reveal != nil`：item 的 `revealUnitID` 不在字典中 → 隐藏（alpha=0，不可交互）；
///   可揭示 unit 存在且值为 N → 显示，文本裁剪 `item.glyphClipUTF16Length(revealedCharacters: N)`；
///   原子块（`isAtomicRevealBlock == true`，`charCount == 0`）值为 0 → 整块显示（glyph 不裁剪）。
/// 一个 row 里若有多个 markdown section，各自拥有独立 document 与 container view，`reveal` 字典按该 document
/// 的 `revealUnitID` 命名空间解释；每个 document 内部 `revealUnitID` 已保证全局块下标唯一（`prose-i`/`list-i#r`/
/// `quote-i`/`code-i`/`table-i`/`rule-i`，i 为源 blocks 内唯一 block index）。
final class HMNativeMarkdownDocumentLayout {
    let sourceText: String
    let scale: CGFloat
    let items: [HMNativeMarkdownItemLayout]
    let size: CGSize
    let revealUnits: [HMNativeMarkdownRevealUnit]
    let revealUnitByID: [String: HMNativeMarkdownRevealUnit]
    let itemIndexByRevealUnitID: [String: Int]

    init(sourceText: String,
         scale: CGFloat,
         items: [HMNativeMarkdownItemLayout],
         size: CGSize,
         revealUnits: [HMNativeMarkdownRevealUnit]) {
        self.sourceText = sourceText
        self.scale = scale
        self.items = items
        self.size = size
        self.revealUnits = revealUnits
        var unitMap: [String: HMNativeMarkdownRevealUnit] = [:]
        unitMap.reserveCapacity(revealUnits.count)
        for unit in revealUnits where unitMap[unit.id] == nil { unitMap[unit.id] = unit }
        self.revealUnitByID = unitMap
        var indexMap: [String: Int] = [:]
        indexMap.reserveCapacity(items.count)
        for (idx, item) in items.enumerated() {
            if let id = item.revealUnitID, indexMap[id] == nil { indexMap[id] = idx }
        }
        self.itemIndexByRevealUnitID = indexMap
    }

    /// 已揭示前缀在文档坐标系中占用的高度（相对 document 顶部的 y）。
    /// - `nil`（已落定/未跟踪）= 全文底部 `size.height`；空字典 = 0；某 unit 缺 key（隐藏）= 前缀停在其上方。
    /// - 文本 unit 按已揭示 grapheme 数经 `utf16Length(forRevealedCharacters:)` 映射到 UTF-16，再用 `revealUnitByID`
    ///   的 charCount 判断是否完成；进入末行就计入底部内边距，避免 quote 等在最后一个字额外跳高。
    ///   其余取 `frame.minY + textRect.minY + fragment.bottom`，不按字符比例估算。
    /// - 原子块（code/table/rule）出现即取整块底边 `frame.maxY`；同一行内逐字揭示返回值不变。结果 clamp 到 `[0, size.height]`。
    func revealedPrefixHeight(for state: [String: Int]?) -> CGFloat {
        guard let state else { return size.height }
        guard !state.isEmpty else { return 0 }
        var bottom: CGFloat = 0
        func clamped(_ value: CGFloat) -> CGFloat {
            guard value.isFinite else { return 0 }
            return min(size.height, max(0, value))
        }
        for item in items {
            let unitID = item.revealUnitID ?? item.id
            guard let value = state[unitID] else { return clamped(bottom) }
            if item.isAtomicRevealBlock {
                bottom = item.frame.maxY
                continue
            }
            let charCount = revealUnitByID[unitID]?.charCount ?? max(0, item.utf16BoundaryOffsets.count - 1)
            let characters = min(max(0, value), charCount)
            // 已到达的零长度单元（如空列表项）已完成，不能挡住后续正文；非空单元的 0 仍不可见。
            if characters >= charCount {
                bottom = item.frame.maxY
                continue
            }
            guard characters > 0 else { return clamped(bottom) }
            let end = item.utf16Length(forRevealedCharacters: characters)
            guard let fragment = item.lastRevealedFragment(beforeUTF16: end) else { return clamped(bottom) }
            if fragment.characterRange == item.lineFragments.last?.characterRange { return clamped(item.frame.maxY) }
            return clamped(item.frame.minY + item.textRect.minY + fragment.bottom)
        }
        return size.height
    }

    /// 把 blocks 分组为渲染项（规则同 MarkdownView.swift:435-485），并一次性量出全部 frame。
    static func make(blocks: [HMMarkdownBlock], width: CGFloat, scale: CGFloat,
                     sourceText: String = "") -> HMNativeMarkdownDocumentLayout {
        let safeWidth = max(1, floor(width))
        var items: [HMNativeMarkdownItemLayout] = []
        var units: [HMNativeMarkdownRevealUnit] = []
        var currentY: CGFloat = 0
        let bodySize = HMNativeMarkdownStyle.bodySize * scale
        let bodySpacing = HMNativeMarkdownStyle.bodyLeading * scale

        var pendingProse: [(block: HMMarkdownBlock, blockIndex: Int)] = []
        var pendingList: [(block: HMMarkdownBlock, blockIndex: Int)] = []

        func place(_ item: HMNativeMarkdownItemLayout) {
            if !items.isEmpty { currentY += HMNativeMarkdownStyle.paragraphGap }
            var moved = item.frame
            moved.origin.y = currentY
            item.frame = moved
            currentY += moved.height
            items.append(item)
        }

        func flushProse() {
            guard !pendingProse.isEmpty else { return }
            let firstIndex = pendingProse[0].blockIndex
            let id = "prose-\(firstIndex)"
            let combined = NSMutableAttributedString()
            for (offset, entry) in pendingProse.enumerated() {
                if offset > 0 {
                    combined.append(NSAttributedString(
                        string: "\n\n",
                        attributes: [.font: UIFont.systemFont(ofSize: bodySize)]))
                }
                switch entry.block {
                case .paragraph(let content):
                    combined.append(HMNativeInlineCache.shared.attributed(source: content, fontSize: bodySize, role: .body))
                case .heading(let level, let content):
                    let size: CGFloat
                    let role: HMNativeInlineRole
                    switch level {
                    case 1: size = HMNativeMarkdownStyle.h1Size * scale; role = .headingBold
                    case 2: size = HMNativeMarkdownStyle.h2Size * scale; role = .headingSemibold
                    case 3: size = HMNativeMarkdownStyle.h3Size * scale; role = .headingSemibold
                    default: size = bodySize; role = .headingSemibold
                    }
                    combined.append(HMNativeInlineCache.shared.attributed(source: content, fontSize: size, role: role))
                default:
                    break
                }
            }
            let attr = combined.copy() as? NSAttributedString ?? NSAttributedString()
            let measured = HMNativeTextMeasurer.revealLayout(attributed: attr, width: safeWidth, lineSpacing: bodySpacing)
            let boundaries = HMNativeMarkdownItemLayout.boundaries(for: attr.string)
            let layout = HMNativeMarkdownItemLayout(
                kind: .prose, id: id,
                frame: CGRect(x: 0, y: 0, width: safeWidth, height: measured.height),
                revealUnitID: id, attributed: attr,
                textRect: CGRect(x: 0, y: 0, width: safeWidth, height: measured.height),
                lineSpacing: bodySpacing,
                utf16BoundaryOffsets: boundaries, lineFragments: measured.fragments)
            place(layout)
            units.append(HMNativeMarkdownRevealUnit(id: id, isRevealable: true, charCount: boundaries.count - 1))
            pendingProse.removeAll(keepingCapacity: true)
        }

        func flushList() {
            guard !pendingList.isEmpty else { return }
            let firstIndex = pendingList[0].blockIndex
            let listID = "list-\(firstIndex)"
            var rowLayouts: [HMNativeMarkdownItemLayout] = []
            var charCounts: [Int] = []
            let numberFont = UIFont.monospacedDigitSystemFont(ofSize: HMNativeMarkdownStyle.bodySize * scale * (13.0 / 17.0),
                                                            weight: .regular)
            for (rowIndex, entry) in pendingList.enumerated() {
                let unitID = "\(listID)#\(rowIndex)"
                let level: Int
                let marker: String
                let symbol: String?
                let markerFont: UIFont
                let markerColor: UIColor
                let content: NSAttributedString
                switch entry.block {
                case .bullet(let lv, let text):
                    level = lv; marker = "•"; symbol = nil
                    markerFont = UIFont.systemFont(ofSize: bodySize); markerColor = HMNativePalette.textSecondary
                    content = HMNativeInlineCache.shared.attributed(source: text, fontSize: bodySize, role: .body)
                case .ordered(let lv, let m, let text):
                    level = lv; marker = m; symbol = nil
                    markerFont = numberFont; markerColor = HMNativePalette.textSecondary
                    content = HMNativeInlineCache.shared.attributed(source: text, fontSize: bodySize, role: .body)
                case .task(let lv, let state, let text):
                    level = lv
                    marker = ""
                    switch state {
                    case .open: symbol = "square"
                    case .active: symbol = "dot.square"
                    case .done: symbol = "checkmark.square.fill"
                    }
                    markerFont = UIFont.systemFont(ofSize: bodySize)
                    markerColor = state == .active ? HMNativePalette.accent : HMNativePalette.textSecondary
                    content = HMNativeInlineCache.shared.attributed(
                        source: text, fontSize: bodySize, role: state == .done ? .listDone : .body)
                default:
                    continue
                }
                let markerWidth: CGFloat
                if symbol != nil {
                    markerWidth = HMNativeMarkdownStyle.markerMinWidth
                } else {
                    let mw = (marker as NSString).size(withAttributes: [.font: markerFont]).width
                    markerWidth = max(HMNativeMarkdownStyle.markerMinWidth, ceil(mw))
                }
                let leadingInset = CGFloat(level) * HMNativeMarkdownStyle.listIndent
                let textX = leadingInset + markerWidth + HMNativeMarkdownStyle.markerSpacing
                let textWidth = max(1, safeWidth - textX)
                let measured = HMNativeTextMeasurer.revealLayout(attributed: content, width: textWidth, lineSpacing: bodySpacing)
                // 对齐 HStack(alignment: .firstTextBaseline)：marker 首基线对齐正文首基线。
                let bodyFirstBaseline = max(markerFont.ascender, (UIFont.systemFont(ofSize: bodySize).ascender))
                let markerBaselineShift = max(0, bodyFirstBaseline - markerFont.ascender)
                let markerBoxH = symbol != nil ? bodySize : markerFont.lineHeight
                let itemHeight = max(measured.height, ceil(markerBaselineShift + markerBoxH))
                let layout = HMNativeMarkdownItemLayout(
                    kind: .listItem, id: unitID,
                    frame: CGRect(x: 0, y: 0, width: safeWidth, height: itemHeight),
                    revealUnitID: unitID, attributed: content,
                    textRect: CGRect(x: textX, y: 0, width: textWidth, height: measured.height),
                    lineSpacing: bodySpacing,
                    utf16BoundaryOffsets: HMNativeMarkdownItemLayout.boundaries(for: content.string),
                    markerText: marker, markerSymbolName: symbol, markerFont: markerFont,
                    markerColor: markerColor,
                    markerRect: CGRect(x: leadingInset, y: markerBaselineShift,
                                       width: markerWidth, height: markerBoxH),
                    lineFragments: measured.fragments)
                rowLayouts.append(layout)
                charCounts.append(layout.utf16BoundaryOffsets.count - 1)
            }
            // 同一 list 组内行与行间距是 listGap(8)（MarkdownView.swift:852），不是 paragraphGap(16)。
            for (idx, row) in rowLayouts.enumerated() {
                if idx > 0 { currentY += HMNativeMarkdownStyle.listGap }
                var frame = row.frame
                frame.origin.y = currentY
                // 用更新后 frame 重建不可变 item 过重；直接平移 frame 并替换到局部数组。
                row.frame = frame
                items.append(row)
                currentY += frame.height
                units.append(HMNativeMarkdownRevealUnit(id: row.id, isRevealable: true, charCount: charCounts[idx]))
            }
            pendingList.removeAll(keepingCapacity: true)
        }

        for (index, block) in blocks.enumerated() {
            switch block {
            case .paragraph, .heading:
                flushList()
                pendingProse.append((block, index))
            case .bullet, .ordered, .task:
                flushProse()
                pendingList.append((block, index))
            case .quote(let content):
                flushProse()
                flushList()
                let attr = HMNativeInlineCache.shared.attributed(source: content, fontSize: bodySize, role: .quote)
                let textW = max(1, safeWidth - HMNativeMarkdownStyle.quoteLeading)
                let measured = HMNativeTextMeasurer.revealLayout(attributed: attr, width: textW, lineSpacing: bodySpacing)
                let totalH = measured.height + HMNativeMarkdownStyle.quoteVertical * 2
                let id = "quote-\(index)"
                let layout = HMNativeMarkdownItemLayout(
                    kind: .quote, id: id,
                    frame: CGRect(x: 0, y: 0, width: safeWidth, height: totalH),
                    revealUnitID: id, attributed: attr,
                    textRect: CGRect(x: HMNativeMarkdownStyle.quoteLeading,
                                     y: HMNativeMarkdownStyle.quoteVertical,
                                     width: textW, height: measured.height),
                    lineSpacing: bodySpacing,
                    utf16BoundaryOffsets: HMNativeMarkdownItemLayout.boundaries(for: attr.string),
                    quoteBarRect: CGRect(x: 0, y: 0, width: HMNativeMarkdownStyle.quoteBarWidth, height: totalH),
                    lineFragments: measured.fragments)
                place(layout)
                units.append(HMNativeMarkdownRevealUnit(id: id, isRevealable: true, charCount: layout.utf16BoundaryOffsets.count - 1))

            case .code(let language, let content):
                flushProse()
                flushList()
                let codeFont = UIFont.monospacedSystemFont(
                    ofSize: HMNativeMarkdownStyle.codeBlockSize * scale, weight: .regular)
                let codeSpacing = HMNativeMarkdownStyle.codeBlockLeading * scale
                let displayText = content.isEmpty ? " " : content
                let attr = NSAttributedString(string: displayText, attributes: [
                    .font: codeFont, .foregroundColor: HMNativePalette.textPrimary
                ])
                let measured = HMNativeTextMeasurer.measure(attributed: attr, width: safeWidth,
                                                           lineSpacing: codeSpacing, wrap: false)
                let pad = HMNativeMarkdownStyle.codePadding
                let headerH = HMNativeMarkdownStyle.codeHeaderHeight
                let totalH = headerH + HMNativeMarkdownStyle.hairlineHeight + measured.height + pad * 2
                let id = "code-\(index)"
                let label = language.trimmingCharacters(in: .whitespaces).isEmpty
                    ? "代码" : language.trimmingCharacters(in: .whitespaces).uppercased()
                let layout = HMNativeMarkdownItemLayout(
                    kind: .code, id: id,
                    frame: CGRect(x: 0, y: 0, width: safeWidth, height: totalH),
                    revealUnitID: id, attributed: attr,
                    textRect: CGRect(x: pad, y: headerH + HMNativeMarkdownStyle.hairlineHeight + pad,
                                     width: measured.width, height: measured.height),
                    lineSpacing: codeSpacing,
                    utf16BoundaryOffsets: [0, attr.length],
                    codeLanguageLabel: label, rawCodeText: content,
                    codeScrollContentSize: CGSize(width: measured.width + pad * 2,
                                                  height: measured.height + pad * 2),
                    codeTextOrigin: CGPoint(x: pad, y: pad))
                place(layout)
                units.append(HMNativeMarkdownRevealUnit(id: id, isRevealable: false, charCount: 0))

            case .table(let header, let rows):
                flushProse()
                flushList()
                let id = "table-\(index)"
                let tableLayout = Self.layoutTable(header: header, rows: rows, scale: scale, width: safeWidth, id: id)
                place(tableLayout)
                units.append(HMNativeMarkdownRevealUnit(id: id, isRevealable: false, charCount: 0))

            case .rule:
                flushProse()
                flushList()
                let pad = HMNativeMarkdownStyle.compact
                let totalH = HMNativeMarkdownStyle.hairlineHeight + pad * 2
                let id = "rule-\(index)"
                let layout = HMNativeMarkdownItemLayout(
                    kind: .rule, id: id,
                    frame: CGRect(x: 0, y: 0, width: safeWidth, height: totalH),
                    revealUnitID: id, attributed: nil,
                    textRect: .zero, lineSpacing: 0, utf16BoundaryOffsets: [],
                    quoteBarRect: CGRect(x: 0, y: pad, width: safeWidth,
                                         height: HMNativeMarkdownStyle.hairlineHeight))
                place(layout)
                units.append(HMNativeMarkdownRevealUnit(id: id, isRevealable: false, charCount: 0))
            }
        }
        flushProse()
        flushList()
        let totalH = items.isEmpty ? 0 : max(currentY, 0)
        return HMNativeMarkdownDocumentLayout(
            sourceText: sourceText,
            scale: scale, items: items,
            size: CGSize(width: safeWidth, height: ceil(totalH)), revealUnits: units)
    }

    private static func layoutTable(header: [String], rows: [[String]], scale: CGFloat,
                                   width: CGFloat, id: String) -> HMNativeMarkdownItemLayout {
        let fontSize = HMNativeMarkdownStyle.tableFontSize * scale
        let columns = max(header.count, rows.map { $0.count }.max() ?? 0)
        var widths = [CGFloat](repeating: HMNativeMarkdownStyle.tableMinColumnWidth, count: columns)
        if columns > 0 {
            for col in 0..<columns {
                var widest: CGFloat = 0
                if col < header.count {
                    widest = max(widest, HMNativeTextMeasurer.singleLineRunSumWidth(header[col], fontSize: fontSize, semibold: true))
                }
                for row in rows where col < row.count {
                    widest = max(widest, HMNativeTextMeasurer.singleLineRunSumWidth(row[col], fontSize: fontSize, semibold: false))
                }
                widths[col] = min(HMNativeMarkdownStyle.tableCellMaxWidth,
                                  max(HMNativeMarkdownStyle.tableMinColumnWidth, widest.rounded(.up)))
            }
        }
        let colSpacing = HMNativeMarkdownStyle.tableColumnSpacing
        let tableContentWidth = widths.reduce(0, +) + CGFloat(max(0, columns - 1)) * colSpacing
        let lineSpacing = HMNativeMarkdownStyle.codeBlockLeading * scale
        let allRows = [header] + rows
        var rowLayouts: [HMNativeTableRowLayout] = []
        var y: CGFloat = HMNativeMarkdownStyle.codePadding
        for (rowIndex, cells) in allRows.enumerated() {
            let isHeader = rowIndex == 0
            let showsRule = isHeader || rowIndex < allRows.count - 1
            var cellAttrs: [NSAttributedString] = []
            var maxCellH: CGFloat = 0
            for col in 0..<columns {
                let text = col < cells.count ? cells[col] : ""
                let attr = HMNativeInlineCache.shared.attributed(
                    source: text, fontSize: fontSize, role: isHeader ? .tableHeader : .tableCell)
                let measured = HMNativeTextMeasurer.measure(attributed: attr, width: widths[col], lineSpacing: lineSpacing)
                cellAttrs.append(attr)
                maxCellH = max(maxCellH, measured.height)
            }
            let extraBottom = showsRule ? HMNativeMarkdownStyle.tableRuleInset : 0
            let outerH = maxCellH + extraBottom
            let ruleY = y + outerH - HMNativeMarkdownStyle.hairlineHeight
            let frame = CGRect(x: HMNativeMarkdownStyle.codePadding, y: y,
                               width: tableContentWidth, height: outerH)
            let ruleRect = CGRect(x: HMNativeMarkdownStyle.codePadding, y: ruleY,
                                  width: tableContentWidth, height: HMNativeMarkdownStyle.hairlineHeight)
            rowLayouts.append(HMNativeTableRowLayout(attributedCells: cellAttrs, frame: frame,
                                                    showsRule: showsRule, ruleRect: ruleRect))
            y += outerH
            if rowIndex < allRows.count - 1 { y += HMNativeMarkdownStyle.tableRowSpacing }
        }
        y += HMNativeMarkdownStyle.codePadding
        let totalH = ceil(y)
        let contentSize = CGSize(width: tableContentWidth + HMNativeMarkdownStyle.codePadding * 2, height: totalH)
        // 单元格绘制时由 table 视图按 columnWidths 与 row.frame.origin 计算每个 cell 的 x/宽度。
        return HMNativeMarkdownItemLayout(
            kind: .table, id: id,
            frame: CGRect(x: 0, y: 0, width: width, height: totalH),
            revealUnitID: id, attributed: nil,
            textRect: .zero, lineSpacing: lineSpacing, utf16BoundaryOffsets: [],
            tableColumnWidths: widths, tableRows: rowLayouts, tableContentSize: contentSize)
    }
}
