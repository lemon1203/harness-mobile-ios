import Foundation
import UIKit

// HMNativeTimelineTableController+DataSource.swift — 从主控制器拆出的 UITableViewDataSource/Delegate 与 cell 配置/原地回放。
// 约束（审计要点）：
// - heightForRowAt / estimatedHeightForRowAt 只读 geometry 账本（O(1)，不测量、不触发 flush、不碰 table、不强制布局）；
// - cellForRowAt / configureCell 只 dequeue + 按已算好的 layout configure；不测量、不更新 table、不读 cell.bounds 做布局决策；
// - configureCell 传给 cell 的 viewportWidth 取 layout.viewportWidth（与本行 sectionFrames/contentFrameInCell 的测量宽度一致），
//   避免 cell 侧依赖“事务提交瞬间”的 tableView.bounds；UIKit 若延迟到下一 layout pass 才更新 cell.frame，由 HMNativeRowCell.layoutSubviews 兜底；
// - reveal 只回放给可见的 message 行且仅当该行含顶层 .markdown section；cell 内部只对 .markdown section 生效；不改变几何、不触发布局/重算。

extension HMNativeTimelineTableController {

    // MARK: - 行内容类型判断（reveal 仅对 markdown 行）

    /// 该行是否含顶层 `.markdown` section（过程成员内嵌 markdown 不算；cell 的 reveal 也只作用于顶层 .markdown）。
    func rowHasMarkdownSection(_ row: HMNativeRowModel) -> Bool {
        for section in row.sections {
            if case .markdown = section.payload { return true }
        }
        return false
    }

    // MARK: - UITableViewDataSource / Delegate（只读几何，不测量/不更新）

    func numberOfSections(in tableView: UITableView) -> Int { 1 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: HMNativeRowCell.reuseIdentifier, for: indexPath) as! HMNativeRowCell
        configureCell(cell, at: indexPath.row)
        return cell
    }

    /// 用当前 layouts[index] 配置 cell（dequeue 新 cell 与原地更新共用）。不测量、不碰 table、不触发 flush。
    /// viewportWidth 取 layout 自身的测量宽度（layout.viewportWidth），保证与 sectionFrames 同源；不依赖 cell.bounds 的即时值。
    func configureCell(_ cell: HMNativeRowCell, at index: Int) {
        guard rows.indices.contains(index), layouts.indices.contains(index) else { return }
        let row = rows[index]
        let layout = layouts[index]
        cell.representedRowID = row.id
        cell.sectionViewFactory = sectionViewFactory
        cell.sectionViewUpdater = sectionViewUpdater
        cell.revealApplier = revealApplier
        cell.emptyStateViewFactory = emptyStateViewFactory
        cell.onAction = { [weak self] action in
            self?.handleRowAction(action)
        }
        let measuredWidth = layout.viewportWidth > 0.5 ? layout.viewportWidth : tableView.bounds.width
        cell.configure(layout: layout, rowMessageID: row.messageUUID, viewportWidth: measuredWidth)
        // 新配置/复用的 cell 回放当前 reveal；仅 markdown 行（cell 内只作用于顶层 .markdown，过程内嵌 markdown 保持全显）。
        if let messageID = row.messageUUID, rowHasMarkdownSection(row), let reveal = revealByMessage[messageID] {
            cell.applyReveal(reveal, sectionID: nil)
        }
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        geometry.height(at: indexPath.row)
    }

    func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
        geometry.height(at: indexPath.row)
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat { 0 }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? { nil }

    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat { 0 }

    func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? { nil }

    func handleRowAction(_ action: HMNativeRowAction) {
        delegate?.didTrigger(action)
    }
}
