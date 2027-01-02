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
        accessibilityTraits = .button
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

    override func accessibilityActivate() -> Bool {
        guard isEnabled, !isHidden, isUserInteractionEnabled, onTap != nil else { return false }
        handleTap()
        return true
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

    /// 正文渲染 attributed：与 `HMNativeTextMeasurer.measure` 同口径（同一个 `storageWithParagraphStyle`
    /// 写入 lineSpacing + `.byWordWrapping`），只复制属性、不改原字符串。测量端已按 `layout.textLineSpacing`
    /// 留出行距，渲染端若直接赋原字符串则实际行距为 0，多行正文实绘矮于测量、长消息气泡底部留大片空白。
    static func textWithMeasuredLineSpacing(_ text: NSAttributedString,
                                            lineSpacing: CGFloat) -> NSAttributedString {
        NSAttributedString(attributedString: HMNativeTextMeasurer.storageWithParagraphStyle(
            text, lineSpacing: lineSpacing, wrap: true))
    }
}

// MARK: - 1) 图片网格（用户/助手共用）

/// 图片网格：frames/items 由 `HMNativeImageGridLayout.make` 算死（items 与 itemFrames 一一对应）。
/// 单图 aspectFit；多图与 +N tile aspectFill 裁剪；loading/unavailable 用占位。解码后按原布局重新配置行。
final class HMNativeImageGridView: UIView {
    private var rowMessageID: UUID?
    private var isUserGrid = false
    private var singleMode = false
    private var action: ((HMNativeRowAction) -> Void)? = nil

    /// 位置与布局一一对应；同一图片重复出现也可各自刷新，避免按 ID 覆盖前一个格子。
    private struct Tile {
        let item: HMNativeImageItem
        let cell: UIView
        let imageView: UIImageView
        let tap: HMNativeChromeButton
        var placeholder: UIView?
    }
    private var tiles: [Tile] = []
    private var moreTile: UIView?
    private var moreImageView: UIImageView?
    private var moreButton: HMNativeChromeButton?
    private var moreCount = 0
    private var collapseButton: HMNativeChromeButton?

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
        let single = layout.itemFrames.count == 1 && layout.moreTileFrame == nil
        if isUserGrid != isUser || singleMode != single { prepareForReuse() }
        self.rowMessageID = rowMessageID
        self.isUserGrid = isUser
        self.singleMode = single
        self.action = action

        // 解码回调会重新配置同一行。保留同位置同规格的格子，仍查询 provider 以接收异步到图。
        while tiles.count > layout.items.count { tiles.removeLast().cell.removeFromSuperview() }
        for (index, item) in layout.items.enumerated() {
            let frame = layout.itemFrames[index]
            if index == tiles.count {
                tiles.append(buildImageCell(item: item, frame: frame))
            } else if tiles[index].item != item || tiles[index].cell.bounds.size != frame.size {
                tiles[index].cell.removeFromSuperview()
                tiles[index] = buildImageCell(item: item, frame: frame)
            } else if tiles[index].cell.frame != frame {
                tiles[index].cell.frame = frame
            }
            updateTile(at: index, currentImage: imageProvider(item))
        }
        if moreTile?.frame != layout.moreTileFrame || moreCount != layout.moreCount {
            moreTile?.removeFromSuperview()
            moreTile = nil
            moreImageView = nil
            moreButton = nil
            moreCount = layout.moreCount
            if let frame = layout.moreTileFrame { buildMoreTile(frame: frame, count: layout.moreCount) }
        }
        let moreImage = layout.moreTileItem.flatMap(imageProvider)
        if moreImageView?.image !== moreImage { moreImageView?.image = moreImage }
        if collapseButton?.frame != layout.collapseButtonFrame {
            collapseButton?.removeFromSuperview()
            collapseButton = nil
            if let frame = layout.collapseButtonFrame { buildCollapseButton(frame: frame) }
        }
        moreButton?.isEnabled = rowMessageID != nil
        collapseButton?.isEnabled = rowMessageID != nil
    }

    private func updateTile(at index: Int, currentImage: UIImage?) {
        let tile = tiles[index]
        if tile.imageView.image === currentImage, currentImage != nil || tile.placeholder != nil { return }
        tile.imageView.image = currentImage
        if currentImage == nil, tile.placeholder == nil {
            let placeholder = buildPlaceholder(for: tile.item, in: tile.cell.bounds)
            placeholder.accessibilityElementsHidden = true
            tile.cell.insertSubview(placeholder, belowSubview: tile.tap)
            tiles[index].placeholder = placeholder
        }
        if let placeholder = tiles[index].placeholder {
            placeholder.isHidden = currentImage != nil
            if placeholder.isHidden {
                placeholder.removeFromSuperview()
                tiles[index].placeholder = nil
            }
        }
        let canOpen = tile.item.state == .ready && currentImage != nil
        tile.tap.isEnabled = canOpen
        tile.tap.accessibilityLabel = canOpen ? "查看图片"
            : (tile.item.state == .unavailable ? "历史图片暂不可用" : "历史图片加载中")
        tile.tap.accessibilityTraits = canOpen ? [.image, .button] : [.image, .notEnabled]
    }

    func prepareForReuse() {
        subviews.forEach { $0.removeFromSuperview() }
        tiles.removeAll()
        moreTile = nil
        moreImageView = nil
        moreButton = nil
        moreCount = 0
        collapseButton = nil
        rowMessageID = nil
        action = nil
        singleMode = false
    }

    // MARK: 子视图构建

    private func buildImageCell(item: HMNativeImageItem, frame: CGRect) -> Tile {
        let cell = UIView(frame: frame)
        cell.clipsToBounds = true
        cell.layer.cornerRadius = isUserGrid ? 16 : 14
        cell.layer.cornerCurve = .continuous
        cell.backgroundColor = HMNativePalette.surfaceMuted
        addSubview(cell)

        let imageView = UIImageView(frame: cell.bounds)
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.contentMode = singleMode ? .scaleAspectFit : .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.accessibilityElementsHidden = true
        cell.addSubview(imageView)

        let tap = HMNativeChromeButton(frame: cell.bounds)
        tap.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tap.isAccessibilityElement = true
        tap.onTap = { [weak self, id = item.id] in
            guard let self else { return }
            self.action?(.openImage(imageID: id, messageID: self.rowMessageID))
        }
        cell.addSubview(tap)
        return Tile(item: item, cell: cell, imageView: imageView, tap: tap)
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

    private func buildMoreTile(frame: CGRect, count: Int) {
        let tile = UIView(frame: frame)
        tile.clipsToBounds = true
        tile.layer.cornerRadius = 12
        tile.layer.cornerCurve = .continuous
        tile.backgroundColor = HMNativePalette.fillStrong
        addSubview(tile)
        moreTile = tile

        let bg = UIImageView(frame: tile.bounds)
        bg.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        bg.contentMode = .scaleAspectFill
        bg.clipsToBounds = true
        bg.alpha = 0.45
        bg.accessibilityElementsHidden = true
        tile.addSubview(bg)
        moreImageView = bg

        let label = UILabel(frame: tile.bounds)
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        label.text = "+\(count)"
        label.font = UIFont.systemFont(ofSize: 17, weight: .semibold)
        label.textColor = HMNativePalette.textPrimary
        label.textAlignment = .center
        label.isAccessibilityElement = false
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
        moreButton = tap
    }

    private func buildCollapseButton(frame: CGRect) {
        let button = HMNativeChromeButton(frame: frame)
        button.isAccessibilityElement = true
        button.accessibilityLabel = "收起图片"
        addSubview(button)
        collapseButton = button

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
    private var renderedLineSpacing: CGFloat? = nil
    private var imageGrid: HMNativeImageGridView? = nil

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
        let previousText = self.layout?.text
        self.layout = layout
        let bubbleFrame = layout.bubbleFrame(inContentWidth: bounds.width)

        // 气泡背景：4 值独立圆角（topLeading 18 / bottomLeading 18 / bottomTrailing 6 / topTrailing 18，LTR）。
        if bubbleBackground == nil {
            let background = UIView(frame: bubbleFrame)
            background.isUserInteractionEnabled = false
            let shape = CAShapeLayer()
            background.layer.addSublayer(shape)
            addSubview(background)
            bubbleBackground = background
            bubbleShapeLayer = shape
        }
        bubbleShapeLayer?.fillColor = HMNativePalette.surfaceMuted.cgColor

        // 文本：只读可选 UITextView，容器宽 = textRectInBubble.width（与测量端一致）。
        if let text = layout.text, text.length > 0, layout.textRectInBubble.height > 0 {
            let textFrame = CGRect(x: bubbleFrame.minX + layout.textRectInBubble.minX,
                                   y: bubbleFrame.minY + layout.textRectInBubble.minY,
                                   width: layout.textRectInBubble.width,
                                   height: layout.textRectInBubble.height)
            let view = textView ?? HMNativeChromeTextKit.makeSelectableTextView(
                in: textFrame, maximumLines: 0, truncation: .byWordWrapping)
            let needsText = textView == nil
                || (previousText !== text && previousText?.isEqual(to: text) != true)
                || renderedLineSpacing != layout.textLineSpacing
            if textView == nil {
                addSubview(view)
                textView = view
            }
            if view.textContainer.size != textFrame.size { view.textContainer.size = textFrame.size }
            // 收图/展开图片不重置同一条正文的选区（needsText 仍以 raw text 比较，不逐次比较 attributed）。
            if needsText {
                // 必须复用测量同参的 paragraph style，否则线距丢失（build 151 真机长消息底部空白）。
                view.attributedText = HMNativeChromeTextKit.textWithMeasuredLineSpacing(
                    text, lineSpacing: layout.textLineSpacing)
                renderedLineSpacing = layout.textLineSpacing
            }
        } else {
            textView?.removeFromSuperview()
            textView = nil
            renderedLineSpacing = nil
        }

        // 图片网格：气泡内 imagesOriginInBubble 处，尺寸 = grid.size。
        if let grid = layout.images, grid.size.width > 0, grid.size.height > 0 {
            let gridFrame = CGRect(x: bubbleFrame.minX + layout.imagesOriginInBubble.x,
                                   y: bubbleFrame.minY + layout.imagesOriginInBubble.y,
                                   width: grid.size.width,
                                   height: grid.size.height)
            let gridView = imageGrid ?? HMNativeImageGridView(frame: gridFrame)
            gridView.configure(layout: grid,
                               rowMessageID: rowMessageID,
                               isUser: true,
                               expanded: expandedImages || grid.isExpanded,
                               imageProvider: imageProvider,
                               action: action)
            if imageGrid == nil {
                addSubview(gridView)
                imageGrid = gridView
            }
        } else {
            imageGrid?.removeFromSuperview()
            imageGrid = nil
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
        if shape.bounds.size != bubbleFrame.size || shape.path == nil {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shape.frame = background.bounds
            shape.path = bubblePath(in: background.bounds)
            CATransaction.commit()
        }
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
        renderedLineSpacing = nil
        imageGrid = nil
        layout = nil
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
    private var copyIcon: UIImageView?
    private var usageButton: HMNativeChromeButton? = nil
    private var usageLabel: UILabel?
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
        let previous = self.model
        self.model = model
        self.rowMessageID = rowMessageID
        self.action = action

        // 复制按钮：44×44 命中区，垂直居中于 28 高行（y = -8），图标 15pt。
        if model.showsCopy && copyButton == nil {
            let button = HMNativeChromeButton(frame: CGRect(x: 0, y: -8, width: 44, height: 44))
            button.isAccessibilityElement = true
            let icon = UIImageView()
            icon.contentMode = .center
            icon.isUserInteractionEnabled = false
            icon.frame = CGRect(x: (44 - 16) / 2, y: (44 - 16) / 2, width: 16, height: 16)
            button.addSubview(icon)
            button.onTap = { [weak self] in
                guard let self, self.model?.revealed == true, self.model?.showsCopy == true,
                      let messageID = self.rowMessageID else { return }
                self.action?(.copyMessage(messageID: messageID))
            }
            addSubview(button)
            copyButton = button
            copyIcon = icon
        }
        copyButton?.isHidden = !model.showsCopy
        copyButton?.isEnabled = model.revealed && model.showsCopy && rowMessageID != nil
        if model.showsCopy, previous?.showsCopy != true || previous?.copied != model.copied {
            copyButton?.accessibilityLabel = model.copied ? "已复制回复" : "复制回复"
            copyIcon?.image = HMNativeChromeIcon.image(model.copied ? "checkmark" : "doc.on.doc", size: 15, weight: .medium)
            copyIcon?.tintColor = model.copied ? HMNativePalette.success : HMNativePalette.textTertiary
        }

        // 用量 pill：总用量 > 0 且 detailedUsage；文案仅行宽 > 480 时显示。
        if model.showsUsagePill && usageButton == nil {
            usageButton = buildUsagePill()
            if let usageButton { addSubview(usageButton) }
        }
        usageButton?.isHidden = !model.showsUsagePill
        usageButton?.isEnabled = model.revealed && model.showsUsagePill
        if model.showsUsagePill, let usageLabel,
           previous?.showsUsagePill != true || previous?.usageShortText != model.usageShortText {
            usageButton?.accessibilityLabel = "本轮用量 \(model.usageShortText)，轻点查看详情"
            let text = "用量 \(model.usageShortText)"
            let font: UIFont = usageLabel.font
            let size = text.size(withAttributes: [.font: font])
            usageLabel.text = text
            usageLabel.frame = CGRect(x: 22 + 4, y: (44 - ceil(size.height)) / 2,
                                      width: ceil(size.width), height: ceil(size.height))
        }

        // 时间文本：12pt medium monospacedDigit tertiary（与 AssistantTurnFooter.swift:167-170 对齐）。
        // copyOnly 行（hasTurnFooter == false，footer==nil）不画时间，避免伪造 Date()（模型契约）。
        if model.hasTurnFooter && timeLabel == nil {
            let time = UILabel()
            time.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            time.textColor = HMNativePalette.textTertiary
            time.isUserInteractionEnabled = false
            addSubview(time)
            timeLabel = time
        }
        timeLabel?.isHidden = !model.hasTurnFooter
        if model.hasTurnFooter, let timeLabel, timeLabel.text != model.clockText {
            timeLabel.text = model.clockText
            let font: UIFont = timeLabel.font
            let size = model.clockText.size(withAttributes: [.font: font])
            timeLabel.bounds.size = CGSize(width: ceil(size.width), height: ceil(size.height))
        }

        applyRevealState(model.revealed)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let model else { return }
        // 间距 12：复制(44) → 用量 pill → 时间，左对齐（AssistantTurnFooter.swift:139 HStack spacing 12）。
        var x: CGFloat = 0
        // 视图创建时以 height=0 配置；真正 frame 到位后必须重算垂直位置，不能只改 x。
        let buttonY = (bounds.height - 44) / 2
        if let copyButton, model.showsCopy {
            copyButton.frame.origin = CGPoint(x: x, y: buttonY)
            x += copyButton.frame.width + 12
        }
        if let usageButton, model.showsUsagePill {
            let showLabel = model.showsUsageLabel(footerWidth: bounds.width) && !model.usageShortText.isEmpty
            usageLabel?.isHidden = !showLabel
            let width: CGFloat = 6 + 16 + 6 + (showLabel ? 4 + (usageLabel?.bounds.width ?? 0) : 0)
            if usageButton.bounds.width != width { usageButton.bounds.size.width = width }
            usageButton.frame.origin = CGPoint(x: x, y: buttonY)
            x += usageButton.frame.width + 12
        }
        if let timeLabel, model.hasTurnFooter {
            timeLabel.frame.origin = CGPoint(x: x, y: (bounds.height - timeLabel.bounds.height) / 2)
        }
    }

    private func buildUsagePill() -> HMNativeChromeButton {
        let button = HMNativeChromeButton(frame: CGRect(x: 0, y: -8, width: 28, height: 44))
        button.isAccessibilityElement = true

        let icon = UIImageView(image: HMNativeChromeIcon.image("cylinder.split.1x2", size: 15, weight: .regular))
        icon.tintColor = HMNativePalette.textTertiary
        icon.contentMode = .center
        icon.isUserInteractionEnabled = false
        icon.frame = CGRect(x: 6, y: (44 - 16) / 2, width: 16, height: 16)
        button.addSubview(icon)

        let label = UILabel()
        label.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        label.textColor = HMNativePalette.textTertiary
        label.isUserInteractionEnabled = false
        label.isAccessibilityElement = false
        button.addSubview(label)
        usageLabel = label

        button.onTap = { [weak self] in
            guard let self, let model = self.model, model.revealed, model.showsUsagePill else { return }
            self.action?(.openUsageDetail(totalTokens: model.totalTokens, time: model.time))
        }
        return button
    }

    /// 复制/用量按钮 frame 高 44、y=-8，超出本 view（高 28）上下界。
    /// 父容器不裁剪时触摸点落在 y<0/y>28 区域：重写 point(inside:) 让按钮 frame 命中，
    /// hitTest 随后按子视图 frame 正常分发到按钮（不依赖 cell 容器行为）。
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard model?.revealed == true else { return false }
        if super.point(inside: point, with: event) { return true }
        for button in [copyButton, usageButton].compactMap({ $0 }) {
            if button.isEnabled && !button.isHidden && button.frame.contains(point) { return true }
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
        copyIcon = nil
        usageButton = nil
        usageLabel = nil
        timeLabel = nil
        applyRevealState(false)
    }
}

// MARK: - 4) metadata 行

/// metadata：11.5pt tertiary 单行拼接文本，等效 lineLimit 2 + 选择（TextKit1 UITextView，容器宽 = section 宽）。
final class HMNativeMetadataView: UIView {
    private var textView: UITextView? = nil
    private var lineText: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    func configure(model: HMNativeMetadataModel) {
        guard lineText != model.lineText else { return }
        guard !model.lineText.isEmpty else {
            prepareForReuse()
            return
        }
        lineText = model.lineText
        let view = textView ?? HMNativeChromeTextKit.makeSelectableTextView(
            in: bounds, maximumLines: 2, truncation: .byTruncatingTail)
        let paragraph = HMNativeTextMeasurer.makeParagraphStyle(lineSpacing: 0)
        let attributed = NSAttributedString(string: model.lineText, attributes: [
            .font: UIFont.systemFont(ofSize: 11.5),
            .foregroundColor: HMNativePalette.textTertiary,
            .paragraphStyle: paragraph,
        ])
        view.attributedText = attributed
        if textView == nil {
            addSubview(view)
            textView = view
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 工厂首次构造时高度可能为 0，宽高都以最终 section frame 为准。
        guard let textView, bounds.size != .zero else { return }
        if textView.frame != bounds { textView.frame = bounds }
        if textView.textContainer.size != bounds.size { textView.textContainer.size = bounds.size }
    }

    func prepareForReuse() {
        subviews.forEach { $0.removeFromSuperview() }
        textView = nil
        lineText = nil
    }
}

// MARK: - 5) 未知块 / 不支持内容

/// 未知块卡片：surface 圆角 10；标题 11.5 semibold + 可选正文（lineLimit 3，已由计算器封顶）。
/// 卡片 frame 由本视图按 HeightCalculator 同口径公式（HMNativeTextMeasurer + cappedTextHeight）摆放，
/// 卡片高度之和精确等于 section frame 高度，不引入额外测量偏差。
final class HMNativeUnsupportedView: UIView {
    private var previousItems: [HMNativeUnsupportedItemModel] = []
    private var previousWidth: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    func configure(items: [HMNativeUnsupportedItemModel], width: CGFloat? = nil) {
        let cardWidth = width ?? bounds.width
        if previousWidth == cardWidth, previousItems.count == items.count,
           zip(previousItems, items).allSatisfy({ pair in
               pair.0.typeName == pair.1.typeName && pair.0.text == pair.1.text
           }) { return }
        prepareForReuse()
        guard !items.isEmpty else { return }
        previousItems = items
        previousWidth = cardWidth
        let innerWidth = max(1, cardWidth - 20)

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

            let card = UIView(frame: CGRect(x: 0, y: y, width: cardWidth, height: cardHeight))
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
        previousItems = []
        previousWidth = 0
    }
}
