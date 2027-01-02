import Foundation
import UIKit

// HMNativeMarkdownBlockViews.swift — 原生 Markdown 视图层（纯 UIKit / TextKit 1，无 SwiftUI、无上层类型依赖）。
// 消费 HMNativeMarkdownDocumentLayout（HMNativeMarkdownLayout.swift）的固定 frame：
// - 文本块（prose/listItem/quote）：自建 NSTextStorage + HMNativeRevealLayoutManager + NSTextContainer 的只读 UITextView，
//   与测量端同一 attributed + 同一宽度 + 同一 lineFragmentPadding(0)/usesFontLeading(true) 参数 → 高度/折行与布局一致；
// - 揭示只改 HMNativeRevealLayoutManager.revealedUTF16Length（全文布局不动、只裁剪绘制区间）+ alpha/交互，
//   不重建 AttributedString、不重排、不改 frame；
// - code/table/rule：原生自定义视图，frame 全部来自 layout.item。
// 视觉数值对齐 MarkdownView.swift / MarkdownTable.swift / HMNativeMarkdownStyle / HMNativePalette。

// MARK: - 揭示文本视图（prose / listItem / quote 正文）

/// 只读 UITextView：携带 HMNativeRevealLayoutManager 做全文裁剪绘制；
/// 自绘 `.hmInlineCodeFill` 行内代码浅底（圆角矩形，避免 TextKit backgroundColor 直角差异）。
final class HMNativeMarkdownRevealTextView: UITextView, UITextViewDelegate {
    /// 链接点击转发（true = 已处理，应返回 false 阻止系统打开）。
    var onLinkTapped: ((URL) -> Void)?

    private let revealManager: HMNativeRevealLayoutManager
    private let textStorageRef: NSTextStorage
    /// 该 UITextView 的全文不可变。按 run 只扫描一次，无 inline code 的长文本后续重绘不再扫已揭示前缀。
    private lazy var inlineCodeRanges: [NSRange] = {
        var ranges: [NSRange] = []
        let all = NSRange(location: 0, length: textStorageRef.length)
        textStorageRef.enumerateAttribute(.hmInlineCodeFill, in: all) { value, range, _ in
            if (value as? Bool) == true, range.length > 0 { ranges.append(range) }
        }
        return ranges
    }()
    /// 行内代码浅底圆角（自绘；对齐卡片小圆角观感）。
    static let inlineCodeFillCornerRadius: CGFloat = 4

    init(attributed: NSAttributedString, frame: CGRect, lineSpacing: CGFloat, wrap: Bool) {
        // 与 HMNativeTextMeasurer.measure 完全同参：同一 paragraphStyle 归一 + lineFragmentPadding=0 + usesFontLeading。
        let storage = HMNativeTextMeasurer.storageWithParagraphStyle(attributed, lineSpacing: lineSpacing, wrap: wrap)
        let manager = HMNativeRevealLayoutManager()
        manager.usesFontLeading = true
        let container = NSTextContainer(size: CGSize(width: frame.width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        revealManager = manager
        textStorageRef = storage
        super.init(frame: frame, textContainer: container)
        isEditable = false
        isScrollEnabled = false
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        textContainerInset = .zero
        backgroundColor = .clear
        // 保留 attributed 里的链接色；链接点击交给 onLinkTapped，不自己打开。
        linkTextAttributes = [:]
        dataDetectorTypes = []
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// 揭示推进：`utf16Clamp` = item.glyphClipUTF16Length(revealedCharacters:)；负值 = 全文绘制。
    /// 只改裁剪长度并重绘本视图（不触发 TextKit 重新排版）。
    func setGlyphClipUTF16Length(_ length: Int) {
        let old = revealManager.revealedUTF16Length
        guard old != length else { return }
        revealManager.revealedUTF16Length = length
        // UITextView 的 glyph 由 TextKit 内容视图绘制，单独刷新外层 view 不保证其缓存失效。
        // 只失效裁剪边界扫过的 UTF-16 区间；不改 textStorage、容器或排版。
        let total = textStorageRef.length
        let before = old < 0 ? total : min(total, old)
        let after = length < 0 ? total : min(total, length)
        if before != after {
            let changed = NSRange(location: min(before, after), length: abs(after - before))
            revealManager.invalidateDisplay(forCharacterRange: changed)
        }
        setNeedsDisplay()
    }

    /// 全部显示（非流式 / unit 完成）。
    func revealAll() { setGlyphClipUTF16Length(-1) }

    override func draw(_ rect: CGRect) {
        drawInlineCodeFills()
        super.draw(rect)
    }

    /// 在 glyph 层下绘制 `.hmInlineCodeFill` run 的圆角浅底（只画已揭示范围）。
    private func drawInlineCodeFills() {
        let total = textStorageRef.length
        guard total > 0 else { return }
        let clip = revealManager.revealedUTF16Length
        let charLength = clip < 0 ? total : min(clip, total)
        guard charLength > 0 else { return }
        let fillColor = HMNativePalette.surfaceMuted
        for range in inlineCodeRanges {
            guard range.location < charLength else { break }
            let subRange = NSRange(location: range.location, length: min(range.length, charLength - range.location))
            let subGlyphRange = revealManager.glyphRange(forCharacterRange: subRange, actualCharacterRange: nil)
            var glyphIndex = subGlyphRange.location
            let glyphEnd = NSMaxRange(subGlyphRange)
            while glyphIndex < glyphEnd {
                var lineGlyphRange = NSRange()
                _ = revealManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &lineGlyphRange)
                let intersection = NSIntersectionRange(lineGlyphRange, subGlyphRange)
                guard intersection.length > 0 else { break }
                let runRect = revealManager.boundingRect(
                    forGlyphRange: intersection, in: textContainer)
                guard runRect.width > 0, runRect.height > 0 else {
                    glyphIndex = NSMaxRange(lineGlyphRange)
                    continue
                }
                let path = UIBezierPath(
                    roundedRect: runRect,
                    cornerRadius: Self.inlineCodeFillCornerRadius)
                fillColor.setFill()
                path.fill()
                glyphIndex = NSMaxRange(lineGlyphRange)
            }
        }
    }

    // MARK: UITextViewDelegate

    func textView(_ textView: UITextView,
                  shouldInteractWith URL: URL,
                  in characterRange: NSRange,
                  interaction: UITextItemInteraction) -> Bool {
        onLinkTapped?(URL)
        return false
    }
}

// MARK: - 文本渲染项视图（prose / listItem / quote 的容器：正文 + marker + 引用竖条）

/// 一个文本类渲染项的完整视图：frame 来自 item.frame；子视图位于 item 内部 rect。
final class HMNativeMarkdownTextItemView: UIView {
    let item: HMNativeMarkdownItemLayout
    let textView: HMNativeMarkdownRevealTextView
    private let markerView: UIView?
    private let quoteBarView: UIView?

    init(item: HMNativeMarkdownItemLayout) {
        self.item = item
        let attributed = item.attributed ?? NSAttributedString()
        textView = HMNativeMarkdownRevealTextView(
            attributed: attributed,
            frame: item.textRect,
            lineSpacing: item.lineSpacing,
            wrap: true)
        var marker: UIView? = nil
        if !item.markerRect.isEmpty {
            if let symbol = item.markerSymbolName {
                let imageView = UIImageView(image: UIImage(systemName: symbol))
                imageView.tintColor = item.markerColor ?? HMNativePalette.textSecondary
                imageView.contentMode = .right
                imageView.frame = item.markerRect
                imageView.accessibilityElementsHidden = true
                marker = imageView
            } else if !item.markerText.isEmpty {
                let label = UILabel()
                label.text = item.markerText
                label.font = item.markerFont ?? UIFont.systemFont(ofSize: UIFont.labelFontSize)
                label.textColor = item.markerColor ?? HMNativePalette.textSecondary
                label.textAlignment = .right
                label.frame = item.markerRect
                label.accessibilityElementsHidden = true
                marker = label
            }
        }
        markerView = marker
        var bar: UIView? = nil
        if item.kind == .quote, !item.quoteBarRect.isEmpty {
            let barView = UIView()
            barView.backgroundColor = HMNativePalette.textSecondary.withAlphaComponent(0.5)
            barView.layer.cornerRadius = HMNativeMarkdownStyle.quoteBarCornerRadius
            barView.frame = item.quoteBarRect
            barView.isUserInteractionEnabled = false
            barView.accessibilityElementsHidden = true
            bar = barView
        }
        quoteBarView = bar
        super.init(frame: item.frame)
        // textView 的 isUserInteractionEnabled 保持默认 true（选择/链接可用）；
        // 揭示裁剪期间只在 applyReveal 里按需 isSelectable=false，落定/非流式恢复 true；
        // 未揭示文本不响应靠 glyph 裁剪与 wrapper alpha/隐藏，不关 textView 整体交互。
        addSubview(textView)
        if let bar { addSubview(bar) }
        if let marker { addSubview(marker) }
        isAccessibilityElement = false
        accessibilityElements = [textView]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// 揭示推进：只改裁剪长度 + 重绘（不重排、不改 frame）。
    func applyRevealedCharacters(_ count: Int) {
        textView.setGlyphClipUTF16Length(item.glyphClipUTF16Length(revealedCharacters: count))
    }

    /// 完整显示（unit 完成 / 非流式）。
    func revealAll() { textView.revealAll() }
}

// MARK: - 复制按钮（代码块头部）

/// 44×44 复制按钮：doc.on.doc → checkmark + success 色 1.5s 复位（可取消的 work item）。
final class HMNativeMarkdownCopyButton: UIButton {
    var onCopy: (() -> Void)?
    private var resetWorkItem: DispatchWorkItem?

    init() {
        super.init(frame: CGRect(x: 0, y: 0,
                                 width: HMNativeMarkdownStyle.codeHeaderHeight,
                                 height: HMNativeMarkdownStyle.codeHeaderHeight))
        setImage(Self.icon("doc.on.doc"), for: .normal)
        tintColor = HMNativePalette.textSecondary
        accessibilityLabel = "复制代码"
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private static func icon(_ name: String) -> UIImage? {
        UIImage(systemName: name,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
    }

    @objc private func tapped() {
        onCopy?()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        setImage(Self.icon("checkmark"), for: .normal)
        tintColor = HMNativePalette.success
        accessibilityLabel = "已复制代码"
        resetWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.setImage(Self.icon("doc.on.doc"), for: .normal)
            self.tintColor = HMNativePalette.textSecondary
            self.accessibilityLabel = "复制代码"
        }
        resetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
    }

    /// 复用清理：取消未触发的复位、恢复初始图标。
    func prepareForReuse() {
        resetWorkItem?.cancel()
        resetWorkItem = nil
        setImage(Self.icon("doc.on.doc"), for: .normal)
        tintColor = HMNativePalette.textSecondary
        accessibilityLabel = "复制代码"
    }
}

// MARK: - 卡片外观（code / table 共用：codeSurface 圆角 14 + hairline 0.8 描边）

/// 动态色卡片底座：trait 变化时重解析 layer 描边 CGColor。
class HMNativeMarkdownCardView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        applyChrome()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func applyChrome() {
        backgroundColor = HMNativePalette.codeSurface
        layer.cornerRadius = HMNativeMarkdownStyle.cardCornerRadius
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.8
        layer.borderColor = HMNativePalette.hairline.resolvedColor(with: traitCollection).cgColor
        clipsToBounds = true
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.preferredContentSizeCategory != previousTraitCollection?.preferredContentSizeCategory
            || traitCollection.userInterfaceStyle != previousTraitCollection?.userInterfaceStyle {
            applyChrome()
        }
    }
}

// MARK: - 代码块视图

/// 代码块：头部 44pt（语言标签 + 复制按钮）+ hairline + 横向滚动的等宽文本。
/// frame 全部来自 item；文本视图不自行撑高（contentSize 由 layout 的 codeScrollContentSize 给出）。
final class HMNativeMarkdownCodeItemView: HMNativeMarkdownCardView {
    let item: HMNativeMarkdownItemLayout
    private let copyButton = HMNativeMarkdownCopyButton()
    private let codeTextView: HMNativeMarkdownRevealTextView

    init(item: HMNativeMarkdownItemLayout) {
        self.item = item
        let pad = HMNativeMarkdownStyle.codePadding
        let contentWidth = max(1, item.codeScrollContentSize.width - pad * 2)
        let contentHeight = max(1, item.codeScrollContentSize.height - pad * 2)
        let textFrame = CGRect(origin: item.codeTextOrigin,
                               size: CGSize(width: contentWidth, height: contentHeight))
        let codeView = HMNativeMarkdownRevealTextView(
            attributed: item.attributed ?? NSAttributedString(string: " "),
            frame: textFrame,
            lineSpacing: item.lineSpacing,
            wrap: false)
        self.codeTextView = codeView
        super.init(frame: item.frame)

        let width = item.frame.width
        let height = item.frame.height

        // 头部：语言标签 11pt semibold monospaced（leading 12 / trailing 4，对齐 MarkdownView.swift:1108-1129）。
        let headerHeight = HMNativeMarkdownStyle.codeHeaderHeight
        let label = UILabel()
        label.text = item.codeLanguageLabel
        label.font = UIFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
        label.textColor = HMNativePalette.textSecondary
        label.lineBreakMode = .byTruncatingTail
        label.frame = CGRect(x: 12, y: 0, width: max(0, width - 4 - headerHeight - 12), height: headerHeight)
        label.accessibilityLabel = "代码语言 \(item.codeLanguageLabel)"
        addSubview(label)

        copyButton.frame = CGRect(x: max(0, width - headerHeight), y: 0,
                                  width: headerHeight, height: headerHeight)
        addSubview(copyButton)

        let hairline = UIView()
        hairline.backgroundColor = HMNativePalette.hairline
        hairline.frame = CGRect(x: 0, y: headerHeight, width: width,
                                height: HMNativeMarkdownStyle.hairlineHeight)
        hairline.isUserInteractionEnabled = false
        hairline.accessibilityElementsHidden = true
        addSubview(hairline)

        codeTextView.revealAll()

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.alwaysBounceHorizontal = true
        scroll.frame = CGRect(x: 0, y: headerHeight + HMNativeMarkdownStyle.hairlineHeight,
                              width: width,
                              height: max(0, height - headerHeight - HMNativeMarkdownStyle.hairlineHeight))
        scroll.contentSize = item.codeScrollContentSize
        scroll.addSubview(codeTextView)
        scroll.isAccessibilityElement = false
        addSubview(scroll)

        copyButton.onCopy = { [weak self] in
            guard let self else { return }
            self.onCopyCode?(self.item.rawCodeText)
        }
        isAccessibilityElement = false
        accessibilityElements = [label, copyButton, codeTextView]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var onCopyCode: ((String) -> Void)?

    /// 复用清理：按钮复位。
    func prepareForReuse() { copyButton.prepareForReuse() }
}

// MARK: - 表格视图

/// 管道表格：横向 UIScrollView，单元格文本/列宽/行 frame 全部来自 layout（含 codePadding 内边距）。
final class HMNativeMarkdownTableItemView: HMNativeMarkdownCardView {
    let item: HMNativeMarkdownItemLayout

    init(item: HMNativeMarkdownItemLayout) {
        self.item = item
        super.init(frame: item.frame)

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.frame = CGRect(origin: .zero, size: item.frame.size)
        scroll.contentSize = item.tableContentSize
        scroll.isAccessibilityElement = false

        let content = UIView()
        content.frame = CGRect(origin: .zero, size: item.tableContentSize)
        var cellViews: [UIView] = []
        let columns = item.tableColumnWidths.count
        let colSpacing = HMNativeMarkdownStyle.tableColumnSpacing
        for row in item.tableRows {
            if row.showsRule {
                let rule = UIView()
                rule.backgroundColor = HMNativePalette.hairline
                rule.frame = row.ruleRect
                rule.isUserInteractionEnabled = false
                rule.accessibilityElementsHidden = true
                content.addSubview(rule)
            }
            let cellHeight = max(1, row.frame.height
                                    - (row.showsRule ? HMNativeMarkdownStyle.tableRuleInset : 0))
            var x = HMNativeMarkdownStyle.codePadding
            for col in 0..<columns {
                guard col < row.attributedCells.count else { break }
                let label = UILabel()
                label.attributedText = row.attributedCells[col]
                label.numberOfLines = 0
                label.lineBreakMode = .byWordWrapping
                label.frame = CGRect(x: x, y: row.frame.origin.y,
                                     width: item.tableColumnWidths[col], height: cellHeight)
                content.addSubview(label)
                cellViews.append(label)
                x += item.tableColumnWidths[col] + colSpacing
            }
        }
        content.accessibilityElements = cellViews
        scroll.addSubview(content)
        addSubview(scroll)
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

// MARK: - 分割线视图

/// rule 渲染项：hairline 0.5（几何来自 layout 存在 quoteBarRect 里的 ruleRect）。
final class HMNativeMarkdownRuleItemView: UIView {
    init(item: HMNativeMarkdownItemLayout) {
        super.init(frame: item.frame)
        let line = UIView()
        line.backgroundColor = HMNativePalette.hairline
        line.frame = item.quoteBarRect.isEmpty
            ? CGRect(x: 0, y: HMNativeMarkdownStyle.compact, width: item.frame.width,
                     height: HMNativeMarkdownStyle.hairlineHeight)
            : item.quoteBarRect
        line.isUserInteractionEnabled = false
        line.accessibilityElementsHidden = true
        addSubview(line)
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

// MARK: - 渲染项包装

/// 容器内的一个渲染项视图与其揭示状态（alpha/交互由统一 applyReveal 维护）。
struct HMNativeMarkdownItemRenderEntry {
    let item: HMNativeMarkdownItemLayout
    let view: UIView
    let textView: HMNativeMarkdownRevealTextView?
}

// MARK: - 文档容器视图

/// 一份 HMNativeMarkdownDocumentLayout 的渲染容器：按 item.frame 摆放全部渲染项；
/// 揭示契约（冻结）：`reveal == nil` 全部显示；字典缺 unit id = 隐藏；可揭示 unit 值 N = 已揭示 N 字符；
/// 原子块（code/table/rule）出现（值 0）即整块显示完成（首次出现 0.18s alpha + 2pt transform 淡入，不改 frame）。
final class HMNativeMarkdownContainerView: UIView, HMNativeProjectedMarkdownView {
    var onOpenLink: ((URL) -> Void)?
    var onCopyCode: ((String) -> Void)?
    var committedReveal: (() -> [String: Int]?)?

    private var currentLayout: HMNativeMarkdownDocumentLayout?
    private var entries: [HMNativeMarkdownItemRenderEntry] = []
    private var lastReveal: [String: Int]?
    /// 本轮揭示中已完成淡入的原子块（跨 applyReveal 调用保留，避免重复淡入）。
    private var appearedAtomicIDs: Set<String> = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        // 子项仍用全文 frame。禁止尚未揭示的引用竖条/列表标记或超前一拍的文字穿透到后续 section。
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// 配置渲染项并应用初始揭示状态。同一 layout 重复 configure 只重建 reveal 状态、不重建子视图。
    func configure(layout: HMNativeMarkdownDocumentLayout, reveal: [String: Int]? = nil) {
        if currentLayout !== layout {
            let canReuse = (committedReveal != nil || reveal != nil) && lastReveal != nil && currentLayout?.scale == layout.scale
            currentLayout = layout
            rebuildSubviews(for: layout, keepingPrefix: canReuse)
        }
        // 原地换正文时工厂取到的可能是协调器尚未提交的进度。绑定后统一由 cell 配合投影 frame 回放。
        guard committedReveal == nil else { return }
        applyReveal(reveal)
    }

    /// 揭示推进：只改显隐 / 绘制裁剪 / transform，不重排、不改 frame。
    /// `nil` = 全部显示；字典缺 id = 隐藏；存在 = 该 unit 的已揭示字符数。
    func applyReveal(_ reveal: [String: Int]?) {
        defer { lastReveal = reveal }
        guard let reveal else {
            for entry in entries {
                entry.view.alpha = 1
                entry.view.transform = .identity
                entry.view.isUserInteractionEnabled = true
                entry.textView?.isSelectable = true
                entry.textView?.revealAll()
            }
            appearedAtomicIDs = []
            return
        }
        var prefix = HMNativeMarkdownRevealPrefix(reveal)
        for entry in entries {
            let item = entry.item
            let unitID = item.revealUnitID ?? item.id
            guard let clip = prefix.glyphClip(for: item) else {
                if entry.view.alpha == 0 { continue }
                entry.view.alpha = 0
                entry.view.transform = .identity
                entry.view.isUserInteractionEnabled = false
                entry.textView?.setGlyphClipUTF16Length(0)
                continue
            }
            if let lastReveal, lastReveal[unitID] == reveal[unitID], entry.view.alpha == 1 { continue }
            if item.isAtomicRevealBlock {
                showAtomic(entry: entry, animated: !appearedAtomicIDs.contains(unitID))
                appearedAtomicIDs.insert(unitID)
            } else {
                entry.view.alpha = 1
                entry.view.transform = .identity
                entry.view.isUserInteractionEnabled = true
                if clip < 0 {
                    // unit 完成：恢复可选（对齐「揭示期禁选、落定恢复」语义）。
                    entry.textView?.isSelectable = true
                    entry.textView?.revealAll()
                } else {
                    // 部分揭示：禁用选择（选区不可伸入未揭示文本），链接交互随 selectable 一并关闭。
                    if entry.textView?.isSelectable == true { entry.textView?.isSelectable = false }
                    entry.textView?.setGlyphClipUTF16Length(clip)
                }
            }
        }
    }

    /// 复用清理：恢复全部显示态、按钮复位、清空淡入记录。
    func prepareForReuse() {
        committedReveal = nil
        applyReveal(nil)
        for case let code as HMNativeMarkdownCodeItemView in subviews {
            code.prepareForReuse()
        }
    }

    // MARK: 私有构建

    private func rebuildSubviews(for layout: HMNativeMarkdownDocumentLayout, keepingPrefix: Bool) {
        // 只复用连续且渲染输入完全相同的前缀，保留 TextKit 栈、水平滚动和已淡入状态。
        var keep = 0
        if keepingPrefix {
            while keep < entries.count, keep < layout.items.count,
                  layout.items[keep].canReuseRendering(of: entries[keep].item) { keep += 1 }
        }
        for entry in entries.dropFirst(keep) { entry.view.removeFromSuperview() }
        if keepingPrefix, !appearedAtomicIDs.isEmpty {
            // 未闭合的代码/表格随 chunk 增长会更换视图，但不是新块；重复从 alpha=0 开始会持续闪白。
            appearedAtomicIDs.formIntersection(layout.items.compactMap { $0.isAtomicRevealBlock ? $0.revealUnitID : nil })
        } else { appearedAtomicIDs.removeAll(keepingCapacity: true) }
        entries.removeLast(entries.count - keep)
        lastReveal = nil // 新增/重分类的单元即使值相同也必须做完整的首次显隐设置。
        if committedReveal == nil { bounds = CGRect(origin: .zero, size: layout.size) }
        for item in layout.items.dropFirst(keep) {
            switch item.kind {
            case .prose, .listItem, .quote:
                let view = HMNativeMarkdownTextItemView(item: item)
                wireTextView(view, unitID: item.revealUnitID ?? item.id)
                install(entry: HMNativeMarkdownItemRenderEntry(item: item, view: view, textView: view.textView))
            case .code:
                let view = HMNativeMarkdownCodeItemView(item: item)
                view.onCopyCode = { [weak self] text in self?.onCopyCode?(text) }
                install(entry: HMNativeMarkdownItemRenderEntry(item: item, view: view, textView: nil))
            case .table:
                let view = HMNativeMarkdownTableItemView(item: item)
                install(entry: HMNativeMarkdownItemRenderEntry(item: item, view: view, textView: nil))
            case .rule:
                let view = HMNativeMarkdownRuleItemView(item: item)
                install(entry: HMNativeMarkdownItemRenderEntry(item: item, view: view, textView: nil))
            }
        }
    }

    private func install(entry: HMNativeMarkdownItemRenderEntry) {
        if committedReveal != nil {
            entry.view.alpha = 0
            entry.view.isUserInteractionEnabled = false
            entry.textView?.setGlyphClipUTF16Length(0)
        }
        addSubview(entry.view)
        entries.append(entry)
    }

    private func wireTextView(_ view: HMNativeMarkdownTextItemView, unitID: String) {
        view.textView.onLinkTapped = { [weak self] url in
            self?.onOpenLink?(url)
        }
        // VoiceOver：文本项整体暴露为该 unit 的文本。
        view.textView.accessibilityIdentifier = unitID
    }

    /// 原子块显示：首次出现做一次性 0.18s alpha + 2pt 上移淡入（对齐 HMBlockArrivalFade，不改 frame/高度）。
    private func showAtomic(entry: HMNativeMarkdownItemRenderEntry, animated: Bool) {
        entry.view.isUserInteractionEnabled = true
        guard animated else {
            entry.view.alpha = 1
            entry.view.transform = .identity
            return
        }
        entry.view.alpha = 0
        entry.view.transform = CGAffineTransform(translationX: 0, y: 2)
        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            entry.view.alpha = 1
            entry.view.transform = .identity
        }
    }
}
