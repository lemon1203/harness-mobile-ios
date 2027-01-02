import Foundation
import UIKit

// HMNativeRowChromeViews.swift — 原生行 Chrome 视图（图片网格 / 用户气泡 / footer / metadata / 未知块）。
// 纯 UIKit、显式 frames：布局与测量全部由 HMNativeRowHeightCalculator / mapper 一次算死，
// 本文件只做摆放与交互回调（HMNativeRowAction 上行），不持有 store、不做 AutoLayout 自撑高。
// 颜色一律走 HMNativePalette（HMNativeMarkdownLayout.swift，与 Theme.swift hex 同源）。

// MARK: - 共享小件

/// 模板 SF Symbol 图标（tint 在使用处设置）。
enum HMNativeChromeIcon {
    static func image(_ systemName: String, size: CGFloat, weight: UIImage.SymbolWeight) -> UIImage? {
        let config = UIImage.SymbolConfiguration(pointSize: size, weight: weight)
        return UIImage(systemName: systemName, withConfiguration: config)
    }
}

/// 固定 frame 的点击控件：tap → onTap + 触觉；prepareForReuse 语义由调用方清 onTap。
final class HMNativeChromeButton: UIControl {
    var onTap: (() -> Void)? = nil

    override init(frame: CGRect) {
        super.init(frame: frame)
        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }

    @objc private func handleTap() {
        guard isEnabled else { return }
        HMHaptics.tap()
        onTap?()
    }
}

/// 文本容器通用配置：TextKit1、禁滚动、零内边距、固定容器宽（与 HMNativeTextMeasurer 口径一致）。
enum HMNativeChromeTextKit {
    @discardableResult
    static func makeSelectableTextView(in bounds: CGRect,
                                       maximumLines: Int,
                                       truncation: NSLineBreakMode) -> UITextView {
        let textView = UITextView(frame: bounds)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainer.widthTracksTextView = false
        textView.textContainer.size = bounds.size
        textView.textContainer.maximumNumberOfLines = maximumLines
        textView.textContainer.lineBreakMode = truncation
        return textView
    }
}

// MARK: - 1) 图片网格（用户/助手共用）

/// 图片网格：frames/items 由 `HMNativeImageGridLayout.make` 算死（items 与 itemFrames 一一对应）。
/// 单图 aspectFit；多图与 +N tile aspectFill 裁剪；loading/unavailable 用占位；解码完成走 updateImage 换图不改 frame。
final class HMNativeImageGridView: UIView {
    private var rowMessageID: UUID?
    private var isUserGrid = false
    private var singleMode = false
    private var imageProvider: ((HMNativeImageItem) -> UIImage?)? = nil
    private var action: ((HMNativeRowAction) -> Void)? = nil

    /// itemID → 图片视图 / 占位视图 / 当前状态，供 updateImage 定点换图。
    private var imageViews: [String: UIImageView] = [:]
    private var placeholders: [String: UIView] = [:]
    private var states: [String: HMNativeImageState] = [:]
    private var cornerRadius: CGFloat = 16

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    func configure(layout: HMNativeImageGridLayout,
                   rowMessageID: UUID?,
                   isUser: Bool,
                   expanded: Bool,
                   imageProvider: @escaping (HMNativeImageItem) -> UIImage?,
                   action: @escaping (HMNativeRowAction) -> Void) {
        prepareForReuse()
        self.rowMessageID = rowMessageID
        self.isUserGrid = isUser
        self.singleMode = layout.itemFrames.count == 1 && layout.moreTileFrame == nil
        self.cornerRadius = isUser ? 16 : 14
        self.imageProvider = imageProvider
        self.action = action

        for (index, item) in layout.items.enumerated() {
            guard index < layout.itemFrames.count else { break }
            buildImageCell(item: item, frame: layout.itemFrames[index])
        }
        if let moreFrame = layout.moreTileFrame {
            buildMoreTile(frame: moreFrame, backgroundItem: layout.moreTileItem, count: layout.moreCount)
        }
        if let collapseFrame = layout.collapseButtonFrame {
            buildCollapseButton(frame: collapseFrame)
        }
    }

    /// 解码完成换图：只换 UIImage 与占位显隐，绝不改 frame。
    func updateImage(itemID: String, image: UIImage?) {
        guard let imageView = imageViews[itemID] else { return }
        imageView.image = image
        if let image {
            imageView.contentMode = singleMode ? .scaleAspectFit : .scaleAspectFill
            placeholders[itemID]?.isHidden = true
        } else {
            placeholders[itemID]?.isHidden = false
        }
    }

    func prepareForReuse() {
        subviews.forEach { $0.removeFromSuperview() }
        imageViews.removeAll()
        placeholders.removeAll()
        states.removeAll()
        rowMessageID = nil
        imageProvider = nil
        action = nil
        singleMode = false
    }

    // MARK: 子视图构建

    private func buildImageCell(item: HMNativeImageItem, frame: CGRect) {
        let cell = UIView(frame: frame)
        cell.clipsToBounds = true
        cell.layer.cornerRadius = cornerRadius
        cell.layer.cornerCurve = .continuous
        cell.backgroundColor = HMNativePalette.surfaceMuted
        addSubview(cell)

        let imageView = UIImageView(frame: cell.bounds)
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.contentMode = singleMode ? .scaleAspectFit : .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.accessibilityElementsHidden = true
        cell.addSubview(imageView)
        imageViews[item.id] = imageView
        states[item.id] = item.state

        let placeholder = buildPlaceholder(for: item, in: cell.bounds)
        cell.addSubview(placeholder)
        placeholders[item.id] = placeholder

        let currentImage = imageProvider?(item)
        imageView.image = currentImage
        // 未拿到图前一律显示占位（.ready 也可能在异步解码/解码失败中）；否则空白图片框会被误认为漏渲染。
        placeholder.isHidden = currentImage != nil

        let tap = HMNativeChromeButton(frame: cell.bounds)
        tap.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tap.isAccessibilityElement = true
        tap.accessibilityLabel = "查看图片"
        tap.accessibilityTraits = .image
        tap.onTap = { [weak self] in
            guard let self, self.states[item.id] == .ready, self.imageViews[item.id]?.image != nil else { return }
            self.action?(.openImage(imageID: item.id, messageID: self.rowMessageID))
        }
        cell.addSubview(tap)
    }

    private func buildPlaceholder(for item: HMNativeImageItem, in bounds: CGRect) -> UIView {
        let container = UIView(frame: bounds)
        container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.backgroundColor = HMNativePalette.surfaceMuted

        switch item.state {
        case .loading, .ready:
            // .ready 但 imageProvider 暂未返回图（异步解码中/解码失败）：先显示加载占位，image 到达后隐藏。
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.color = HMNativePalette.textTertiary
            spinner.frame = CGRect(x: (bounds.width - 20) / 2, y: (bounds.height - 20) / 2, width: 20, height: 20)
            if singleMode {
                spinner.frame.origin.y -= 8
            }
            spinner.startAnimating()
            container.addSubview(spinner)
            if singleMode {
                let caption = UILabel(frame: CGRect(x: 4, y: bounds.height / 2 + 14, width: bounds.width - 8, height: 14))
                caption.text = "图片加载中…"
                caption.font = UIFont.systemFont(ofSize: 10.5, weight: .medium)
                caption.textColor = HMNativePalette.textTertiary
                caption.textAlignment = .center
                container.addSubview(caption)
            }
            container.accessibilityLabel = "历史图片加载中"

        case .unavailable:
            let icon = UIImageView(image: HMNativeChromeIcon.image("photo.badge.exclamationmark",
                                                                   size: singleMode ? 16 : 14,
                                                                   weight: .semibold))
            icon.tintColor = HMNativePalette.textTertiary
            icon.contentMode = .center
            icon.frame = CGRect(x: (bounds.width - 20) / 2, y: (bounds.height - 20) / 2 - (singleMode ? 8 : 10),
                                width: 20, height: 20)
            container.addSubview(icon)
            if singleMode {
                let caption = UILabel(frame: CGRect(x: 4, y: bounds.height / 2 + 14, width: bounds.width - 8, height: 14))
                caption.text = "图片不可用"
                caption.font = UIFont.systemFont(ofSize: 10.5, weight: .medium)
                caption.textColor = HMNativePalette.textSecondary
                caption.textAlignment = .center
                container.addSubview(caption)
            }
            container.accessibilityLabel = "历史图片暂不可用"

        }
        return container
    }

    private func buildMoreTile(frame: CGRect, backgroundItem: HMNativeImageItem?, count: Int) {
        let tile = UIView(frame: frame)
        tile.clipsToBounds = true
        tile.layer.cornerRadius = 12
        tile.layer.cornerCurve = .continuous
        tile.backgroundColor = HMNativePalette.fillStrong
        addSubview(tile)

        if let item = backgroundItem, let image = imageProvider?(item) {
            let bg = UIImageView(frame: tile.bounds)
            bg.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            bg.image = image
            bg.contentMode = .scaleAspectFill
            bg.clipsToBounds = true
            bg.alpha = 0.45
            bg.accessibilityElementsHidden = true
            tile.addSubview(bg)
        }

        let label = UILabel(frame: tile.bounds)
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        label.text = "+\(count)"
        label.font = UIFont.systemFont(ofSize: 17, weight: .semibold)
        label.textColor = HMNativePalette.textPrimary
        label.textAlignment = .center
        tile.addSubview(label)

        let tap = HMNativeChromeButton(frame: tile.bounds)
        tap.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tap.isAccessibilityElement = true
        tap.accessibilityLabel = "展开另外 \(count) 张图片"
        tap.onTap = { [weak self] in
            guard let self, let messageID = self.rowMessageID else { return }
            self.action?(.toggleImagesExpanded(messageID: messageID))
        }
        tile.addSubview(tap)
    }

    private func buildCollapseButton(frame: CGRect) {
        let button = HMNativeChromeButton(frame: frame)
        button.isAccessibilityElement = true
        button.accessibilityLabel = "收起图片"
        addSubview(button)

        let capsule = UIView(frame: button.bounds)
        capsule.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        capsule.backgroundColor = HMNativePalette.fillStrong
        capsule.layer.cornerRadius = 14
        capsule.layer.cornerCurve = .continuous
        capsule.isUserInteractionEnabled = false
        button.addSubview(capsule)

        let icon = UIImageView(image: HMNativeChromeIcon.image("chevron.up", size: 10, weight: .bold))
        icon.tintColor = HMNativePalette.textPrimary
        icon.contentMode = .center
        icon.isUserInteractionEnabled = false
        button.addSubview(icon)

        let label = UILabel()
        label.text = "收起"
        label.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
        label.textColor = HMNativePalette.textPrimary
        label.isUserInteractionEnabled = false
        label.sizeToFit()
        button.addSubview(label)

        // 摆放：icon + 4pt + 文本 居中（对齐 ConversationRows.swift:255-273 的收起胶囊）。
        let iconSize = icon.image?.size ?? CGSize(width: 10, height: 10)
        let totalWidth = ceil(iconSize.width) + 4 + ceil(label.frame.width)
        var x = (frame.width - totalWidth) / 2
        icon.frame = CGRect(x: x, y: (frame.height - iconSize.height) / 2,
                            width: ceil(iconSize.width), height: ceil(iconSize.height))
        x += ceil(iconSize.width) + 4
        label.frame = CGRect(x: x, y: (frame.height - label.frame.height) / 2,
                             width: label.frame.width, height: label.frame.height)

        button.onTap = { [weak self] in
            guard let self, let messageID = self.rowMessageID else { return }
            self.action?(.toggleImagesExpanded(messageID: messageID))
        }
    }
}

// MARK: - 2) 用户气泡

/// 用户气泡：view frame = section frame（宽 contentWidth，高 bubbleSize.height）；
/// 气泡经 `layout.bubbleFrame(inContentWidth:)` 右对齐；4 值不等圆角用 CAShapeLayer 绘制。
/// 文本 = layout.text（mapper 已构建 NSAttributedString）放进只读可选中的 TextKit1 UITextView；
/// 图片区嵌入 HMNativeImageGridView（frame = imagesOriginInBubble，尺寸 = grid.size）。
final class HMNativeUserBubbleView: UIView {
    private var layout: HMNativeUserBubbleLayout? = nil
    private var bubbleBackground: UIView? = nil
    private var bubbleShapeLayer: CAShapeLayer? = nil
    private var textView: UITextView? = nil
    private var imageGrid: HMNativeImageGridView? = nil
    private var rowMessageID: UUID?
    private var imageProvider: ((HMNativeImageItem) -> UIImage?)? = nil
    private var action: ((HMNativeRowAction) -> Void)? = nil

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    func configure(layout: HMNativeUserBubbleLayout,
                   rowMessageID: UUID?,
                   expandedImages: Bool,
                   imageProvider: @escaping (HMNativeImageItem) -> UIImage?,
                   action: @escaping (HMNativeRowAction) -> Void) {
        prepareForReuse()
        self.layout = layout
        self.rowMessageID = rowMessageID
        self.imageProvider = imageProvider
        self.action = action

        let bubbleFrame = layout.bubbleFrame(inContentWidth: bounds.width)

        // 气泡背景：4 值独立圆角（topLeading 18 / bottomLeading 18 / bottomTrailing 6 / topTrailing 18，LTR）。
        let background = UIView(frame: bubbleFrame)
        background.isUserInteractionEnabled = false
        let shape = CAShapeLayer()
        shape.fillColor = HMNativePalette.surfaceMuted.cgColor
        // path 从 background 原点(0,0)起算，避免与 background.frame 的 minX 重复偏移。
        shape.path = bubblePath(in: CGRect(origin: .zero, size: bubbleFrame.size))
        background.layer.addSublayer(shape)
        addSubview(background)
        bubbleBackground = background
        bubbleShapeLayer = shape

        // 文本：只读可选 UITextView，容器宽 = textRectInBubble.width（与测量端一致）。
        if let text = layout.text, text.length > 0, layout.textRectInBubble.height > 0 {
            let textFrame = CGRect(x: bubbleFrame.minX + layout.textRectInBubble.minX,
                                   y: bubbleFrame.minY + layout.textRectInBubble.minY,
                                   width: layout.textRectInBubble.width,
                                   height: layout.textRectInBubble.height)
            let view = HMNativeChromeTextKit.makeSelectableTextView(in: textFrame,
                                                                    maximumLines: 0,
                                                                    truncation: .byWordWrapping)
            view.attributedText = text
            addSubview(view)
            textView = view
        }

        // 图片网格：气泡内 imagesOriginInBubble 处，尺寸 = grid.size。
        if let grid = layout.images, grid.size.width > 0, grid.size.height > 0 {
            let gridFrame = CGRect(x: bubbleFrame.minX + layout.imagesOriginInBubble.x,
                                   y: bubbleFrame.minY + layout.imagesOriginInBubble.y,
                                   width: grid.size.width,
                                   height: grid.size.height)
            let gridView = HMNativeImageGridView(frame: gridFrame)
            gridView.configure(layout: grid,
                               rowMessageID: rowMessageID,
                               isUser: true,
                               expanded: expandedImages || grid.isExpanded,
                               imageProvider: imageProvider,
                               action: action)
            addSubview(gridView)
            imageGrid = gridView
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // bounds.width 可能在 configure 之后才赋值（cell 先 factory 后赋 frame 的路径）：
        // 这里统一按最新 bubbleFrame 重定位背景、文本与图片网格。
        guard let layout, let background = bubbleBackground, let shape = bubbleShapeLayer else { return }
        let bubbleFrame = layout.bubbleFrame(inContentWidth: bounds.width)
        background.frame = bubbleFrame
        shape.frame = background.bounds
        shape.path = bubblePath(in: CGRect(origin: .zero, size: bubbleFrame.size))
        if let textView {
            textView.frame = CGRect(
                x: bubbleFrame.minX + layout.textRectInBubble.minX,
                y: bubbleFrame.minY + layout.textRectInBubble.minY,
                width: layout.textRectInBubble.width,
                height: layout.textRectInBubble.height)
        }
        if let grid = layout.images, let imageGrid {
            imageGrid.frame = CGRect(x: bubbleFrame.minX + layout.imagesOriginInBubble.x,
                                     y: bubbleFrame.minY + layout.imagesOriginInBubble.y,
                                     width: grid.size.width,
                                     height: grid.size.height)
        }
    }

    /// 入参 rect 必须从 (0,0) 起算（layer.frame = background.bounds）。
    private func bubblePath(in bounds: CGRect) -> CGPath {
        // 显式带标签类型：无标签字面量 fallback 会把 ?? 结果推断成无标签 tuple，成员访问编译错。
        let radii: (topLeading: CGFloat, bottomLeading: CGFloat, bottomTrailing: CGFloat, topTrailing: CGFloat)
            = layout?.cornerRadii ?? (18, 18, 6, 18)
        // 四角半径不同（18/18/6/18）：逐角绘制，不能用 layer.cornerRadius。
        let path2 = UIBezierPath()
        let topLeft = radii.topLeading
        let bottomLeft = radii.bottomLeading
        let bottomRight = radii.bottomTrailing
        let topRight = radii.topTrailing
        path2.move(to: CGPoint(x: bounds.minX + topLeft, y: bounds.minY))
        path2.addLine(to: CGPoint(x: bounds.maxX - topRight, y: bounds.minY))
        path2.addArc(withCenter: CGPoint(x: bounds.maxX - topRight, y: bounds.minY + topRight),
                     radius: topRight, startAngle: -.pi / 2, endAngle: 0, clockwise: true)
        path2.addLine(to: CGPoint(x: bounds.maxX, y: bounds.maxY - bottomRight))
        path2.addArc(withCenter: CGPoint(x: bounds.maxX - bottomRight, y: bounds.maxY - bottomRight),
                     radius: bottomRight, startAngle: 0, endAngle: .pi / 2, clockwise: true)
        path2.addLine(to: CGPoint(x: bounds.minX + bottomLeft, y: bounds.maxY))
        path2.addArc(withCenter: CGPoint(x: bounds.minX + bottomLeft, y: bounds.maxY - bottomLeft),
                     radius: bottomLeft, startAngle: .pi / 2, endAngle: .pi, clockwise: true)
        path2.addLine(to: CGPoint(x: bounds.minX, y: bounds.minY + topLeft))
        path2.addArc(withCenter: CGPoint(x: bounds.minX + topLeft, y: bounds.minY + topLeft),
                     radius: topLeft, startAngle: .pi, endAngle: .pi * 1.5, clockwise: true)
        path2.close()
        return path2.cgPath
    }

    func prepareForReuse() {
        subviews.forEach { $0.removeFromSuperview() }
        bubbleShapeLayer?.removeFromSuperlayer()
        bubbleBackground = nil
        bubbleShapeLayer = nil
        textView = nil
        imageGrid = nil
        layout = nil
        rowMessageID = nil
        imageProvider = nil
        action = nil
    }
}

// MARK: - 3) 助手回合 footer

/// footer：高 28 固定（HMNativeFooterModel.layoutHeight）；复制/用量按钮 28×44 命中区（frame 高 44、y=-8，
/// 不撑高父视图）；用量 pill 仅 `showsUsagePill`，文案仅 `showsUsageLabel(footerWidth: bounds.width)`
/// （bounds.width 即 layout.contentWidth = 原 footerRowWidth，口径与 AssistantTurnFooter.swift:151 一致）。
/// revealed == false → alpha 0 / 禁交互 / a11y 隐藏，高度保留（MessageBubble.swift:113-126 语义）。
final class HMNativeFooterView: UIView {
    private var model: HMNativeFooterModel? = nil
    private var rowMessageID: UUID?
    private var action: ((HMNativeRowAction) -> Void)? = nil
    private var copyButton: HMNativeChromeButton? = nil
    private var usageButton: HMNativeChromeButton? = nil
    private var timeLabel: UILabel? = nil

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    func configure(model: HMNativeFooterModel,
                   rowMessageID: UUID?,
                   action: @escaping (HMNativeRowAction) -> Void) {
        prepareForReuse()
        self.model = model
        self.rowMessageID = rowMessageID
        self.action = action

        // 复制按钮：44×44 命中区，垂直居中于 28 高行（y = -8），图标 15pt。
        if model.showsCopy {
            let button = HMNativeChromeButton(frame: CGRect(x: 0, y: -8, width: 44, height: 44))
            button.isAccessibilityElement = true
            button.accessibilityLabel = model.copied ? "已复制回复" : "复制回复"
            // HMNativeChromeButton 继承 UIControl（无 setImage/imageView）：图标用子视图 UIImageView，
            // 居中放在 44×44 命中区中央（与 buildUsagePill 同做法）。
            let icon = UIImageView(image: HMNativeChromeIcon.image(model.copied ? "checkmark" : "doc.on.doc",
                                                                   size: 15, weight: .medium))
            icon.tintColor = model.copied ? HMNativePalette.success : HMNativePalette.textTertiary
            icon.contentMode = .center
            icon.isUserInteractionEnabled = false
            icon.frame = CGRect(x: (44 - 16) / 2, y: (44 - 16) / 2, width: 16, height: 16)
            button.addSubview(icon)
            button.onTap = { [weak self] in
                guard let self, let messageID = self.rowMessageID else { return }
                self.action?(.copyMessage(messageID: messageID))
            }
            addSubview(button)
            copyButton = button
        }

        // 用量 pill：总用量 > 0 且 detailedUsage；文案仅行宽 > 480 时显示。
        // 宽度可能因 configure 时 bounds.width 尚未赋值而不准：layoutSubviews 按 pillWidth 重建。
        if model.showsUsagePill {
            usageButton = buildUsagePill(model: model)
            if let usageButton { addSubview(usageButton) }
        }

        // 时间文本：12pt medium monospacedDigit tertiary（与 AssistantTurnFooter.swift:167-170 对齐）。
        // copyOnly 行（hasTurnFooter == false，footer==nil）不画时间，避免伪造 Date()（模型契约）。
        if model.hasTurnFooter {
            let time = UILabel()
            time.text = model.clockText
            time.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            time.textColor = HMNativePalette.textTertiary
            time.isUserInteractionEnabled = false
            let timeSize = model.clockText.size(withAttributes: [.font: time.font])
            time.frame = CGRect(x: 0, y: (frame.height - ceil(timeSize.height)) / 2,
                                width: ceil(timeSize.width), height: ceil(timeSize.height))
            addSubview(time)
            timeLabel = time
        }

        applyRevealState(model.revealed)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // bounds.width 就绪后按需重建 pill（文案显隐随 footerWidth > 480 变化）。
        if let model, model.showsUsagePill {
            let desiredWidth = pillWidth(for: model)
            if usageButton?.frame.width != desiredWidth {
                usageButton?.removeFromSuperview()
                usageButton = buildUsagePill(model: model)
                if let usageButton { addSubview(usageButton) }
            }
        }
        // 间距 12：复制(44) → 用量 pill → 时间，左对齐（AssistantTurnFooter.swift:139 HStack spacing 12）。
        var x: CGFloat = 0
        // 视图创建时以 height=0 配置；真正 frame 到位后必须重算垂直位置，不能只改 x。
        let buttonY = (bounds.height - 44) / 2
        if let copyButton {
            copyButton.frame.origin = CGPoint(x: x, y: buttonY)
            x += copyButton.frame.width + 12
        }
        if let usageButton {
            usageButton.frame.origin = CGPoint(x: x, y: buttonY)
            x += usageButton.frame.width + 12
        }
        if let timeLabel {
            timeLabel.frame.origin = CGPoint(x: x, y: (bounds.height - timeLabel.bounds.height) / 2)
        }
    }

    /// pill 内容宽度：hPadding 6 + 图标 16 + (文案 4 + 宽)（有文案时）；高度恒 44、y=-8。
    private func pillWidth(for model: HMNativeFooterModel) -> CGFloat {
        var width: CGFloat = 6 + 16 + 6
        if model.showsUsageLabel(footerWidth: bounds.width), !model.usageShortText.isEmpty {
            let font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            let size = "用量 \(model.usageShortText)".size(withAttributes: [.font: font])
            width += 4 + ceil(size.width)
        }
        return width
    }

    private func buildUsagePill(model: HMNativeFooterModel) -> HMNativeChromeButton {
        let button = HMNativeChromeButton(frame: CGRect(x: 0, y: -8, width: pillWidth(for: model), height: 44))
        button.isAccessibilityElement = true
        button.accessibilityLabel = "本轮用量 \(model.usageShortText)，轻点查看详情"

        let icon = UIImageView(image: HMNativeChromeIcon.image("cylinder.split.1x2", size: 15, weight: .regular))
        icon.tintColor = HMNativePalette.textTertiary
        icon.contentMode = .center
        icon.isUserInteractionEnabled = false
        icon.frame = CGRect(x: 6, y: (44 - 16) / 2, width: 16, height: 16)
        button.addSubview(icon)

        if model.showsUsageLabel(footerWidth: bounds.width), !model.usageShortText.isEmpty {
            let font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            let text = "用量 \(model.usageShortText)"
            let size = text.size(withAttributes: [.font: font])
            let label = UILabel(frame: CGRect(x: 22 + 4, y: (44 - ceil(size.height)) / 2,
                                              width: ceil(size.width), height: ceil(size.height)))
            label.text = text
            label.font = font
            label.textColor = HMNativePalette.textTertiary
            label.isUserInteractionEnabled = false
            button.addSubview(label)
        }

        button.onTap = { [weak self] in
            guard let self, let model = self.model else { return }
            self.action?(.openUsageDetail(totalTokens: model.totalTokens, time: model.time))
        }
        return button
    }

    /// 复制/用量按钮 frame 高 44、y=-8，超出本 view（高 28）上下界。
    /// 父容器不裁剪时触摸点落在 y<0/y>28 区域：重写 point(inside:) 让按钮 frame 命中，
    /// hitTest 随后按子视图 frame 正常分发到按钮（不依赖 cell 容器行为）。
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        for button in [copyButton, usageButton].compactMap({ $0 }) {
            if button.frame.contains(point) { return true }
        }
        return false
    }

    private func applyRevealState(_ revealed: Bool) {
        alpha = revealed ? 1 : 0
        isUserInteractionEnabled = revealed
        accessibilityElementsHidden = !revealed
    }

    func prepareForReuse() {
        subviews.forEach { $0.removeFromSuperview() }
        model = nil
        rowMessageID = nil
        action = nil
        copyButton = nil
        usageButton = nil
        timeLabel = nil
        alpha = 1
        isUserInteractionEnabled = true
        accessibilityElementsHidden = false
    }
}

// MARK: - 4) metadata 行

/// metadata：11.5pt tertiary 单行拼接文本，等效 lineLimit 2 + 选择（TextKit1 UITextView，容器宽 = section 宽）。
final class HMNativeMetadataView: UIView {
    private var textView: UITextView? = nil

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    func configure(model: HMNativeMetadataModel) {
        prepareForReuse()
        guard !model.lineText.isEmpty else { return }
        let view = HMNativeChromeTextKit.makeSelectableTextView(in: bounds,
                                                                maximumLines: 2,
                                                                truncation: .byTruncatingTail)
        let paragraph = HMNativeTextMeasurer.makeParagraphStyle(lineSpacing: 0)
        let attributed = NSAttributedString(string: model.lineText, attributes: [
            .font: UIFont.systemFont(ofSize: 11.5),
            .foregroundColor: HMNativePalette.textTertiary,
            .paragraphStyle: paragraph,
        ])
        view.attributedText = attributed
        addSubview(view)
        textView = view
    }

    func prepareForReuse() {
        subviews.forEach { $0.removeFromSuperview() }
        textView = nil
    }
}

// MARK: - 5) 未知块 / 不支持内容

/// 未知块卡片：surface 圆角 10；标题 11.5 semibold + 可选正文（lineLimit 3，已由计算器封顶）。
/// 卡片 frame 由本视图按 HeightCalculator 同口径公式（HMNativeTextMeasurer + cappedTextHeight）摆放，
/// 卡片高度之和精确等于 section frame 高度，不引入额外测量偏差。
final class HMNativeUnsupportedView: UIView {

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    func configure(items: [HMNativeUnsupportedItemModel]) {
        prepareForReuse()
        guard !items.isEmpty else { return }
        let innerWidth = max(1, bounds.width - 20)

        var y: CGFloat = 0
        for (index, item) in items.enumerated() {
            if index > 0 { y += 4 } // 与 HeightCalculator.unsupported 的卡片间距一致

            let titleText = "未支持的内容块 · \(item.typeName)"
            let titleFont = UIFont.systemFont(ofSize: 11.5, weight: .semibold)
            let titleAttr = NSAttributedString(string: titleText, attributes: [.font: titleFont])
            let titleH = HMNativeTextMeasurer.measure(attributed: titleAttr, width: innerWidth, lineSpacing: 0).height

            var textH: CGFloat = 0
            if let text = item.text, !text.isEmpty {
                let bodyFont = UIFont.systemFont(ofSize: 11.5)
                let bodyAttr = NSAttributedString(string: text, attributes: [.font: bodyFont])
                textH = HMNativeRowHeightCalculator.cappedTextHeight(bodyAttr, width: innerWidth,
                                                                     lineSpacing: 0, maxLines: 3)
            }
            let cardHeight = ceil(titleH) + (textH > 0 ? 4 + textH : 0) + 12

            let card = UIView(frame: CGRect(x: 0, y: y, width: bounds.width, height: cardHeight))
            card.backgroundColor = HMNativePalette.surface
            card.layer.cornerRadius = 10
            card.layer.cornerCurve = .continuous
            card.isAccessibilityElement = true
            card.accessibilityLabel = [titleText, item.text ?? ""].filter { !$0.isEmpty }.joined(separator: "，")
            addSubview(card)

            let title = UILabel(frame: CGRect(x: 10, y: 6, width: innerWidth, height: ceil(titleH)))
            title.text = titleText
            title.font = titleFont
            title.textColor = HMNativePalette.textSecondary
            title.isUserInteractionEnabled = false
            card.addSubview(title)

            if textH > 0, let text = item.text {
                let view = HMNativeChromeTextKit.makeSelectableTextView(
                    in: CGRect(x: 10, y: 6 + ceil(titleH) + 4, width: innerWidth, height: textH),
                    maximumLines: 3, truncation: .byTruncatingTail)
                let paragraph = HMNativeTextMeasurer.makeParagraphStyle(lineSpacing: 0)
                view.attributedText = NSAttributedString(string: text, attributes: [
                    .font: UIFont.systemFont(ofSize: 11.5),
                    .foregroundColor: HMNativePalette.textSecondary,
                    .paragraphStyle: paragraph,
                ])
                card.addSubview(view)
            }

            y += cardHeight
        }
    }

    func prepareForReuse() {
        subviews.forEach { $0.removeFromSuperview() }
    }
}
