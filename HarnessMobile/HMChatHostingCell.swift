// 时间线自撑开 cell：UIHostingConfiguration(margins 0) + SwiftUI 测量缓存 + 行高自报告（防复用旧高度/异步高度不失效）。
import SwiftUI
import UIKit

final class HMChatHostingCell: UICollectionViewCell {
    /// 上次 SwiftUI 宿主内容测得的尺寸与测量宽度（nil 表示内容可能已变，下次 sizing 重新测量）。
    var measurement: (width: CGFloat, size: CGSize)?
    /// 增量 apply 中由 VC 对未改动可见 cell 临时置 true：直接复用 measurement，避免 O(可见数) 次 SwiftUI 重测。
    var reusesMeasurement = false
    /// VC 跨 cell 高度缓存命中时预填 measurement 后置 true：一次性消费，首次命中返回后即复位（保留 measurement），
    /// 下次 sizing 走 super 实测以立即响应 disclosure/内容变化；与 apply 窗口的 reusesMeasurement 相互独立、互不覆盖。
    var reusesPrefilledMeasurement = false
    /// 防测量重入（SwiftUI 布局过程中触发二次 sizing 时直接返回原 attributes，避免无限递归）。
    var isMeasuring = false
    /// 当前 cell 承载的 item；用于高度自报告校验归属（旧行延迟回调不会改到新行高度）。
    var representedItem: HMChatListItem?
    var lastReportedHeight: CGFloat = 0
    var onSelfHeightChange: ((HMChatHostingCell, CGFloat) -> Void)?
    /// super 实测完成回调（VC 用来把最新 SwiftUI 尺寸回写到跨 cell 高度缓存）。参数：cell、实测尺寸、测量宽度。
    var onMeasuredSize: ((HMChatHostingCell, CGSize, CGFloat) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        backgroundConfiguration = UIBackgroundConfiguration.clear()
        contentView.layoutMargins = .zero
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self]) { (cell: HMChatHostingCell, _) in
            cell.invalidateMeasurement()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func invalidateMeasurement() {
        measurement = nil
        reusesPrefilledMeasurement = false
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        measurement = nil
        reusesMeasurement = false
        reusesPrefilledMeasurement = false
        isMeasuring = false
        representedItem = nil
        lastReportedHeight = 0
        onSelfHeightChange = nil
        onMeasuredSize = nil
        alpha = 1
        contentView.alpha = 1
        clipsToBounds = false
        contentView.clipsToBounds = false
        backgroundConfiguration = UIBackgroundConfiguration.clear()
    }

    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        if isMeasuring {
            return attributes.copy() as? UICollectionViewLayoutAttributes ?? attributes
        }
        let offeredWidth = attributes.frame.width
        if (reusesMeasurement || reusesPrefilledMeasurement),
           let cached = measurement,
           abs(cached.width - offeredWidth) < 0.5,
           let copy = attributes.copy() as? UICollectionViewLayoutAttributes {
            copy.frame.size = cached.size
            // 预填标记一次性消费：首次返回缓存高度后即清除（不动 reusesMeasurement 的 apply 窗口语义），
            // 避免后续 disclosure/行内变化再次 sizing 仍返回旧预填高度或 apply 期间回调被丢弃而卡住。
            reusesPrefilledMeasurement = false
            return copy
        }
        isMeasuring = true
        defer { isMeasuring = false }
        let measured = super.preferredLayoutAttributesFitting(attributes)
        measurement = (offeredWidth, measured.frame.size)
        reusesPrefilledMeasurement = false
        onMeasuredSize?(self, measured.frame.size, offeredWidth)
        return measured
    }
}

/// SwiftUI 高度自报告：贴在含 topGap 的根视图背景上，读取布局后的实际高度（打字机逐字高度不变时不重复回调）。
struct HMChatRowHeightReporter: View {
    let onHeight: (CGFloat) -> Void

    var body: some View {
        Color.clear
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { newHeight in
                onHeight(newHeight)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// UIHostingConfiguration 内的统一根视图（每 cell 一层 AnyView，避免巨型 opaque type 类型检查超时）。
/// - 行内 state 隔离：`.id(item.swiftIdentity)` 使同一 cell 换行时重建整棵 @State 子树；同 item reconfigure 时 identity 不变。
/// - 环境注入：R1 所需的 settings/hmDayStart/hmStreamTailMessageID 等由 Wave2 在 contentBuilder 或 config.decorateContent 注入，
///   因为 hosted cell 不继承外层 SwiftUI EnvironmentObject。
struct HMChatCellRootView: View {
    let item: HMChatListItem
    let topGap: CGFloat
    let content: AnyView
    let onHeight: (CGFloat) -> Void

    var body: some View {
        content
            .id(item.swiftIdentity)
            .padding(.top, max(0, topGap))
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(HMChatRowHeightReporter(onHeight: onHeight))
    }
}
