import Foundation
import SwiftUI
import UIKit

// MARK: - 表格样式令牌（从 MarkdownView.swift 拆出；数值与语义不变）

extension HMMarkdownStyle {
    /// 表格：字号 15pt（subheadline）、列距 20pt（TranscriptMetrics.turn）、行距 10pt、单元格最大宽 220pt。
    static let tableFontSize: CGFloat = 15
    static let tableColumnSpacing: CGFloat = 20
    static let tableRowSpacing: CGFloat = 10
    static let tableCellMaxWidth: CGFloat = 220
    /// 表格列最小宽度（空列 / 单字符列不塌缩）。
    static let tableMinColumnWidth: CGFloat = 40
    static let tableRuleInset: CGFloat = 6
}

// MARK: - 表格列宽计算 / 缓存 / 视图（从 MarkdownView.swift 拆出；行为与缓存键不变）

/// 表格列宽计算（纯逻辑）：每列取表头与本列所有单元格单行固有宽的最大值并收敛到 [minWidth, maxWidth]；
/// 先定列宽再由 Text 在该宽度内换行撑高行。算法与 DevChecks/markdown_table_replay.py 对照。
enum HMMarkdownTableLayout {
    static func columnWidths(header: [String], rows: [[String]], fontSize: CGFloat,
                             maxWidth: CGFloat = HMMarkdownStyle.tableCellMaxWidth,
                             minWidth: CGFloat = HMMarkdownStyle.tableMinColumnWidth,
                             measure: (String, HMMarkdownInlineStyle, CGFloat) -> CGFloat) -> [CGFloat] {
        let columns = max(header.count, rows.map { $0.count }.max() ?? 0)
        guard columns > 0 else { return [] }
        var widths = [CGFloat](repeating: minWidth, count: columns)
        for column in 0..<columns {
            var widest: CGFloat = 0
            if column < header.count {
                widest = max(widest, measure(header[column], .tableHeader, fontSize))
            }
            for row in rows where column < row.count {
                widest = max(widest, measure(row[column], .tableCell, fontSize))
            }
            widths[column] = min(maxWidth, max(minWidth, widest.rounded(.up)))
        }
        return widths
    }

    /// UIKit 单行固有宽：沿用与 HMMarkdownInline.attributed 相同的行内语义（粗体加粗、行内代码 0.92× 等宽）。
    static func measure(_ source: String, style: HMMarkdownInlineStyle, fontSize: CGFloat) -> CGFloat {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let parsed = (try? AttributedString(markdown: source, options: options)) ?? AttributedString(source)
        let baseWeight: UIFont.Weight = style == .tableHeader ? .semibold : .regular
        let codeSize = max(11, fontSize * 0.92)
        var width: CGFloat = 0
        for run in parsed.runs {
            let piece = String(parsed[run.range].characters)
            guard !piece.isEmpty else { continue }
            let intent = run.inlinePresentationIntent ?? []
            let weight: UIFont.Weight = intent.contains(.stronglyEmphasized) ? .bold : baseWeight
            let font: UIFont = intent.contains(.code)
                ? UIFont.monospacedSystemFont(ofSize: codeSize, weight: weight)
                : UIFont.systemFont(ofSize: fontSize, weight: weight)
            width += (piece as NSString).size(withAttributes: [.font: font]).width
        }
        return width
    }
}

final class HMMarkdownTableWidthBox {
    let widths: [CGFloat]

    init(widths: [CGFloat]) {
        self.widths = widths
    }
}

/// 列宽缓存：键 = 算法版本 + 字号 bitPattern + 上限 + 表头/各行单元格（数量与 UTF-8 长度前缀）；列宽只由文本与字号决定。
final class HMMarkdownTableWidthCache: @unchecked Sendable {
    static let shared = HMMarkdownTableWidthCache()

    private let cache = NSCache<NSString, HMMarkdownTableWidthBox>()

    private init() {
        cache.countLimit = 512
        cache.totalCostLimit = 2 * 1024 * 1024
    }

    func widths(header: [String], rows: [[String]], fontSize: CGFloat) -> [CGFloat] {
        let maxWidth = HMMarkdownStyle.tableCellMaxWidth
        var parts = ["t1", "\(Double(fontSize).bitPattern)", "\(Double(maxWidth).bitPattern)", "h\(header.count)"]
        parts.append(contentsOf: header.map { "c\($0.utf8.count):\($0)" })
        for row in rows {
            parts.append("r\(row.count)")
            parts.append(contentsOf: row.map { "c\($0.utf8.count):\($0)" })
        }
        let key = parts.joined(separator: "|") as NSString
        if let hit = cache.object(forKey: key) {
            return hit.widths
        }
        let value = HMMarkdownTableLayout.columnWidths(
            header: header, rows: rows, fontSize: fontSize, maxWidth: maxWidth,
            measure: HMMarkdownTableLayout.measure)
        let cost = parts.reduce(0) { $0 + $1.utf8.count } + 128
        cache.setObject(HMMarkdownTableWidthBox(widths: value), forKey: key, cost: cost)
        return value
    }
}

/// 管道表格：横向可滚动的确定性列布局（VStack 行 + HStack 单元格 + 显式列宽）。列宽先按全表单行固有宽算出
/// （上限 220pt），Text 在确定宽度内换行，行高由行内最高单元格自然撑开；行距 10pt、列距 20pt。
/// 不再用「Grid + maxWidth + fixedSize」：无界提议下列宽/行高分趟测量，文本折行后行高仍按单行计 → 相邻行叠印。
struct HMMarkdownTableBlockView: View {
    let header: [String]
    let rows: [[String]]
    let scale: CGFloat
    private let columnWidths: [CGFloat]

    init(header: [String], rows: [[String]], scale: CGFloat) {
        self.header = header
        self.rows = rows
        self.scale = scale
        self.columnWidths = HMMarkdownTableWidthCache.shared.widths(
            header: header, rows: rows,
            fontSize: HMChatMetrics.scaled(HMMarkdownStyle.tableFontSize, by: scale))
    }

    private var fontSize: CGFloat { HMChatMetrics.scaled(HMMarkdownStyle.tableFontSize, by: scale) }

    private var tableWidth: CGFloat {
        columnWidths.reduce(CGFloat(0), +) + CGFloat(max(0, columnWidths.count - 1)) * HMMarkdownStyle.tableColumnSpacing
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: HMMarkdownStyle.tableRowSpacing) {
                row(header, style: .tableHeader, showsRule: true)
                ForEach(Array(rows.enumerated()), id: \.offset) { entry in
                    row(entry.element, style: .tableCell, showsRule: entry.offset < rows.count - 1)
                }
            }
            .frame(width: tableWidth, alignment: .leading)
            .padding(HMChatMetrics.codePadding)
        }
        .background(HMColor.codeSurface, in: RoundedRectangle(cornerRadius: HMChatMetrics.cardCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: HMChatMetrics.cardCornerRadius, style: .continuous)
                .strokeBorder(HMColor.hairline, lineWidth: 0.8)
        )
    }

    private func row(_ cells: [String], style: HMMarkdownInlineStyle, showsRule: Bool) -> some View {
        return HStack(alignment: .top, spacing: HMMarkdownStyle.tableColumnSpacing) {
            ForEach(0..<columnWidths.count, id: \.self) { column in
                cell(cells.indices.contains(column) ? cells[column] : "", column: column, style: style)
            }
        }
        .frame(width: tableWidth, alignment: .leading)
        .padding(.bottom, showsRule ? HMMarkdownStyle.tableRuleInset : 0)
        .overlay(alignment: .bottom) {
            if showsRule {
                Rectangle().fill(HMColor.hairline).frame(height: 0.5)
            }
        }
    }

    private func cell(_ text: String, column: Int, style: HMMarkdownInlineStyle) -> some View {
        return Text(HMMarkdownInlineCache.shared.attributed(source: text, fontSize: fontSize, style: style))
            .lineSpacing(HMChatMetrics.codeLineSpacing(scale: scale))
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: columnWidths[column], alignment: .leading)
    }
}
