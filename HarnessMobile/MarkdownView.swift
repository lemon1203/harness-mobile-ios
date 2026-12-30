import Foundation
import SwiftUI
import UIKit

// MARK: - 轻量 Markdown 解析与渲染
//
// 面向聊天回复的基础可读性：标题、段落、无序 / 有序列表、引用、分隔线、围栏代码块，
// 行内粗体 / 斜体 / 删除线 / 行内代码与链接交给系统的 AttributedString(markdown:)。
// 流式输出时未闭合的代码围栏按代码块处理，直到收到结束围栏。

enum HMMarkdownBlock: Equatable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case bullet(String)
    case ordered(marker: String, text: String)
    case quote(String)
    case code(language: String, content: String)
    case rule
}

enum HMMarkdownParser {
    static func parse(_ source: String) -> [HMMarkdownBlock] {
        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var blocks: [HMMarkdownBlock] = []
        var paragraphLines: [String] = []
        var index = 0

        func flushParagraph() {
            guard !paragraphLines.isEmpty else { return }
            let joined = paragraphLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { blocks.append(.paragraph(joined)) }
            paragraphLines.removeAll()
        }

        while index < lines.count {
            let raw = lines[index]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushParagraph()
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
                blocks.append(heading)
                index += 1
                continue
            }

            if isRule(trimmed) {
                flushParagraph()
                blocks.append(.rule)
                index += 1
                continue
            }

            if let item = bulletText(trimmed) {
                flushParagraph()
                blocks.append(.bullet(item))
                index += 1
                continue
            }

            if let ordered = orderedText(trimmed) {
                flushParagraph()
                blocks.append(.ordered(marker: ordered.marker, text: ordered.text))
                index += 1
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                let quote = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                if !quote.isEmpty { blocks.append(.quote(quote)) }
                index += 1
                continue
            }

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
        guard level > 0, cursor < line.endIndex, line[cursor] == " " else { return nil }
        let text = String(line[cursor...]).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return .heading(level: level, text: text)
    }

    private static func isRule(_ line: String) -> Bool {
        let compact = line.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3 else { return false }
        guard let first = compact.first, first == "-" || first == "*" || first == "_" else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func bulletText(_ line: String) -> String? {
        for prefix in ["- ", "* ", "• ", "+ "] where line.hasPrefix(prefix) {
            let text = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { return text }
        }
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
        let afterMarker = line.index(after: cursor)
        guard afterMarker < line.endIndex, line[afterMarker] == " " else { return nil }
        let text = String(line[afterMarker...]).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (digits + ".", text)
    }
}

enum HMMarkdownInline {
    /// 把一段行内 Markdown 解析成 AttributedString；解析失败时退回纯文本。
    /// `fontSize` 来自设置里的会话字号（标准 = 17pt 正文）。
    static func attributed(_ text: String, fontSize: CGFloat) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var result = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        result.font = Font.system(size: fontSize)
        // 先收集范围再修改，避免在遍历 runs 时修改同一个 AttributedString。
        let codeRanges: [Range<AttributedString.Index>] = result.runs.compactMap { run in
            guard let intent = run.inlinePresentationIntent, intent.contains(.code) else { return nil }
            return run.range
        }
        for range in codeRanges {
            result[range].font = Font.system(size: max(11, fontSize * 0.92), design: .monospaced)
        }
        return result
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
        cache.countLimit = 512
        cache.totalCostLimit = 128 * 1024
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

/// 块级行内 Markdown 渲染缓存：键 = 传入解析器的完整字符串 + 字号 bitPattern + 色调标签。
/// 缓存已应用字号与前景色的最终 `AttributedString`（值类型，读出后只做拼接不再改它），
/// 前景色为 `HMColor` 动态令牌（渲染时按 trait 解析），浅/深色切换与现算结果一致。
/// NSCache 线程安全、内存警告自动逐出，并限制条数与近似源字节总成本。
final class HMMarkdownInlineCache: @unchecked Sendable {
    static let shared = HMMarkdownInlineCache()

    private let cache = NSCache<NSString, HMMarkdownInlineCacheBox>()

    private init() {
        cache.countLimit = 1024
        cache.totalCostLimit = 256 * 1024
    }

    func attributed(source: String, fontSize: CGFloat, toneTag: Int, tone: Color) -> AttributedString {
        let key = "\(toneTag)|\(Double(fontSize).bitPattern)|\(source)" as NSString
        if let hit = cache.object(forKey: key) {
            return hit.attributed
        }
        var slice = HMMarkdownInline.attributed(source, fontSize: fontSize)
        let ranges = slice.runs.map(\.range)
        for range in ranges {
            slice[range].foregroundColor = tone
        }
        cache.setObject(HMMarkdownInlineCacheBox(attributed: slice), forKey: key, cost: source.utf8.count + 64)
        return slice
    }
}

// MARK: - 渲染视图

struct HMMarkdownText: View {
    @EnvironmentObject private var settings: AppSettings
    let text: String
    /// 保留流式参数兼容调用点；build 93 起不再在正文末尾追加自造光标/占位，仅渲染真实文本。
    var isStreaming: Bool = false
    /// 解析结果缓存：只在文本真正变化时重新解析；父视图（例如流式输出时的 ChatView）重绘时，
    /// 历史消息不会在每次 token 到达时被重复解析/重新排版，保证长会话 VStack 渲染仍然轻量。
    @State private var blocks: [HMMarkdownBlock]

    init(text: String, isStreaming: Bool = false) {
        self.text = text
        self.isStreaming = isStreaming
        _blocks = State(initialValue: HMMarkdownBlockCache.shared.blocks(for: text))
    }

    private var bodySize: CGFloat { HMChatMetrics.scaled(HMChatMetrics.bodySize, by: settings.chatFontScale) }

    /// 连续的非代码块合并成一个可选择的 Text；代码块保留独立视图（横向滚动 + 复制按钮）。
    private enum RenderSegment {
        case text([HMMarkdownBlock])
        case code(language: String, content: String)
    }

    private var segments: [RenderSegment] {
        var result: [RenderSegment] = []
        var pending: [HMMarkdownBlock] = []
        for block in blocks {
            if case .code(let language, let content) = block {
                if !pending.isEmpty {
                    result.append(.text(pending))
                    pending.removeAll()
                }
                result.append(.code(language: language, content: content))
            } else {
                pending.append(block)
            }
        }
        if !pending.isEmpty { result.append(.text(pending)) }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HMChatMetrics.paragraphGap) {
            ForEach(0..<segments.count, id: \.self) { index in
                switch segments[index] {
                case .text(let textBlocks):
                    // 单个 Text 承载整段连续文本：SwiftUI 的 `.textSelection(.enabled)` 只能在同一个
                    // Text 内跨行拖动选择；原先每块/每行独立 Text 会把选区截断在单行或单块。
                    Text(combinedAttributed(textBlocks))
                        .lineSpacing(HMChatMetrics.bodyLineSpacing(scale: settings.chatFontScale))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .code(let language, let content):
                    HMCodeBlockView(language: language, content: content)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        .onChange(of: text) { newValue in
            blocks = HMMarkdownBlockCache.shared.blocks(for: newValue)
        }
    }

    /// 把连续的非代码块拼成单个 AttributedString，保留标题字号、行内粗体/代码、列表与引用样式。
    private func combinedAttributed(_ textBlocks: [HMMarkdownBlock]) -> AttributedString {
        var result = AttributedString()
        let bodyTone = HMColor.textPrimary.opacity(HMChatMetrics.bodyTone)
        for (index, block) in textBlocks.enumerated() {
            if index > 0 {
                var separator = AttributedString("\n\n")
                separator.font = HMChatMetrics.bodyFont(scale: settings.chatFontScale)
                result.append(separator)
            }
            switch block {
            case .paragraph(let content):
                result.append(HMMarkdownInlineCache.shared.attributed(
                    source: content, fontSize: bodySize, toneTag: 0, tone: bodyTone))
            case .heading(let level, let content):
                result.append(HMMarkdownInlineCache.shared.attributed(
                    source: content, fontSize: headingSize(level), toneTag: 1, tone: HMColor.textPrimary))
            case .bullet(let content):
                result.append(HMMarkdownInlineCache.shared.attributed(
                    source: "•  \(content)", fontSize: bodySize, toneTag: 0, tone: bodyTone))
            case .ordered(let marker, let content):
                result.append(HMMarkdownInlineCache.shared.attributed(
                    source: "\(marker)  \(content)", fontSize: bodySize, toneTag: 0, tone: bodyTone))
            case .quote(let content):
                result.append(HMMarkdownInlineCache.shared.attributed(
                    source: "│ \(content)", fontSize: bodySize, toneTag: 2, tone: HMColor.textSecondary))
            case .rule:
                var slice = AttributedString("────────────────")
                slice.font = HMChatMetrics.bodyFont(scale: settings.chatFontScale)
                let ranges = slice.runs.map(\.range)
                for range in ranges {
                    slice[range].foregroundColor = HMColor.textTertiary
                }
                result.append(slice)
            case .code:
                continue
            }
        }
        return result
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

/// 运行中状态的小脉冲点。
struct HMPulsingDot: View {
    var color: Color = HMColor.accent
    @State private var pulsing = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 6, height: 6)
            .scaleEffect(pulsing ? 1.5 : 0.9)
            .opacity(pulsing ? 0.45 : 1)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) {
                    pulsing = true
                }
            }
            .accessibilityHidden(true)
    }
}
