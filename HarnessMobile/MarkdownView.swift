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

// HMMarkdownTaskState / HMMarkdownBlock / HMMarkdownParser（纯逻辑解析 + 检查点增量）已拆到 HMMarkdownParser.swift。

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

// HMMarkdownBlockCache（全文缓存 + 最近增量检查点环 + 后台冷解析去重）已拆到 HMMarkdownBlockCache.swift；
// 行内样式缓存（HMMarkdownInlineCache）依赖 SwiftUI 渲染样式，留在本文件。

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

/// 落定通知门控（build 130 P2-1；引用语义，body 求值期 / 回调里只改引用内部，不写 SwiftUI 状态）：
/// - `blocksReady`：当期已解析出真实 blocks（非占位）。占位期（冷长文本后台解析尚未落地）`notifySettledIfNeeded`
///   一律不回调 onRevealSettled → MessageBubble 的尾部 / 复制容器不会在骨架仍显示时提前显形；
/// - `notifiedRevealID` / `notifiedText`：已派发落定通知的 (revealID, text)。同一就绪态只派发一次
///   （onAppear / onChange / blocks 落地首拍补发不重复）；流式 / 排水期间清空，下一轮落定重新派发。
final class HMMarkdownSettleGate {
    var blocksReady = false
    var notifiedRevealID: String?
    var notifiedText: String?

    func noteBlocksReady() { blocksReady = true }
    func notePlaceholder() { blocksReady = false }

    func noteUnsettled() {
        notifiedRevealID = nil
        notifiedText = nil
    }
}

/// 外部注入的揭示状态盒引用（build 136）：行视图按消息 id 缓存后传入 `MessageBubble` → `HMMarkdownText`，
/// 同一消息跨 UIKit cell 复用保持同一实例（逐字进度不重置、不重播）。只透传引用，状态盒仍由 HMMarkdownText 创建。
typealias HMRevealBox = HMStreamRevealBox

struct HMMarkdownText: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.hmStreamTailMessageID) private var streamTailMessageID
    let text: String
    /// 流式参数：整条流式消息按最终渲染顺序全局揭示（prose / 列表每行 / 引用逐字；代码 / 表格 /
    /// 分隔线原子块轮到才出现，只有原子块做一次性淡入）；逐字揭示类块直接显示（build 133，不淡入/不下移）；
    /// 生成结束后跨块排水打完再切普通 Text。
    /// 历史消息完全走原路径，零额外时钟与渲染开销。
    var isStreaming: Bool = false
    /// 消息 / 文本身份：变化时揭示队列立即对齐全文（不重播旧动画）。缺省空串由视图身份保证隔离。
    var revealID: String = ""
    /// 该条 ChatMessage 的 UUID（仅 MessageBubble 路径提供）：用于「新消息到达 → 立即结束排水」判定。
    var trackedTailID: UUID? = nil
    /// 揭示全部落定（切回普通 Text）时异步回调：MessageBubble 据此再显示尾部 / 复制按钮。
    var onRevealSettled: (() -> Void)? = nil
    /// 外部注入的揭示状态盒（build 136；nil = 内部创建，旧路径行为完全不变）：UIKit cell 复用/重排时由行视图
    /// 按消息 id 传入同一实例，逐字进度保留、滚出屏幕再回来不重播。
    let externalRevealBox: HMRevealBox?
    /// 流式块级到达记录（引用语义）：只在揭示期间记录首次出现的原子块（code/table/rule）；
    /// 逐字揭示类块（prose/list/quote）不登记（不套 arrival 淡入，避免刚露出 1–2 字时先淡入再落位跳动）。
    @State private var arrivals = HMStreamArrivalTracker()
    /// 揭示状态盒（引用语义）：跨「流式 → 排水 → 普通 Text」存活；队列 / 游标在盒内，跨块不重建。
    /// 初值取注入的外部盒（同一消息跨 cell 同一实例），未注入时内部新建（旧路径不变）。
    @State private var revealBox: HMStreamRevealBox
    /// 已落定快速路径的按文本缓存（build 136，引用语义）：blocks / 渲染项 / prose 组合文本；
    /// text（或字号）变化自动重建，历史已落定行在 75ms flush 触发的全页重算中直接命中。
    @State private var renderCache = RenderCache()
    /// 揭示回调（块边界 / 排水完成）由揭示视图异步递增，触发 body 重算 → 切下一块或切回普通 Text。
    @State private var revealTick = 0
    /// 后台冷解析结果（P0-C）：只在 text 完全一致时使用（文本已替换则弃用，绝不显示旧文本的块）。
    @State private var asyncBlocks: AsyncBlocks?
    /// 落定通知门控（P2-1）：占位期不回调 onRevealSettled；blocks 落地首拍补发、同一就绪态去重。
    @State private var settleGate = HMMarkdownSettleGate()
    /// 应用内侧边栏：当前弹出的应用内 Safari sheet 链接（关闭后置 nil 恢复对话页）。
    @State private var browserLink: HMLinkBrowserItem?

    init(text: String, isStreaming: Bool = false, revealID: String = "", trackedTailID: UUID? = nil,
         onRevealSettled: (() -> Void)? = nil, externalRevealBox: HMRevealBox? = nil) {
        self.text = text
        self.isStreaming = isStreaming
        self.revealID = revealID
        self.trackedTailID = trackedTailID
        self.onRevealSettled = onRevealSettled
        self.externalRevealBox = externalRevealBox
        _revealBox = State(initialValue: externalRevealBox ?? HMStreamRevealBox())
    }

    private var bodySize: CGFloat { HMChatMetrics.scaled(HMChatMetrics.bodySize, by: settings.chatFontScale) }

    /// 揭示是否按「立即对齐全文」处理（build 135）：系统减弱动态效果，或「打字机速度 = 直接显示」。
    /// 传给 revealBox.sync / 揭示参数 / 原子块淡入：队列直接 snap（不逐字、不挂 30fps 时钟），
    /// 与 reduceMotion 同一路径，不额外增加时钟或状态。
    private var effectiveReduceMotion: Bool {
        reduceMotion || settings.typewriterSpeed.isInstant
    }

    /// 当前「打字机速度」档位的逐字速率（字符/秒）：慢 12 / 标准 18 / 快 26。
    /// 「直接显示」档 rate 为 nil → 回退标准速率仅作参数占位（该档已由 effectiveReduceMotion 强制 snap）。
    private var typewriterRate: Double {
        settings.typewriterSpeed.revealRate
    }

    /// 时间线尾条判定：`@Entry hmStreamTailMessageID` 与 trackedTailID 不等（新消息到达）→ 立即对齐全文。
    private var streamIsTail: Bool {
        guard let tail = streamTailMessageID, let tracked = trackedTailID else { return true }
        return tail == tracked
    }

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

        /// 可逐字揭示的块：prose（段落+标题）/ 列表 / 引用。代码 / 表格 / 分隔线只做块级淡入。
        var isRevealable: Bool {
            switch self {
            case .prose, .list, .quote: return true
            case .table, .code, .rule: return false
            }
        }
    }

    /// 渲染项身份 = 种类 + 首块在 `blocks` 中的下标：流式追加只改变最后一项的内容，
    /// 已存在项的 id 不变（替代原先 `ForEach(0..<items.count)` 的 index 身份，避免重挂载 / 丢状态）。
    private struct RenderEntry: Identifiable {
        let id: String
        let item: RenderItem
    }

    /// 渲染计划：渲染项 + 全局揭示单元（按最终渲染顺序展开；随 blocks 在 body 内重建，解析与行内样式走缓存）。
    /// 揭示进度不在此处：它由 `HMStreamRevealBox`（引用语义）的全局字符游标单独驱动，
    /// 每帧只重绘当前揭示单元，不重排 / 不重解析全部块。
    private struct RenderPlan {
        let items: [RenderEntry]
        let units: [HMStreamRevealUnit]
        let startOffsets: [Int]
        let indexByID: [String: Int]

        func unit(_ id: String) -> (unit: HMStreamRevealUnit, startOffset: Int)? {
            guard let index = indexByID[id] else { return nil }
            return (units[index], startOffsets[index])
        }
    }

    /// 已落定快速路径的按文本缓存（build 136；引用语义，body 求值期只改引用内部，不写 SwiftUI 状态）：
    /// - `blocks*`：同一 text 上一拍解析出的 blocks（跳过重复 NSCache 全文键哈希 / 增量前缀匹配）；
    /// - `items*`：块 → 渲染项（非揭示行只需要它，不构造揭示单元 / 不算 charCount / 不拼行内 key）；
    /// - `combined*`：prose 组合 AttributedString，key = text + chatFontScale（标题字号随档位）；
    /// - `blocksStreamedOnly` / `promotedKey`：流式中间版本（只进增量环）落定后补写一次全文缓存。
    /// text 变化（流式追加 / 文本被替换）→ key 不匹配自动重建；历史已落定行在 75ms flush 触发的
    /// 全页重算中直接命中，不再每次重建。
    private final class RenderCache {
        var blocksKey: String?
        var blocks: [HMMarkdownBlock]?
        var blocksStreamedOnly = false
        var promotedKey: String?
        var itemsKey: String?
        var items: [RenderEntry] = []
        var combinedKey: String?
        var combinedScaleBits: UInt64 = 0
        var combinedByID: [String: AttributedString] = [:]
        /// 揭示队列最近一次 sync 时的 text（nil = 从未 sync，纯历史行）。
        var revealSyncedKey: String?
    }

    private static func makeRenderItems(from blocks: [HMMarkdownBlock]) -> [RenderEntry] {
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

    /// 把渲染项展开为全局揭示单元：
    /// - prose / 引用各 1 个可揭示单元；列表每行 1 个可揭示单元（id "渲染项 id#行号"）；
    /// - 代码 / 表格 / 分隔线为原子单元（charCount 0，游标轮到才出现）。
    /// 全局字符流按可揭示单元的 charCount 累加；原子单元的 startOffset 不消耗字符。
    private static func makePlan(from blocks: [HMMarkdownBlock]) -> RenderPlan {
        let items = makeRenderItems(from: blocks)
        var units: [HMStreamRevealUnit] = []
        for entry in items {
            switch entry.item {
            case .prose(let textBlocks):
                units.append(HMStreamRevealUnit(id: entry.id, isRevealable: true,
                                                charCount: proseCharacterCount(textBlocks)))
            case .list(let listBlocks):
                for (rowIndex, block) in listBlocks.enumerated() {
                    units.append(HMStreamRevealUnit(id: "\(entry.id)#\(rowIndex)", isRevealable: true,
                                                    charCount: listCharacterCount(block)))
                }
            case .quote(let content):
                units.append(HMStreamRevealUnit(id: entry.id, isRevealable: true,
                                                charCount: inlineCharacterCount(content, style: .quote)))
            case .table, .code, .rule:
                units.append(HMStreamRevealUnit(id: entry.id, isRevealable: false, charCount: 0))
            }
        }
        var startOffsets: [Int] = []
        startOffsets.reserveCapacity(units.count)
        var indexByID: [String: Int] = [:]
        indexByID.reserveCapacity(units.count)
        var offset = 0
        for (index, unit) in units.enumerated() {
            startOffsets.append(offset)
            indexByID[unit.id] = index
            if unit.isRevealable { offset += unit.charCount }
        }
        return RenderPlan(items: items, units: units, startOffsets: startOffsets, indexByID: indexByID)
    }

    /// 行内字符数：与视图构造走同一解析与缓存（字号不影响 Markdown 解析出的字符，固定 17 命中缓存）。
    private static func inlineCharacterCount(_ source: String, style: HMMarkdownInlineStyle) -> Int {
        HMMarkdownInlineCache.shared.attributed(source: source, fontSize: 17, style: style).characters.count
    }

    /// 连续 prose（段落 + 标题以 "\n\n" 拼接）的字符数，与 `combinedAttributed` 的拼接一致。
    private static func proseCharacterCount(_ blocks: [HMMarkdownBlock]) -> Int {
        var count = 0
        var isFirst = true
        for block in blocks {
            switch block {
            case .paragraph(let content):
                if !isFirst { count += 2 }
                count += inlineCharacterCount(content, style: .body)
                isFirst = false
            case .heading(let level, let content):
                if !isFirst { count += 2 }
                count += inlineCharacterCount(content, style: level == 1 ? .headingBold : .headingSemibold)
                isFirst = false
            default:
                continue
            }
        }
        return count
    }

    private static func listCharacterCount(_ block: HMMarkdownBlock) -> Int {
        switch block {
        case .bullet(_, let text), .ordered(_, _, let text):
            return inlineCharacterCount(text, style: .body)
        case .task(_, let state, let text):
            return inlineCharacterCount(text, style: state == .done ? .listDone : .body)
        default:
            return 0
        }
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .tint(HMMarkdownStyle.accent)
            .textSelection(.enabled)
            // 链接点击按「网页链接默认打开方式」分流（官方 linkOpening）；只接管本视图子树内的 Text/Markdown 链接。
            .environment(\.openURL, OpenURLAction { url in openLink(url) })
            .sheet(item: $browserLink) { item in
                HMInAppBrowserView(url: item.url) { browserLink = nil }
                    .ignoresSafeArea()
            }
            .onAppear { notifySettledIfNeeded() }
            .onChange(of: isStreaming) { _, streaming in
                if !streaming { arrivals.reset() }
                notifySettledIfNeeded()
            }
            .onChange(of: reduceMotion) { _, _ in notifySettledIfNeeded() }
            .onChange(of: streamTailMessageID) { _, _ in notifySettledIfNeeded() }
            .onChange(of: revealID) { _, _ in notifySettledIfNeeded() }
            .onChange(of: revealTick) { _, _ in
                notifySettledIfNeeded()
            }
    }

    /// 链接点击分流：应用内侧边栏 → 应用内 SFSafariViewController sheet；默认浏览器 → 系统浏览器；
    /// 非 HTTP(S) 链接交回系统默认处理，非法网页链接直接忽略（不崩溃）。
    private func openLink(_ url: URL) -> OpenURLAction.Result {
        switch HMLinkOpenPolicy.route(for: url, mode: settings.linkOpenMode) {
        case .inAppSidebar(let target):
            browserLink = HMLinkBrowserItem(url: target)
            return .handled
        case .defaultBrowser(let target):
            UIApplication.shared.open(target)
            return .handled
        case .system:
            return .systemAction
        case .reject:
            return .discarded
        }
    }

    /// 当期内容：blocks 已确定 → 非揭示 / 已落定行走快速路径（build 136：不构造揭示单元、不 makePlan），
    /// 流式尾行 / 排水中的行仍走原渲染路径（同步，语义零变化）；未确定 → 轻量占位。
    @ViewBuilder
    private var content: some View {
        if let blocks = resolveBlocks() {
            if usesSettledFastPath {
                settledRenderedBlocks(blocks)
            } else {
                renderedBlocks(blocks)
            }
        } else {
            skeletonPlaceholder
        }
    }

    /// 冷解析占位（P0-C）：长冷文本解析未完成时显示三行轻量骨架（不解析、不挂时钟、不播动画，
    /// 也不显示旧文本的块 —— 宁可短暂占位也不串错文本）。块到达后按真实内容渲染。
    private var skeletonPlaceholder: some View {
        VStack(alignment: .leading, spacing: 10) {
            skeletonBar(trailingInset: 0)
            skeletonBar(trailingInset: 28)
            skeletonBar(trailingInset: 132)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
        // P0-C 后台冷解析只在占位可见期间存在：id 随 text 变化重启；占位消失（已解析 / 文本替换）
        // 自动取消等待（在途 detached 解析完成仍写缓存/增量环，供后续续解析）。缓存/增量/短文本
        // 同步路径不渲染占位，因此不挂载任何任务（零附加开销）。
        // 先查缓存：别的视图（同文本）或上一次在途解析已写完 → 回写状态触发重绘（不会卡在占位）；
        // 否则 parseInBackground（同 text 在途任务共享去重），完成后回主线程写状态。
        .task(id: text) {
            if let ready = asyncBlocks, ready.text == text { return }
            if let hit = HMMarkdownBlockCache.shared.cachedBlocks(for: text) {
                asyncBlocks = AsyncBlocks(text: text, blocks: hit)
                return
            }
            // P2-2：冷长流式文本在首个解析落地前可能每个 chunk 都改 text（.task(id:) 反复重启）。
            // 先让出 ~12ms 再解析：连发 chunk 只在文本稍停后启动一次 detached 全文解析（旧等待被取消；
            // 已在途的 detached 解析完成仍入缓存/增量环），避免为过期文本并发多个整段解析。
            try? await Task.sleep(for: .milliseconds(12))
            if Task.isCancelled { return }
            if let hit = HMMarkdownBlockCache.shared.cachedBlocks(for: text) {
                asyncBlocks = AsyncBlocks(text: text, blocks: hit)
                return
            }
            let result = await HMMarkdownBlockCache.shared.parseInBackground(for: text)
            if Task.isCancelled { return }
            asyncBlocks = AsyncBlocks(text: text, blocks: result.blocks)
        }
    }

    private func skeletonBar(trailingInset: CGFloat) -> some View {
        return RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(HMColor.surfaceMuted)
            .frame(height: 12)
            .padding(.trailing, trailingInset)
    }

    /// 当期 blocks 解析（P0-C 冷解析 + B3 增量）：顺序固定，绝不返回旧文本的块。
    /// 1) 本视图已收到的后台解析结果（text 完全一致）→ 直接用；
    /// 2) 全文缓存命中 → 同步即时（首屏短会话 / 已流式解析过的消息零延迟）；
    /// 3) 最近记录是本文本的精确 UTF-8 字节前缀且有前缀收益（检查点 lineIndex > 0）→ 同步只解析新增尾段
    ///    （流式 / 追加当期进入揭示计划）；
    /// 4) 其余同步整段：短文本（≤ 上限），或流式 + 仅有初始检查点前缀记录（无收益，续解析 == 整段）；
    /// 5) 冷长文本（含仅初始检查点前缀记录的非流式长文本）→ nil（占位 + `.task(id: text)` 后台解析）。
    private func resolveBlocks() -> [HMMarkdownBlock]? {
        // build 136：同一 text 上一拍已解析出的 blocks 直接复用（跳过重复 NSCache 全文键哈希 / 增量前缀匹配）。
        if renderCache.blocksKey == text, let cached = renderCache.blocks {
            settleGate.noteBlocksReady()
            return cached
        }
        if let ready = asyncBlocks, ready.text == text {
            settleGate.noteBlocksReady()
            rememberBlocks(ready.blocks, for: text, streamedOnly: false)
            return ready.blocks
        }
        let cache = HMMarkdownBlockCache.shared
        let cached = cache.cachedBlocks(for: text)
        let match = cached == nil ? cache.incrementalMatch(for: text) : HMMarkdownIncrementalMatch.none
        let mode = HMMarkdownTextPolicy.parseMode(
            isCached: cached != nil,
            incrementalMatch: match,
            utf8Count: text.utf8.count,
            isStreaming: isStreaming)
        let blocks: [HMMarkdownBlock]?
        // build 136：流式中间版本只写增量环、不写全文缓存（否则长回复每个 flush 的中间文本会把历史消息挤出
        // 2MB 全文缓存）；收口（isStreaming == false）/ 非流式文本仍按原语义写全文缓存。
        var streamedOnly = false
        switch mode {
        case .cached:
            blocks = cached
        case .incremental:
            if isStreaming {
                blocks = cache.incrementalBlocks(for: text, storeInFullCache: false) ?? cache.fullBlocks(for: text)
                streamedOnly = true
            } else {
                blocks = cache.incrementalBlocks(for: text) ?? cache.fullBlocks(for: text)
            }
        case .synchronousFull:
            if isStreaming {
                blocks = cache.fullBlocks(for: text, storeInFullCache: false)
                streamedOnly = true
            } else {
                blocks = cache.fullBlocks(for: text)
            }
        case .background:
            blocks = nil
        }
        // 占位期（blocks == nil）由门控挡住落定通知；blocks 就绪后才允许 onRevealSettled。
        if blocks == nil { settleGate.notePlaceholder() } else { settleGate.noteBlocksReady() }
        if let resolved = blocks { rememberBlocks(resolved, for: text, streamedOnly: streamedOnly) }
        return blocks
    }

    /// 原渲染路径（blocks 已确定，流式尾行 / 排水中的行）：渲染项 + 揭示计划 + 当期 reveal 快照。
    /// 在 body 内同步求值（计划与揭示单元的字符口径同源；流式新文本当期进入揭示队列，不等后台解析）。
    @ViewBuilder
    private func renderedBlocks(_ blocks: [HMMarkdownBlock]) -> some View {
        let plan = Self.makePlan(from: blocks)
        let _ = revealTick
        let snapshot = revealSnapshot(plan)
        // 占位期被 settleGate 挡下的落定通知在 blocks 落地首拍（或随后拍）补发；同一 (revealID, text)
        // 只派发一次（onRevealSettled 仅在 async 中回调，不写状态）。
        let _ = notifySettledIfNeeded()
        let visibleItems = plan.items.filter { entryVisible($0, progress: snapshot.progress) }
        let arrivalStreaming = isStreaming || snapshot.revealing
        VStack(alignment: .leading, spacing: HMChatMetrics.paragraphGap) {
            ForEach(visibleItems) { entry in
                if entry.item.isRevealable {
                    // build 133：prose / list / quote 由前缀揭示逐字出现，直接显示——不套 arrival 淡入与 +2pt 下移，
                    // 也不调用 arrivals.arrive（tracker 不记非原子块）。
                    itemView(entry, plan: plan, progress: snapshot.progress)
                } else {
                    // 只有原子块（code/table/rule，charCount=0 轮到才整块出现）做一次性 arrival 淡入。
                    HMBlockArrivalFade(arriving: arrivals.arrive(entry.id, streaming: arrivalStreaming),
                                       reduceMotion: effectiveReduceMotion) {
                        itemView(entry, plan: plan, progress: snapshot.progress)
                    }
                }
            }
        }
    }

    /// 后台冷解析结果（text 用于确认结果属于当前文本）。
    private struct AsyncBlocks: Equatable {
        let text: String
        let blocks: [HMMarkdownBlock]
    }

    /// 每个单元的进度快照（不可变，传给子视图构造）：未轮到的不渲染，当前单元挂揭示视图，其余普通 Text。
    private struct RevealSnapshot {
        let revealing: Bool
        let progress: [String: HMStreamRevealUnitProgress]
    }

    /// 同步整个揭示队列（幂等）：流式保留进度；完成进入 / 继续排水；
    /// reduceMotion（含「直接显示」档）/ 非尾条（新消息到达）/ 历史 / 消息身份变化 → 立即对齐全文。
    /// 每次 body 同步都传入当前档位速率（build 135：设置修改立即生效，不重置游标 / 首帧基准）。
    private func revealSnapshot(_ plan: RenderPlan) -> RevealSnapshot {
        // build 136：记录揭示队列已对齐到的文本（`usesSettledFastPath` 用：曾流式行必须等队列对齐到当期
        // 文本且无未揭示字符才走快速路径；收口同批新增文本 / 原地追加仍走原路径 finish 排水）。
        renderCache.revealSyncedKey = text
        revealBox.sync(units: plan.units,
                       revealID: revealID,
                       isStreaming: isStreaming,
                       reduceMotion: effectiveReduceMotion,
                       isTail: streamIsTail,
                       rate: typewriterRate)
        // body 级 snap（排水期间切 reduceMotion / 新消息到达 / 消息身份变化 / 重分类追平）没有
        // isStreaming 变化也没有 revealTick：消费一次「revealing → 落定」边沿，异步补 onRevealSettled。
        if revealBox.consumeSettledEdge() { notifySettledIfNeeded() }
        guard revealBox.isRevealing else { return RevealSnapshot(revealing: false, progress: [:]) }
        var progress: [String: HMStreamRevealUnitProgress] = [:]
        progress.reserveCapacity(plan.units.count)
        for unit in plan.units {
            progress[unit.id] = revealBox.progress(of: unit.id)
        }
        return RevealSnapshot(revealing: true, progress: progress)
    }

    /// 渲染项是否已轮到：已轮到的单元才渲染（游标之后的块不占位、不提前露出）。
    private func entryVisible(_ entry: RenderEntry,
                              progress: [String: HMStreamRevealUnitProgress]) -> Bool {
        guard !progress.isEmpty else { return true }
        switch entry.item {
        case .list(let listBlocks):
            return listBlocks.indices.contains { index in
                progress["\(entry.id)#\(index)"] != .hidden
            }
        default:
            return progress[entry.id] != .hidden
        }
    }

    @ViewBuilder
    private func itemView(_ entry: RenderEntry, plan: RenderPlan,
                          progress: [String: HMStreamRevealUnitProgress]) -> some View {
        switch entry.item {
        case .prose(let textBlocks):
            // 单个 Text 承载整段连续文本：SwiftUI 的 `.textSelection(.enabled)` 只能在同一个
            // Text 内跨行拖动选择；原先每块/每行独立 Text 会把选区截断在单行或单块。
            proseView(textBlocks, unitID: entry.id, plan: plan, progress: progress)
        case .list(let listBlocks):
            listView(listBlocks, entryID: entry.id, plan: plan, progress: progress)
        case .quote(let content):
            HMMarkdownQuoteView(content: content,
                                scale: settings.chatFontScale,
                                reveal: revealParams(for: entry.id, plan: plan, progress: progress))
        case .table(let header, let rows):
            HMMarkdownTableBlockView(header: header, rows: rows, scale: settings.chatFontScale)
        case .code(let language, let content):
            HMCodeBlockView(language: language, content: content)
        case .rule:
            HMDivider()
                .padding(.vertical, HMChatMetrics.compact)
        }
    }

    /// 组装当前揭示单元的揭示参数：仅 `.revealing` 的单元返回非 nil（其余走普通 Text / 整块显示）。
    /// `onBoundary` / `onFinished` 由揭示视图异步回调 → 递增 `revealTick` 触发 body 重算
    /// （切下一块 / 切回普通 Text，一次块边界一次重算，不是每帧）。
    private func revealParams(for unitID: String, plan: RenderPlan,
                              progress: [String: HMStreamRevealUnitProgress]) -> HMStreamRevealParams? {
        guard progress[unitID] == .revealing, let resolved = plan.unit(unitID) else { return nil }
        return HMStreamRevealParams(box: revealBox,
                                    revealID: revealID,
                                    trackedTailID: trackedTailID,
                                    key: unitID,
                                    startOffset: resolved.startOffset,
                                    charCount: resolved.unit.charCount,
                                    isStreaming: isStreaming,
                                    reduceMotion: effectiveReduceMotion,
                                    onBoundary: { revealTick &+= 1 },
                                    onFinished: { revealTick &+= 1 })
    }

    /// 当前揭示单元的 prose：只剩它轮到（.revealing）时走「已揭示前缀」布局（未揭示文本不占位）；
    /// 已完成或未轮到（后者不会渲染）走普通 Text 路径。
    private func proseView(_ textBlocks: [HMMarkdownBlock], unitID: String, plan: RenderPlan,
                           progress: [String: HMStreamRevealUnitProgress]) -> some View {
        return HMStreamRevealText(attributed: cachedCombined(textBlocks, id: unitID),
                                  lineSpacing: HMChatMetrics.bodyLineSpacing(scale: settings.chatFontScale),
                                  reveal: revealParams(for: unitID, plan: plan, progress: progress))
    }

    /// 列表：每行是全局队列里的独立单元（id "渲染项 id#行号"），逐行依次揭示；
    /// 未轮到的行不渲染，已完成的行走普通 Text，当前行挂揭示参数。
    @ViewBuilder
    private func listView(_ listBlocks: [HMMarkdownBlock], entryID: String, plan: RenderPlan,
                          progress: [String: HMStreamRevealUnitProgress]) -> some View {
        VStack(alignment: .leading, spacing: HMMarkdownStyle.listGap) {
            ForEach(0..<listBlocks.count, id: \.self) { rowIndex in
                let unitID = "\(entryID)#\(rowIndex)"
                if progress.isEmpty || progress[unitID] != .hidden {
                    HMMarkdownListRow(block: listBlocks[rowIndex],
                                      scale: settings.chatFontScale,
                                      reveal: revealParams(for: unitID, plan: plan, progress: progress))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 揭示已落定（非流式、无未揭示字符且当期 blocks 已就绪 ≠ 占位）时异步回调：MessageBubble 据此显示尾部 / 复制按钮。
    /// build 130 P2-1：占位期（冷长文本后台解析尚未落地、仍是 skeletonPlaceholder）绝不回调，避免 footer 在骨架
    /// 还显示时提前显形；blocks 落地后的渲染首拍由 renderedBlocks 调本方法补发；流式 / 排水期间清空已通知标记，
    /// 下一轮落定重新派发；同一 (revealID, text) 只派发一次。
    private func notifySettledIfNeeded() {
        if isStreaming || revealBox.isRevealing {
            settleGate.noteUnsettled()
            return
        }
        guard let onRevealSettled, settleGate.blocksReady else { return }
        if settleGate.notifiedRevealID == revealID, settleGate.notifiedText == text { return }
        settleGate.notifiedRevealID = revealID
        settleGate.notifiedText = text
        DispatchQueue.main.async(execute: onRevealSettled)
    }

    /// 把连续的段落/标题拼成单个 AttributedString，保留标题字号/字重与行内粗体、斜体、
    /// 删除线、行内代码（含文件名强调色 + 浅底）与链接样式。
    /// `HMStreamRevealText` 揭示分支直接切该文本的已揭示前缀，这里保持纯文本。
    private func combinedAttributed(_ textBlocks: [HMMarkdownBlock]) -> AttributedString {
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
        return result
    }

    // MARK: - 已落定 / 非揭示快速路径（build 136）

    /// 已落定快速路径条件：
    /// - 非流式且揭示状态盒当前没有未揭示字符（历史行 / 排水已结束的曾流式行）；
    /// - 从未 sync 过揭示队列的纯历史行（revealSyncedKey == nil）→ 直接快速路径；
    /// - 曾 sync 过的行：只有揭示队列对齐的正是当期 text（revealSyncedKey == text）才走快速路径——
    ///   收口同批新增文本 / 非流式原地追加（text 变新）仍走 renderedBlocks 原路径，由队列按原来
    ///   `wasStreaming` 粘性 / finish / 排水语义处理（build 128「收口同批新增不 snap」不变）。
    /// 流式尾行（isStreaming == true）与仍在逐字排水（revealBox.isRevealing == true）一律走原路径。
    private var usesSettledFastPath: Bool {
        guard !isStreaming, !revealBox.isRevealing else { return false }
        guard let synced = renderCache.revealSyncedKey else { return true }
        return synced == text
    }

    /// 非揭示 / 已落定快速路径：不构造揭示单元、不调用 makePlan（不算 charCount / 不查行内字符缓存）、
    /// 不同步 revealBox；只用按 text 缓存的渲染项渲染（prose 组合文本也走缓存）。
    /// 分支结构与 renderedBlocks 落定态一致（可揭示块直出 itemView；原子块仍包 HMBlockArrivalFade(arriving: false)），
    /// 视图身份 / 层级与落定后的原路径相同；落定通知照旧由 notifySettledIfNeeded 门控派发一次。
    @ViewBuilder
    private func settledRenderedBlocks(_ blocks: [HMMarkdownBlock]) -> some View {
        let items = settledRenderItems(blocks)
        let plan = settledPlan(items)
        let _ = promoteSettledBlocksIfNeeded(blocks)
        let _ = notifySettledIfNeeded()
        VStack(alignment: .leading, spacing: HMChatMetrics.paragraphGap) {
            ForEach(items) { entry in
                if entry.item.isRevealable {
                    itemView(entry, plan: plan, progress: [:])
                } else {
                    HMBlockArrivalFade(arriving: false, reduceMotion: effectiveReduceMotion) {
                        itemView(entry, plan: plan, progress: [:])
                    }
                }
            }
        }
    }

    /// 已落定渲染项（按 text 缓存）：只做 `makeRenderItems`（块 → 渲染项），不构造揭示单元、不算字符数。
    private func settledRenderItems(_ blocks: [HMMarkdownBlock]) -> [RenderEntry] {
        if renderCache.itemsKey == text { return renderCache.items }
        let items = Self.makeRenderItems(from: blocks)
        renderCache.itemsKey = text
        renderCache.items = items
        return items
    }

    /// 已落定快速路径的占位计划：只带渲染项（供 itemView 复用），**不携带任何揭示单元**；
    /// progress 为空 → revealParams 恒 nil → prose / list / quote 全部走普通 Text（与落定态原路径逐项一致）。
    private func settledPlan(_ items: [RenderEntry]) -> RenderPlan {
        RenderPlan(items: items, units: [], startOffsets: [], indexByID: [:])
    }

    /// 记住当期 blocks（按 text 失效）：快速路径与下一次同文本 body 求值直接复用。
    /// `streamedOnly`：本次 blocks 是流式中间版本（只进了增量环、没写全文缓存）→ 落定后补写一次全文缓存。
    private func rememberBlocks(_ blocks: [HMMarkdownBlock], for source: String, streamedOnly: Bool) {
        renderCache.blocksKey = source
        renderCache.blocks = blocks
        renderCache.blocksStreamedOnly = streamedOnly
        renderCache.promotedKey = nil
    }

    /// 流式中间版本（未写全文缓存）的行落定后补写一次全文缓存：之后回看 / 重建该行直接命中，
    /// 不退回冷解析占位（长单段回复检查点仍为初始态时尤其重要）。只写全文缓存，不动增量环。
    private func promoteSettledBlocksIfNeeded(_ blocks: [HMMarkdownBlock]) {
        guard renderCache.blocksStreamedOnly, renderCache.promotedKey != text else { return }
        renderCache.promotedKey = text
        HMMarkdownBlockCache.shared.promoteBlocksToFullCache(blocks, for: text)
    }

    /// prose 组合 AttributedString 缓存：key = text + chatFontScale（标题字号随档位）。
    /// 历史已落定行不再重复 append / 拷贝整段 AttributedString；文本或字号变化才重建。
    private func cachedCombined(_ textBlocks: [HMMarkdownBlock], id: String) -> AttributedString {
        let cache = renderCache
        let scaleBits = Double(settings.chatFontScale).bitPattern
        if cache.combinedKey != text || cache.combinedScaleBits != scaleBits {
            cache.combinedKey = text
            cache.combinedScaleBits = scaleBits
            cache.combinedByID.removeAll(keepingCapacity: true)
        }
        if let hit = cache.combinedByID[id] { return hit }
        let built = combinedAttributed(textBlocks)
        cache.combinedByID[id] = built
        return built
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
    /// 流式 / 排水期间：只有当前揭示行带揭示参数（key 含行号）；已完成 / 未轮到的行为 nil 或不渲染。
    var reveal: HMStreamRevealParams? = nil

    private var fontSize: CGFloat { HMChatMetrics.scaled(HMChatMetrics.bodySize, by: scale) }
    private var bodyFont: Font { Font.system(size: fontSize) }
    private var numberFont: Font { Font.system(size: HMChatMetrics.scaled(13, by: scale)).monospacedDigit() }

    var body: some View {
        switch block {
        case .bullet(let level, let text):
            row(level: level, marker: Text("•"), markerFont: bodyFont, markerColor: HMColor.textSecondary,
                attributed: content(text, style: .body))
        case .ordered(let level, let marker, let text):
            row(level: level, marker: Text(marker), markerFont: numberFont, markerColor: HMColor.textSecondary,
                attributed: content(text, style: .body))
        case .task(let level, let state, let text):
            row(level: level, marker: Image(systemName: taskSymbol(state)), markerFont: bodyFont,
                markerColor: state == .active ? HMMarkdownStyle.accent : HMColor.textSecondary,
                attributed: content(text, style: state == .done ? .listDone : .body))
        default:
            EmptyView()
        }
    }

    private func row<Marker: View>(
        level: Int,
        marker: Marker,
        markerFont: Font,
        markerColor: Color,
        attributed: AttributedString
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HMMarkdownStyle.markerSpacing) {
            marker
                .font(markerFont)
                .foregroundStyle(markerColor)
                .frame(minWidth: HMMarkdownStyle.markerMinWidth, alignment: .trailing)
            // 普通行（reveal == nil）走原 Text；流式当前行只布局已揭示前缀。
            HMStreamRevealText(attributed: attributed,
                               lineSpacing: HMChatMetrics.bodyLineSpacing(scale: scale),
                               reveal: reveal)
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
    /// 流式 / 排水期间且该引用是揭示目标时非 nil；否则普通 Text。
    var reveal: HMStreamRevealParams? = nil

    private var fontSize: CGFloat { HMChatMetrics.scaled(HMChatMetrics.bodySize, by: scale) }

    var body: some View {
        HMStreamRevealText(attributed: HMMarkdownInlineCache.shared.attributed(source: content, fontSize: fontSize, style: .quote),
                           lineSpacing: HMChatMetrics.bodyLineSpacing(scale: scale),
                           reveal: reveal)
            .padding(.leading, HMMarkdownStyle.quoteLeading)
            .padding(.vertical, HMMarkdownStyle.quoteVertical)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: HMMarkdownStyle.quoteBarCornerRadius, style: .continuous)
                    .fill(HMMarkdownStyle.quoteBar)
                    .frame(width: HMMarkdownStyle.quoteBarWidth)
            }
    }
}

// 表格样式令牌 / 列宽布局 / 宽度缓存 / HMMarkdownTableBlockView 已拆到 MarkdownTable.swift。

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
