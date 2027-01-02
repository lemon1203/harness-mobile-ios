import Foundation

// HMNativeTimelineGeometry.swift — 原生固定高度时间线的唯一几何账本（纯 Foundation/CoreGraphics，零 UIKit/SwiftUI）。
// 约定与 HMChatListViewController 保持一致：items 为显示序 newest→oldest（index 0 视觉最底），
// rowHeight 已含 topGap，heightForRowAt 直接返回 heights[indexPath.row]，绝不用 automaticDimension。
// 本文件可直接编入 unhosted HarnessMobileTests 做数值镜像验证。

enum HMNativeFollowMode: Equatable {
    case following
    case browsing
}

/// 行高缓存 key：内容指纹 + 字号档位 bitPattern + 内容列宽 bitPattern + 展开态指纹。
/// 注意：打字机揭示进度（revealedCharacters）绝不进入全文布局/内容 key；
/// 行显示高度由控制器按已揭示行前缀投影（跨行才提交高度，同一行只裁剪）。
struct HMNativeHeightKey: Hashable {
    let contentFingerprint: String
    let fontScaleBits: UInt64
    let widthBits: UInt64
    let expansionFingerprint: String
    let layoutVersion: Int

    init(contentFingerprint: String, fontScale: CGFloat, width: CGFloat,
         expansionFingerprint: String, layoutVersion: Int = 1) {
        self.contentFingerprint = contentFingerprint
        self.fontScaleBits = Double(fontScale).bitPattern
        self.widthBits = Double(width).bitPattern
        self.expansionFingerprint = expansionFingerprint
        self.layoutVersion = layoutVersion
    }

    var cacheKey: String {
        "\(layoutVersion)|\(fontScaleBits)|\(widthBits)|\(expansionFingerprint.hashValue)|\(expansionFingerprint)|\(contentFingerprint)"
    }
}

/// 线程安全固定行高缓存（后台预计算写入，主线程 heightForRowAt O(1) 读取）。
final class HMNativeHeightCache: @unchecked Sendable {
    private let cache = NSCache<NSString, NSNumber>()
    private let lock = NSLock()
    private var lruOrder: [String] = []
    private let capacity: Int

    init(capacity: Int = 2048) {
        self.capacity = max(64, capacity)
        cache.countLimit = self.capacity
    }

    func height(for key: HMNativeHeightKey) -> CGFloat? {
        let raw = key.cacheKey as NSString
        guard let number = cache.object(forKey: raw) else { return nil }
        return CGFloat(truncating: number)
    }

    func insert(height: CGFloat, for key: HMNativeHeightKey) {
        let raw = key.cacheKey
        cache.setObject(NSNumber(value: Double(height)), forKey: raw as NSString, cost: 16)
        lock.lock()
        lruOrder.removeAll { $0 == raw }
        lruOrder.append(raw)
        if lruOrder.count > capacity {
            let evictCount = lruOrder.count - capacity
            for victim in lruOrder.prefix(evictCount) {
                cache.removeObject(forKey: victim as NSString)
            }
            lruOrder.removeFirst(evictCount)
        }
        lock.unlock()
    }

    func removeAll() {
        cache.removeAllObjects()
        lock.lock()
        lruOrder.removeAll()
        lock.unlock()
    }
}

/// 不可变行高几何快照：行 i 占据 table 本地坐标 y ∈ [prefixHeights[i], prefixHeights[i+1]]。
/// 在 scaleY:-1 翻转下，row 0 在视觉最底，row i 的视觉顶边对应本地 y = prefixHeights[i+1]。
struct HMNativeTimelineGeometry: Equatable {
    let items: [HMNativeRowID]
    let heights: [CGFloat]
    /// count + 1 个前缀和，prefixHeights[0] == 0。
    let prefixHeights: [CGFloat]
    let indexByID: [HMNativeRowID: Int]

    init(items: [HMNativeRowID], heights: [CGFloat]) {
        let count = min(items.count, heights.count)
        let safeItems = Array(items.prefix(count))
        let safeHeights = Array(heights.prefix(count)).map { max(0, $0) }
        var prefix: [CGFloat] = [0]
        prefix.reserveCapacity(safeItems.count + 1)
        for h in safeHeights {
            prefix.append((prefix.last ?? 0) + h)
        }
        var map: [HMNativeRowID: Int] = [:]
        map.reserveCapacity(safeItems.count)
        for (idx, id) in safeItems.enumerated() where map[id] == nil {
            map[id] = idx
        }
        self.items = safeItems
        self.heights = safeHeights
        self.prefixHeights = prefix
        self.indexByID = map
    }

    static let empty = HMNativeTimelineGeometry(items: [], heights: [])

    var totalHeight: CGFloat { prefixHeights.last ?? 0 }
    var isEmpty: Bool { items.isEmpty }

    func height(at row: Int) -> CGFloat {
        guard heights.indices.contains(row) else { return 0 }
        return heights[row]
    }

    func index(of id: HMNativeRowID) -> Int? { indexByID[id] }

    /// row 的视觉顶边在 table 本地坐标中的 y（翻转坐标下对应 convert(rectForRow).maxY 一侧的本地边界）。
    func localTopBoundary(ofRow row: Int) -> CGFloat {
        guard row >= 0, row < items.count else { return 0 }
        return prefixHeights[row + 1]
    }

    /// 本地 y → 在 offsetY 下的屏幕视觉 y（与 HMChatTimelinePolicy.swift:497 convertedY = offsetY + C - localY 同构；C 为常量抵消项）。
    static func screenY(offsetY: CGFloat, constantC: CGFloat, localY: CGFloat) -> CGFloat {
        offsetY + constantC - localY
    }
}

enum HMNativeGeometryDeltaKind: Equatable {
    case initial
    case structural(anchorRowInNew: Int?)
    case heightsOnly(changedRows: [Int])
    case insetsOnly
}

struct HMNativeGeometryTransactionPlan {
    let kind: HMNativeGeometryDeltaKind
    let newGeometry: HMNativeTimelineGeometry
    /// 若本次事务需要写 contentOffset，给出精确目标值；nil 表示保持当前 offset 不动。
    let proposedOffsetY: CGFloat?
    /// 纯浏览补偿时的 offset 增量（targetOffset - oldOffset），便于动画/无动画写入审计。
    let offsetCompensationDelta: CGFloat
}

/// 纯函数测试/镜像辅助工具（非线上行高/offset 第二事实源）：
/// - 线上行高唯一事实源 = HMNativeTimelineTableController.geometry（heightForRowAt/estimated 直接读它）；
/// - 线上 maxOffset 的「短内容单页收敛」与 bounds H 变化补偿由 controller 内部实现（本 planner.plan 的简化
///   clampedOffset/maxOffsetY 仅供纯逻辑数值镜像测试使用，线上代码不调用 planner.plan）；
/// - bottomOffsetY / clampedOffset 基础边界公式与 controller 一致，controller 直接复用 bottomOffsetY。
/// 保留 `plan(old:...)` 入口签名仅为兼容 native_timeline_replay.py 的源码不变量检查。
enum HMNativeGeometryTransactionPlanner {
    static func bottomOffsetY(insetTop: CGFloat) -> CGFloat {
        -max(0, insetTop) - 1
    }

    static func maxOffsetY(contentHeight: CGFloat, boundsHeight: CGFloat,
                           insetTop: CGFloat, insetBottom: CGFloat) -> CGFloat {
        max(bottomOffsetY(insetTop: insetTop), contentHeight + insetBottom - boundsHeight)
    }

    static func clampedOffset(_ proposed: CGFloat, contentHeight: CGFloat, boundsHeight: CGFloat,
                              insetTop: CGFloat, insetBottom: CGFloat) -> CGFloat {
        let lower = bottomOffsetY(insetTop: insetTop)
        let upper = maxOffsetY(contentHeight: contentHeight, boundsHeight: boundsHeight,
                               insetTop: insetTop, insetBottom: insetBottom)
        return min(max(proposed, lower), max(lower, upper))
    }

    /// 给定旧/新账本与锚定行（视觉阅读行在旧 items 中的 row index），计算让该行屏幕位置不变的 offset。
    /// 推导：screenMinY = offset + C - prefixHeights[row+1]。
    /// 若 row 上方（index >= row+1）的行高变了，prefixHeights[row+1] 不变，无需补偿；
    /// 若 row 自身或 row 下方（index <= row）的行高变了（如流式尾行 index 0 增高 dH），
    /// 则 ΔprefixTop = newPrefix[row+1] - oldPrefix[row+1]，补偿后 newOffset = oldOffset + ΔprefixTop 使 screenMinY 严格不变。
    static func compensatedOffset(old: HMNativeTimelineGeometry,
                                  new: HMNativeTimelineGeometry,
                                  anchorRowInOld: Int,
                                  offsetBefore: CGFloat) -> CGFloat {
        guard old.items.indices.contains(anchorRowInOld) else { return offsetBefore }
        let anchorID = old.items[anchorRowInOld]
        guard let newIndex = new.index(of: anchorID) else { return offsetBefore }
        let oldTop = old.localTopBoundary(ofRow: anchorRowInOld)
        let newTop = new.localTopBoundary(ofRow: newIndex)
        return offsetBefore + (newTop - oldTop)
    }

    /// 统一事务规划：同集合同序 → 原地高度事务（不 reload 不 reconfigure，只 beginUpdates/endUpdates 或直接改 frame）；
    /// 结构变化 → 结构事务（调用方在 main.async + CATransaction 禁动画中提交快照/reloadData），按 following 或阅读锚定 offset。
    static func plan(old: HMNativeTimelineGeometry,
                     newItems: [HMNativeRowID],
                     newHeights: [CGFloat],
                     offsetBefore: CGFloat,
                     contentWidthChanged: Bool,
                     isInitial: Bool,
                     mode: HMNativeFollowMode,
                     anchorRowInOld: Int?,
                     insetTop: CGFloat,
                     insetBottom: CGFloat,
                     boundsHeight: CGFloat) -> HMNativeGeometryTransactionPlan {
        let newGeo = HMNativeTimelineGeometry(items: newItems, heights: newHeights)
        let contentH = newGeo.totalHeight
        func finalizeOffset(_ raw: CGFloat?) -> CGFloat? {
            guard let value = raw else { return nil }
            return clampedOffset(value, contentHeight: contentH, boundsHeight: boundsHeight,
                                 insetTop: insetTop, insetBottom: insetBottom)
        }

        if isInitial || old.isEmpty {
            let target = mode == .following ? bottomOffsetY(insetTop: insetTop) : offsetBefore
            return HMNativeGeometryTransactionPlan(
                kind: .initial, newGeometry: newGeo,
                proposedOffsetY: finalizeOffset(target),
                offsetCompensationDelta: (target - offsetBefore))
        }

        let sameOrder = old.items == newGeo.items
        if sameOrder && !contentWidthChanged {
            var changed: [Int] = []
            for idx in newGeo.heights.indices where abs(old.heights[idx] - newGeo.heights[idx]) > 0.01 {
                changed.append(idx)
            }
            if changed.isEmpty {
                return HMNativeGeometryTransactionPlan(kind: .insetsOnly, newGeometry: newGeo,
                                                       proposedOffsetY: nil, offsetCompensationDelta: 0)
            }
            if mode == .following {
                let target = bottomOffsetY(insetTop: insetTop)
                return HMNativeGeometryTransactionPlan(
                    kind: .heightsOnly(changedRows: changed), newGeometry: newGeo,
                    proposedOffsetY: finalizeOffset(target), offsetCompensationDelta: target - offsetBefore)
            }
            let raw: CGFloat
            if let anchor = anchorRowInOld, old.items.indices.contains(anchor) {
                raw = compensatedOffset(old: old, new: newGeo, anchorRowInOld: anchor, offsetBefore: offsetBefore)
            } else {
                raw = offsetBefore
            }
            let clamped = finalizeOffset(raw) ?? raw
            return HMNativeGeometryTransactionPlan(
                kind: .heightsOnly(changedRows: changed), newGeometry: newGeo,
                proposedOffsetY: abs(clamped - offsetBefore) > 0.01 ? clamped : nil,
                offsetCompensationDelta: clamped - offsetBefore)
        }

        // 结构变化（加载更早 append / 展开收起上下文增删行 / 切会话后重建）：
        // 浏览态优先找仍存在的锚行做精确补偿；找不到则按新 contentHeight 与旧差值兜底（纯尾部 append 时上方不动）。
        if mode == .browsing {
            let raw: CGFloat
            if let anchor = anchorRowInOld, old.items.indices.contains(anchor),
               newGeo.index(of: old.items[anchor]) != nil {
                raw = compensatedOffset(old: old, new: newGeo, anchorRowInOld: anchor, offsetBefore: offsetBefore)
            } else {
                // 纯尾部（index 末尾追加旧历史）append：prefixHeights 对已有行不变，offset 不变天然成立。
                raw = offsetBefore
            }
            let clamped = finalizeOffset(raw) ?? raw
            let anchorNewIndex = anchorRowInOld.flatMap { old.items.indices.contains($0) ? newGeo.index(of: old.items[$0]) : nil }
            return HMNativeGeometryTransactionPlan(
                kind: .structural(anchorRowInNew: anchorNewIndex), newGeometry: newGeo,
                proposedOffsetY: abs(clamped - offsetBefore) > 0.01 ? clamped : nil,
                offsetCompensationDelta: clamped - offsetBefore)
        }

        let target = bottomOffsetY(insetTop: insetTop)
        return HMNativeGeometryTransactionPlan(
            kind: .structural(anchorRowInNew: nil), newGeometry: newGeo,
            proposedOffsetY: finalizeOffset(target), offsetCompensationDelta: target - offsetBefore)
    }
}
