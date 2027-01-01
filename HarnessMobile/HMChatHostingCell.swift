// 时间线自撑开 UITableViewCell：UIHostingConfiguration(margins 0) + 系统 automaticDimension。
// 无 preferredLayoutAttributesFitting / 跨 cell 高度缓存；HMChatRowHeightReporter 仅作行高重核触发。
import SwiftUI
import UIKit

final class HMChatHostingCell: UITableViewCell {
    static let reuseIdentifier = "HMChatHostingCell"

    /// 当前 cell 承载的 item；用于高度自报告校验归属（旧行延迟回调不会改到新行高度）。
    var representedItem: HMChatListItem?
    var lastReportedHeight: CGFloat = 0
    var lastHeightRecheckValue: CGFloat = 0
    var onSelfHeightChange: ((HMChatHostingCell, CGFloat) -> Void)?
    var onTraitSizeChange: ((HMChatHostingCell) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        backgroundConfiguration = UIBackgroundConfiguration.clear()
        contentView.layoutMargins = .zero
        // tableView 整体 scaleY:-1，contentView 反向 transform 恢复正向渲染与正常命中测试。
        contentView.transform = CGAffineTransform(scaleX: 1, y: -1)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self]) { (cell: HMChatHostingCell, _: UITraitCollection) in
            cell.lastHeightRecheckValue = 0
            cell.onTraitSizeChange?(cell)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        contentConfiguration = nil
        representedItem = nil
        lastReportedHeight = 0
        lastHeightRecheckValue = 0
        onSelfHeightChange = nil
        onTraitSizeChange = nil
        alpha = 1
        contentView.alpha = 1
        clipsToBounds = false
        contentView.clipsToBounds = false
        backgroundConfiguration = UIBackgroundConfiguration.clear()
        contentView.transform = CGAffineTransform(scaleX: 1, y: -1)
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
/// - topGap：cell.contentView 已反翻转回正常方向，`.padding(.top, ...)` 即该行视觉上方间距（由 plan 侧按 newest→oldest 计算）。
struct HMChatCellRootView: View {
    let item: HMChatListItem
    let topGap: CGFloat
    let content: AnyView
    /// 非 0 时给行内容最小高度（仅空态行用于铺满 header 下沿至底部遮挡的可用视口，让欢迎页 Spacer 居中展开）。
    var minHeight: CGFloat = 0
    let onHeight: (CGFloat) -> Void

    var body: some View {
        Group {
            if minHeight > 0.5 {
                rowContent.frame(minHeight: minHeight, alignment: .top)
            } else {
                rowContent
            }
        }
        .background(HMChatRowHeightReporter(onHeight: onHeight))
    }

    private var rowContent: some View {
        content
            .id(item.swiftIdentity)
            .padding(.top, max(0, topGap))
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
