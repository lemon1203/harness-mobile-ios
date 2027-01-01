import Foundation
import UIKit

// HMNativeActivityGroupSectionView.swift — HMNativeActivityGroupModel 的原生 section 视图（纯 UIKit，不持 Timer/store）。
// 所有子视图 frame 直接取骨架同源 HMNativeActivityGroupLayoutPlan.build(model:width:) 的结果，
// 高度计算器（activityGroupSize → plan.size）与此视图布局严格同源，渲染内容底部与 rowHeight 误差为 0。
// 子步骤展开态切换通过 .toggleActivityStep(stepID:) 上行；摘要切换通过 .toggleActivityGroup(messageID:) 上行。

final class HMNativeActivityGroupSectionView: UIView {
    private var model: HMNativeActivityGroupModel?
    private var rowMessageID: UUID?
    private var action: ((HMNativeRowAction) -> Void)?
    private var lastPlannedWidth: CGFloat = -1
    private var summaryControl: UIControl?
    private var stepControls: [UIControl] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ model: HMNativeActivityGroupModel,
                   rowMessageID: UUID?,
                   action: @escaping (HMNativeRowAction) -> Void) {
        self.model = model
        self.rowMessageID = rowMessageID
        self.action = action
        rebuild()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard abs(bounds.width - lastPlannedWidth) > 0.5, model != nil else { return }
        rebuild()
    }

    private func makeLabel(_ attributed: NSAttributedString,
                           frame: CGRect,
                           lines: Int,
                           alignment: NSTextAlignment = .left) -> UILabel {
        let label = UILabel(frame: frame)
        label.attributedText = attributed
        label.numberOfLines = lines
        label.textAlignment = alignment
        label.isUserInteractionEnabled = false
        label.clipsToBounds = true
        label.backgroundColor = .clear
        return label
    }

    private func rebuild() {
        subviews.removeAll { view in
            view.removeFromSuperview()
            return true
        }
        stepControls.removeAll()
        summaryControl = nil
        guard let model else { return }
        let width = max(1, bounds.width)
        let plan = HMNativeActivityGroupLayoutPlan.build(model: model, width: width)
        lastPlannedWidth = width

        let headlineColor = HMNativePalette.textSecondary
        let summaryAttr = NSAttributedString(string: model.headline, attributes: [
            .font: UIFont.systemFont(ofSize: 12.5, weight: .medium),
            .foregroundColor: headlineColor
        ])

        // 1. 摘要行（外层 spacing 0，内部元素都在 section 原点坐标系）。
        let summaryBG = UIControl(frame: CGRect(x: 0, y: 0, width: width, height: plan.summaryTextFrame.maxY + 8))
        summaryBG.backgroundColor = .clear
        if model.isInteractive {
            summaryBG.addTarget(self, action: #selector(onSummaryTap), for: .touchUpInside)
            summaryBG.accessibilityTraits = .button
        } else {
            summaryBG.isAccessibilityElement = true
        }
        summaryBG.accessibilityLabel = model.headline
        summaryBG.accessibilityValue = model.isExpanded ? "已展开" : "已折叠"
        addSubview(summaryBG)
        summaryControl = summaryBG

        let dot = UIView(frame: plan.summaryDotFrame)
        dot.backgroundColor = summaryTintColor(model)
        dot.layer.cornerRadius = plan.summaryDotFrame.width / 2
        dot.isUserInteractionEnabled = false
        dot.accessibilityElementsHidden = true
        addSubview(dot)

        let summaryLabel = makeLabel(summaryAttr, frame: plan.summaryTextFrame, lines: 1)
        summaryLabel.lineBreakMode = .byTruncatingTail
        addSubview(summaryLabel)

        if let chevronFrame = plan.summaryChevronFrame {
            let chevron = UIImageView(image: chevronImage(pointSize: 10, weight: .semibold))
            chevron.tintColor = HMNativePalette.textTertiary
            chevron.contentMode = .scaleAspectFit
            chevron.transform = CGAffineTransform(rotationAngle: model.isExpanded ? .pi : 0)
            chevron.frame = chevronFrame
            chevron.isUserInteractionEnabled = false
            chevron.accessibilityElementsHidden = true
            addSubview(chevron)
        }

        // 2. 展开区（divider + older control + steps list + note）。
        if let dividerFrame = plan.dividerFrame {
            let divider = UIView(frame: dividerFrame)
            divider.backgroundColor = HMNativePalette.hairline
            divider.isUserInteractionEnabled = false
            divider.accessibilityElementsHidden = true
            addSubview(divider)
        }

        if let errorFrame = plan.olderErrorFrame, let error = model.stepsLoadError {
            let attr = NSAttributedString(string: error, attributes: [
                .font: UIFont.systemFont(ofSize: 11.5), .foregroundColor: HMNativePalette.danger
            ])
            addSubview(makeLabel(attr, frame: errorFrame, lines: 0))
        }

        if let actionFrame = plan.olderActionFrame {
            if model.stepsLoadingMore {
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.color = HMNativePalette.textSecondary
                spinner.startAnimating()
                let side = min(actionFrame.height, 20)
                spinner.frame = CGRect(x: actionFrame.minX, y: actionFrame.minY + (actionFrame.height - side) / 2,
                                       width: side, height: side)
                spinner.isUserInteractionEnabled = false
                addSubview(spinner)
            } else {
                let button = UIControl(frame: actionFrame)
                button.backgroundColor = .clear
                button.accessibilityTraits = .button
                button.accessibilityLabel = "加载更早步骤"
                button.accessibilityHint = "从电脑端补更早的步骤并去重合并"
                button.addTarget(self, action: #selector(onLoadOlderTap), for: .touchUpInside)
                addSubview(button)

                let titleText = model.remainingStepCount > 0
                    ? "加载更早步骤（还有 \(model.remainingStepCount) 步）" : "加载更早步骤"
                let textAttr = NSAttributedString(string: titleText, attributes: [
                    .font: UIFont.systemFont(ofSize: 12), .foregroundColor: HMNativePalette.textPrimary
                ])
                let textH = min(actionFrame.height, ceil(UIFont.systemFont(ofSize: 12).lineHeight))
                let textLabel = makeLabel(textAttr,
                                          frame: CGRect(x: actionFrame.minX + 22, y: actionFrame.minY + (actionFrame.height - textH) / 2,
                                                        width: max(1, actionFrame.width - 22), height: textH),
                                          lines: 1)
                addSubview(textLabel)
            }
        }

        if let listFrame = plan.listCardFrame {
            let card = UIView(frame: listFrame)
            card.backgroundColor = HMNativePalette.fillSoft
            card.layer.cornerRadius = 10
            card.layer.cornerCurve = .continuous
            card.isUserInteractionEnabled = false
            card.accessibilityElementsHidden = true
            addSubview(card)
        }

        for (index, step) in model.steps.enumerated() where index < plan.stepFrames.count {
            let frames = plan.stepFrames[index]
            if let dividerAbove = frames.dividerAboveFrame {
                let divider = UIView(frame: dividerAbove)
                divider.backgroundColor = HMNativePalette.hairline
                divider.isUserInteractionEnabled = false
                divider.accessibilityElementsHidden = true
                addSubview(divider)
            }

            let icon = UIImageView(image: symbolImage(named: step.iconName, pointSize: 12, weight: .semibold))
            icon.tintColor = HMNativePalette.textSecondary
            icon.contentMode = .scaleAspectFit
            icon.frame = frames.iconFrame
            icon.isUserInteractionEnabled = false
            icon.accessibilityElementsHidden = true
            addSubview(icon)

            let titleComposed = NSMutableAttributedString(string: step.title, attributes: [
                .font: UIFont.systemFont(ofSize: 12.5, weight: .semibold),
                .foregroundColor: HMNativePalette.textPrimary
            ])
            if let stateLabel = step.stateLabel, !stateLabel.isEmpty {
                titleComposed.append(NSAttributedString(string: "  \(stateLabel)", attributes: [
                    .font: UIFont.systemFont(ofSize: 10.5, weight: .medium),
                    .foregroundColor: HMNativePalette.textSecondary
                ]))
            }
            let titleLabel = makeLabel(titleComposed, frame: frames.titleTextFrame, lines: 1)
            titleLabel.lineBreakMode = .byTruncatingTail
            addSubview(titleLabel)

            if let summaryFrame = frames.summaryTextFrame {
                let summaryText = (step.summary?.isEmpty == false) ? (step.summary ?? "") : "正在分析…"
                let attr = NSAttributedString(string: summaryText, attributes: [
                    .font: UIFont.systemFont(ofSize: 11.5), .foregroundColor: HMNativePalette.textSecondary
                ])
                addSubview(makeLabel(attr, frame: summaryFrame, lines: 2))
            }

            if let chevronFrame = frames.chevronFrame {
                let chevron = UIImageView(image: chevronImage(pointSize: 9, weight: .semibold))
                chevron.tintColor = HMNativePalette.textTertiary
                chevron.contentMode = .scaleAspectFit
                chevron.transform = CGAffineTransform(rotationAngle: step.expanded ? .pi : 0)
                chevron.frame = chevronFrame
                chevron.isUserInteractionEnabled = false
                chevron.accessibilityElementsHidden = true
                addSubview(chevron)
            }

            if let cardFrame = frames.detailCardFrame, let textFrame = frames.detailTextFrame, let detail = step.detailText {
                let card = UIView(frame: cardFrame)
                card.backgroundColor = HMNativePalette.surface
                card.layer.cornerRadius = 10
                card.layer.cornerCurve = .continuous
                card.layer.borderWidth = 0.7
                card.layer.borderColor = HMNativePalette.hairline.cgColor
                card.isUserInteractionEnabled = false
                card.accessibilityElementsHidden = true
                addSubview(card)

                let label = UILabel(frame: textFrame)
                label.attributedText = detail
                label.numberOfLines = 12
                label.clipsToBounds = true
                label.isUserInteractionEnabled = false
                addSubview(label)
            }

            if step.isInteractive {
                let control = UIControl(frame: frames.headerFrame)
                control.backgroundColor = .clear
                control.accessibilityTraits = .button
                control.accessibilityLabel = step.stateLabel.map { "\(step.title)，\($0)" } ?? step.title
                control.accessibilityValue = step.expanded ? "已展开" : "已折叠"
                control.accessibilityIdentifier = step.id
                control.addTarget(self, action: #selector(onStepTap(_:)), for: .touchUpInside)
                addSubview(control)
                stepControls.append(control)
            }
        }

        if let noteFrame = plan.noteFrame, let note = model.autoLiveLimitedNote {
            let attr = NSAttributedString(string: note, attributes: [
                .font: UIFont.systemFont(ofSize: 11), .foregroundColor: HMNativePalette.textSecondary
            ])
            addSubview(makeLabel(attr, frame: noteFrame, lines: 0))
        }
    }

    private func summaryTintColor(_ model: HMNativeActivityGroupModel) -> UIColor {
        // ConversationActivityViews.swift:59-63：running = HMColor.accent（ink = textPrimary），failed = danger，其他 success。
        if model.isSuccessTint { return HMNativePalette.success }
        if model.summaryTintKind == .error { return HMNativePalette.danger }
        return HMNativePalette.textPrimary
    }

    private func chevronImage(pointSize: CGFloat, weight: UIFont.Weight) -> UIImage? {
        symbolImage(named: "chevron.down", pointSize: pointSize, weight: weight)
    }

    private func symbolImage(named name: String, pointSize: CGFloat, weight: UIFont.Weight) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight))
    }

    @objc private func onSummaryTap() {
        guard let model, model.isInteractive, let rowMessageID else { return }
        HMHaptics.tap()
        action?(.toggleActivityGroup(messageID: rowMessageID))
    }

    @objc private func onLoadOlderTap() {
        HMHaptics.tap()
        action?(.loadOlderSteps(messageID: rowMessageID))
    }

    @objc private func onStepTap(_ sender: UIControl) {
        guard let id = sender.accessibilityIdentifier, !id.isEmpty else { return }
        HMHaptics.tap()
        action?(.toggleActivityStep(groupKey: model?.id ?? "", stepID: id))
    }

    deinit {
        summaryControl?.removeTarget(self, action: nil, for: .allEvents)
    }
}
