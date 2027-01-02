import Foundation
import UIKit

// HMNativeProcessMemberViews.swift — 原生时间线过程组的成员/正文/重试/通知视图（纯 UIKit，显式 frames）。
// 与 HMNativeProcessViews.swift（共享基建 + 轮次头/加载更早/流项分发）配套；跨文件共享类型均 internal。
// 几何与 HMNativeRowHeightCalculator 的 flowItemSize(.group/.retry/.notice) 与 memberBodyExtra 同一公式：
// mapper 把成员缩进 24pt 已扣进 body 容器（block.frame/titleFrame/bodyFrame 相对 body 容器原点），
// HMNativeProcessMemberView 只把 HMNativeStepBodyView 放在 x=24 一次，内部绝不再叠加缩进。
// 本文件只 import Foundation/UIKit。

// MARK: - 3a) 重试行（复刻 OfficialRetryRowView；标题和倒计时取自 mapper 生成的行模型）

final class HMNativeRetryRowView: UIView {
    var fontScale: CGFloat = 1
    private var appliedScale: CGFloat = 0

    private var model: HMNativeRetryModel?
    private var action: ((HMNativeRowAction) -> Void)?
    private let headerControl = HMNativeActionControl()
    private let iconView = UIImageView()
    private let shimmer = HMNativeShimmerView()
    private let suffixLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let chevron = HMNativeChevronView()
    private var detailLabels: [UILabel] = []
    private var detailCachedHeights: [CGFloat] = []
    private var detailCacheWidth: CGFloat = -1

    override init(frame: CGRect) {
        super.init(frame: frame)
        iconView.contentMode = .center
        suffixLabel.numberOfLines = 1
        spinner.color = HMNativePalette.textSecondary
        spinner.hidesWhenStopped = true
        addSubview(headerControl)
        headerControl.addSubview(iconView)
        headerControl.addSubview(shimmer)
        headerControl.addSubview(suffixLabel)
        headerControl.addSubview(spinner)
        headerControl.addSubview(chevron)
        headerControl.onAction = { [weak self] in self?.handleTap() }
    }

    required init?(coder: NSCoder) {
        fatalError("HMNativeRetryRowView 不支持 xib/storyboard")
    }

    func configure(_ model: HMNativeRetryModel, action: @escaping (HMNativeRowAction) -> Void) {
        // 行重新配置时，只有标题或倒计时变化不需要重建详情。
        let detailsChanged = self.model?.expanded != model.expanded || appliedScale != fontScale
            || self.model?.delayDetail != model.delayDetail || self.model?.failureDetail != model.failureDetail
            || self.model?.degradationNote != model.degradationNote
        self.model = model
        self.action = action
        appliedScale = fontScale
        applyModel(rebuildDetails: detailsChanged)
    }

    func prepareForReuse() {
        model = nil
        action = nil
        shimmer.prepareForReuse()
        spinner.stopAnimating()
        suffixLabel.attributedText = nil
        for label in detailLabels { label.removeFromSuperview() }
        detailLabels.removeAll()
    }

    private func applyHeaderText(_ model: HMNativeRetryModel) {
        shimmer.configure(text: model.title,
                          font: .systemFont(ofSize: 14 * fontScale, weight: .medium),
                          color: HMNativePalette.textSecondary,
                          running: model.isRetrying)
        if let suffix = model.collapsedSuffix, !suffix.isEmpty {
            suffixLabel.attributedText = NSAttributedString(string: suffix, attributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 13.5 * fontScale, weight: .regular),
                .foregroundColor: HMNativePalette.textSecondary
            ])
        } else {
            suffixLabel.attributedText = nil
        }
        headerControl.accessibilityLabel = model.title + (model.collapsedSuffix ?? "")
    }

    private func applyModel(rebuildDetails: Bool) {
        guard let model else { return }
        iconView.image = HMNativeProcessIcon.templateImage(model.iconAsset)
        iconView.tintColor = model.isFailed ? HMNativePalette.danger : HMNativePalette.textSecondary
        iconView.isHidden = iconView.image == nil
        applyHeaderText(model)
        if model.isRetrying {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
        chevron.update(expanded: model.expanded, size: 12 * fontScale, motion: .vertical, animated: false)
        headerControl.isAccessibilityElement = true
        headerControl.accessibilityValue = model.expanded ? "已展开" : "已折叠"
        headerControl.accessibilityHint = model.expanded ? "收起重试详情" : "展开重试详情"
        headerControl.accessibilityTraits = .button
        if rebuildDetails { rebuildDetailLabels(model) }
        setNeedsLayout()
    }

    /// P2 审计：TextKit 测量只在宽度变化时执行一次并缓存，滚动 layoutSubviews 不再重复测量。
    private func refreshDetailFrameCache(width: CGFloat) {
        let detailWidth = max(1, width - HMNativeProcessVisual.memberIndent)
        guard detailCachedHeights.count != detailLabels.count || detailCacheWidth != detailWidth else { return }
        detailCacheWidth = detailWidth
        detailCachedHeights = detailLabels.map { label in
            HMNativeTextMeasurer.measure(attributed: label.attributedText ?? NSAttributedString(),
                                         width: detailWidth, lineSpacing: 0).height
        }
    }

    private func rebuildDetailLabels(_ model: HMNativeRetryModel) {
        for label in detailLabels { label.removeFromSuperview() }
        detailLabels.removeAll()
        detailCachedHeights = []
        detailCacheWidth = -1
        guard model.expanded else { return }
        var items: [(text: String, size: CGFloat, color: UIColor)] = []
        for text in [model.delayDetail, model.failureDetail].compactMap({ $0 }) where !text.isEmpty {
            items.append((text, 13 * fontScale, HMNativePalette.textSecondary))
        }
        if let note = model.degradationNote, !note.isEmpty {
            items.append((note, 12 * fontScale, HMNativePalette.textTertiary))
        }
        for item in items {
            let label = UILabel()
            label.numberOfLines = 0
            label.attributedText = NSAttributedString(string: item.text, attributes: [
                .font: UIFont.systemFont(ofSize: item.size),
                .foregroundColor: item.color
            ])
            addSubview(label)
            detailLabels.append(label)
        }
    }

    private func handleTap() {
        guard let model else { return }
        HMHaptics.tap()
        action?(.toggleRetry(retryID: model.retryID))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        headerControl.frame = CGRect(x: 0, y: 0, width: width, height: HMNativeProcessVisual.rowHeight)
        let iconSide: CGFloat = 16 * fontScale
        iconView.frame = CGRect(x: 0, y: (HMNativeProcessVisual.rowHeight - iconSide) / 2,
                                width: iconSide, height: iconSide)
        let chevronSide = 12 * fontScale
        let spinnerSide: CGFloat = 20
        var trailingX = width - chevronSide
        chevron.frame = CGRect(x: trailingX, y: (HMNativeProcessVisual.rowHeight - chevronSide) / 2,
                               width: chevronSide, height: chevronSide)
        if spinner.isAnimating {
            trailingX -= 6 + spinnerSide
            spinner.frame = CGRect(x: trailingX, y: (HMNativeProcessVisual.rowHeight - spinnerSide) / 2,
                                   width: spinnerSide, height: spinnerSide)
        }
        var titleRight = trailingX - 8
        if let suffix = suffixLabel.attributedText, suffix.length > 0 {
            let suffixFont = UIFont.monospacedDigitSystemFont(ofSize: 13.5 * fontScale, weight: .regular)
            let suffixSize = (suffix.string as NSString).size(withAttributes: [.font: suffixFont])
            let suffixWidth = min(ceil(suffixSize.width), max(1, titleRight - 24 - 8))
            suffixLabel.frame = CGRect(x: titleRight - suffixWidth,
                                       y: (HMNativeProcessVisual.rowHeight - ceil(suffixSize.height)) / 2,
                                       width: suffixWidth, height: ceil(suffixSize.height))
            titleRight -= suffixWidth + 8
        } else {
            suffixLabel.frame = .zero
        }
        let titleX: CGFloat = iconView.isHidden ? 0 : iconSide + HMNativeProcessVisual.rowTitleSpacing
        shimmer.frame = CGRect(x: titleX, y: 0, width: max(1, titleRight - titleX),
                               height: HMNativeProcessVisual.rowHeight)
        // 详情（expanded）：leading 24，逐段 13/12 文本间距 4，y 起点 36+6；与 height calculator 同公式。
        var y: CGFloat = HMNativeProcessVisual.rowHeight + 6
        let detailWidth = max(1, width - HMNativeProcessVisual.memberIndent)
        refreshDetailFrameCache(width: width)
        for (index, label) in detailLabels.enumerated() {
            guard index < detailCachedHeights.count else { break }
            let height = detailCachedHeights[index]
            label.frame = CGRect(x: HMNativeProcessVisual.memberIndent, y: y,
                                 width: detailWidth, height: height)
            y += height + 4
        }
    }
}

// MARK: - 3b) 轮次通知行（复刻 OfficialTurnNoticeRow）

final class HMNativeNoticeRowView: UIView {
    var fontScale: CGFloat = 1
    private var appliedScale: CGFloat = 0

    private var model: HMNativeNoticeModel?
    private let dotView = UIView()
    private var textLabels: [UILabel] = []
    private var noticeCachedHeights: [CGFloat] = []
    private var noticeCacheWidth: CGFloat = -1

    override init(frame: CGRect) {
        super.init(frame: frame)
        dotView.layer.cornerRadius = 4
        addSubview(dotView)
        isAccessibilityElement = true
        accessibilityTraits = .staticText
    }

    required init?(coder: NSCoder) {
        fatalError("HMNativeNoticeRowView 不支持 xib/storyboard")
    }

    func configure(_ model: HMNativeNoticeModel) {
        if let old = self.model, appliedScale == fontScale, old.kind == model.kind,
           old.title == model.title, old.detail == model.detail, old.code == model.code { return }
        self.model = model
        appliedScale = fontScale
        applyModel()
    }

    func prepareForReuse() {
        model = nil
        for label in textLabels { label.removeFromSuperview() }
        textLabels.removeAll()
        accessibilityLabel = nil
    }

    private func dotColor(for kind: HMNativeNoticeKind) -> UIColor {
        switch kind {
        case .error: return HMNativePalette.danger
        case .maxTokens: return HMNativePalette.warning
        case .stopped, .credential, .quota: return HMNativePalette.textTertiary
        }
    }

    private func applyModel() {
        guard let model else { return }
        dotView.backgroundColor = dotColor(for: model.kind)
        for label in textLabels { label.removeFromSuperview() }
        textLabels.removeAll()
        noticeCachedHeights = []
        noticeCacheWidth = -1
        var combined = ""
        func appendLabel(_ attr: NSAttributedString) {
            let label = UILabel()
            label.numberOfLines = 0
            label.attributedText = attr
            addSubview(label)
            textLabels.append(label)
            combined += attr.string
        }
        if let title = model.title, !title.isEmpty {
            appendLabel(NSAttributedString(string: title, attributes: [
                .font: UIFont.systemFont(ofSize: 13.5 * fontScale, weight: .medium),
                .foregroundColor: model.kind == .error ? HMNativePalette.danger : HMNativePalette.textPrimary
            ]))
        }
        if let detail = model.detail, !detail.isEmpty {
            appendLabel(NSAttributedString(string: detail, attributes: [
                .font: UIFont.systemFont(ofSize: 13 * fontScale),
                .foregroundColor: HMNativePalette.textSecondary
            ]))
        }
        if let code = model.code, !code.isEmpty, code != "INTERRUPTED" {
            appendLabel(NSAttributedString(string: code, attributes: [
                .font: UIFont.monospacedSystemFont(ofSize: 11.5, weight: .regular),
                .foregroundColor: HMNativePalette.textTertiary
            ]))
        }
        accessibilityLabel = combined
        setNeedsLayout()
    }

    /// P2 审计：通知行文本测量只在宽度变化时执行一次并缓存。
    private func refreshNoticeFrameCache(width: CGFloat) {
        let textWidth = max(1, width - 16)
        guard noticeCachedHeights.count != textLabels.count || noticeCacheWidth != textWidth else { return }
        noticeCacheWidth = textWidth
        noticeCachedHeights = textLabels.map { label in
            HMNativeTextMeasurer.measure(attributed: label.attributedText ?? NSAttributedString(),
                                         width: textWidth, lineSpacing: 0).height
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 官方：外层 vertical padding 4，圆点 top 6 → y=10；文本列 x=16（dot 8 + spacing 8）。
        dotView.frame = CGRect(x: 0, y: 10, width: 8, height: 8)
        let textWidth = max(1, bounds.width - 16)
        var y: CGFloat = 4
        refreshNoticeFrameCache(width: bounds.width)
        for (index, label) in textLabels.enumerated() {
            guard index < noticeCachedHeights.count else { break }
            let height = noticeCachedHeights[index]
            label.frame = CGRect(x: 16, y: y, width: textWidth, height: height)
            y += height + 4
        }
    }
}

// MARK: - 3c) 成员正文（HMNativeStepBodyLayout 摆放；markdown 委托 GLM-A 容器）

/// body 容器原点 = 成员缩进 24 处、成员头下方 4pt（由 HMNativeProcessMemberView 摆放，本视图内部不再缩进）。
/// - loading：size 已含 spinner + 4pt*2 垂直 padding；
/// - error：textBlocks 为 isDetailErrorRetry 块（右侧「重新加载」→ .loadStepDetail）；
/// - markdown：委托 HMNativeMarkdownContainerView（doc 尺寸已按 行宽-44 测好）；
/// - toolSections：block.frame/titleFrame/bodyFrame 全由 mapper 算死，view 只按字段摆放。
final class HMNativeStepBodyView: UIView {
    /// 上层可注入（nil 时用默认：链接 UIApplication.open、代码 UIPasteboard）。
    var onOpenLink: ((URL) -> Void)?
    var onCopyCode: ((String) -> Void)?

    private let markdownContainer = HMNativeMarkdownContainerView(frame: .zero)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var blockLabels: [UILabel] = []
    private var blockTitleLabels: [UILabel] = []
    private var blockCards: [UIView] = []
    private var actionButtons: [UILabel] = []   // 「重新加载」/「全屏查看」按钮文本
    private var tapControls: [HMNativeActionControl] = []
    private var kind: HMNativeStepBodyLayout.Kind = .none

    private var stepID: String = ""
    private var turn: Int?
    private var rowMessageID: UUID?
    private var action: ((HMNativeRowAction) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        spinner.color = HMNativePalette.textSecondary
        spinner.hidesWhenStopped = true
        markdownContainer.isHidden = true
        addSubview(spinner)
        addSubview(markdownContainer)
        // 容器 delegate 拦截后默认回调为 nil 会吞掉链接/复制；无上层注入时走系统默认。
        markdownContainer.onOpenLink = { [weak self] url in
            if let onOpenLink = self?.onOpenLink {
                onOpenLink(url)
            } else {
                UIApplication.shared.open(url)
            }
        }
        markdownContainer.onCopyCode = { [weak self] code in
            if let onCopyCode = self?.onCopyCode {
                onCopyCode(code)
            } else {
                UIPasteboard.general.string = code
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("HMNativeStepBodyView 不支持 xib/storyboard")
    }

    func configure(_ body: HMNativeStepBodyLayout,
                   stepID: String,
                   turn: Int?,
                   rowMessageID: UUID? = nil,
                   action: @escaping (HMNativeRowAction) -> Void) {
        self.stepID = stepID
        self.turn = turn
        self.rowMessageID = rowMessageID
        self.action = action
        clearBlockSubviews()
        spinner.stopAnimating()
        if kind == .markdown && body.kind != .markdown { markdownContainer.prepareForReuse() }
        markdownContainer.isHidden = true
        kind = body.kind
        switch body.kind {
        case .none:
            break
        case .loading:
            spinner.startAnimating()
        case .markdown:
            if let doc = body.markdown {
                markdownContainer.isHidden = false
                markdownContainer.configure(layout: doc, reveal: nil)
            }
        case .error, .toolSections:
            layoutTextBlocks(body.textBlocks)
        }
        setNeedsLayout()
    }

    func prepareForReuse() {
        stepID = ""
        turn = nil
        rowMessageID = nil
        action = nil
        kind = .none
        spinner.stopAnimating()
        markdownContainer.isHidden = true
        markdownContainer.prepareForReuse()
        clearBlockSubviews()
    }

    private func clearBlockSubviews() {
        for label in blockLabels { label.removeFromSuperview() }
        blockLabels.removeAll()
        for label in blockTitleLabels { label.removeFromSuperview() }
        blockTitleLabels.removeAll()
        for card in blockCards { card.removeFromSuperview() }
        blockCards.removeAll()
        for label in actionButtons { label.removeFromSuperview() }
        actionButtons.removeAll()
        for control in tapControls { control.removeFromSuperview() }
        tapControls.removeAll()
    }

    private func layoutTextBlocks(_ blocks: [HMNativeTextLineBlock]) {
        for block in blocks {
            if block.hasCardBackground {
                let card = UIView()
                card.backgroundColor = HMNativePalette.fillSoft
                card.layer.cornerRadius = 10
                card.layer.cornerCurve = .continuous
                card.frame = block.frame
                addSubview(card)
                blockCards.append(card)
            }
            // 小节标题：titleAttributed（diff 富文本）优先，否则 12pt medium textTertiary。
            if let titleAttr = block.titleAttributed {
                let titleLabel = UILabel()
                titleLabel.numberOfLines = 1
                titleLabel.attributedText = titleAttr
                titleLabel.frame = HMNativeProcessInnerFrame(outer: block.frame, inner: block.titleFrame)
                addSubview(titleLabel)
                blockTitleLabels.append(titleLabel)
            } else if let title = block.title, !title.isEmpty {
                let titleLabel = UILabel()
                titleLabel.numberOfLines = 1
                titleLabel.attributedText = NSAttributedString(string: title, attributes: [
                    .font: UIFont.systemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: HMNativePalette.textTertiary
                ])
                titleLabel.frame = HMNativeProcessInnerFrame(outer: block.frame, inner: block.titleFrame)
                addSubview(titleLabel)
                blockTitleLabels.append(titleLabel)
            }
            // 正文：精确用 bodyFrame（不铺满整个块 frame，避免压标题/卡片 padding）。
            let bodyLabel = UILabel()
            bodyLabel.numberOfLines = block.lineLimit > 0 ? block.lineLimit : 0
            bodyLabel.attributedText = block.attributed
            bodyLabel.frame = HMNativeProcessInnerFrame(outer: block.frame, inner: block.bodyFrame)
            addSubview(bodyLabel)
            blockLabels.append(bodyLabel)
            if block.isDetailErrorRetry {
                attachDetailButton(text: "重新加载",
                                   frame: retryButtonFrame(for: block),
                                   accessibilityLabel: "重新加载",
                                   to: .loadStepDetail(stepID: stepID, turn: turn, rowMessageID: rowMessageID))
            }
            if block.showsFullOutputButton {
                // 「全屏查看」：bodyFrame 下方 4pt 间距 + 18pt（HMNativeRowHeightCalculator.fullOutputButtonBlockHeight）。
                let buttonFrame = HMNativeProcessInnerFrame(outer: block.frame, inner: CGRect(
                    x: block.bodyFrame.origin.x,
                    y: block.bodyFrame.maxY + 4,
                    width: block.bodyFrame.width,
                    height: HMNativeProcessVisual.detailButtonHeight))
                attachDetailButton(text: "全屏查看",
                                   frame: buttonFrame,
                                   accessibilityLabel: "全屏查看输出",
                                   to: .loadFullToolOutput(stepID: stepID, rowMessageID: rowMessageID))
            }
        }
    }

    /// isDetailErrorRetry 块的「重新加载」：错误文本 bodyFrame 行右侧、右对齐贴块尾。
    private func retryButtonFrame(for block: HMNativeTextLineBlock) -> CGRect {
        let bodyAbs = HMNativeProcessInnerFrame(outer: block.frame, inner: block.bodyFrame)
        let buttonWidth: CGFloat = 64
        let x = max(bodyAbs.minX, block.frame.maxX - buttonWidth)
        return CGRect(x: x,
                      y: bodyAbs.minY + max(0, (bodyAbs.height - HMNativeProcessVisual.detailButtonHeight) / 2),
                      width: buttonWidth,
                      height: HMNativeProcessVisual.detailButtonHeight)
    }

    private func attachDetailButton(text: String, frame: CGRect, accessibilityLabel: String, to rowAction: HMNativeRowAction) {
        let buttonLabel = UILabel()
        buttonLabel.numberOfLines = 1
        buttonLabel.attributedText = NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: HMNativePalette.accent
        ])
        buttonLabel.frame = frame
        addSubview(buttonLabel)
        actionButtons.append(buttonLabel)
        let control = HMNativeActionControl(frame: frame)
        control.onAction = { [weak self] in self?.action?(rowAction) }
        control.isAccessibilityElement = true
        buttonLabel.isAccessibilityElement = false
        control.accessibilityLabel = accessibilityLabel
        control.accessibilityTraits = .button
        addSubview(control)
        tapControls.append(control)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        switch kind {
        case .loading:
            // size 已含 4pt*2 垂直 padding；spinner 20×20 居中于内区（HMNativeRowHeightCalculator.spinnerHeight）。
            let innerHeight = max(0, bounds.height - 8)
            spinner.frame = CGRect(x: 0, y: 4 + (innerHeight - 20) / 2, width: 20, height: 20)
        case .markdown:
            markdownContainer.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height)
        default:
            break
        }
        // 各块互不重叠；构建时已按卡片、文本、按钮、控件顺序插入，无需在布局期重排层级。
    }
}

// MARK: - 3d) 过程成员行（思考/工具/上下文）

final class HMNativeProcessMemberView: UIView {
    private var fontScale: CGFloat = 1

    private var model: HMNativeProcessMemberModel?
    private var rowMessageID: UUID?
    private var action: ((HMNativeRowAction) -> Void)?
    private let headerControl = HMNativeActionControl()
    private let iconView = UIImageView()
    private let shimmer = HMNativeShimmerView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let chevron = HMNativeChevronView()
    private var bodyView: HMNativeStepBodyView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        iconView.contentMode = .center
        spinner.color = HMNativePalette.textSecondary
        spinner.hidesWhenStopped = true
        addSubview(headerControl)
        headerControl.addSubview(iconView)
        headerControl.addSubview(shimmer)
        headerControl.addSubview(spinner)
        headerControl.addSubview(chevron)
        headerControl.onAction = { [weak self] in self?.handleTap() }
    }

    required init?(coder: NSCoder) {
        fatalError("HMNativeProcessMemberView 不支持 xib/storyboard")
    }

    static func contentHeight(for model: HMNativeProcessMemberModel) -> CGFloat {
        let body = model.expanded ? model.body : HMNativeStepBodyLayout.none
        return HMNativeProcessVisual.rowHeight + bodyExtra(body)
    }

    /// 与 HMNativeRowHeightCalculator.memberBodyExtra 同一公式。
    static func bodyExtra(_ body: HMNativeStepBodyLayout) -> CGFloat {
        switch body.kind {
        case .none: return 0
        case .loading, .error: return HMNativeProcessVisual.bodyGap + body.size.height
        case .markdown: return HMNativeProcessVisual.bodyGap + (body.markdown?.size.height ?? 0)
        case .toolSections: return HMNativeProcessVisual.bodyGap + body.size.height + HMNativeProcessVisual.bodyGap
        }
    }

    func configure(_ model: HMNativeProcessMemberModel,
                   fontScale: CGFloat,
                   rowMessageID: UUID? = nil,
                   action: @escaping (HMNativeRowAction) -> Void) {
        let previous = self.model
        let sameMember = previous?.id == model.id && previous?.turn == model.turn
            && previous?.kind == model.kind && self.rowMessageID == rowMessageID
        let sameHeader = sameMember && self.fontScale == fontScale && previous?.title == model.title
            && previous?.iconAsset == model.iconAsset && previous?.isRunning == model.isRunning
            && previous?.phase == model.phase && previous?.canExpand == model.canExpand
            && previous?.expanded == model.expanded && previous?.accessibilityLabel == model.accessibilityLabel
        self.fontScale = fontScale
        self.model = model
        self.rowMessageID = rowMessageID
        self.action = action
        if !sameHeader { applyHeader(model) }
        if !sameMember || previous?.expanded != model.expanded || !Self.matches(previous?.body, model.body) {
            applyBody(model)
        }
    }

    /// 不能只比较高度：流式同高换字、加载变错误和截断按钮变化均需刷新。
    private static func matches(_ old: HMNativeStepBodyLayout?, _ next: HMNativeStepBodyLayout) -> Bool {
        guard let old, old.kind == next.kind, old.size == next.size,
              old.markdown === next.markdown, old.textBlocks.count == next.textBlocks.count else { return false }
        return zip(old.textBlocks, next.textBlocks).allSatisfy { pair in
            let (a, b) = pair
            return a.frame == b.frame && a.bodyFrame == b.bodyFrame && a.titleFrame == b.titleFrame
                && a.title == b.title && a.lineLimit == b.lineLimit && a.hasCardBackground == b.hasCardBackground
                && a.showsFullOutputButton == b.showsFullOutputButton && a.isDetailErrorRetry == b.isDetailErrorRetry
                && a.titleAttributed == b.titleAttributed && (a.attributed === b.attributed || a.attributed.isEqual(to: b.attributed))
        }
    }

    func prepareForReuse() {
        model = nil
        rowMessageID = nil
        action = nil
        shimmer.prepareForReuse()
        spinner.stopAnimating()
        bodyView?.removeFromSuperview()
        bodyView = nil
        headerControl.isAccessibilityElement = false
        headerControl.accessibilityLabel = nil
        headerControl.isUserInteractionEnabled = false
    }

    private func applyHeader(_ model: HMNativeProcessMemberModel) {
        if let named = HMNativeProcessIcon.templateImage(model.iconAsset) {
            iconView.image = named
            iconView.tintColor = iconTint(for: model)
            iconView.isHidden = false
        } else {
            iconView.isHidden = true
        }
        if model.kind == .context {
            // 官方 context 行：13.5pt 常规 textSecondary，无 chevron/spinner/shimmer/tap。
            shimmer.configure(text: model.title,
                              font: .systemFont(ofSize: 13.5, weight: .regular),
                              color: HMNativePalette.textSecondary,
                              running: false)
        } else {
            shimmer.configure(text: model.title,
                              font: .systemFont(ofSize: 14 * fontScale, weight: .medium),
                              color: HMNativePalette.textPrimary.withAlphaComponent(0.92),
                              running: model.isRunning)
        }
        if model.isRunning {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
        chevron.isHidden = !model.canExpand
        if model.canExpand {
            chevron.update(expanded: model.expanded,
                           size: 12 * fontScale,
                           motion: model.kind == .tool ? .rightThenVertical : .vertical,
                           animated: false)
        }
        let interactive = model.canExpand && model.kind != .context
        headerControl.isUserInteractionEnabled = interactive
        headerControl.isAccessibilityElement = true
        headerControl.accessibilityLabel = model.accessibilityLabel
        headerControl.accessibilityValue = interactive ? (model.expanded ? "已展开" : "已折叠") : nil
        headerControl.accessibilityHint = interactive ? (model.expanded ? "收起详情" : "展开详情") : nil
        headerControl.accessibilityTraits = interactive ? .button : .staticText
        setNeedsLayout()
    }

    private func applyBody(_ model: HMNativeProcessMemberModel) {
        // 正文：仅 expanded 时展示（骨架契约）；member 缩进只在这一处加（body 容器 x=24）。
        if model.expanded, Self.bodyExtra(model.body) > 0 {
            let bodyView = self.bodyView ?? HMNativeStepBodyView(frame: .zero)
            if self.bodyView == nil {
                self.bodyView = bodyView
                addSubview(bodyView)
            }
            // 思考正文内的链接/代码复制走宿主注入的链接策略与复制反馈（HMNativeSectionViewFactory 环境），
            // 不绕过 linkOpenMode 直接 UIApplication.open / 无反馈写粘贴板。
            bodyView.onOpenLink = { url in HMNativeSectionViewFactory.openLink(url) }
            bodyView.onCopyCode = { text in HMNativeSectionViewFactory.copyCode(text) }
            bodyView.configure(model.body, stepID: model.id, turn: model.turn,
                               rowMessageID: rowMessageID) { [weak self] rowAction in
                self?.action?(rowAction)
            }
        } else {
            bodyView?.removeFromSuperview()
            bodyView = nil
        }
        setNeedsLayout()
    }

    private func iconTint(for model: HMNativeProcessMemberModel) -> UIColor {
        if model.phase == .error { return HMNativePalette.danger }
        if model.phase == .stopped { return HMNativePalette.warning }
        return HMNativePalette.textSecondary
    }

    private func handleTap() {
        guard let model, model.canExpand, model.kind != .context else { return }
        HMHaptics.tap()
        switch model.kind {
        case .reasoning:
            action?(.toggleReasoning(stepID: model.id, turn: model.turn))
        case .tool:
            action?(.toggleTool(stepID: model.id, turn: model.turn))
        case .context:
            break
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        headerControl.frame = CGRect(x: 0, y: 0, width: width, height: HMNativeProcessVisual.rowHeight)
        let iconSide: CGFloat = 16 * fontScale
        iconView.frame = CGRect(x: 0, y: (HMNativeProcessVisual.rowHeight - iconSide) / 2,
                                width: iconSide, height: iconSide)
        let chevronSide = 12 * fontScale
        let spinnerSide: CGFloat = 20
        var trailingX = width - chevronSide
        chevron.frame = CGRect(x: trailingX, y: (HMNativeProcessVisual.rowHeight - chevronSide) / 2,
                               width: chevronSide, height: chevronSide)
        if spinner.isAnimating {
            trailingX -= 6 + spinnerSide
            spinner.frame = CGRect(x: trailingX, y: (HMNativeProcessVisual.rowHeight - spinnerSide) / 2,
                                   width: spinnerSide, height: spinnerSide)
        }
        let titleX: CGFloat = iconView.isHidden ? 0 : iconSide + HMNativeProcessVisual.rowTitleSpacing
        shimmer.frame = CGRect(x: titleX, y: 0, width: max(1, trailingX - 8 - titleX),
                               height: HMNativeProcessVisual.rowHeight)
        if let bodyView, let model, model.expanded {
            // 正文容器：x=24（成员缩进，全链路只加这一次），y=36+4；
            // 高度 = extra - 首个 4pt 间距（loading/error/markdown 无尾部间距，toolSections 保留尾部 4pt padding）。
            let extra = Self.bodyExtra(model.body)
            bodyView.frame = CGRect(x: HMNativeProcessVisual.memberIndent,
                                    y: HMNativeProcessVisual.rowHeight + HMNativeProcessVisual.bodyGap,
                                    width: max(1, width - HMNativeProcessVisual.memberIndent),
                                    height: extra - HMNativeProcessVisual.bodyGap)
        }
    }
}

// MARK: - 3e) 过程组卡片（复刻 OfficialProcessGroupView + OfficialGroupBody）

final class HMNativeProcessGroupView: UIView, UIScrollViewDelegate {
    var fontScale: CGFloat = 1
    private var appliedScale: CGFloat = 0

    private var model: HMNativeProcessGroupModel?
    private var rowMessageID: UUID?
    private var action: ((HMNativeRowAction) -> Void)?
    private let headerControl = HMNativeActionControl()
    private let headerIcon = UIImageView()
    private let headerShimmer = HMNativeShimmerView()
    private let headerChevron = HMNativeChevronView()
    private let cardView = UIView()
    private let membersScroll = UIScrollView()
    private let membersContent = UIView()
    private var memberViews: [Int: HMNativeProcessMemberView] = [:]
    private var memberFrames: [CGRect] = []
    private var mountedRange = 0..<0
    private var mountedForAccessibility = false
    private var membersNeedUpdate = false
    private var layingOutMembers = false
    private var resetOffset = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        headerIcon.contentMode = .center
        cardView.layer.cornerRadius = HMNativeProcessVisual.cardCornerRadius
        cardView.layer.cornerCurve = .continuous
        cardView.layer.borderWidth = HMNativeProcessVisual.cardStrokeWidth
        cardView.layer.borderColor = HMNativePalette.hairline.withAlphaComponent(0.7).cgColor
        cardView.backgroundColor = HMNativePalette.surface
        membersScroll.showsVerticalScrollIndicator = false
        membersScroll.isDirectionalLockEnabled = true
        membersScroll.alwaysBounceVertical = false
        membersScroll.delegate = self
        for name in [UIAccessibility.voiceOverStatusDidChangeNotification,
                     UIAccessibility.switchControlStatusDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(accessibilityModeChanged(_:)),
                                                   name: name, object: nil)
        }
        addSubview(headerControl)
        headerControl.addSubview(headerIcon)
        headerControl.addSubview(headerShimmer)
        headerControl.addSubview(headerChevron)
        addSubview(cardView)
        cardView.addSubview(membersScroll)
        membersScroll.addSubview(membersContent)
        headerControl.onAction = { [weak self] in self?.handleHeaderTap() }
    }

    required init?(coder: NSCoder) {
        fatalError("HMNativeProcessGroupView 不支持 xib/storyboard")
    }

    private static func clampInnerHeight(for group: HMNativeProcessGroupModel, contentHeight: CGFloat) -> CGFloat {
        group.showsHeader && group.members.count > HMNativeProcessVisual.unlimitedMembersThreshold
            ? min(contentHeight, HMNativeProcessVisual.limitedScrollHeight)
            : contentHeight
    }

    private static func bodyIsVisible(_ group: HMNativeProcessGroupModel) -> Bool {
        group.bodyIsFlat || (group.showsHeader && group.expanded)
    }

    func configure(_ model: HMNativeProcessGroupModel,
                   rowMessageID: UUID? = nil,
                   action: @escaping (HMNativeRowAction) -> Void) {
        if self.model?.id != model.id || self.rowMessageID != rowMessageID { resetOffset = true }
        let old = self.model
        let updateHeader = old?.showsHeader != model.showsHeader || old?.headerTitle != model.headerTitle
            || old?.iconAsset != model.iconAsset || old?.running != model.running
            || old?.expanded != model.expanded || appliedScale != fontScale
        self.model = model
        self.rowMessageID = rowMessageID
        self.action = action
        appliedScale = fontScale
        if updateHeader { applyHeader(model) }
        cardView.isHidden = !Self.bodyIsVisible(model)
        if cardView.isHidden { clearMembers() } else { prepareMemberFrames(model) }
        setNeedsLayout()
    }

    func prepareForReuse() {
        model = nil
        rowMessageID = nil
        action = nil
        headerShimmer.prepareForReuse()
        clearMembers()
        headerControl.isAccessibilityElement = false
        headerControl.accessibilityLabel = nil
    }

    private func applyHeader(_ model: HMNativeProcessGroupModel) {
        headerControl.isHidden = !model.showsHeader
        if model.showsHeader {
            if let named = HMNativeProcessIcon.templateImage(model.iconAsset) {
                headerIcon.image = named
                headerIcon.tintColor = HMNativePalette.textSecondary
                headerIcon.isHidden = false
            } else {
                headerIcon.isHidden = true
            }
            headerShimmer.configure(text: model.headerTitle,
                                    font: .systemFont(ofSize: 14 * fontScale, weight: .medium),
                                    color: HMNativePalette.textSecondary,
                                    running: model.running)
            headerChevron.update(expanded: model.expanded, size: 12 * fontScale,
                                 motion: .vertical, animated: false)
            headerControl.isAccessibilityElement = true
            headerControl.accessibilityLabel = model.headerTitle
            headerControl.accessibilityValue = model.expanded ? "已展开" : "已折叠"
            headerControl.accessibilityHint = model.expanded ? "收起步骤" : "展开步骤"
            headerControl.accessibilityTraits = .button
        } else {
            headerShimmer.prepareForReuse()
            headerControl.isAccessibilityElement = false
            headerControl.accessibilityLabel = nil
        }
    }

    private func clearMembers() {
        membersContent.accessibilityElements = nil
        mountedForAccessibility = false
        for member in memberViews.values { member.removeFromSuperview() }
        memberViews.removeAll()
        memberFrames.removeAll()
        mountedRange = 0..<0
        membersNeedUpdate = false
        resetOffset = true
    }

    // 高度由 mapper/行模型给定；只在配置时按同一公式累加一次，滚动及宽度更新不再遍历全部成员。
    private func prepareMemberFrames(_ model: HMNativeProcessGroupModel) {
        membersNeedUpdate = true
        memberFrames.removeAll(keepingCapacity: true)
        memberFrames.reserveCapacity(model.members.count)
        var y: CGFloat = 0
        for memberModel in model.members {
            let height = HMNativeProcessMemberView.contentHeight(for: memberModel)
            memberFrames.append(CGRect(x: 0, y: y, width: 0, height: height))
            y += height + HMNativeProcessVisual.memberSpacing
        }
    }

    @objc private func accessibilityModeChanged(_ notification: Notification) { setNeedsLayout() }

    private func visibleMemberRange() -> Range<Int> {
        guard membersScroll.isScrollEnabled else { return memberFrames.indices }
        let buffer = 2 * HMNativeProcessVisual.rowHeight
        let viewport = membersScroll.bounds.insetBy(dx: 0, dy: -buffer)
        var start = 0, end = memberFrames.count
        while start < end {
            let mid = start + (end - start) / 2
            if memberFrames[mid].maxY <= viewport.minY { start = mid + 1 } else { end = mid }
        }
        while end < memberFrames.count, memberFrames[end].minY < viewport.maxY { end += 1 }
        return start..<end
    }

    private func updateMountedMembers(_ model: HMNativeProcessGroupModel, layout: Bool) {
        let assistive = UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
        let range = assistive ? model.members.indices : visibleMemberRange()
        let mountsChanged = range != mountedRange || assistive != mountedForAccessibility
        guard layout || mountsChanged else { return }
        var recycled: [HMNativeProcessMemberView] = []
        for index in mountedRange where !range.contains(index) {
            if let member = memberViews.removeValue(forKey: index) {
                member.removeFromSuperview()
                recycled.append(member)
            }
        }
        for index in range {
            var frame = memberFrames[index]
            frame.size.width = membersContent.bounds.width
            let existing = memberViews[index]
            let member = existing ?? recycled.popLast() ?? HMNativeProcessMemberView(frame: frame)
            if existing == nil {
                memberViews[index] = member
                membersContent.insertSubview(member, at: index - range.lowerBound)
            }
            if member.frame != frame { member.frame = frame }
            if existing == nil || membersNeedUpdate {
                member.configure(model.members[index], fontScale: fontScale, rowMessageID: rowMessageID) { [weak self] in
                    self?.action?($0)
                }
            }
        }
        // 成员视图是包含标题和正文的容器。按模型索引指定遍历顺序，不依赖回收后的 subviews 顺序。
        if mountsChanged && (assistive || mountedForAccessibility) {
            membersContent.accessibilityElements = assistive ? range.compactMap { memberViews[$0] } : nil
        }
        mountedForAccessibility = assistive
        mountedRange = range
        membersNeedUpdate = false
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !layingOutMembers, !membersNeedUpdate, !cardView.isHidden, let model else { return }
        layingOutMembers = true
        defer { layingOutMembers = false }
        updateMountedMembers(model, layout: false)
    }

    private func handleHeaderTap() {
        guard let model, model.showsHeader else { return }
        HMHaptics.tap()
        action?(.toggleProcessGroup(groupID: model.id))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let model else { return }
        let width = bounds.width
        let headerHeight: CGFloat = model.showsHeader ? HMNativeProcessVisual.rowHeight : 0
        if model.showsHeader {
            headerControl.frame = CGRect(x: 0, y: 0, width: width, height: headerHeight)
            let iconSide: CGFloat = 16 * fontScale
            headerIcon.frame = CGRect(x: 0, y: (headerHeight - iconSide) / 2,
                                      width: iconSide, height: iconSide)
            let chevronSide = 12 * fontScale
            headerChevron.frame = CGRect(x: width - chevronSide, y: (headerHeight - chevronSide) / 2,
                                         width: chevronSide, height: chevronSide)
            let titleX: CGFloat = headerIcon.isHidden ? 0 : iconSide + HMNativeProcessVisual.headerTitleSpacing
            headerShimmer.frame = CGRect(x: titleX, y: 0,
                                         width: max(1, width - chevronSide - 4 - titleX),
                                         height: headerHeight)
        }
        let bodyVisible = Self.bodyIsVisible(model)
        cardView.isHidden = !bodyVisible
        guard bodyVisible else { return }
        layingOutMembers = true
        defer { layingOutMembers = false }
        let contentH = memberFrames.last?.maxY ?? 0
        let clampedInner = Self.clampInnerHeight(for: model, contentHeight: contentH)
        let cardY = model.showsHeader ? headerHeight + 8 : 0
        cardView.frame = CGRect(x: 0, y: cardY, width: width, height: clampedInner + 16)
        let memberWidth = max(1, width - HMNativeProcessVisual.cardPaddingH * 2)
        let useScroll = model.showsHeader && model.members.count > HMNativeProcessVisual.unlimitedMembersThreshold
        membersScroll.frame = CGRect(x: HMNativeProcessVisual.cardPaddingH,
                                     y: HMNativeProcessVisual.cardPaddingV,
                                     width: memberWidth,
                                     height: clampedInner)
        if membersScroll.isScrollEnabled != useScroll { membersScroll.isScrollEnabled = useScroll }
        let contentSize = CGSize(width: memberWidth, height: contentH)
        if membersContent.frame.size != contentSize { membersContent.frame = CGRect(origin: .zero, size: contentSize) }
        if membersScroll.contentSize != contentSize { membersScroll.contentSize = contentSize }
        if resetOffset || !useScroll {
            if membersScroll.contentOffset != .zero { membersScroll.contentOffset = .zero }
            resetOffset = false
        } else if !membersScroll.isDragging && !membersScroll.isDecelerating,
                  membersScroll.contentOffset.y > contentH - clampedInner {
            membersScroll.contentOffset = CGPoint(x: 0, y: contentH - clampedInner)
        }
        updateMountedMembers(model, layout: true)
    }
}
