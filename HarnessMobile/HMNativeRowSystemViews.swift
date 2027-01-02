import UIKit

// HMNativeRowSystemViews.swift — 原生时间线「系统行/压缩行 / 更早历史栏 / 运行状态」三个纯 UIKit section 视图。
// 对应 HMNativeRowSection.Payload 的 .system / .historyBar / .runningStatus，由 cell 的 section factory
// 按 payload 创建并调用 configure；所有 view 按传入 section frame 填满、在 layoutSubviews 里用显式 frames
// 布局，绝不自动撑高（高度全部来自 HMNativeRowHeightCalculator）。无 store 引用，动作经 HMNativeRowAction
// 回调上行；不持有 Timer/TimelineView，运行文案由 controller 通过 update(statusText:) 共享驱动。
// 视觉复刻基准：ConversationRows.swift:612-773（ConversationSystemRowView）、
// RemoteHistoryPagingViews.swift（ChatRemoteOlderHistoryBar / HMOlderLoadingRow）、
// OfficialProcessViews.swift:178-212（OfficialRunningStatusView）。

// MARK: - 本文件局部色板（只补 HMNativePalette 缺的令牌，动态色与 Theme.swift 对齐）

enum HMNativeSystemPalette {
    /// Theme.swift:32 `accentSoft = control`（#E5E5E8 / #2A2A2E）。
    /// 注意 HMNativePalette.accent 是蓝色，而当前 UI 冻结规范里 HMColor.accent == ink == textPrimary，
    /// 因此本文件所有「accent」语义处一律用 textPrimary，与 ChatRemoteOlderHistoryBar 的实际视觉一致。
    static let accentSoft = HMNativePalette.dynamic(0xE5E5E8, 0x2A2A2E)
    /// 官方运行态 deep-diving base（OfficialProcessViews.swift:26-32），图标与文字同色。
    static let runningBase = OfficialRunningPalette.baseUIColor
    /// 按压态高亮透明度（近似 SwiftUI HMScaleButtonStyle 的轻微缩放/变暗）。
    static let pressedAlpha: CGFloat = 0.55
}

// MARK: - 轻量按压控件（显式 frame 的 UIControl；供压缩行整行点击与历史栏按钮复用）

final class HMNativeTapControl: UIControl {
    var onTap: (() -> Void)?
    /// 按压时整体变暗的内容容器（nil 则只变暗自身背景）。
    weak var dimmingTarget: UIView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func handleTap() {
        onTap?()
    }

    override var isHighlighted: Bool {
        didSet { syncDimming() }
    }

    private func syncDimming() {
        let alpha: CGFloat = isHighlighted ? HMNativeSystemPalette.pressedAlpha : 1
        dimmingTarget?.alpha = alpha
        self.alpha = dimmingTarget == nil ? alpha : 1
    }
}

// MARK: - 胶囊徽标（复刻 HMBadge：11pt semibold、水平 8 / 垂直 3、胶囊底 tint 11% 透明度）

final class HMNativeBadgeView: UIView {
    private let textLabel = UILabel()
    /// configure 时按文本测量缓存（徽标尺寸与宿主宽度无关），布局期零 TextKit 测量。
    private var cachedTextSize: CGSize = .zero

    init() {
        super.init(frame: .zero)
        textLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        textLabel.numberOfLines = 1
        textLabel.textAlignment = .center
        addSubview(textLabel)
        accessibilityElementsHidden = true
        clipsToBounds = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @discardableResult
    func configure(text: String, tint: UIColor) -> CGFloat {
        if textLabel.text != text {
            textLabel.text = text
            cachedTextSize = text.isEmpty ? .zero : Self.size(for: text)
        }
        isHidden = text.isEmpty
        textLabel.textColor = tint
        backgroundColor = tint.withAlphaComponent(0.11)
        setNeedsLayout()
        return cachedTextSize.width
    }

    /// 显式测量（与 HMBadge 的 padding 一致），供宿主布局直接使用，不依赖 intrinsicContentSize。
    static func size(for text: String) -> CGSize {
        let measured = HMNativeTextMeasurer.measure(attributed: NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: 11, weight: .semibold)
        ]), width: 10_000, lineSpacing: 0, wrap: false)
        return CGSize(width: ceil(measured.width) + 16, height: ceil(measured.height) + 6)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !isHidden else { return }
        layer.cornerRadius = bounds.height / 2
        let size = cachedTextSize
        textLabel.frame = CGRect(x: 8, y: (bounds.height - size.height + 6) / 2,
                                 width: max(0, bounds.width - 16), height: size.height - 6)
    }
}

// MARK: - 系统行 / 压缩行（payload.system）

final class HMNativeSystemView: UIView {
    // 复刻 ConversationSystemRowView 的 compact/card 双形态：
    // - compaction：单行标记（图标 + 标题 · 摘要），有 preview 时整行可点查看完整摘要；
    // - 卡片：surface 圆角卡（radius 14）内 icon + 标题 + 徽标 + detail + errorText。
    private let cardBackground = UIView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let badgeView = HMNativeBadgeView()
    private let statusBadgeView = HMNativeBadgeView()
    private let summaryDot = UIView()
    private let summaryLabel = UILabel()
    private let chevronView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var detailTextView: UITextView?
    private var errorTextView: UITextView?
    private let tapControl = HMNativeTapControl()

    private struct Content {
        var model: HMNativeSystemModel?
        var tint: UIColor = HMNativePalette.textSecondary
        var isOpenable: Bool = false
        /// 只有 detail 和 error 同时出现才需要测量分界；单段直接使用已算好的行高。
        var detailHeight: CGFloat = 0
        var measuredWidth: CGFloat = 0
        /// 徽标宽度只与文本有关，configure 一次测量缓存，布局期不再测量。
        var titleBadgeWidth: CGFloat = 0
        var statusBadgeWidth: CGFloat = 0
    }

    private var content = Content()
    private var action: ((HMNativeRowAction) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false

        cardBackground.backgroundColor = HMNativePalette.surface
        cardBackground.layer.cornerRadius = 14
        cardBackground.layer.cornerCurve = .continuous
        cardBackground.clipsToBounds = true
        addSubview(cardBackground)

        iconView.contentMode = .center
        summaryDot.layer.cornerRadius = 1
        summaryDot.backgroundColor = HMNativePalette.textTertiary
        chevronView.contentMode = .center
        spinner.hidesWhenStopped = true

        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.numberOfLines = 1
        summaryLabel.lineBreakMode = .byTruncatingTail

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(badgeView)
        addSubview(statusBadgeView)
        addSubview(summaryDot)
        addSubview(summaryLabel)
        addSubview(chevronView)
        addSubview(spinner)
        tapControl.isHidden = true
        tapControl.dimmingTarget = self
        addSubview(tapControl)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(_ model: HMNativeSystemModel, rowMessageID: UUID?, action: @escaping (HMNativeRowAction) -> Void) {
        self.action = action
        var next = Content()
        next.model = model
        next.tint = Self.tint(forKind: model.tintKind)

        // 图标：SF Symbol 模板渲染，13pt semibold（ConversationSystemRowView:724-727 / 665-668）。
        let symbol = UIImage(systemName: model.iconName)?
            .withConfiguration(UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        iconView.image = symbol?.withRenderingMode(.alwaysTemplate)
        iconView.tintColor = model.isCompaction
            ? (model.isRunning ? next.tint : HMNativePalette.textSecondary)
            : next.tint

        // 压缩行错误态来自 isError（原视图 normalizedState failed/error）。
        let isError = model.isCompaction ? model.isError : (model.errorText?.isEmpty == false)
        titleLabel.text = model.title
        titleLabel.textColor = model.isCompaction
            ? (isError ? HMNativePalette.danger : HMNativePalette.textSecondary)
            : HMNativePalette.textPrimary
        titleLabel.font = model.isCompaction
            ? .systemFont(ofSize: 13, weight: .medium)
            : .systemFont(ofSize: 13.5, weight: .semibold)

        let trimmedSummary = (model.summaryLine ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        summaryLabel.text = trimmedSummary
        summaryLabel.textColor = model.isCompaction && isError ? HMNativePalette.danger : HMNativePalette.textTertiary
        summaryLabel.font = .systemFont(ofSize: 13)

        next.titleBadgeWidth = badgeView.configure(text: model.isCompaction ? "" : (model.badgeText ?? ""), tint: next.tint)
        next.statusBadgeWidth = statusBadgeView.configure(text: model.isCompaction ? "" : (model.badgeStatusText ?? ""), tint: next.tint)

        let chevronImage = UIImage(systemName: "chevron.right")?
            .withConfiguration(UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        chevronView.image = chevronImage?.withRenderingMode(.alwaysTemplate)
        chevronView.tintColor = HMNativePalette.textTertiary

        // 整行可点：仅压缩行且带完整摘要（ConversationSystemRowView:636-649）。
        let whitespace = CharacterSet.whitespacesAndNewlines
        next.isOpenable = model.isCompaction && model.previewText?.unicodeScalars.contains(where: {
            !whitespace.contains($0)
        }) == true
        tapControl.isHidden = !next.isOpenable
        tapControl.onTap = { [weak self] in _ = self?.openSummary() }

        // 压缩行或无详情卡片无需创建 UITextView；同文案复用原选区。
        detailTextView = bodyView(detailTextView, previous: content.model?.detail, text: model.isCompaction ? nil : model.detail,
                                  fontSize: 12.5, color: HMNativePalette.textSecondary)
        errorTextView = bodyView(errorTextView, previous: content.model?.errorText, text: model.isCompaction ? nil : model.errorText,
                                 fontSize: 12, color: HMNativePalette.danger)
        if model.detail == content.model?.detail {
            next.detailHeight = content.detailHeight
            next.measuredWidth = content.measuredWidth
        }

        content = next

        if model.isRunning && model.isCompaction {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
        applyAccessibility()
        setNeedsLayout()
    }

    private func bodyView(_ existing: UITextView?, previous: String?, text: String?, fontSize: CGFloat, color: UIColor) -> UITextView? {
        guard let text, !text.isEmpty else {
            existing?.removeFromSuperview()
            return nil
        }
        let view = existing ?? UITextView()
        if existing == nil {
            view.isEditable = false
            view.isScrollEnabled = false
            view.isSelectable = true
            view.showsHorizontalScrollIndicator = false
            view.showsVerticalScrollIndicator = false
            view.backgroundColor = .clear
            view.textContainerInset = .zero
            view.textContainer.lineFragmentPadding = 0
            view.contentMode = .topLeft
            addSubview(view)
        }
        if existing == nil || previous != text {
            view.attributedText = NSAttributedString(string: text, attributes: [
                .font: UIFont.systemFont(ofSize: fontSize), .foregroundColor: color
            ])
        }
        return view
    }

    private func openSummary() -> Bool {
        guard content.isOpenable, let model = content.model, let text = model.previewText, let action else { return false }
        action(.openCompactionSummary(title: model.title, text: text))
        return true
    }

    override func accessibilityActivate() -> Bool { openSummary() }

    func prepareForReuse() {
        action = nil
        content = Content()
        iconView.image = nil
        titleLabel.text = nil
        summaryLabel.text = nil
        detailTextView?.removeFromSuperview()
        errorTextView?.removeFromSuperview()
        detailTextView = nil
        errorTextView = nil
        badgeView.configure(text: "", tint: HMNativePalette.textSecondary)
        statusBadgeView.configure(text: "", tint: HMNativePalette.textSecondary)
        spinner.stopAnimating()
        tapControl.isHidden = true
        tapControl.onTap = nil
        isAccessibilityElement = false
        accessibilityLabel = nil
        accessibilityHint = nil
    }

    private static func tint(forKind raw: Int) -> UIColor {
        // tintKind 编码以 HMNativeTimelineModelMapper.swift:206-215 为准：
        // 0=primary, 1=success, 2=warning, 3=danger, 4=secondary；越界回退 secondary。
        switch raw {
        case 0: return HMNativePalette.textPrimary
        case 1: return HMNativePalette.success
        case 2: return HMNativePalette.warning
        case 3: return HMNativePalette.danger
        default: return HMNativePalette.textSecondary
        }
    }

    private func applyAccessibility() {
        guard let model = content.model else {
            isAccessibilityElement = false
            return
        }
        isAccessibilityElement = true
        if model.isCompaction {
            accessibilityLabel = [model.title, summaryLabel.text ?? ""]
                .filter { !$0.isEmpty }
                .joined(separator: "，")
            accessibilityTraits = content.isOpenable ? .button : []
            accessibilityHint = content.isOpenable ? "查看完整压缩摘要" : nil
        } else {
            var parts = [model.title]
            if let badge = model.badgeText, !badge.isEmpty { parts.append(badge) }
            if let status = model.badgeStatusText, !status.isEmpty { parts.append(status) }
            if let detail = model.detail, !detail.isEmpty { parts.append(detail) }
            if let error = model.errorText, !error.isEmpty { parts.append(error) }
            accessibilityLabel = parts.joined(separator: "，")
            accessibilityTraits = []
            accessibilityHint = nil
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let model = content.model, bounds.width > 0, bounds.height > 0 else {
            for subview in subviews { subview.frame = .zero }
            return
        }
        if model.isCompaction {
            layoutCompaction()
        } else {
            layoutCard()
        }
        tapControl.frame = bounds
    }

    private func layoutCompaction() {
        cardBackground.frame = .zero
        badgeView.frame = .zero
        statusBadgeView.frame = .zero

        let centerY = bounds.height / 2
        // 图标 18×18，间距 6；标题 13pt；有摘要时 2pt 圆点 + 摘要（compactionLabel:664-692）。
        iconView.frame = CGRect(x: 0, y: centerY - 9, width: 18, height: 18)
        var x: CGFloat = 24
        let titleSize = titleLabel.intrinsicContentSize
        titleLabel.frame = CGRect(x: x, y: centerY - ceil(titleSize.height) / 2,
                                  width: ceil(titleSize.width), height: ceil(titleSize.height))
        x = titleLabel.frame.maxX

        if let summary = summaryLabel.text, !summary.isEmpty {
            x += 6
            summaryDot.frame = CGRect(x: x, y: centerY - 1, width: 2, height: 2)
            x += 2 + 4
            let available = max(1, rightEdge() - x)
            let summarySize = summaryLabel.intrinsicContentSize
            let summaryW = min(ceil(summarySize.width), available)
            summaryLabel.frame = CGRect(x: x, y: centerY - ceil(summarySize.height) / 2,
                                        width: summaryW, height: ceil(summarySize.height))
            x = summaryLabel.frame.maxX
        } else {
            summaryDot.frame = .zero
            summaryLabel.frame = .zero
        }

        // 尾部：运行 spinner（mini 尺寸近似 14pt）在前、chevron 在后（684-691）。
        var trailing = rightEdge()
        if content.isOpenable {
            let chevronSize: CGFloat = 11
            chevronView.frame = CGRect(x: trailing - chevronSize, y: centerY - chevronSize / 2,
                                       width: chevronSize, height: chevronSize)
            trailing = chevronView.frame.minX - 6
        } else {
            chevronView.frame = .zero
        }
        if spinner.isAnimating {
            spinner.frame = CGRect(x: trailing - 20, y: centerY - 10, width: 20, height: 20)
        } else {
            spinner.frame = .zero
        }
    }

    private func layoutCard() {
        // systemSize 口径：垂直 padding 8*2，标题行 20，detail/error 各前 4pt 间距。
        cardBackground.frame = bounds
        summaryDot.frame = .zero
        summaryLabel.frame = .zero
        chevronView.frame = .zero
        spinner.frame = .zero

        let top: CGFloat = 8
        let iconX: CGFloat = 12
        let textX: CGFloat = 12 + 20 + 8 // 40
        let textWidth = max(1, bounds.width - 20 - 8 - 24) // 与 systemSize textW 一致（右缘 width-12）
        let titleCenterY = top + 10

        if content.measuredWidth != bounds.width, errorTextView != nil, let detail = detailTextView?.attributedText {
            content.detailHeight = HMNativeTextMeasurer.measure(attributed: detail, width: textWidth, lineSpacing: 2).height
            content.measuredWidth = bounds.width
        }
        let iconSide: CGFloat = 18
        iconView.frame = CGRect(x: iconX, y: titleCenterY - iconSide / 2, width: 20, height: iconSide)

        titleLabel.frame = CGRect(x: textX, y: top,
                                  width: max(1, textWidth - content.titleBadgeWidth - content.statusBadgeWidth - 8),
                                  height: 20)
        var x = titleLabel.frame.maxX + 4
        if content.titleBadgeWidth > 0 {
            badgeView.frame = CGRect(x: x, y: top + (20 - 19) / 2, width: content.titleBadgeWidth, height: 19)
            x = badgeView.frame.maxX + 4
        } else {
            badgeView.frame = .zero
        }
        if content.statusBadgeWidth > 0 {
            statusBadgeView.frame = CGRect(x: x, y: top + (20 - 19) / 2, width: content.statusBadgeWidth, height: 19)
        } else {
            statusBadgeView.frame = .zero
        }

        var y = top + 20
        if let detailTextView {
            y += 4
            let remaining = max(0, bounds.height - y - 8)
            let height = errorTextView == nil ? remaining : min(content.detailHeight, remaining)
            detailTextView.frame = CGRect(x: textX, y: y, width: textWidth, height: height)
            y += height
        }
        if let errorTextView {
            y += 4
            let height = max(0, bounds.height - y - 8)
            errorTextView.frame = CGRect(x: textX, y: y, width: textWidth, height: height)
        }
    }

    /// 压缩行尾部预留（运行 spinner / chevron 最少 20pt），避免标题/摘要挤穿右缘。
    private func rightEdge() -> CGFloat {
        max(24, bounds.width - 20)
    }
}

// MARK: - 更早历史栏（payload.historyBar）

final class HMNativeHistoryBarView: UIView {
    // 复刻 ChatRemoteOlderHistoryBar（RemoteHistoryPagingViews.swift:9-128）与 HMOlderLoadingRow：
    // loading 36pt 小 spinner；hidden/transparentPlaceholder 透明占位；armed 胶囊提示；button 手动加载；
    // end 一行轻字；error 卡 + 重试。高度全部来自 HMNativeRowHeightCalculator.historyBar 分支。
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let armedIconView = UIImageView()
    private let armedLabel = UILabel()
    private let armedCapsule = UIView()
    private let loadIconView = UIImageView()
    private let loadLabel = UILabel()
    private let endLabel = UILabel()
    private let errorIconView = UIImageView()
    private let errorTitleLabel = UILabel()
    private let errorMessageLabel = UILabel()
    private let retryCapsule = HMNativeTapControl()
    private let retryLabel = UILabel()
    private let loadControl = HMNativeTapControl()

    private var model: HMNativeHistoryBarModel?
    private var action: ((HMNativeRowAction) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false

        spinner.color = HMNativePalette.textSecondary
        spinner.hidesWhenStopped = true

        armedCapsule.backgroundColor = HMNativeSystemPalette.accentSoft
        armedCapsule.layer.cornerRadius = 14
        armedCapsule.layer.cornerCurve = .continuous
        armedCapsule.clipsToBounds = true
        armedIconView.contentMode = .center
        armedLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        armedLabel.textColor = HMNativePalette.textPrimary
        armedLabel.numberOfLines = 1

        loadIconView.contentMode = .center
        loadLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        loadLabel.textColor = HMNativePalette.textTertiary
        loadLabel.numberOfLines = 1

        endLabel.font = .systemFont(ofSize: 11, weight: .medium)
        endLabel.textColor = HMNativePalette.textTertiary
        endLabel.numberOfLines = 1
        endLabel.textAlignment = .center

        errorIconView.contentMode = .center
        errorTitleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        errorTitleLabel.textColor = HMNativePalette.textPrimary
        errorTitleLabel.numberOfLines = 1
        errorMessageLabel.font = .systemFont(ofSize: 11.5)
        errorMessageLabel.textColor = HMNativePalette.textSecondary
        errorMessageLabel.numberOfLines = 0
        errorMessageLabel.textAlignment = .center

        retryCapsule.backgroundColor = HMNativeSystemPalette.accentSoft
        retryCapsule.layer.cornerRadius = 16
        retryCapsule.layer.cornerCurve = .continuous
        retryCapsule.clipsToBounds = true
        retryLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        retryLabel.textColor = HMNativePalette.textPrimary
        retryLabel.numberOfLines = 1
        retryCapsule.addSubview(retryLabel)
        retryCapsule.onTap = { [weak self] in
            guard let self, self.model?.mode == .error, let action = self.action else { return }
            action(.retryLoadOlderHistory)
        }

        loadControl.onTap = { [weak self] in
            guard let self, self.model?.mode == .button, let action = self.action else { return }
            action(.loadOlderHistory)
        }
        loadControl.dimmingTarget = loadLabel

        addSubview(spinner)
        addSubview(armedCapsule)
        armedCapsule.addSubview(armedIconView)
        armedCapsule.addSubview(armedLabel)
        addSubview(loadIconView)
        addSubview(loadLabel)
        addSubview(endLabel)
        addSubview(errorIconView)
        addSubview(errorTitleLabel)
        addSubview(errorMessageLabel)
        addSubview(retryCapsule)
        addSubview(loadControl)
        configureStaticContent()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func configureStaticContent() {
        // 文案与 ChatRemoteOlderHistoryBar 逐项一致。
        armedLabel.text = "松开加载更早的消息"
        loadLabel.text = "加载更早的消息"
        endLabel.text = "已经到最早了"
        errorTitleLabel.text = "更早的消息加载失败"
        retryLabel.text = "重试"

        let arrowUp = UIImage(systemName: "arrow.up")?
            .withConfiguration(UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        armedIconView.image = arrowUp?.withRenderingMode(.alwaysTemplate)
        armedIconView.tintColor = HMNativePalette.textPrimary

        let chevronUp = UIImage(systemName: "chevron.up")?
            .withConfiguration(UIImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold))
        loadIconView.image = chevronUp?.withRenderingMode(.alwaysTemplate)
        loadIconView.tintColor = HMNativePalette.textTertiary

        let triangle = UIImage(systemName: "exclamationmark.triangle.fill")?
            .withConfiguration(UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        errorIconView.image = triangle?.withRenderingMode(.alwaysTemplate)
        errorIconView.tintColor = HMNativePalette.warning
    }

    /// cell 传 rowMessageID 仅为工厂签名对齐，历史栏与会话消息无关，本视图忽略。
    func configure(_ model: HMNativeHistoryBarModel, rowMessageID: UUID?, action: @escaping (HMNativeRowAction) -> Void) {
        self.action = action
        if self.model?.mode == model.mode, self.model?.errorMessage == model.errorMessage { return }
        self.model = model
        let message = model.errorMessage ?? ""
        errorMessageLabel.attributedText = message.isEmpty ? nil : NSAttributedString(string: message, attributes: [
            .font: UIFont.systemFont(ofSize: 11.5), .foregroundColor: HMNativePalette.textSecondary
        ])

        applyAccessibility()
        setNeedsLayout()
    }

    func prepareForReuse() {
        model = nil
        action = nil
        spinner.stopAnimating()
        errorMessageLabel.attributedText = nil
        isAccessibilityElement = false
        accessibilityLabel = nil
        hideAll(except: [])
    }

    private func applyAccessibility() {
        guard let model else { return }
        switch model.mode {
        case .loading:
            isAccessibilityElement = true
            accessibilityLabel = "正在加载更早的消息"
            accessibilityTraits = []
        case .hidden:
            isAccessibilityElement = false
            accessibilityLabel = nil
            accessibilityTraits = []
        case .transparentPlaceholder:
            // 空闲时不显示文字，但保留 VoiceOver 的显式加载入口（远程显式分页没有常驻按钮）。
            isAccessibilityElement = true
            accessibilityLabel = "加载更早的消息"
            accessibilityTraits = .button
        case .armed:
            isAccessibilityElement = true
            // 视觉仍是“松开…”胶囊；VoiceOver 双击即加载，不要求做下拉手势。
            accessibilityLabel = "加载更早的消息"
            accessibilityTraits = .button
        case .button:
            isAccessibilityElement = true
            accessibilityLabel = "加载更早的消息，每次一页"
            accessibilityTraits = .button
        case .end:
            isAccessibilityElement = true
            accessibilityLabel = "已经到最早了"
            accessibilityTraits = []
        case .error:
            isAccessibilityElement = true
            accessibilityLabel = ["更早的消息加载失败", model.errorMessage ?? ""]
                .filter { !$0.isEmpty }.joined(separator: "，")
            accessibilityTraits = [.button]
        }
    }

    /// 透明占位/武装态在 VoiceOver 下不能靠“下拉松手”，直接用激活动作加载；错误态重试。
    override func accessibilityActivate() -> Bool {
        guard let model, let action else { return false }
        switch model.mode {
        case .transparentPlaceholder, .armed, .button:
            action(.loadOlderHistory)
            return true
        case .error:
            action(.retryLoadOlderHistory)
            return true
        default:
            return false
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let model, bounds.width > 0, bounds.height > 0 else {
            for view in subviews {
                view.isHidden = true
                view.frame = .zero
            }
            return
        }
        let centerX = bounds.width / 2
        let centerY = bounds.height / 2

        switch model.mode {
        case .loading:
            hideAll(except: [spinner])
            spinner.frame = CGRect(x: centerX - 10, y: centerY - 10, width: 20, height: 20)
            if !spinner.isAnimating { spinner.startAnimating() }

        case .hidden, .transparentPlaceholder:
            hideAll(except: [])
            spinner.stopAnimating()

        case .armed:
            // 胶囊：水平 11 / 高 28 居中于 32pt 行（armedRow:47-60）。
            hideAll(except: [armedCapsule])
            spinner.stopAnimating()
            let iconSize: CGFloat = 10
            let textWidth = ceil(armedLabel.intrinsicContentSize.width)
            let capsuleWidth = min(bounds.width, 11 + iconSize + 5 + textWidth + 11)
            let capsuleHeight: CGFloat = 28
            armedCapsule.frame = CGRect(x: centerX - capsuleWidth / 2, y: centerY - capsuleHeight / 2,
                                        width: capsuleWidth, height: capsuleHeight)
            var x: CGFloat = 11
            armedIconView.frame = CGRect(x: x, y: (capsuleHeight - iconSize) / 2,
                                         width: iconSize, height: iconSize)
            x += iconSize + 5
            armedLabel.frame = CGRect(x: x, y: (capsuleHeight - 15) / 2, width: textWidth, height: 15)

        case .button:
            // 整行 UIControl 命中（buttonStyle(.plain) + contentShape 的等价物）。
            hideAll(except: [loadControl, loadIconView, loadLabel])
            spinner.stopAnimating()
            let iconSize: CGFloat = 9.5
            let textWidth = ceil(loadLabel.intrinsicContentSize.width)
            let rowHeight: CGFloat = 28
            var x = centerX - (iconSize + 4 + textWidth) / 2
            loadIconView.frame = CGRect(x: x, y: centerY - iconSize / 2, width: iconSize, height: iconSize)
            x += iconSize + 4
            loadLabel.frame = CGRect(x: x, y: centerY - 7, width: textWidth, height: 14)
            loadControl.frame = CGRect(x: 0, y: centerY - rowHeight / 2, width: bounds.width, height: rowHeight)

        case .end:
            hideAll(except: [endLabel])
            spinner.stopAnimating()
            let size = endLabel.intrinsicContentSize
            endLabel.frame = CGRect(x: 0, y: centerY - ceil(size.height) / 2,
                                    width: bounds.width, height: ceil(size.height))

        case .error:
            // innerH = 16 + 6 + msgH + 6 + 32，外层 padding 12（6 上 6 下）。
            hideAll(except: [errorIconView, errorTitleLabel, errorMessageLabel, retryCapsule])
            spinner.stopAnimating()
            var y: CGFloat = 6
            let titleIconSize: CGFloat = 12
            let titleWidth = ceil(errorTitleLabel.intrinsicContentSize.width)
            let rowWidth = titleIconSize + 6 + titleWidth
            var x = centerX - rowWidth / 2
            errorIconView.frame = CGRect(x: x, y: y + (16 - titleIconSize) / 2,
                                         width: titleIconSize, height: titleIconSize)
            x += titleIconSize + 6
            errorTitleLabel.frame = CGRect(x: x, y: y + 1, width: titleWidth, height: 14)
            y += 16 + 6

            let messageWidth = max(1, bounds.width - 24)
            // 行模型已按同一宽度测过正文，此处从固定高度反推，避免滚动期间再做一次 TextKit 排版。
            let messageHeight = max(0, bounds.height - y - 6 - 32 - 6)
            errorMessageLabel.frame = CGRect(x: 12, y: y, width: messageWidth, height: messageHeight)
            y += messageHeight + 6

            let retrySize = retryLabel.intrinsicContentSize
            let retryWidth = min(bounds.width, ceil(retrySize.width) + 28)
            let retryHeight: CGFloat = 32
            retryCapsule.frame = CGRect(x: centerX - retryWidth / 2, y: y,
                                        width: retryWidth, height: retryHeight)
            retryLabel.frame = CGRect(x: 14, y: (retryHeight - ceil(retrySize.height)) / 2,
                                      width: ceil(retrySize.width), height: ceil(retrySize.height))
        }
    }

    private func hideAll(except visible: [UIView]) {
        for view in subviews {
            let show = visible.contains { $0 === view }
            if view.isHidden == show { view.isHidden = !show }
            if !show, view.frame != .zero { view.frame = .zero }
        }
    }
}

// MARK: - 运行状态行（payload.runningStatus）

final class HMNativeRunningStatusView: UIView {
    // 复刻 OfficialRunningStatusView（OfficialProcessViews.swift:178-212）：鲸鱼/图标 16×scale +
    // 12×scale monospacedDigit 文案，行高 32；分隔线 0.5pt 顶部 -4；active 控制整行透明度。
    // 不自带 Timer/TimelineView/CADisplayLink：文案由 controller 的共享 1s 定时器经 update(statusText:) 推送。
    private let glyphView = UIImageView()
    private let statusLabel = UILabel()
    private let divider = UIView()

    private var model: HMNativeRunningStatusModel?
    private var action: ((HMNativeRowAction) -> Void)?
    private var renderedChoice: HMRunningGlyphChoice = .whale
    private var reduceMotionObserver: NSObjectProtocol?

    private static let whaleBobKey = "hmWhaleBob"
    private static let whaleSwayKey = "hmWhaleSway"

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        // 分隔线 y=-4 越出 bounds 渲染（对齐 .overlay(alignment: .top) + .offset(y: -4)），不裁剪。
        clipsToBounds = false

        glyphView.contentMode = .scaleAspectFit
        statusLabel.numberOfLines = 1
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.textColor = HMNativeSystemPalette.runningBase
        divider.backgroundColor = HMNativePalette.hairline
        divider.isUserInteractionEnabled = false
        divider.accessibilityElementsHidden = true

        addSubview(glyphView)
        addSubview(statusLabel)
        addSubview(divider)

        reduceMotionObserver = NotificationCenter.default.addObserver(
            forName: UIAccessibility.reduceMotionStatusDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.updateWhaleAnimation() }
        }
    }

    deinit {
        if let reduceMotionObserver {
            NotificationCenter.default.removeObserver(reduceMotionObserver)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// cell 传 rowMessageID 仅为工厂签名对齐；运行状态无点击动作，action 仅存储备用。
    func configure(_ model: HMNativeRunningStatusModel,
                   statusText: String,
                   rowMessageID: UUID? = nil,
                   action: @escaping (HMNativeRowAction) -> Void) {
        self.model = model
        self.action = action
        _ = rowMessageID

        // 每次 configure 都按当前 glyph 刷新，覆盖设置切换、cell 复用与自定义图回退。
        configureGlyph(scale: model.scale)
        statusLabel.text = statusText
        alpha = model.active ? 1 : 0
        isUserInteractionEnabled = false
        isAccessibilityElement = model.active
        accessibilityElementsHidden = !model.active
        accessibilityLabel = model.active ? statusText : nil
        accessibilityTraits = .staticText
        setNeedsLayout()
    }

    private func resolvedGlyphChoice(for model: HMNativeRunningStatusModel) -> HMRunningGlyphChoice {
        let parsed = HMRunningGlyphChoice(rawValue: model.glyphRawValue) ?? .whale
        switch parsed {
        case .whale:
            return .whale
        case .symbol(let name):
            return UIImage(systemName: name) != nil ? .symbol(name) : .whale
        case .custom:
            return model.customImage != nil ? .custom : .whale
        }
    }

    private func configureGlyph(scale: CGFloat) {
        guard let model else { return }
        let size = max(1, 16 * scale)
        let choice = resolvedGlyphChoice(for: model)
        renderedChoice = choice
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: size * 0.86, weight: .medium)
        switch choice {
        case .whale:
            if let whale = UIImage(named: "OfficialRunningWhale")?.withRenderingMode(.alwaysTemplate) {
                glyphView.image = whale
            } else {
                glyphView.image = UIImage(systemName: "fish.fill")?
                    .withConfiguration(symbolConfig).withRenderingMode(.alwaysTemplate)
            }
        case .symbol(let name):
            if let symbol = UIImage(systemName: name)?.withConfiguration(symbolConfig) {
                glyphView.image = symbol.withRenderingMode(.alwaysTemplate)
            } else {
                glyphView.image = UIImage(named: "OfficialRunningWhale")?.withRenderingMode(.alwaysTemplate)
            }
        case .custom:
            if let custom = model.customImage {
                glyphView.image = custom.withRenderingMode(.alwaysTemplate)
            } else {
                glyphView.image = UIImage(named: "OfficialRunningWhale")?.withRenderingMode(.alwaysTemplate)
            }
        }
        glyphView.tintColor = HMNativeSystemPalette.runningBase

        statusLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 12 * scale, weight: .regular)
        updateWhaleAnimation()
    }

    private func updateWhaleAnimation() {
        let shouldAnimate = renderedChoice == .whale && model?.active == true
            && window != nil && !UIAccessibility.isReduceMotionEnabled
        guard shouldAnimate else {
            stopWhaleAnimation()
            return
        }
        guard glyphView.layer.animation(forKey: Self.whaleBobKey) == nil else { return }

        let bob = CABasicAnimation(keyPath: "transform.translation.y")
        bob.fromValue = -1.2
        bob.toValue = 1.2
        bob.isAdditive = true
        let sway = CABasicAnimation(keyPath: "transform.rotation.z")
        sway.fromValue = -3.0 * CGFloat.pi / 180.0
        sway.toValue = 3.0 * CGFloat.pi / 180.0
        sway.isAdditive = true
        for (anim, key) in [(bob, Self.whaleBobKey), (sway, Self.whaleSwayKey)] {
            anim.duration = 1.4
            anim.autoreverses = true
            anim.repeatCount = .infinity
            anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            glyphView.layer.add(anim, forKey: key)
        }
    }

    private func stopWhaleAnimation() {
        glyphView.layer.removeAnimation(forKey: Self.whaleBobKey)
        glyphView.layer.removeAnimation(forKey: Self.whaleSwayKey)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateWhaleAnimation()
    }

    /// controller 共享 1s 定时器推送的静态文案（「深度求索中，用时 m:ss ···」等）。
    func update(statusText: String) {
        guard model?.active == true, statusLabel.text != statusText else { return }
        statusLabel.text = statusText
        if isAccessibilityElement { accessibilityLabel = statusText }
        setNeedsLayout()
    }

    func prepareForReuse() {
        stopWhaleAnimation()
        renderedChoice = .whale
        model = nil
        action = nil
        statusLabel.text = nil
        glyphView.image = nil
        alpha = 0
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        accessibilityLabel = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let model, bounds.width > 0, bounds.height > 0 else {
            glyphView.frame = .zero
            statusLabel.frame = .zero
            divider.frame = .zero
            return
        }
        let scale = max(0.1, model.scale)
        let glyphSize = max(1, 16 * scale)
        let centerY = bounds.height / 2
        glyphView.frame = CGRect(x: 0, y: centerY - glyphSize / 2, width: glyphSize, height: glyphSize)

        let x = glyphSize + 6
        let available = max(1, bounds.width - x)
        let textWidth = min(ceil(statusLabel.intrinsicContentSize.width), available)
        statusLabel.frame = CGRect(x: x, y: centerY - 8, width: textWidth, height: 16)

        if model.showsDivider {
            divider.frame = CGRect(x: 0, y: -4, width: bounds.width, height: 0.5)
        } else {
            divider.frame = .zero
        }
    }
}
