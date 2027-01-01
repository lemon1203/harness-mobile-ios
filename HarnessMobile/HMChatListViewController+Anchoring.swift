// 时间线锚定与原子 apply：apply 前捕获阅读行内容坐标，CATransaction 禁动画内 apply + layout + 迭代收敛 contentOffset。
import UIKit

struct HMChatPositionAnchor {
    struct Candidate {
        let item: HMChatListItem
        let oldMinY: CGFloat
    }

    let primary: Candidate?
    let fallbacks: [Candidate]

    /// 解析首个仍在新布局中有 frame 的候选行（primary 被折叠隐藏时自动退到 fallbacks）。
    func resolved(using layoutMinY: (HMChatListItem) -> CGFloat?) -> (item: HMChatListItem, oldMinY: CGFloat, currentMinY: CGFloat)? {
        if let primary, let current = layoutMinY(primary.item) {
            return (primary.item, primary.oldMinY, current)
        }
        for candidate in fallbacks {
            if let current = layoutMinY(candidate.item) {
                return (candidate.item, candidate.oldMinY, current)
            }
        }
        return nil
    }
}

struct HMChatPendingPrependAnchor {
    let item: HMChatListItem
    var minY: CGFloat
    var screenY: CGFloat
    let expiresAt: CFTimeInterval
}

extension HMChatListViewController {

    // MARK: - 坐标与 offset 基础工具（全部走 contentInset 显式控制，.never 不叠加系统安全区）

    func contentOffsetLowerBound() -> CGFloat {
        -collectionView.adjustedContentInset.top
    }

    func bottomOffsetY() -> CGFloat {
        HMChatScrollPolicy.bottomOffsetY(
            contentHeight: collectionView.contentSize.height,
            boundsHeight: collectionView.bounds.height,
            insetBottom: collectionView.adjustedContentInset.bottom,
            insetTop: collectionView.adjustedContentInset.top
        )
    }

    func clampedContentOffsetY(_ proposedY: CGFloat) -> CGFloat {
        let inset = collectionView.adjustedContentInset
        let lower = -inset.top
        let upper = max(lower, collectionView.contentSize.height + inset.bottom - collectionView.bounds.height)
        return min(max(proposedY, lower), upper)
    }

    func moveOffset(to y: CGFloat) {
        guard abs(collectionView.contentOffset.y - y) > 0.01 else { return }
        isMovingOffset = true
        collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: y), animated: false)
        isMovingOffset = false
    }

    /// 前插预补偿目标：不能按旧 contentSize 的 max 夹紧——旧内容即将因前插变高，按旧 max 夹会先跳到旧内容底，
    /// 反而创建一屏无关 cell。下界仍守住顶部 inset，上界交给 apply 后的真实 contentSize 与锚定收敛。
    func preShiftOffsetY(offsetBefore: CGFloat, shift: CGFloat) -> CGFloat {
        max(-collectionView.adjustedContentInset.top, offsetBefore + shift)
    }

    func layoutMinY(forItem item: HMChatListItem) -> CGFloat? {
        guard let indexPath = dataSource.indexPath(for: item) else { return nil }
        return collectionView.collectionViewLayout.layoutAttributesForItem(at: indexPath)?.frame.minY
    }

    // MARK: - 捕获阅读锚（header 下 44pt 阅读行，OpenCode readingStableID 思路）

    func capturePositionAnchor() -> HMChatPositionAnchor? {
        guard collectionView.bounds.width > 0, collectionView.bounds.height > 0 else { return nil }
        let visibleTop = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        let readingTop = visibleTop + 44
        let entries: [(HMChatListItem, CGRect)] = collectionView.indexPathsForVisibleItems.sorted().compactMap { indexPath in
            guard let item = dataSource.itemIdentifier(for: indexPath),
                  let frame = collectionView.collectionViewLayout.layoutAttributesForItem(at: indexPath)?.frame else { return nil }
            return (item, frame)
        }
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

    /// 按内容坐标差把锚行收敛回捕获位置（同一布局事务内多次 layoutIfNeeded，抵消估算高度挂载修正）。
    /// 若上一轮已经对齐（例如前插前预补偿已经命中估计高度），跳过重复 move/layout。
    @discardableResult
    func convergeOffsetPreservingAnchor(_ anchor: HMChatPositionAnchor,
                                        offsetBefore: CGFloat,
                                        maxPasses: Int) -> CGFloat {
        var lastDelta: CGFloat = 0
        for _ in 0..<max(1, maxPasses) {
            guard let resolved = anchor.resolved(using: layoutMinY(forItem:)) else { break }
            let delta = resolved.currentMinY - resolved.oldMinY
            lastDelta = delta
            let target = clampedContentOffsetY(offsetBefore + delta)
            if abs(collectionView.contentOffset.y - target) > 0.01 {
                moveOffset(to: target)
                collectionView.layoutIfNeeded()
            }
            guard let next = anchor.resolved(using: layoutMinY(forItem:)) else { break }
            let nextDelta = next.currentMinY - next.oldMinY
            lastDelta = nextDelta
            if abs(nextDelta - delta) <= 0.5 {
                // 最后一遍按收敛后的 delta 再对齐一次 offset，保证偏移精确。
                let finalTarget = clampedContentOffsetY(offsetBefore + nextDelta)
                if abs(collectionView.contentOffset.y - finalTarget) > 0.01 {
                    moveOffset(to: finalTarget)
                }
                break
            }
        }
        collectionView.layoutIfNeeded()
        return lastDelta
    }

    // MARK: - 原子 apply（非动画 + 禁 CoreAnimation actions + 锚点补偿 + 未改动行复用测量缓存）

    func applyPreservingPosition(_ newSnapshot: NSDiffableDataSourceSnapshot<HMChatListSection, HMChatListItem>,
                                 reconfigured: [HMChatListItem],
                                 reloaded: [HMChatListItem],
                                 isInitialForSession: Bool) {
        let offsetBefore = collectionView.contentOffset.y
        let modeBefore = policy.mode
        let userScrolling = isUserScrollingActive
        let anchor: HMChatPositionAnchor? = (!isInitialForSession && (modeBefore == .browsing || userScrolling))
            ? capturePositionAnchor()
            : nil
        pendingPrependAnchor = nil

        let touched = Set(reconfigured).union(reloaded)
        // 任何未改动的可见行（前插时全部可见旧行）都复用上次 SwiftUI 测量结果，避免 apply 布局时重测。
        let untouchedCells: [HMChatHostingCell] = (!isInitialForSession)
            ? collectionView.visibleCells.compactMap { cell in
                guard let hosted = cell as? HMChatHostingCell,
                      let item = hosted.representedItem, !touched.contains(item) else { return nil }
                return hosted
            }
            : []
        for cell in untouchedCells { cell.reusesMeasurement = true }

        // 前插预补偿：按 layout 的估算行高先把 offset 推到「前插行全部位于视口上方」的位置，
        // 这样首次 layoutIfNeeded 只会复用仍可见的旧 cell（含测量缓存），不会先把新行拉进视口
        // 创建/测量一顿、再被下面的锚定收敛丢回回收池。纯删除 / 无新增前插时为 0。
        let preShift: CGFloat = {
            guard !isInitialForSession, let anchor else { return 0 }
            let newItems = newSnapshot.itemIdentifiers
            var candidates: [HMChatListItem] = []
            if let primary = anchor.primary { candidates.append(primary.item) }
            candidates.append(contentsOf: anchor.fallbacks.map(\.item))
            guard let anchorItem = candidates.first(where: { newItems.contains($0) }) else { return 0 }
            return HMChatScrollPolicy.estimatedPrependShift(
                oldIDs: lastAppliedItems.map(\.swiftIdentity),
                newIDs: newItems.map(\.swiftIdentity),
                anchorID: anchorItem.swiftIdentity
            )
        }()

        isApplyingSnapshot = true
        defer {
            for cell in untouchedCells { cell.reusesMeasurement = false }
            isApplyingSnapshot = false
        }

        var anchorDelta: CGFloat = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            if preShift > 0 {
                // apply 前的第一次布局（若 diffable apply 内部触发）也落在预补偿后的位置。
                moveOffset(to: preShiftOffsetY(offsetBefore: offsetBefore, shift: preShift))
            }
            dataSource.apply(newSnapshot, animatingDifferences: false)
            if preShift > 0 {
                // apply 可能夹紧过 offset：布局前再对齐一次。
                moveOffset(to: preShiftOffsetY(offsetBefore: offsetBefore, shift: preShift))
            }
            guard collectionView.bounds.width > 0, collectionView.bounds.height > 0 else {
                collectionView.setNeedsLayout()
                return
            }
            collectionView.layoutIfNeeded()
            if syncShortContentTopInset() {
                collectionView.layoutIfNeeded()
            }

            if isInitialForSession {
                if policy.mode == .following {
                    pinBottomSynchronously()
                }
            } else if modeBefore == .following, !userScrolling, !isProgrammaticScrollAnimating {
                // 跟随时 UIKit 在增量布局中可能自行夹紧或推移 offset，统一由显式 pin 收尾。
                pinBottomSynchronously()
            } else if let anchor {
                anchorDelta = convergeOffsetPreservingAnchor(anchor, offsetBefore: offsetBefore, maxPasses: 12)
                if let resolved = anchor.resolved(using: layoutMinY(forItem:)),
                   let minY = layoutMinY(forItem: resolved.item) {
                    pendingPrependAnchor = HMChatPendingPrependAnchor(
                        item: resolved.item,
                        minY: minY,
                        screenY: minY - collectionView.contentOffset.y,
                        expiresAt: CACurrentMediaTime() + 0.45
                    )
                }
            } else {
                moveOffset(to: clampedContentOffsetY(offsetBefore))
                collectionView.layoutIfNeeded()
            }
        }
        CATransaction.commit()

        execute(policy.handleContentApplied(anchorDelta: anchorDelta, makeScrollMetrics(offsetDelta: 0)))
    }

    /// prepend 后 0.45s 内 self-size 二次修正（SwiftUI hosting 异步测量 / 未挂载估算行真实高度落位）继续稳住锚行屏幕位置。
    func stabilizePendingPrependAnchorIfNeeded() {
        guard !isApplyingSnapshot, !isStabilizingPrependAnchor, let pending = pendingPrependAnchor else { return }
        if CACurrentMediaTime() > pending.expiresAt || policy.mode == .following {
            pendingPrependAnchor = nil
            return
        }
        guard layoutMinY(forItem: pending.item) != nil else {
            pendingPrependAnchor = nil
            return
        }
        // 只在读者真正停稳（无跟踪/拖动/惯性）时做自撑开晚到高度的二次稳定；
        // 读者一旦继续滑动，滚动事件已在 ScrollEngine 里清掉 pending，绝不把 offset 拉回旧屏幕位置。
        guard !isUserScrollingActive, !isUserGestureActive, policy.mode == .browsing else { return }

        isStabilizingPrependAnchor = true
        defer { isStabilizingPrependAnchor = false }
        var current = pending
        UIView.performWithoutAnimation {
            for _ in 0..<4 {
                guard let minY = layoutMinY(forItem: current.item) else { break }
                let delta = (minY - collectionView.contentOffset.y) - current.screenY
                if abs(delta) <= 0.5 { break }
                let proposed = collectionView.contentOffset.y + delta
                let target = clampedContentOffsetY(proposed)
                moveOffset(to: target)
                collectionView.layoutIfNeeded()
                if abs(target - proposed) > 0.5 {
                    // 撞到顶部/底部边界：接受夹紧结果并重置屏幕基线，避免残差无限累加。
                    if let adjustedMinY = layoutMinY(forItem: current.item) {
                        current.screenY = adjustedMinY - collectionView.contentOffset.y
                    }
                    break
                }
            }
        }
        current.minY = layoutMinY(forItem: current.item) ?? current.minY
        pendingPrependAnchor = current
    }
}
