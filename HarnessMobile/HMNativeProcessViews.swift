import Foundation
import UIKit

// HMNativeProcessViews.swift — 原生时间线过程流的共享基建 + 轮次头/加载更早/流项分发（纯 UIKit，显式 frames）。
// 复刻 OfficialProcessViews.swift 的 SwiftUI 视觉参数；几何与 HMNativeRowHeightCalculator 的
// turnHeader / olderSteps 分支同一公式。cell 把 section frame 直接铺给本文件视图，视图内部按 model
// 摆放，不自撑高、不持 store，动作一律经 HMNativeRowAction 回调上行。
// 过程组/成员/重试/通知视图在 HMNativeProcessMemberViews.swift（跨文件共享类型均 internal）。
// 依赖（同目录）：HMNativeRowModel.swift（骨架模型）、HMNativeMarkdownLayout.swift（调色板/测量）、
// HMNativeMarkdownContainerView（GLM-A 落盘）。本文件只 import Foundation/UIKit。

// MARK: - 视觉常量（对齐 OfficialProcessViews.swift / HMChatMetrics）

enum HMNativeProcessVisual {
    static let turnHeaderHeight: CGFloat = 32
    static let rowHeight: CGFloat = 36            // 组头/成员/重试行高
    static let olderButtonHeight: CGFloat = 36
    static let cardCornerRadius: CGFloat = 14     // HMChatMetrics.cardCornerRadius
    static let cardPaddingH: CGFloat = 10
    static let cardPaddingV: CGFloat = 8
    static let cardStrokeWidth: CGFloat = 0.6
    static let headerTitleSpacing: CGFloat = 4    // HMChatMetrics.compact（组头图标-标题间距）
    static let rowTitleSpacing: CGFloat = 8       // HMChatMetrics.clustered（成员/重试图标-标题间距）
    static let memberSpacing: CGFloat = 2
    static let bodyGap: CGFloat = 4               // 成员头与正文间距（骨架契约，memberBodyExtra 的首个 +4）
    static let memberIndent: CGFloat = 24         // 详情/正文 leading 缩进
    static let limitedScrollHeight: CGFloat = 340 - 16 // height calculator 限高（340-16）
    static let unlimitedMembersThreshold = 8
    static let detailButtonHeight: CGFloat = 18   // 「全屏查看」/「重新加载」按钮行高（22-4 间距）
    static let expandAnimationDuration: TimeInterval = 0.18

    static var isReduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }
}

/// mapper 已把成员缩进（24pt）扣进 block.frame/titleFrame/bodyFrame（相对 body 容器原点），
/// 视图只做「外框 origin + 内相对 rect」的纯平移，不再叠加任何缩进。
func HMNativeProcessInnerFrame(outer: CGRect, inner: CGRect) -> CGRect {
    CGRect(x: outer.origin.x + inner.origin.x, y: outer.origin.y + inner.origin.y,
           width: inner.width, height: inner.height)
}

// MARK: - 图标加载（资产名与 SwiftUI Image(asset) 同源；chevron 有 SF 兜底）

enum HMNativeProcessIcon {
    static func templateImage(_ asset: String) -> UIImage? {
        if let named = UIImage(named: asset) {
            return named.withRenderingMode(.alwaysTemplate)
        }
        // 兜底：仅 chevron 有可靠 SF 等价物；其余资产缺失时返回 nil（视图隐藏图标位）。
        if asset.contains("chevron-up") { return UIImage(systemName: "chevron.up")?.withRenderingMode(.alwaysTemplate) }
        if asset.contains("chevron-down") { return UIImage(systemName: "chevron.down")?.withRenderingMode(.alwaysTemplate) }
        if asset.contains("chevron-right") { return UIImage(systemName: "chevron.right")?.withRenderingMode(.alwaysTemplate) }
        return nil
    }
}

// MARK: - 闭包按钮

final class HMNativeActionControl: UIControl {
    var onAction: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }

    required init?(coder: NSCoder) {
        fatalError("HMNativeActionControl 不支持 xib/storyboard")
    }

    @objc private func handleTap() {
        onAction?()
    }
}

// MARK: - 运行 shimmer 文本（复刻 OfficialShimmerText：底字不动，15° 斜向高光 1.5s 扫过）

final class HMNativeShimmerView: UIView {
    private let baseLabel = UILabel()
    private let sweepLabel = UILabel()
    private let maskGradient = CAGradientLayer()
    private var isRunning = false
    private static let sweepAnimationKey = "hm-shimmer-sweep"

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        baseLabel.numberOfLines = 1
        sweepLabel.numberOfLines = 1
        sweepLabel.isHidden = true
        addSubview(baseLabel)
        addSubview(sweepLabel)
        // 官方 LinearGradient stops：clear(0) / black(0.4) / black(0.6) / clear(1)，15° 旋转。
        maskGradient.colors = [
            UIColor.black.cgColor, UIColor.black.cgColor,
            UIColor.black.cgColor, UIColor.black.cgColor
        ]
        maskGradient.locations = [0, 0.4, 0.6, 1]
        maskGradient.startPoint = CGPoint(x: 0, y: 0.5)
        maskGradient.endPoint = CGPoint(x: 1, y: 0.5)
        maskGradient.opacity = 0
        sweepLabel.layer.mask = maskGradient
    }

    required init?(coder: NSCoder) {
        fatalError("HMNativeShimmerView 不支持 xib/storyboard")
    }

    func configure(text: String,
                   font: UIFont,
                   color: UIColor = HMNativePalette.textSecondary,
                   running: Bool,
                   monospacedDigits: Bool = false) {
        let effectiveFont = monospacedDigits
            ? UIFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: font.descriptorWeight)
            : font
        baseLabel.attributedText = NSAttributedString(string: text, attributes: [
            .font: effectiveFont, .foregroundColor: color
        ])
        sweepLabel.attributedText = NSAttributedString(string: text, attributes: [
            .font: effectiveFont,
            .foregroundColor: UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(white: 1, alpha: 0.45)
                    : UIColor(white: 0, alpha: 0.30)
            }
        ])
        isRunning = running
        if running && !HMNativeProcessVisual.isReduceMotion {
            startSweep()
        } else {
            stopSweep()
        }
    }

    func prepareForReuse() {
        isRunning = false
        stopSweep()
        baseLabel.attributedText = nil
        sweepLabel.attributedText = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        baseLabel.frame = bounds
        sweepLabel.frame = bounds
        if isRunning && !HMNativeProcessVisual.isReduceMotion {
            startSweep() // 尺寸变化后按新宽度重建扫光轨道
        }
    }

    private func startSweep() {
        let width = max(bounds.width, 1)
        let height = max(bounds.height, 1)
        let bandHeight = height * 1.6
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        maskGradient.opacity = 1
        maskGradient.frame = CGRect(x: 0, y: -(bandHeight - height) / 2, width: width, height: bandHeight)
        maskGradient.transform = CATransform3DMakeRotation(.pi * 15.0 / 180.0, 0, 0, 1)
        CATransaction.commit()
        sweepLabel.isHidden = false
        guard maskGradient.animation(forKey: Self.sweepAnimationKey) == nil else { return }
        let sweep = CAKeyframeAnimation(keyPath: "transform.translation.x")
        sweep.duration = 1.5
        sweep.repeatCount = .infinity
        // 官方节奏：0.3s 首轮延迟 + 1.0s 扫过 + 0.5s 停（周期 1.5s）。
        sweep.values = [-width, width, width]
        sweep.keyTimes = [NSNumber(value: 0.0), NSNumber(value: 1.0 / 1.5), NSNumber(value: 1.0)]
        sweep.timingFunctions = [
            CAMediaTimingFunction(name: .easeIn),
            CAMediaTimingFunction(name: .linear)
        ]
        sweep.beginTime = CACurrentMediaTime() + 0.3
        sweep.isRemovedOnCompletion = false
        sweep.fillMode = .forwards
        maskGradient.add(sweep, forKey: Self.sweepAnimationKey)
    }

    private func stopSweep() {
        maskGradient.removeAnimation(forKey: Self.sweepAnimationKey)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        maskGradient.opacity = 0
        CATransaction.commit()
        sweepLabel.isHidden = true
    }
}

internal extension UIFont {
    /// 保留 shimmer 传入字号的 weight（descriptor 检测，粗体之外回退 regular）。
    var descriptorWeight: UIFont.Weight {
        fontDescriptor.symbolicTraits.contains(.traitBold) ? .bold : .regular
    }
}

// MARK: - chevron 旋转辅助（单「chevron-up」资产 + transform 旋转，0.18s ease-in-out 可选动画）

enum HMNativeChevronMotion {
    case vertical          // 折叠=down / 展开=up（turn header、reasoning、retry）
    case rightThenVertical // 折叠=right / 展开=up（tool 行）

    func rotation(isExpanded: Bool) -> CGFloat {
        switch self {
        case .vertical: return isExpanded ? 0 : .pi
        case .rightThenVertical: return isExpanded ? 0 : .pi / 2
        }
    }
}

final class HMNativeChevronView: UIImageView {
    init() {
        super.init(frame: .zero)
        image = HMNativeProcessIcon.templateImage("OfficialIcon-chevron-up-outline")
        tintColor = HMNativePalette.textTertiary
        contentMode = .center
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        fatalError("HMNativeChevronView 不支持 xib/storyboard")
    }

    func update(expanded: Bool, size: CGFloat, motion: HMNativeChevronMotion, animated: Bool) {
        let side = max(1, size)
        frame = CGRect(x: 0, y: 0, width: side, height: side)
        let target = CGAffineTransform(rotationAngle: motion.rotation(isExpanded: expanded))
        if animated && !HMNativeProcessVisual.isReduceMotion {
            UIView.animate(withDuration: HMNativeProcessVisual.expandAnimationDuration,
                           delay: 0,
                           options: [.beginFromCurrentState, .curveEaseInOut]) {
                self.transform = target
            }
        } else {
            self.transform = target
        }
    }
}

// MARK: - 1) 轮次总控头（复刻 OfficialTurnHeaderView）

final class HMNativeTurnHeaderView: UIView {
    /// 字号档位（骨架 HMNativeTurnHeaderModel 无 scale 字段；官方按 chatFontScale 乘字号，由 cell 传入）。
    var fontScale: CGFloat = 1 {
        didSet { if oldValue != fontScale { applyModel() } }
    }

    private var model: HMNativeTurnHeaderModel?
    private var action: ((HMNativeRowAction) -> Void)?
    private let titleLabel = UILabel()
    private let chevron = HMNativeChevronView()
    private let tapControl = HMNativeActionControl()

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.numberOfLines = 1
        addSubview(titleLabel)
        addSubview(chevron)
        addSubview(tapControl)
        tapControl.onAction = { [weak self] in self?.handleTap() }
    }

    required init?(coder: NSCoder) {
        fatalError("HMNativeTurnHeaderView 不支持 xib/storyboard")
    }

    func configure(_ model: HMNativeTurnHeaderModel, action: @escaping (HMNativeRowAction) -> Void) {
        self.model = model
        self.action = action
        applyModel()
    }

    func prepareForReuse() {
        model = nil
        action = nil
        titleLabel.attributedText = nil
        tapControl.isEnabled = false
        tapControl.isAccessibilityElement = false
        tapControl.accessibilityLabel = nil
        isAccessibilityElement = false
        accessibilityLabel = nil
    }

    private func applyModel() {
        guard let model else { return }
        let labelColor: UIColor = model.isFailed
            ? HMNativePalette.danger
            : (model.isStopped ? HMNativePalette.warning : HMNativePalette.textSecondary)
        titleLabel.attributedText = NSAttributedString(string: model.title, attributes: [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 13.5 * fontScale, weight: .medium),
            .foregroundColor: labelColor
        ])
        tapControl.isEnabled = model.canCollapse
        tapControl.isAccessibilityElement = model.canCollapse
        if model.canCollapse {
            tapControl.accessibilityLabel = model.title
            tapControl.accessibilityValue = model.expanded ? "已展开" : "已折叠"
            tapControl.accessibilityHint = model.expanded ? "收起工作过程" : "展开工作过程"
            tapControl.accessibilityTraits = .button
            isAccessibilityElement = false
            accessibilityLabel = nil
        } else {
            // cannotCollapse：无按钮行为，整行作静态可读元素。
            isAccessibilityElement = true
            accessibilityLabel = model.title
            accessibilityTraits = .staticText
        }
        chevron.update(expanded: model.expanded,
                       size: 12 * fontScale,
                       motion: .vertical,
                       animated: false)
        setNeedsLayout()
    }

    private func handleTap() {
        guard let model else { return }
        HMHaptics.tap()
        action?(.toggleTurnHeader(turn: model.turn))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height = HMNativeProcessVisual.turnHeaderHeight
        let titleAttributes = titleLabel.attributedText?.attributes(at: 0, effectiveRange: nil) ?? [:]
        let titleWidth = ceil((titleLabel.attributedText?.string as NSString? ?? "")
            .size(withAttributes: titleAttributes).width)
        let chevronSide = 12 * fontScale
        titleLabel.frame = CGRect(x: 0, y: 0, width: max(1, titleWidth), height: height)
        if model?.canCollapse == true {
            chevron.frame = CGRect(x: titleWidth + 5, y: (height - chevronSide) / 2,
                                   width: chevronSide, height: chevronSide)
            chevron.isHidden = false
        } else {
            chevron.isHidden = true
        }
        tapControl.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
    }
}

// MARK: - 2) 加载更早步骤控件（复刻 OfficialOlderStepsControl 分支）

final class HMNativeOlderStepsView: UIView {
    var fontScale: CGFloat = 1 {
        didSet { if oldValue != fontScale { applyModel() } }
    }

    private var model: HMNativeOlderStepsModel?
    private var rowMessageID: UUID?
    private var action: ((HMNativeRowAction) -> Void)?
    private let errorLabel = UILabel()
    private let buttonControl = HMNativeActionControl()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let buttonLabel = UILabel()
    private var errorCachedHeight: CGFloat = -1
    private var errorCacheWidth: CGFloat = -1

    override init(frame: CGRect) {
        super.init(frame: frame)
        errorLabel.numberOfLines = 0
        buttonLabel.numberOfLines = 1
        spinner.color = HMNativePalette.textSecondary
        spinner.hidesWhenStopped = true
        addSubview(errorLabel)
        addSubview(buttonControl)
        buttonControl.addSubview(spinner)
        buttonControl.addSubview(buttonLabel)
        buttonControl.onAction = { [weak self] in self?.handleTap() }
    }

    required init?(coder: NSCoder) {
        fatalError("HMNativeOlderStepsView 不支持 xib/storyboard")
    }

    func configure(_ model: HMNativeOlderStepsModel, rowMessageID: UUID?, action: @escaping (HMNativeRowAction) -> Void) {
        self.model = model
        self.rowMessageID = rowMessageID
        self.action = action
        applyModel()
    }

    func prepareForReuse() {
        model = nil
        rowMessageID = nil
        action = nil
        errorLabel.attributedText = nil
        buttonLabel.attributedText = nil
        spinner.stopAnimating()
    }

    private func applyModel() {
        guard let model else { return }
        if let error = model.errorText, !error.isEmpty {
            errorLabel.attributedText = NSAttributedString(string: error, attributes: [
                .font: UIFont.systemFont(ofSize: 12.5 * fontScale),
                .foregroundColor: HMNativePalette.danger
            ])
        } else {
            errorLabel.attributedText = nil
        }
        let showsControl = model.hasMore || model.errorText != nil || model.loading
        buttonControl.isHidden = !showsControl
        buttonControl.isEnabled = !model.loading
        buttonControl.isAccessibilityElement = showsControl
        if showsControl {
            buttonControl.accessibilityLabel = model.loading
                ? "正在加载更早步骤"
                : (model.errorText != nil ? "重新加载更早步骤" : "加载更早步骤")
            buttonControl.accessibilityTraits = model.loading ? [] : .button
        }
        if model.loading {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
        buttonLabel.attributedText = NSAttributedString(
            string: model.loading ? "正在加载" : (model.errorText != nil ? "重新加载" : "加载更早步骤"),
            attributes: [
                .font: UIFont.systemFont(ofSize: 13 * fontScale, weight: .medium),
                .foregroundColor: HMNativePalette.textSecondary
            ])
        if bounds.width > 1 { refreshErrorHeightCache(width: bounds.width) }
        setNeedsLayout()
    }

    private func handleTap() {
        guard let model, !model.loading else { return }
        HMHaptics.tap()
        action?(.loadOlderSteps(messageID: rowMessageID))
    }

    /// P2 审计：错误文本 TextKit 测量只在宽度变化时执行一次并缓存。
    private func refreshErrorHeightCache(width: CGFloat) {
        guard let attributed = errorLabel.attributedText, attributed.length > 0 else {
            errorCachedHeight = 0
            errorCacheWidth = width
            return
        }
        guard errorCacheWidth != width || errorCachedHeight < 0 else { return }
        errorCacheWidth = width
        errorCachedHeight = HMNativeTextMeasurer.measure(attributed: attributed,
                                                         width: max(1, width), lineSpacing: 0).height
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        var y: CGFloat = 0
        if errorLabel.attributedText?.length ?? 0 > 0 {
            // 与 height calculator olderSteps 分支同公式（error 12.5 danger，全宽测量）。
            refreshErrorHeightCache(width: width)
            errorLabel.frame = CGRect(x: 0, y: 0, width: width, height: max(0, errorCachedHeight))
            y = max(0, errorCachedHeight)
        } else {
            errorLabel.frame = .zero
        }
        guard buttonControl.isHidden == false else { return }
        if y > 0 { y += 4 }
        let buttonHeight = HMNativeProcessVisual.olderButtonHeight
        buttonControl.frame = CGRect(x: 0, y: y, width: width, height: buttonHeight)
        let spinnerSide: CGFloat = 20
        var textX: CGFloat = 0
        if spinner.isAnimating {
            spinner.frame = CGRect(x: 0, y: (buttonHeight - spinnerSide) / 2, width: spinnerSide, height: spinnerSide)
            textX = spinnerSide + 6
        }
        buttonLabel.frame = CGRect(x: textX, y: 0, width: max(1, width - textX), height: buttonHeight)
    }
}

// MARK: - 3) 流项统一分发（cell 对 .flowItem payload 创建；子视图在 HMNativeProcessMemberViews.swift）

final class HMNativeFlowItemView: UIView {
    var fontScale: CGFloat = 1 {
        didSet {
            guard oldValue != fontScale else { return }
            groupView.fontScale = fontScale
            retryView.fontScale = fontScale
            noticeView.fontScale = fontScale
        }
    }

    private var currentPayload: HMNativeFlowItemModel?
    private lazy var groupView = HMNativeProcessGroupView(frame: .zero)
    private lazy var retryView = HMNativeRetryRowView(frame: .zero)
    private lazy var noticeView = HMNativeNoticeRowView(frame: .zero)

    override init(frame: CGRect) {
        super.init(frame: frame)
        for child in [groupView, retryView, noticeView] {
            child.isHidden = true
            addSubview(child)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("HMNativeFlowItemView 不支持 xib/storyboard")
    }

    func configure(_ model: HMNativeFlowItemModel, rowMessageID: UUID?, action: @escaping (HMNativeRowAction) -> Void) {
        currentPayload = model
        groupView.isHidden = true
        retryView.isHidden = true
        noticeView.isHidden = true
        switch model {
        case .group(let group):
            groupView.isHidden = false
            groupView.configure(group, rowMessageID: rowMessageID, action: action)
        case .retry(let retry):
            retryView.isHidden = false
            retryView.configure(retry, action: action)
        case .notice(let notice):
            noticeView.isHidden = false
            noticeView.configure(notice)
        }
        setNeedsLayout()
    }

    /// controller 共享 timer 对重试行倒计时的直达更新；返回是否命中重试行。
    @discardableResult
    func updateRetryLiveText(title: String, suffix: String?) -> Bool {
        guard case .retry = currentPayload else { return false }
        retryView.updateLiveText(title: title, suffix: suffix)
        return true
    }

    func prepareForReuse() {
        currentPayload = nil
        groupView.prepareForReuse()
        retryView.prepareForReuse()
        noticeView.prepareForReuse()
        groupView.isHidden = true
        retryView.isHidden = true
        noticeView.isHidden = true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for child in [groupView, retryView, noticeView] where child.isHidden == false {
            child.frame = bounds
        }
    }
}
