import Foundation
import UIKit

// HMNativeSectionViewFactory.swift — cell 的 sectionViewFactory / sectionViewUpdater / revealApplier 统一组装器。
// 纯 UIKit、覆盖全部 15 个 Payload case、绝不调用 HMNativeRowHeightCalculator.height 重算高度：
// cell 在 factory/updater 返回后按 sectionFrame.frame 赋精确 frame，预尺寸仅用传入 size（或 width 占位）。
// 复用路径 configureExisting 与 cell 的 HMNativeSectionViewUpdater 类型完全对齐。

typealias HMNativeSectionViewUpdater =
    (UIView, HMNativeRowSection.Payload, UUID?, CGSize, @escaping (HMNativeRowAction) -> Void) -> Bool

enum HMNativeSectionViewFactory {
    // 由宿主的桥接配置一次（主线程），供无闭包参数的静态 makeView/configureExisting 使用。
    static var scale: CGFloat = 1
    static var imageProvider: (HMNativeImageItem) -> UIImage? = { _ in nil }
    static var openLink: (URL) -> Void = { url in
        DispatchQueue.main.async { UIApplication.shared.open(url) }
    }
    static var copyCode: (String) -> Void = { text in UIPasteboard.general.string = text }
    /// 由宿主注入：按 messageID 查询 revealCoordinator 当前揭示字典（仅对已 tracked 流式行非 nil）。
    static var markdownRevealProvider: ((UUID) -> [String: Int]?)? = nil
    /// 记录每个 markdown container 上次配置的 layout 实例（weak key，container 释放自动清理；主线程使用）。
    private static let lastMarkdownLayouts = NSMapTable<UIView, HMNativeMarkdownDocumentLayout>(
        keyOptions: .weakMemory, valueOptions: .strongMemory)

    static func configureMarkdownRevealProvider(_ provider: ((UUID) -> [String: Int]?)?) {
        markdownRevealProvider = provider
    }

    static func configureEnvironment(scale: CGFloat,
                                     imageProvider: @escaping (HMNativeImageItem) -> UIImage?,
                                     onOpenLink: @escaping (URL) -> Void,
                                     onCopyCode: @escaping (String) -> Void) {
        self.scale = scale
        self.imageProvider = imageProvider
        self.openLink = onOpenLink
        self.copyCode = onCopyCode
    }

    static func makeView(for payload: HMNativeRowSection.Payload,
                         rowMessageID: UUID?,
                         contentWidth: CGFloat,
                         size: CGSize? = nil,
                         action: @escaping (HMNativeRowAction) -> Void) -> UIView {
        let width = max(1, contentWidth)
        let preSize = size ?? CGSize(width: width, height: 0)
        let preFrame = CGRect(origin: .zero, size: preSize)

        switch payload {
        case .turnHeader(let model):
            let view = HMNativeTurnHeaderView(frame: preFrame)
            view.fontScale = scale
            view.configure(model, action: action)
            return view

        case .olderSteps(let model):
            let view = HMNativeOlderStepsView(frame: preFrame)
            view.fontScale = scale
            view.configure(model, rowMessageID: rowMessageID, action: action)
            return view

        case .flowItem(let model):
            let view = HMNativeFlowItemView(frame: preFrame)
            view.fontScale = scale
            view.configure(model, rowMessageID: rowMessageID, action: action)
            return view

        case .userBubble(let layout):
            let view = HMNativeUserBubbleView(frame: preFrame)
            view.configure(layout: layout, rowMessageID: rowMessageID,
                           expandedImages: layout.images?.isExpanded ?? false,
                           imageProvider: imageProvider, action: action)
            return view

        case .markdown(let document, _):
            let view = HMNativeMarkdownContainerView(frame: preFrame)
            view.onOpenLink = openLink
            view.onCopyCode = copyCode
            view.configure(layout: document, reveal: nil)
            lastMarkdownLayouts.setObject(document, forKey: view)
            return view

        case .images(let grid, let isUser):
            let view = HMNativeImageGridView(frame: preFrame)
            view.configure(layout: grid, rowMessageID: rowMessageID, isUser: isUser,
                           expanded: grid.isExpanded, imageProvider: imageProvider, action: action)
            return view

        case .unsupported(let items):
            let view = HMNativeUnsupportedView(frame: preFrame)
            view.configure(items: items)
            return view

        case .activityGroup(let model):
            let view = HMNativeActivityGroupSectionView(frame: preFrame)
            view.configure(model, rowMessageID: rowMessageID, action: action)
            return view

        case .footer(let model):
            let view = HMNativeFooterView(frame: preFrame)
            view.configure(model: model, rowMessageID: rowMessageID, action: action)
            return view

        case .metadata(let model):
            let view = HMNativeMetadataView(frame: preFrame)
            view.configure(model: model)
            return view

        case .system(let model):
            let view = HMNativeSystemView(frame: preFrame)
            view.configure(model, rowMessageID: rowMessageID, action: action)
            return view

        case .historyBar(let model):
            let view = HMNativeHistoryBarView(frame: preFrame)
            view.configure(model, rowMessageID: rowMessageID, action: action)
            return view

        case .runningStatus(let model):
            let view = HMNativeRunningStatusView(frame: preFrame)
            let text = OfficialTurnDisplay.runningIndicator(startedAt: model.startedAt, now: Date())
            view.configure(model, statusText: text, rowMessageID: rowMessageID, action: action)
            return view
        }
    }

    /// cell sectionViewUpdater 入口：按 payload case + 具体视图类型校验复用；不匹配返回 false。
    /// markdown 走 container 自身 `configure(layout:reveal:)`（同 layout 实例引用相等时 container 不重建子视图）。
    static func configureExisting(view: UIView,
                                  payload: HMNativeRowSection.Payload,
                                  rowMessageID: UUID?,
                                  size: CGSize,
                                  action: @escaping (HMNativeRowAction) -> Void) -> Bool {
        switch payload {
        case .turnHeader(let model):
            guard let typed = view as? HMNativeTurnHeaderView else { return false }
            typed.fontScale = scale
            typed.configure(model, action: action)
            return true

        case .olderSteps(let model):
            guard let typed = view as? HMNativeOlderStepsView else { return false }
            typed.fontScale = scale
            typed.configure(model, rowMessageID: rowMessageID, action: action)
            return true

        case .flowItem(let model):
            guard let typed = view as? HMNativeFlowItemView else { return false }
            typed.fontScale = scale
            typed.configure(model, rowMessageID: rowMessageID, action: action)
            return true

        case .userBubble(let layout):
            guard let typed = view as? HMNativeUserBubbleView else { return false }
            typed.configure(layout: layout, rowMessageID: rowMessageID,
                            expandedImages: layout.images?.isExpanded ?? false,
                            imageProvider: imageProvider, action: action)
            return true

        case .markdown(let document, _):
            guard let typed = view as? HMNativeMarkdownContainerView else { return false }
            typed.onOpenLink = openLink
            typed.onCopyCode = copyCode
            // 同一 layout 实例（文本未变，如复制态/行内其它 section 更新）：
            // 完全不调 container.configure —— 避免 applyReveal(nil) 清空 appearedAtomicIDs 导致原子块重播淡入、也避免重建子视图。
            if let previous = lastMarkdownLayouts.object(forKey: typed), previous === document {
                return true
            }
            // layout 实例变化（流式追加等）：传非 nil reveal 字典，让 container 走字典分支而不执行
            // `applyReveal(nil)` 里的 `appearedAtomicIDs.removeAll()`；未 tracked 的行传全量完成字典保持全显。
            let trackedReveal = rowMessageID.flatMap { id -> [String: Int]? in
                markdownRevealProvider?(id) ?? nil
            }
            let fullDict: [String: Int] = Dictionary(
                uniqueKeysWithValues: document.revealUnits.map { unit in
                    (unit.id, unit.isRevealable ? unit.charCount : 0)
                })
            let nonNilReveal: [String: Int] = trackedReveal ?? fullDict
            typed.configure(layout: document, reveal: nonNilReveal)
            lastMarkdownLayouts.setObject(document, forKey: typed)
            return true

        case .images(let grid, let isUser):
            guard let typed = view as? HMNativeImageGridView else { return false }
            typed.configure(layout: grid, rowMessageID: rowMessageID, isUser: isUser,
                            expanded: grid.isExpanded, imageProvider: imageProvider, action: action)
            return true

        case .unsupported(let items):
            guard let typed = view as? HMNativeUnsupportedView else { return false }
            // Cell 在复用配置返回后才写新 frame，换宽时不能沿用旧 bounds 做卡片测量。
            typed.configure(items: items, width: size.width)
            return true

        case .activityGroup(let model):
            guard let typed = view as? HMNativeActivityGroupSectionView else { return false }
            typed.configure(model, rowMessageID: rowMessageID, action: action)
            return true

        case .footer(let model):
            guard let typed = view as? HMNativeFooterView else { return false }
            typed.configure(model: model, rowMessageID: rowMessageID, action: action)
            return true

        case .metadata(let model):
            guard let typed = view as? HMNativeMetadataView else { return false }
            typed.configure(model: model)
            return true

        case .system(let model):
            guard let typed = view as? HMNativeSystemView else { return false }
            typed.configure(model, rowMessageID: rowMessageID, action: action)
            return true

        case .historyBar(let model):
            guard let typed = view as? HMNativeHistoryBarView else { return false }
            typed.configure(model, rowMessageID: rowMessageID, action: action)
            return true

        case .runningStatus(let model):
            guard let typed = view as? HMNativeRunningStatusView else { return false }
            let text = OfficialTurnDisplay.runningIndicator(startedAt: model.startedAt, now: Date())
            typed.configure(model, statusText: text, rowMessageID: rowMessageID, action: action)
            return true
        }
    }

    /// revealApplier 桥接：只把揭示字典交给顶层 `.markdown` section 的 container；
    /// 过程成员内嵌的 markdown（思考详情）保持 nil 全显，绝不误吃正文字典里同名 `prose-0`。
    @MainActor
    static func applyReveal(to view: UIView,
                            payload: HMNativeRowSection.Payload,
                            reveal: [String: Int]?) {
        guard case .markdown = payload,
              let container = view as? HMNativeMarkdownContainerView else { return }
        container.applyReveal(reveal)
    }
}
