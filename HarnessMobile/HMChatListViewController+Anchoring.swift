// flipped 时间线快照 apply、阅读锚恢复、行高重核与闲置近屏 reload。
// 所有 layoutIfNeeded 只出现在 main 异步拍 / 命令路径（非 SwiftUI update、非 viewDidLayoutSubviews、非手指/惯性滚动中）。
import UIKit

struct HMChatPositionAnchor {
    struct Candidate {
        let item: HMChatListItem
        /// view 坐标系中的视觉 minY（`tableView.convert(rectForRow, to: view).minY`）。
        let oldMinY: CGFloat
    }

    let primary: Candidate?
    let fallbacks: [Candidate]

    func resolved(using screenMinY: (HMChatListItem) -> CGFloat?) -> (item: HMChatListItem, oldMinY: CGFloat, currentMinY: CGFloat)? {
        if let primary, let current = screenMinY(primary.item) {
            return (primary.item, primary.oldMinY, current)
        }
        for candidate in fallbacks {
            if let current = screenMinY(candidate.item) {
                return (candidate.item, candidate.oldMinY, current)
            }
        }
        return nil
    }
}

extension HMChatListViewController {

    // MARK: - flipped 坐标与 offset 工具（contentInset.top 为视觉底遮挡，contentInset.bottom 为视觉顶 header）

    func maxContentOffsetY() -> CGFloat {
        HMChatScrollPolicy.maxOffsetY(
            contentHeight: tableView.contentSize.height,
            boundsHeight: tableView.bounds.height,
            insetTop: tableView.contentInset.top,
            insetBottom: tableView.contentInset.bottom
        )
    }

    func bottomOffsetY() -> CGFloat {
        HMChatScrollPolicy.bottomOffsetY(insetTop: tableView.contentInset.top)
    }

    func clampedContentOffsetY(_ proposedY: CGFloat) -> CGFloat {
        HMChatScrollPolicy.clampedOffset(
            proposedY,
            contentHeight: tableView.contentSize.height,
            boundsHeight: tableView.bounds.height,
            insetTop: tableView.contentInset.top,
            insetBottom: tableView.contentInset.bottom
        )
    }

    func moveOffset(to y: CGFloat) {
        guard abs(tableView.contentOffset.y - y) > 0.01 else { return }
        isMovingOffset = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: y), animated: false)
        CATransaction.commit()
        isMovingOffset = false
    }

    /// 行在 VC.view 中的视觉顶部 y（翻转坐标下 convertedMinY 随 contentOffset.y 同向 +1 变化）。
    func rowScreenMinY(forItem item: HMChatListItem) -> CGFloat? {
        guard isViewLoaded, let indexPath = dataSource.indexPath(for: item),
              indexPath.row < tableView.numberOfRows(inSection: indexPath.section) else { return nil }
        return tableView.convert(tableView.rectForRow(at: indexPath), to: view).minY
    }

    // MARK: - 阅读锚捕获与恢复（视觉最上方靠近 header 下的阅读行优先）

    func capturePositionAnchor() -> HMChatPositionAnchor? {
        guard tableView.bounds.width > 0, tableView.bounds.height > 0 else { return nil }
        let viewportInView = tableView.convert(tableView.bounds, to: view)
        let visibleTop = viewportInView.minY + tableView.contentInset.bottom
        let readingTop = visibleTop + 44
        let entries: [(HMChatListItem, CGRect)] = (tableView.indexPathsForVisibleRows ?? [])
            .sorted()
            .compactMap { indexPath in
                guard let item = dataSource.itemIdentifier(for: indexPath),
                      item != .bottomAnchor else { return nil }
                let frame = tableView.convert(tableView.rectForRow(at: indexPath), to: view)
                return (item, frame)
            }
            .sorted { $0.1.minY < $1.1.minY }
        guard !entries.isEmpty else { return nil }

        var chosen = entries.first(where: { $0.1.maxY > readingTop }) ?? entries[0]
        if chosen.1.minY < visibleTop - 0.5,
           let below = entries.first(where: { $0.1.minY >= visibleTop - 0.5 && $0.1.maxY > readingTop }) {
            chosen = below
        }
        let primaryCandidate = HMChatPositionAnchor.Candidate(item: chosen.0, oldMinY: chosen.1.minY)
        let others = entries.filter { $0.0 != chosen.0 }.map { HMChatPositionAnchor.Candidate(item: $0.0, oldMinY: $0.1.minY) }
        let belowCandidates = others.filter { $0.oldMinY > readingTop }
        let aboveCandidates = others.filter { $0.oldMinY <= readingTop }
        return HMChatPositionAnchor(primary: primaryCandidate, fallbacks: belowCandidates + aboveCandidates)
    }

    func restorePositionAnchor(_ anchor: HMChatPositionAnchor) {
        guard let resolved = anchor.resolved(using: rowScreenMinY(forItem:)) else {
            moveOffset(to: clampedContentOffsetY(tableView.contentOffset.y))
            return
        }
        let target = HMChatScrollPolicy.anchorRestoredOffset(
            offsetBefore: tableView.contentOffset.y,
            oldScreenMinY: resolved.oldMinY,
            newScreenMinY: resolved.currentMinY,
            contentHeight: tableView.contentSize.height,
            boundsHeight: tableView.bounds.height,
            insetTop: tableView.contentInset.top,
            insetBottom: tableView.contentInset.bottom
        )
        moveOffset(to: target)
    }

    // MARK: - 配置应用（由 main.async 驱动；allowImmediateLayout=false 仅用于首帧无强制 layout 路径）

    func applyConfigurationNow(_ configuration: HMChatListConfiguration,
                               isInitialForSession: Bool,
                               allowImmediateLayout: Bool) {
        loadViewIfNeeded()
        guard configuration.sessionKey == currentSessionKey else { return }
        config = configuration
        applyBottomObstructionImmediately()

        if hasAppliedOnce, !lastConfiguredHasMoreHistory, configuration.hasMoreHistory {
            policy.noteHistoryReloaded()
        }
        lastConfiguredHasMoreHistory = configuration.hasMoreHistory

        let orderedItems = deduplicatedItems(configuration.items)
        let oldItems = lastAppliedItems
        let oldSet = Set(oldItems)
        let newSet = Set(orderedItems)
        let reloadSet = Set(configuration.reloadItems.filter { newSet.contains($0) && oldSet.contains($0) })

        var reconfigured: [HMChatListItem] = []
        let orderUnchanged = oldItems == orderedItems
        if !isInitialForSession {
            for item in orderedItems where oldSet.contains(item) {
                if reloadSet.contains(item) { continue }
                let keyChanged: Bool
                if let newKey = configuration.itemDiffKeys[item] {
                    keyChanged = !newKey.isEqual(to: lastDiffKeys[item])
                } else {
                    keyChanged = lastDiffKeys[item] != nil
                }
                let gapChanged = abs((configuration.topGaps[item] ?? 0) - (lastTopGaps[item] ?? 0)) > 0.5
                if keyChanged || gapChanged {
                    reconfigured.append(item)
                }
            }
        }

        let structuralChange = !orderUnchanged || isInitialForSession
            || !oldSet.symmetricDifference(newSet).isEmpty
            || !reconfigured.isEmpty || !reloadSet.isEmpty

        if structuralChange {
            var snapshot = NSDiffableDataSourceSnapshot<HMChatListSection, HMChatListItem>()
            snapshot.appendSections([.main])
            snapshot.appendItems(orderedItems)
            if !reconfigured.isEmpty {
                snapshot.reconfigureItems(reconfigured)
            }
            let reloadArray = orderedItems.filter { reloadSet.contains($0) }
            if !reloadArray.isEmpty {
                snapshot.reloadItems(reloadArray)
            }
            // 只有“真正尾部追加旧历史”才免锚恢复；同 ID 内容重配/展开/图片自增高在浏览中也要恢复阅读锚。
            let isTrueAppend = orderedItems.count > oldItems.count
                && HMChatScrollPolicy.isPureHistoryAppend(
                    oldIDs: oldItems.map(\.swiftIdentity), newIDs: orderedItems.map(\.swiftIdentity)
                )
            let preserveAnchor = !isInitialForSession && policy.mode == .browsing && !isTrueAppend
            applySnapshotWithPositionRestore(
                snapshot,
                preserveAnchor: preserveAnchor,
                isInitialOrPin: isInitialForSession || hasPendingInitialPin,
                allowImmediateLayout: allowImmediateLayout
            )
            lastAppliedItems = orderedItems
            lastDiffKeys = configuration.itemDiffKeys
            lastTopGaps = configuration.topGaps
            markRecentlyReconfigured(reconfigured)
        } else {
            // 结构未变（如纯 bottomObstruction / 键盘 inset 更新）：不在 SwiftUI update 中 layoutIfNeeded。
            if allowImmediateLayout, tableView.bounds.height > 0 {
                tableView.layoutIfNeeded()
                if policy.mode == .following, !isUserScrollingActive, !isJumpScrolling {
                    pinBottomNow()
                }
            } else if policy.mode == .following, !isUserScrollingActive, !isJumpScrolling {
                pinBottomNow()
            } else {
                tableView.setNeedsLayout()
            }
        }

        hasAppliedOnce = true

        if isInitialForSession || hasPendingInitialPin {
            let generation = sessionChangeGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sessionChangeGeneration == generation else { return }
                self.startInitialBottomReveal()
            }
        }

        execute(policy.handleContentApplied(anchorDelta: 0, makeScrollMetrics(offsetDelta: 0)))
        evaluatePrefetchDirectly()
    }

    func applySnapshotWithPositionRestore(_ snapshot: NSDiffableDataSourceSnapshot<HMChatListSection, HMChatListItem>,
                                          preserveAnchor: Bool,
                                          isInitialOrPin: Bool,
                                          allowImmediateLayout: Bool) {
        if allowImmediateLayout, tableView.bounds.height > 0 {
            tableView.layoutIfNeeded()
        }
        let anchor = (preserveAnchor && allowImmediateLayout) ? capturePositionAnchor() : nil
        isApplyingSnapshot = true

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            dataSource.apply(snapshot, animatingDifferences: false)
            guard allowImmediateLayout, tableView.bounds.width > 0, tableView.bounds.height > 0 else {
                tableView.setNeedsLayout()
                if isInitialOrPin || policy.mode == .following {
                    moveOffset(to: bottomOffsetY())
                }
                return
            }
            tableView.layoutIfNeeded()
            if isInitialOrPin || (policy.mode == .following && !isUserScrollingActive && !isJumpScrolling) {
                pinBottomNow()
            } else if let anchor {
                restorePositionAnchor(anchor)
                tableView.layoutIfNeeded()
                restorePositionAnchor(anchor)
            } else {
                moveOffset(to: clampedContentOffsetY(tableView.contentOffset.y))
            }
            tableView.layoutIfNeeded()
        }
        CATransaction.commit()
        isApplyingSnapshot = false
        // apply/idle reload 期间被自报告记录的新高度 mismatch 在下一个 main.async 重核（isApplyingSnapshot 已复位）。
        if !pendingHeightRecheckItems.isEmpty {
            scheduleHeightRecheck()
        }
    }

    // MARK: - 行高自报告 -> automaticDimension 重核（合并、防循环、非滚动空闲执行）

    func noteReportedRowHeight(_ height: CGFloat, from cell: HMChatHostingCell) {
        guard height > 0.5, let item = cell.representedItem, isViewLoaded else { return }
        guard let indexPath = tableView.indexPath(for: cell),
              indexPath.row < tableView.numberOfRows(inSection: indexPath.section),
              dataSource.itemIdentifier(for: indexPath) == item else { return }

        cell.lastReportedHeight = height
        let tableRowHeight = tableView.rectForRow(at: indexPath).height
        guard abs(tableRowHeight - height) > 0.5 else {
            cell.lastHeightRecheckValue = height
            return
        }
        // 同一报告高度已重核过仍与 rect 不一致：等下一次内容/尺寸变化，避免自触发死循环。
        guard abs(cell.lastHeightRecheckValue - height) > 0.5 else { return }
        pendingHeightRecheckItems.insert(item)
        if !isApplyingSnapshot, !isUpdatingRowHeights {
            scheduleHeightRecheck()
        }
    }

    func scheduleHeightRecheck() {
        guard !heightRecheckScheduled, !pendingHeightRecheckItems.isEmpty else { return }
        heightRecheckScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.heightRecheckScheduled = false
            self.performPendingHeightRechecks()
        }
    }

    func performPendingHeightRechecks() {
        guard isViewLoaded, !pendingHeightRecheckItems.isEmpty else { return }
        if isApplyingSnapshot || isUpdatingRowHeights {
            scheduleHeightRecheckRetry(delayMs: 120)
            return
        }
        if isUserScrollingActive || tableView.isTracking || isJumpScrolling
            || isProgrammaticScrollAnimating || pendingConfiguration != nil {
            scheduleHeightRecheckRetry(delayMs: 180)
            return
        }
        let now = CACurrentMediaTime()
        let minInterval: CFTimeInterval = 0.08
        if now - lastHeightRecheckAt < minInterval {
            scheduleHeightRecheckRetry(delayMs: Int((minInterval - (now - lastHeightRecheckAt)) * 1000) + 20)
            return
        }

        // 只处理当前 table 高度仍与 cell 自报告高度不一致的项；已对齐的项直接记录已核值并丢弃。
        // 记录即写 lastHeightRecheckValue：apply 期间 reporter 同高度回调直接被防重守卫挡下，不会自触发循环。
        var targetItems: [HMChatListItem] = []
        var attemptedHeights: [HMChatListItem: CGFloat] = [:]
        for item in lastAppliedItems where pendingHeightRecheckItems.contains(item) {
            guard let indexPath = dataSource.indexPath(for: item),
                  indexPath.section < tableView.numberOfSections,
                  indexPath.row < tableView.numberOfRows(inSection: indexPath.section) else { continue }
            let cell = tableView.cellForRow(at: indexPath) as? HMChatHostingCell
            let reported = cell?.lastReportedHeight ?? 0
            guard reported > 0.5, abs(tableView.rectForRow(at: indexPath).height - reported) > 0.5 else {
                cell?.lastHeightRecheckValue = reported
                continue
            }
            targetItems.append(item)
            attemptedHeights[item] = reported
            cell?.lastHeightRecheckValue = reported
        }
        pendingHeightRecheckItems.removeAll()
        guard !targetItems.isEmpty else { return }

        var snapshot = dataSource.snapshot()
        let existing = targetItems.filter { snapshot.indexOfItem($0) != nil }
        guard !existing.isEmpty else { return }
        snapshot.reconfigureItems(existing)
        lastHeightRecheckAt = now

        // diffable dataSource 禁止直接调 tableView.reconfigureRows（真机 NSAssertion 崩溃）；
        // 与 idle repaint 同走 snapshot.reconfigureItems + apply，由 automaticDimension 重测并保持浏览锚/贴底。
        let preserve = policy.mode == .browsing
        isUpdatingRowHeights = true
        applySnapshotWithPositionRestore(
            snapshot,
            preserveAnchor: preserve,
            isInitialOrPin: false,
            allowImmediateLayout: true
        )
        isUpdatingRowHeights = false

        // reconfigure 若触发 cell 复用/重建报告值：回填本次已核高度记忆，同高度不再触发二次重核。
        for (item, height) in attemptedHeights {
            guard let indexPath = dataSource.indexPath(for: item),
                  let hosted = tableView.cellForRow(at: indexPath) as? HMChatHostingCell else { continue }
            if abs(hosted.lastReportedHeight) < 0.5 {
                hosted.lastReportedHeight = height
            }
            hosted.lastHeightRecheckValue = max(height, hosted.lastReportedHeight)
        }
    }

    func scheduleHeightRecheckRetry(delayMs: Int) {
        guard !heightRecheckRetryScheduled, !pendingHeightRecheckItems.isEmpty else { return }
        heightRecheckRetryScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(max(20, delayMs))) { [weak self] in
            guard let self else { return }
            self.heightRecheckRetryScheduled = false
            self.performPendingHeightRechecks()
        }
    }

    // MARK: - 闲置近屏 reload（修 reconfigure 后偶发旧像素，OpenCode 生产经验；滚动/apply 中禁用）

    func markRecentlyReconfigured(_ items: [HMChatListItem]) {
        guard !items.isEmpty else { return }
        let now = CACurrentMediaTime()
        for item in items {
            recentlyReconfiguredAt[item] = now
        }
        scheduleIdleRepaint()
    }

    func scheduleIdleRepaint(delay: TimeInterval = 0.6) {
        idleRepaintTask?.cancel()
        idleRepaintTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(Int(delay * 1000)))
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.performIdleRepaint()
        }
    }

    func performIdleRepaint() {
        guard isViewLoaded, !isApplyingSnapshot, !isUpdatingRowHeights else { return }
        let now = CACurrentMediaTime()
        guard HMChatScrollPolicy.shouldRunIdleRepaint(
            isUserScrollingActive: isUserScrollingActive || isUserGestureActive,
            isProgrammaticScrollAnimating: isProgrammaticScrollAnimating,
            isJumping: isJumpScrolling,
            hasDeferredApply: pendingConfiguration != nil || tableView.isTracking
        ) else {
            recentlyReconfiguredAt = recentlyReconfiguredAt.mapValues { _ in now }
            if !recentlyReconfiguredAt.isEmpty {
                scheduleIdleRepaint(delay: 0.45)
            }
            return
        }
        recentlyReconfiguredAt = recentlyReconfiguredAt.filter { now - $0.value < 2.0 }
        guard !recentlyReconfiguredAt.isEmpty else { return }

        let viewportInView = tableView.convert(tableView.bounds, to: view)
        let nearRect = viewportInView.insetBy(dx: 0, dy: -viewportInView.height * 0.5)
        var presentTargets: [HMChatListItem] = []
        for (item, _) in recentlyReconfiguredAt {
            guard let indexPath = dataSource.indexPath(for: item) else {
                recentlyReconfiguredAt.removeValue(forKey: item)
                continue
            }
            let frame = tableView.convert(tableView.rectForRow(at: indexPath), to: view)
            guard frame.intersects(nearRect) else { continue }
            if let cell = tableView.cellForRow(at: indexPath), cellIsPresentingSheet(cell) { continue }
            presentTargets.append(item)
        }
        guard !presentTargets.isEmpty else { return }
        for item in presentTargets {
            recentlyReconfiguredAt.removeValue(forKey: item)
        }

        var snapshot = dataSource.snapshot()
        let existing = presentTargets.filter { snapshot.indexOfItem($0) != nil }
        guard !existing.isEmpty else { return }
        snapshot.reloadItems(existing)
        applySnapshotWithPositionRestore(
            snapshot,
            preserveAnchor: policy.mode == .browsing,
            isInitialOrPin: false,
            allowImmediateLayout: true
        )
    }

    func cellIsPresentingSheet(_ cell: UIView) -> Bool {
        var current = cell.next
        while let responder = current {
            if let controller = responder as? UIViewController, controller.presentedViewController != nil {
                return true
            }
            current = responder.next
        }
        return false
    }
}
