import Foundation
import UIKit

// HMNativeRowCell.swift — 原生固定高度时间线行 Cell（纯 UIKit；不 import SwiftUI、不用 AutoLayout、不读 store）。
// 摆放唯一约定（HMNativeRowLayout.contentFrameInCell）：
//   - contentView 已反翻转（外层 tableView 整体 scaleY:-1），其内只放一个内容容器 contentContainer；
//   - contentContainer.frame = layout.contentFrameInCell
//     = (x: contentLeadingX, y: model.topGap + model.contentVisualOffsetY,
//        width: contentWidth, height: contentHeight)；
//   - 各 section 视图直接加在 contentContainer 内，frame = sectionFrames[i].frame（x=0、相对 y）；
//   - Cell 不再手动叠加 topGap / contentVisualOffsetY / contentGutter / contentLeadingX。
// 高度完全由 controller 的 heightForRowAt 给出；cell 只摆固定 frame，不测量、不 layoutIfNeeded、不触发表更新。
// 同一行原地 reconfigure（流式/展开/高度事务）时按 sectionID + payload 类型复用已挂载视图：
// 注入的 sectionViewUpdater 成功即只更新 frame，不重建 NSTextStorage/NSLayoutManager/UITextView。

// MARK: - 内容容器（放行越界命中区）

/// contentContainer：普通点击仍落在自身 bounds 内；对越界子视图（footer 按钮 y=-8、runningStatus divider 等）
/// 用子视图坐标判断命中，避免 contentView 不裁剪时丢触摸。
final class HMNativeRowContentContainerView: UIView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        for subview in subviews where !subview.isHidden && subview.alpha > 0.01 && subview.isUserInteractionEnabled {
            let converted = subview.convert(point, from: self)
            if subview.point(inside: converted, with: event) { return true }
        }
        return false
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return nil }
        if let hit = super.hitTest(point, with: event) { return hit === self ? nil : hit }
        // 越界命中：只放行真正命中的子视图（不返回容器自身）。
        for subview in subviews.reversed() where subview.isUserInteractionEnabled && !subview.isHidden && subview.alpha > 0.01 {
            let converted = subview.convert(point, from: self)
            if let hit = subview.hitTest(converted, with: event) { return hit }
        }
        return nil
    }
}

// MARK: - 行 Cell

/// 仅顶层正文绑定本表的已提交游标；过程组内嵌 markdown 仍由自己的工厂全显。
@MainActor
protocol HMNativeProjectedMarkdownView: AnyObject {
    var committedReveal: (() -> [String: Int]?)? { get set }
    func applyReveal(_ reveal: [String: Int]?)
}

/// 按文档顺序消费，和 revealedPrefixHeight 一致：nil 隐藏整个项，-1 全显，正数是 UTF-16 边界。
struct HMNativeMarkdownRevealPrefix {
    private let state: [String: Int]?
    private var ended = false

    init(_ state: [String: Int]?) { self.state = state }

    mutating func glyphClip(for item: HMNativeMarkdownItemLayout) -> Int? {
        guard let state else { return -1 }
        guard !ended, let value = state[item.revealUnitID ?? item.id] else { ended = true; return nil }
        // 到达的空列表项、原子块即使值为 0 也已完成；非空文本的 0 不能露出列表标记/引用竖条。
        if item.isAtomicRevealBlock || max(0, value) >= item.utf16BoundaryOffsets.count - 1 { return -1 }
        ended = true
        return value > 0 ? item.glyphClipUTF16Length(revealedCharacters: value) : nil
    }
}

final class HMNativeRowCell: UITableViewCell {
    static let reuseIdentifier = "HMNativeRowCell"

    var representedRowID: HMNativeRowID?
    /// cell 内部记录的「当前已挂载行」：controller 可能在 configure 前先写 representedRowID，
    /// 因此换行判断只能用此内部标识，避免复用 cell 时把上一行视图错配给新行。
    var mountedRowID: HMNativeRowID?
    private(set) weak var mountedLayout: HMNativeRowLayout?
    var onAction: ((HMNativeRowAction) -> Void)?
    /// 由 controller/桥接注入：根据 payload 创建并 configure 对应 section view（含 rowMessageID 与 action）。
    var sectionViewFactory: ((HMNativeRowSection.Payload, UUID?, @escaping (HMNativeRowAction) -> Void) -> UIView)?
    /// 由 controller/桥接注入：把 reveal 字典交给 section view（通常仅 markdown container 消费）。
    var revealApplier: ((UIView, HMNativeRowSection.Payload, [String: Int]?) -> Void)?
    /// 由 controller/桥接注入：对已挂载的同类型 section 视图原地更新（不新建视图）。返回 true 表示复用成功。
    /// 约定签名与 HMNativeSectionViewFactory.configureExisting 对齐：
    /// (existingView, payload, rowMessageID, sectionSize, action) -> 是否已更新。
    var sectionViewUpdater: ((UIView, HMNativeRowSection.Payload, UUID?, CGSize, @escaping (HMNativeRowAction) -> Void) -> Bool)?
    /// 由 controller/桥接注入（可选）：空态行宿主。空态行没有 HMNativeRowSection.Payload，无法走 sectionViewFactory；
    /// 未注入时为空态行放置透明占位。
    var emptyStateViewFactory: ((UUID?, @escaping (HMNativeRowAction) -> Void) -> UIView?)?

    /// payload 的粗粒度类型 key：同 sectionID 只有类型一致才允许复用，避免 prose 文本视图错配给 code 等。
    enum SectionKind: Hashable {
        case turnHeader, olderSteps, flowItem, userBubble, markdown, images, unsupported
        case activityGroup, footer, metadata, system, historyBar, runningStatus

        init(_ payload: HMNativeRowSection.Payload) {
            switch payload {
            case .turnHeader: self = .turnHeader
            case .olderSteps: self = .olderSteps
            case .flowItem: self = .flowItem
            case .userBubble: self = .userBubble
            case .markdown: self = .markdown
            case .images: self = .images
            case .unsupported: self = .unsupported
            case .activityGroup: self = .activityGroup
            case .footer: self = .footer
            case .metadata: self = .metadata
            case .system: self = .system
            case .historyBar: self = .historyBar
            case .runningStatus: self = .runningStatus
            }
        }
    }

    /// 单个已挂载 section（按 sectionID 索引；mountedSectionOrder 保留 sectionFrames 顺序）。
    struct MountedSection {
        let sectionID: String
        let kind: SectionKind
        var payload: HMNativeRowSection.Payload
        let view: UIView
        /// factory 未返回 view 时的透明占位（reveal/更新时安全跳过）。
        let isPlaceholder: Bool
    }

    /// 内容容器：contentView 内唯一子视图，frame 恒等于 layout.contentFrameInCell。
    let contentContainer = HMNativeRowContentContainerView()
    /// 当前行挂载的 section，按 sectionID 索引。
    var mountedSections: [String: MountedSection] = [:]
    /// 当前 sectionID 的视觉/逻辑顺序（与 sectionFrames 一致）。
    var mountedSectionOrder: [String] = []
    /// 空态行宿主（或透明占位）视图，仅由 emptyStateViewFactory 提供。
    var emptyStateView: UIView?
    /// 空态宿主当前是否为透明占位（下次 configure 可重试 factory）。
    var emptyStateIsPlaceholder = false

    /// configure 期间置 true，layoutSubviews 不抢跑覆盖。
    var isConfiguring = false
    /// 最近一次 configure 的容器 frame 与测量宽度（layoutSubviews 同步兜底）。
    var appliedContentFrame: CGRect = .zero
    var appliedViewportWidth: CGFloat = 0

    // MARK: 初始化 / 复用

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        // 外层 tableView 整体 scaleY:-1：cell 自身不翻，仅 contentView 反翻转回正向渲染与正常命中测试。
        contentView.transform = CGAffineTransform(scaleX: 1, y: -1)
        // 不裁剪：footer 按钮 y=-8、runningStatus divider 等溢出命中区交给 contentContainer 处理；
        // 普通 section 仍由各自固定 frame / 自身裁剪防叠字。
        clipsToBounds = false
        contentView.clipsToBounds = false
        // 不让 cell 聚合子元素：各 section 原生子视图各自可访问。
        isAccessibilityElement = false
        contentView.isAccessibilityElement = false

        // 全程手动 frame，禁用 AutoLayout。
        contentContainer.backgroundColor = .clear
        contentContainer.isAccessibilityElement = false
        contentContainer.clipsToBounds = false
        contentContainer.translatesAutoresizingMaskIntoConstraints = true
        contentContainer.autoresizingMask = []
        contentContainer.frame = .zero
        contentView.addSubview(contentContainer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        representedRowID = nil
        mountedRowID = nil
        mountedLayout = nil
        onAction = nil
        isConfiguring = false
        clearMountedViews()
        accessibilityIdentifier = nil
        alpha = 1
        contentView.alpha = 1
        clipsToBounds = false
        contentView.clipsToBounds = false
        contentView.transform = CGAffineTransform(scaleX: 1, y: -1)
        contentContainer.alpha = 1
        contentContainer.transform = .identity
        backgroundColor = .clear
        contentView.backgroundColor = .clear
    }

    // MARK: 配置

    /// 固定高度行配置：只按预计算 layout 摆 frame，不测量、不触发表更新。
    /// 同一行（representedRowID 不变）重复 configure 时按 sectionID + 类型复用已挂载视图；
    /// 换行（rowID 变化）或 prepareForReuse 时全清，避免串状态。
    /// - Parameters:
    ///   - layout: HMNativeRowHeightCalculator.layout 的结果（sectionFrames 已含相对 y 与 width）。
    ///   - rowMessageID: 行消息 id（footer/activity 动作使用；chrome 行可空）。
    ///   - viewportWidth: 本行测量宽度（与 layout.viewportWidth 同源）。
    func configure(layout: HMNativeRowLayout, rowMessageID: UUID?, viewportWidth: CGFloat) {
        isConfiguring = true
        defer { isConfiguring = false }

        let model = layout.model
        let rowChanged = mountedRowID != model.id
        representedRowID = model.id
        mountedRowID = model.id
        mountedLayout = layout
        accessibilityIdentifier = model.id.rawValue

        if rowChanged {
            clearMountedViews()
        }

        let contentFrame = layout.contentFrameInCell
        appliedContentFrame = contentFrame
        appliedViewportWidth = viewportWidth > 0.5 ? viewportWidth : layout.viewportWidth
        contentContainer.alpha = 1
        contentContainer.transform = .identity
        contentContainer.frame = contentFrame

        let actionHandler: (HMNativeRowAction) -> Void = { [weak self] action in
            self?.onAction?(action)
        }

        // 空态行：sections 通常为空，宿主只能由可选 emptyStateViewFactory 提供；
        // 若调用方手工给出了 sectionFrames，则仍按普通 section 摆放。
        if model.emptyStateViewportHeight > 0.5 && layout.sectionFrames.isEmpty {
            removeAllMountedSections()
            reuseOrMountEmptyState(rowMessageID: rowMessageID, action: actionHandler)
            return
        }

        // 非空态行：移除空态宿主（若有）。
        removeEmptyStateViewIfNeeded()

        var newOrder: [String] = []
        newOrder.reserveCapacity(layout.sectionFrames.count)
        var newIDs = Set<String>()
        newIDs.reserveCapacity(layout.sectionFrames.count)

        for sectionFrame in layout.sectionFrames {
            let sid = sectionFrame.sectionID
            let payload = sectionFrame.payload
            let kind = SectionKind(payload)
            let frame = sectionFrame.frame
            if newIDs.insert(sid).inserted { newOrder.append(sid) }

            if let existing = mountedSections[sid], existing.kind == kind {
                // 同 sectionID 同类型：优先原地更新，不新建视图（保留 TextKit 栈/原子块淡入状态）。
                let updated = sectionViewUpdater?(existing.view, payload, rowMessageID, frame.size, actionHandler) ?? false
                if updated && !existing.isPlaceholder {
                    placeSection(existing.view, in: frame)
                    if existing.view.superview !== contentContainer {
                        contentContainer.addSubview(existing.view)
                    }
                    mountedSections[sid] = MountedSection(sectionID: sid, kind: kind, payload: payload,
                                                         view: existing.view, isPlaceholder: false)
                    continue
                }
                // 无 updater / 更新失败 / 原为占位：移除旧视图后走 factory 新建替换。
                existing.view.removeFromSuperview()
                mountedSections[sid] = nil
            } else if let existing = mountedSections[sid] {
                // 类型变化：替换旧视图。
                existing.view.removeFromSuperview()
                mountedSections[sid] = nil
            }

            let provided = sectionViewFactory?(payload, rowMessageID, actionHandler)
            let isPlaceholder = provided == nil
            let view: UIView
            if let provided {
                provided.removeFromSuperview()
                provided.translatesAutoresizingMaskIntoConstraints = true
                provided.autoresizingMask = []
                view = provided
            } else {
                view = makePlaceholderView()
            }
            // sectionFrames 的 y 从 0 起；topGap / contentVisualOffsetY / leading / 宽度语义全部来自 contentContainer。
            placeSection(view, in: frame)
            contentContainer.addSubview(view)
            mountedSections[sid] = MountedSection(sectionID: sid, kind: kind, payload: payload,
                                                 view: view, isPlaceholder: isPlaceholder)
        }

        // 移除本轮已消失的 section。
        let staleIDs = mountedSections.keys.filter { !newIDs.contains($0) }
        for sid in staleIDs {
            mountedSections[sid]?.view.removeFromSuperview()
            mountedSections[sid] = nil
        }
        mountedSectionOrder = newOrder

        // 保持 section 顺序 / 不遮挡（后序在上）。
        for sid in newOrder {
            if let view = mountedSections[sid]?.view, view.superview === contentContainer {
                contentContainer.bringSubviewToFront(view)
            }
        }
    }

    /// 增高先放大容器，缩短先收回 glyph。nil 也必须传递：同文档原地配置时工厂不会重置旧裁剪。
    private func placeSection(_ view: UIView, in frame: CGRect) {
        if let body = view as? HMNativeProjectedMarkdownView, let committed = body.committedReveal {
            if view.bounds.height < frame.height { view.frame = frame }
            body.applyReveal(committed())
        }
        if view.frame != frame { view.frame = frame }
    }

    // MARK: 揭示（位置更新，不重排/不改高度/不触发表刷新）

    /// 对匹配 section 的视图透传 reveal 字典；`sectionID == nil` 时按 native-reveal 契约只作用于行内
    /// 顶层正文 `.markdown` section（过程步骤等其它 markdown 文档不受影响，避免 reveal unit id 碰撞）。
    /// 若显式给出 sectionID，则只对该 id 的 section 调用（由 revealApplier 自行决定是否消费）。
    func applyReveal(_ reveal: [String: Int]?, sectionID: String? = nil) {
        guard let revealApplier else { return }
        let ids = mountedSectionOrder.isEmpty ? Array(mountedSections.keys) : mountedSectionOrder
        for sid in ids {
            guard let item = mountedSections[sid], !item.isPlaceholder else { continue }
            if let sectionID {
                guard item.sectionID == sectionID else { continue }
                revealApplier(item.view, item.payload, reveal)
            } else if case .markdown = item.payload {
                revealApplier(item.view, item.payload, reveal)
            }
        }
    }

    // MARK: 布局兜底

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !isConfiguring, contentContainer.superview === contentView else { return }
        let boundsWidth = contentView.bounds.width
        if boundsWidth > 0.5, appliedViewportWidth > 0.5, abs(boundsWidth - appliedViewportWidth) > 0.5 {
            // 旋转/分屏导致宽度变化：水平列是纯几何函数，先按最新 bounds 同步 leading/宽度；
            // 高度沿用已测量值，controller 随后会以新宽度重新 configure 并重算全部行高。
            let col = HMNativeRowHeightCalculator.contentColumn(viewportWidth: boundsWidth)
            contentContainer.frame = CGRect(x: col.leading, y: appliedContentFrame.minY,
                                            width: col.width, height: appliedContentFrame.height)
        } else if contentContainer.frame != appliedContentFrame {
            // beginUpdates/endUpdates 固定高度刷新时 cell frame 可能延迟更新：容器不能滞后。
            contentContainer.frame = appliedContentFrame
        }
    }

    // MARK: 清理

    /// 移除全部已挂载 section 并清空记录；contentContainer 本身保留在 contentView 中。
    func removeAllMountedSections() {
        for item in mountedSections.values {
            item.view.removeFromSuperview()
        }
        mountedSections.removeAll(keepingCapacity: true)
        mountedSectionOrder.removeAll(keepingCapacity: true)
    }

    /// 移除全部已挂载 section / 空态宿主并清空记录；contentContainer 本身保留在 contentView 中。
    func clearMountedViews() {
        removeAllMountedSections()
        removeEmptyStateViewIfNeeded()
        for subview in contentContainer.subviews {
            subview.removeFromSuperview()
        }
        contentContainer.frame = .zero
        appliedContentFrame = .zero
        appliedViewportWidth = 0
    }

    // MARK: 内部装配

    /// 空态行：始终经 factory 询问当前 Host 持有的宿主视图（Host 切会话会重建 hosting；
    /// 缓存旧的 hosting.view 可能已被 removeFromParent，直接复用会再次触发 UIKit containment 断言）。
    func reuseOrMountEmptyState(rowMessageID: UUID?, action: @escaping (HMNativeRowAction) -> Void) {
        mountEmptyState(rowMessageID: rowMessageID, action: action)
    }

    /// 空态行：宿主 frame = contentContainer.bounds（宽 contentWidth、高 emptyStateViewportHeight），
    /// 容器自身已位于 contentFrameInCell（leading + topGap + contentVisualOffsetY）。
    func mountEmptyState(rowMessageID: UUID?, action: @escaping (HMNativeRowAction) -> Void) {
        let host: UIView
        let isPlaceholder: Bool
        if let factory = emptyStateViewFactory, let provided = factory(rowMessageID, action) {
            if let old = emptyStateView, old !== provided {
                old.removeFromSuperview()
            }
            if provided.superview !== contentContainer {
                provided.removeFromSuperview()
                contentContainer.addSubview(provided)
            }
            provided.translatesAutoresizingMaskIntoConstraints = true
            provided.autoresizingMask = []
            host = provided
            isPlaceholder = false
        } else {
            emptyStateView?.removeFromSuperview()
            host = makePlaceholderView()
            isPlaceholder = true
        }
        host.frame = contentContainer.bounds
        emptyStateView = host
        emptyStateIsPlaceholder = isPlaceholder
        if host.superview !== contentContainer {
            contentContainer.addSubview(host)
        }
    }

    func removeEmptyStateViewIfNeeded() {
        emptyStateView?.removeFromSuperview()
        emptyStateView = nil
        emptyStateIsPlaceholder = false
    }

    func makePlaceholderView() -> UIView {
        let placeholder = UIView()
        placeholder.backgroundColor = .clear
        placeholder.isUserInteractionEnabled = false
        placeholder.isAccessibilityElement = false
        placeholder.translatesAutoresizingMaskIntoConstraints = true
        placeholder.autoresizingMask = []
        return placeholder
    }
}
