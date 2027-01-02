import Foundation

// HMChatTimelinePolicy.swift — build 140：flipped（scaleY:-1）UITableView 时间线的滚动 / 跟随 / 预取 / 跳转纯状态机与纯几何。
// Foundation-only（只用 CGFloat / TimeInterval），不 import SwiftUI/UIKit，可直接编入 unhosted HarnessMobileTests。
//
// flipped 坐标约定（与容器一一对应）：
// - tableView.transform = scaleY:-1，cell.contentView 反向 scaleY:-1；数据源 items 为 newest→oldest。
// - UIKit `contentInset.top` = `bottomObstruction`（视觉底部 composer/键盘遮挡）；`contentInset.bottom` = header + topPadding（视觉顶部）。
// - `offsetY` 越大越靠近视觉顶部（更早历史），越小越靠近视觉底部（最新消息）：
//   统一贴底 offset = `bottomOffsetY(insetTop) = -max(0, insetTop) - 1`（比几何边界 -insetTop 再退 1pt，保证状态栏点按出口）；
//   视觉顶 offset = `maxOffsetY = max(bottomOffsetY, contentHeight + insetBottom - boundsHeight)`。
// - `distanceFromBottom = offsetY - bottomOffsetY(insetTop)`（0 = 精确在统一贴底点，>0 离开底部向历史，<0 底部橡皮筋越界）。
// - `distanceFromTop = maxOffsetY - offsetY`（0 = 到达视觉顶部，负值 = 顶部橡皮筋越界；pullOverscroll = max(0, offsetY - maxOffsetY)）。

struct HMChatScrollPolicy: Equatable, Sendable {
    enum Mode: Equatable, Sendable {
        case following
        case browsing
    }

    /// 容器每次回调上报的几何 / 状态快照（纯值；insetTop/insetBottom 指 UIKit contentInset 的 top/bottom，视觉方向见文件头）。
    struct Metrics: Equatable, Sendable {
        var offsetY: CGFloat
        var contentHeight: CGFloat
        var boundsHeight: CGFloat
        /// UIKit contentInset.top = 视觉底部遮挡（composer / 键盘）。
        var insetTop: CGFloat
        /// UIKit contentInset.bottom = 视觉顶部 header 留白。
        var insetBottom: CGFloat
        /// contentOffset.y 增量：正 = 向视觉顶/更早，负 = 向视觉底/更新。
        var offsetDelta: CGFloat
        /// 手指拖动或惯性减速中。
        var isUserScrolling: Bool
        /// 手指正在屏幕上跟踪（区别于惯性），用于下拉武装。
        var isUserTracking: Bool
        var canLoadOlder: Bool
        /// 手动下拉是否允许尝试补页：默认沿用 canLoadOlder；原生路径在有历史但暂时报错/忙时可单独放行重试。
        var canManualLoadOlder: Bool? = nil
        var isJumping: Bool
        var isInitialLanding: Bool
        var prefetchArmed: Bool
        var now: TimeInterval
        /// 原生方案 B 的当前 effective bottom（已揭示前缀贴底 offset）；nil 保持 141 fallback 的 bottomOffsetY 行为。
        var followBottomOffsetY: CGFloat? = nil

        init(offsetY: CGFloat = 0,
             contentHeight: CGFloat = 0,
             boundsHeight: CGFloat = 0,
             insetTop: CGFloat = 0,
             insetBottom: CGFloat = 0,
             offsetDelta: CGFloat = 0,
             isUserScrolling: Bool = false,
             isUserTracking: Bool = false,
             canLoadOlder: Bool = true,
             canManualLoadOlder: Bool? = nil,
             isJumping: Bool = false,
             isInitialLanding: Bool = false,
             prefetchArmed: Bool = false,
             now: TimeInterval = 0,
             followBottomOffsetY: CGFloat? = nil) {
            self.offsetY = offsetY
            self.contentHeight = contentHeight
            self.boundsHeight = boundsHeight
            self.insetTop = insetTop
            self.insetBottom = insetBottom
            self.offsetDelta = offsetDelta
            self.isUserScrolling = isUserScrolling
            self.isUserTracking = isUserTracking
            self.canLoadOlder = canLoadOlder
            self.canManualLoadOlder = canManualLoadOlder
            self.isJumping = isJumping
            self.isInitialLanding = isInitialLanding
            self.prefetchArmed = prefetchArmed
            self.now = now
            self.followBottomOffsetY = followBottomOffsetY
        }
    }

    enum Command: Equatable, Sendable {
        case setFollowing(Bool)
        case pinBottom
        case dismissKeyboard
        /// 自动预取（容器走单飞 loadOlderHistory 异步任务并记完成退避）。
        case requestOlderHistory
        case setPullArmed(Bool)
        /// 视觉顶部下拉松手（容器调 callbacks.manualLoadOlder，不在此处重复走自动预取闭包）。
        case requestManualPullLoad
    }

    enum ItemRole: Equatable, Sendable {
        case user
        case assistant
        case chrome
    }

    struct GapItem: Equatable, Sendable {
        var id: String
        var role: ItemRole

        init(id: String, role: ItemRole) {
            self.id = id
            self.role = role
        }

        var isUser: Bool { role == .user }
    }

    // MARK: - 阈值常量

    static let bottomThreshold: CGFloat = 25
    /// 按已提交的内容高度预留视觉顶部跑道。短页提交后仍在此范围内就继续补。
    static let prefetchLookaheadScreens: CGFloat = 10
    /// UITableView.estimatedRowHeight（仅首测估算提示，非跨 cell 测量缓存）。
    static let estimatedRowHeight: CGFloat = 120
    /// 两次请求起点的最短间隔，网络与落表耗时均计入。
    static let prefetchMinInterval: TimeInterval = 0.20
    static let prefetchPageLimit = 8
    static let prefetchEmptyBackoff: TimeInterval = 1.2
    static let manualPullThreshold: CGFloat = 56
    static let prefetchEmptyPageLimit: Int = 2
    static let directionEpsilon: CGFloat = 0.5
    static let overshootEpsilon: CGFloat = 0.5

    // MARK: - 状态

    private(set) var mode: Mode = .following
    private(set) var pullArmed = false
    private(set) var prefetchArmed = false
    private(set) var lastPrefetchAt: TimeInterval = 0
    private(set) var nextPrefetchAllowedAt: TimeInterval = 0
    private(set) var completedHistoryPages = 0
    private(set) var emptyStreak = 0
    private(set) var prefetchPaused = false
    private(set) var reachedOldest = false

    var showsJumpButton: Bool { mode == .browsing }

    var canAutoPrefetch: Bool {
        mode == .browsing && !prefetchPaused && !reachedOldest
            && emptyStreak < Self.prefetchEmptyPageLimit && completedHistoryPages < Self.prefetchPageLimit
    }

    init() {}

    // MARK: - 手势与滚动回调

    /// 手指开始拖动：立即退出跟随进入 browsing，并清错误/空页暂停（新手势=重试意愿）；退避时间窗仍生效。
    @discardableResult
    mutating func handleDragBegan(_ m: Metrics) -> [Command] {
        mode = .browsing
        prefetchArmed = false
        completedHistoryPages = 0
        emptyStreak = 0
        prefetchPaused = false
        if pullArmed {
            pullArmed = false
            return [.setFollowing(false), .setPullArmed(false)]
        }
        return [.setFollowing(false)]
    }

    /// 滚动中：following/browsing 阈值切换、顶部下拉 armed（松手才触发 manualLoadOlder）、自动预取。
    @discardableResult
    mutating func handleScrolled(_ m: Metrics, pullOverscroll: CGFloat = 0) -> [Command] {
        guard !m.isJumping else { return [] }
        var commands: [Command] = []
        let distance = Self.distanceFromBottom(m)
        let towardTop = m.offsetDelta > Self.directionEpsilon
        let towardBottom = m.offsetDelta < -Self.directionEpsilon

        if m.isUserScrolling, towardTop {
            if !prefetchPaused, !reachedOldest {
                prefetchArmed = true
            }
            if mode == .following, distance > Self.bottomThreshold {
                mode = .browsing
                commands.append(.setFollowing(false))
            }
        }

        // 浏览中滚回视觉底 25pt 内：恢复 following 意图但不打断当前手势/惯性（不硬 pin）。
        if m.isUserScrolling, mode == .browsing, towardBottom, distance <= Self.bottomThreshold {
            mode = .following
            prefetchArmed = false
            if pullArmed {
                pullArmed = false
                commands.append(.setPullArmed(false))
            }
            commands.append(.setFollowing(true))
            return commands
        }

        let overscroll = max(
            pullOverscroll,
            Self.pullOverscroll(offsetY: m.offsetY, contentHeight: m.contentHeight,
                                boundsHeight: m.boundsHeight, insetTop: m.insetTop, insetBottom: m.insetBottom)
        )
        let pullAllowed = (m.canManualLoadOlder ?? m.canLoadOlder) && m.isUserTracking
        if overscroll >= Self.manualPullThreshold, pullAllowed {
            if !pullArmed {
                pullArmed = true
                commands.append(.setPullArmed(true))
            }
        } else if pullArmed, m.isUserTracking, overscroll < Self.manualPullThreshold {
            pullArmed = false
            commands.append(.setPullArmed(false))
        }

        // 手指仍停在视觉顶越界区（pull 手势中）不触发自动预取，避免与松手 manualLoadOlder 抢跑。
        if !pullArmed, overscroll <= 0, let request = takePrefetchCommand(m) {
            commands.append(request)
        }
        return commands
    }

    /// 手指松开（scrollViewDidEndDragging）：若下拉已 armed，则 disarm 并触发一次 manualLoadOlder。
    @discardableResult
    mutating func handlePullReleased(now: TimeInterval) -> [Command] {
        guard pullArmed else { return [] }
        pullArmed = false
        // 避免 store 尚未把 isLoading 写入 config 前同一拍又触发自动预取。
        noteManualPrefetchRetry(now: now)
        notePrefetchStarted(now: now)
        return [.setPullArmed(false), .requestManualPullLoad]
    }

    /// 手势 / 惯性停稳：收口跟随意图、下拉状态与近顶自动续页。
    @discardableResult
    mutating func handleSettled(_ m: Metrics) -> [Command] {
        guard !m.isJumping else { return [] }
        var commands: [Command] = []
        if pullArmed {
            pullArmed = false
            commands.append(.setPullArmed(false))
        }
        let distance = Self.distanceFromBottom(m)
        if mode == .browsing {
            if distance <= Self.bottomThreshold {
                mode = .following
                prefetchArmed = false
                commands.append(.setFollowing(true))
                commands.append(.pinBottom)
                return commands
            }
            if let request = takePrefetchCommand(m) {
                commands.append(request)
            }
            return commands
        }

        prefetchArmed = false
        if abs(distance) > Self.overshootEpsilon {
            commands.append(.pinBottom)
        }
        return commands
    }

    @discardableResult
    mutating func handleInsetChanged(oldInsetTop: CGFloat,
                                     newInsetTop: CGFloat,
                                     _ m: Metrics = Metrics()) -> [Command] {
        guard mode == .following else { return [] }
        return [.pinBottom]
    }

    @discardableResult
    mutating func handleContentApplied(anchorDelta: CGFloat,
                                       _ m: Metrics = Metrics()) -> [Command] {
        guard mode == .following else { return [] }
        return [.pinBottom]
    }

    @discardableResult
    mutating func resumeFollowFromButton(_ m: Metrics) -> [Command] {
        mode = .following
        pullArmed = false
        prefetchArmed = false
        return [.setFollowing(true), .pinBottom]
    }

    @discardableResult
    mutating func resetForSessionChange() -> [Command] {
        mode = .following
        pullArmed = false
        prefetchArmed = false
        lastPrefetchAt = 0
        nextPrefetchAllowedAt = 0
        completedHistoryPages = 0
        emptyStreak = 0
        prefetchPaused = false
        reachedOldest = false
        return [.setFollowing(true), .setPullArmed(false)]
    }

    // MARK: - 预取记账

    mutating func notePrefetchStarted(now: TimeInterval) {
        lastPrefetchAt = now
        nextPrefetchAllowedAt = now + Self.prefetchMinInterval
    }

    mutating func notePrefetchCompleted(addedRows: Bool, hasError: Bool, hasMore: Bool, now: TimeInterval) {
        // 所有入口共用一次手势的预算，滚动、停稳和布局回调均不能绕过续拉上限。
        completedHistoryPages += 1
        if hasError {
            prefetchPaused = true
            prefetchArmed = false
            emptyStreak = 0
            nextPrefetchAllowedAt = now + Self.prefetchEmptyBackoff
            return
        }
        if !hasMore {
            reachedOldest = true
            prefetchArmed = false
            emptyStreak = 0
            nextPrefetchAllowedAt = now
            return
        }
        if addedRows {
            emptyStreak = 0
            prefetchPaused = false
            return
        }
        emptyStreak += 1
        nextPrefetchAllowedAt = now + Self.prefetchEmptyBackoff
        if emptyStreak >= Self.prefetchEmptyPageLimit {
            prefetchPaused = true
            prefetchArmed = false
        }
    }

    mutating func noteUserScrolledTowardTop() {
        guard !prefetchPaused, !reachedOldest else { return }
        prefetchArmed = true
    }

    @discardableResult
    mutating func noteJumpStarted() -> [Command] {
        mode = .browsing
        prefetchArmed = false
        pullArmed = false
        return [.setFollowing(false)]
    }

    @discardableResult
    mutating func noteJumpEnded(atBottom: Bool) -> [Command] {
        guard atBottom else { return [] }
        mode = .following
        prefetchArmed = false
        return [.setFollowing(true), .pinBottom]
    }

    /// 用户拖动打断跳转：退出跳转并保持 browsing（不贴底），返回 `[.setFollowing(false)]`。
    @discardableResult
    mutating func noteJumpInterrupted() -> [Command] {
        mode = .browsing
        prefetchArmed = false
        pullArmed = false
        return [.setFollowing(false)]
    }

    mutating func noteManualPrefetchRetry(now: TimeInterval) {
        completedHistoryPages = 0
        prefetchPaused = false
        emptyStreak = 0
        reachedOldest = false
        prefetchArmed = true
        if nextPrefetchAllowedAt > now {
            nextPrefetchAllowedAt = now
        }
    }

    mutating func noteHistoryReloaded() {
        completedHistoryPages = 0
        reachedOldest = false
        prefetchPaused = false
        emptyStreak = 0
        nextPrefetchAllowedAt = 0
    }

    /// nil 表示当前无需续拉；正数表示只需等完剩余的节流/空页退避时间。
    func prefetchDelay(_ m: Metrics) -> TimeInterval? {
        guard canAutoPrefetch, !pullArmed else { return nil }
        guard m.canLoadOlder, !m.isJumping, !m.isInitialLanding else { return nil }
        guard m.boundsHeight > 0, Self.distanceFromTop(m) >= 0 else { return nil }
        guard Self.distanceFromBottom(m) > Self.bottomThreshold else { return nil }
        guard Self.distanceFromTop(m) <= Self.prefetchLookaheadScreens * m.boundsHeight else { return nil }
        return max(0, nextPrefetchAllowedAt - m.now)
    }

    mutating func takePrefetchCommand(_ m: Metrics) -> Command? {
        guard prefetchDelay(m) == 0 else { return nil }
        notePrefetchStarted(now: m.now)
        return Command.requestOlderHistory
    }

    // MARK: - flipped 纯几何

    static func distanceFromBottom(offsetY: CGFloat, insetTop: CGFloat) -> CGFloat {
        offsetY - bottomOffsetY(insetTop: insetTop)
    }

    static func distanceFromBottom(_ m: Metrics) -> CGFloat {
        m.offsetY - (m.followBottomOffsetY ?? bottomOffsetY(insetTop: m.insetTop))
    }

    static func isAtBottom(offsetY: CGFloat, insetTop: CGFloat, threshold: CGFloat = HMChatScrollPolicy.bottomThreshold) -> Bool {
        distanceFromBottom(offsetY: offsetY, insetTop: insetTop) <= threshold
    }

    /// 统一贴底 contentOffset.y：`-max(0, insetTop) - 1`（insetTop=0→-1，insetTop=100→-101）。
    /// 比几何边界 `-insetTop` 再退 1pt（同 Element X 贴底用 -1 而非 0），避免 UIKit 把 offset 恰等于 -adjustedContentInset.top 视为“已在顶端”而不回调 `scrollViewShouldScrollToTop`。
    static func bottomOffsetY(insetTop: CGFloat) -> CGFloat {
        -max(0, insetTop) - 1
    }

    /// 视觉顶部最大 contentOffset.y（已加载最早处）。短内容时不超过贴底 offset，取贴底值使内容停在底部。
    static func maxOffsetY(contentHeight: CGFloat,
                           boundsHeight: CGFloat,
                           insetTop: CGFloat,
                           insetBottom: CGFloat) -> CGFloat {
        max(bottomOffsetY(insetTop: insetTop), contentHeight + insetBottom - boundsHeight)
    }

    static func maxOffsetY(_ m: Metrics) -> CGFloat {
        maxOffsetY(contentHeight: m.contentHeight, boundsHeight: m.boundsHeight,
                   insetTop: m.insetTop, insetBottom: m.insetBottom)
    }

    static func distanceFromTop(offsetY: CGFloat,
                                contentHeight: CGFloat,
                                boundsHeight: CGFloat,
                                insetTop: CGFloat,
                                insetBottom: CGFloat) -> CGFloat {
        maxOffsetY(contentHeight: contentHeight, boundsHeight: boundsHeight,
                   insetTop: insetTop, insetBottom: insetBottom) - offsetY
    }

    static func distanceFromTop(_ m: Metrics) -> CGFloat {
        maxOffsetY(m) - m.offsetY
    }

    /// 视觉顶部橡皮筋越界距离：`max(0, offsetY - maxOffsetY)`。
    static func pullOverscroll(offsetY: CGFloat,
                               contentHeight: CGFloat,
                               boundsHeight: CGFloat,
                               insetTop: CGFloat,
                               insetBottom: CGFloat) -> CGFloat {
        max(0, offsetY - maxOffsetY(contentHeight: contentHeight, boundsHeight: boundsHeight,
                                    insetTop: insetTop, insetBottom: insetBottom))
    }

    static func clampedOffset(_ proposed: CGFloat,
                              contentHeight: CGFloat,
                              boundsHeight: CGFloat,
                              insetTop: CGFloat,
                              insetBottom: CGFloat) -> CGFloat {
        let lower = bottomOffsetY(insetTop: insetTop)
        let upper = maxOffsetY(contentHeight: contentHeight, boundsHeight: boundsHeight,
                               insetTop: insetTop, insetBottom: insetBottom)
        return min(max(proposed, lower), max(lower, upper))
    }

    /// bottomObstruction（即 table 的 contentInset.top）变化后的 offset：
    /// 贴底 offset = bottomOffsetY(insetTop)，insetTop 增大 Δ 时 offset 减少 Δ（屏幕 y = offset + H - localY，故内容同步上移 Δ 避开 composer）。
    /// following 或原距底 ≤25pt 时保持距底距离并 clamp；阅读历史中段保持原 offset（仅做边界 clamp）。
    static func offsetAfterBottomInsetChange(oldOffsetY: CGFloat,
                                             oldInsetTop: CGFloat,
                                             newInsetTop: CGFloat,
                                             contentHeight: CGFloat,
                                             boundsHeight: CGFloat,
                                             insetBottom: CGFloat,
                                             isFollowing: Bool) -> CGFloat {
        let safeOldInsetTop = max(0, oldInsetTop)
        let safeNewInsetTop = max(0, newInsetTop)
        let distanceBefore = distanceFromBottom(offsetY: oldOffsetY, insetTop: safeOldInsetTop)
        let proposed: CGFloat
        if isFollowing || distanceBefore <= bottomThreshold {
            proposed = bottomOffsetY(insetTop: safeNewInsetTop) + distanceBefore
        } else {
            proposed = oldOffsetY
        }
        return clampedOffset(proposed, contentHeight: contentHeight, boundsHeight: boundsHeight,
                             insetTop: safeNewInsetTop, insetBottom: insetBottom)
    }

    /// 滚动指示条 insets（与 contentInset 同口径：top=bottomObstruction 视觉底，bottom=headerInset 视觉顶），保证最小轨道长度。
    static func verticalScrollIndicatorInsets(bottomObstruction: CGFloat,
                                              headerInset: CGFloat,
                                              boundsHeight: CGFloat,
                                              minTrackLength: CGFloat = 80) -> (top: CGFloat, bottom: CGFloat) {
        let top = max(0, bottomObstruction)
        let bottom = max(0, headerInset)
        guard boundsHeight > 0 else { return (top, bottom) }
        return (min(top, max(0, boundsHeight - bottom - minTrackLength)), bottom)
    }

    /// 被动快照 apply 钟控（保守）：手指 tracking/dragging 绝不 apply；惯性中被动 apply 等停稳，force 可越过惯性但不越过手指。
    static func canApplySnapshot(isTracking: Bool,
                                 isDragging: Bool,
                                 isDecelerating: Bool,
                                 isApplying: Bool,
                                 isJumping: Bool = false,
                                 force: Bool = false) -> Bool {
        if isApplying || isTracking || isDragging { return false }
        if (isDecelerating || isJumping) && !force { return false }
        return true
    }

    /// 纯旧历史 append 分类（newest→oldest 显示序）：去掉 chrome（historyBar）后，旧非 chrome 序列是新序列的前缀。
    /// 用于诊断/纯函数测试；即使纯 append 在惯性中我们也选择保守等停稳。
    static func isPureHistoryAppend(oldIDs: [String], newIDs: [String], chromeIDs: Set<String> = ["hm-history-bar"]) -> Bool {
        let oldCore = oldIDs.filter { !chromeIDs.contains($0) }
        let newCore = newIDs.filter { !chromeIDs.contains($0) }
        guard !oldCore.isEmpty, newCore.count >= oldCore.count else { return false }
        return Array(newCore.prefix(oldCore.count)) == oldCore
    }

    /// 浏览锚恢复：锚行在 view 坐标中的 screenMinY 随 contentOffset 1:1 同向变化（convertedY = offsetY + C - localY），
    /// 因此 apply 后 newScreenMinY 比 oldScreenMinY 大多少，就把 offset 减小多少把内容推回原屏幕位置。
    static func anchorRestoredOffset(offsetBefore: CGFloat,
                                     oldScreenMinY: CGFloat,
                                     newScreenMinY: CGFloat,
                                     contentHeight: CGFloat,
                                     boundsHeight: CGFloat,
                                     insetTop: CGFloat,
                                     insetBottom: CGFloat) -> CGFloat {
        let proposed = offsetBefore - (newScreenMinY - oldScreenMinY)
        return clampedOffset(proposed, contentHeight: contentHeight, boundsHeight: boundsHeight,
                             insetTop: insetTop, insetBottom: insetBottom)
    }

    /// 跳转目标 offset：convertedMinY 是 `tableView.convert(rectForRow, to: view).minY`（视觉顶边在 VC.view 的 y）。
    /// 实测视觉 y 随 offset 增大而增大（dY/dOffset = +1），故 newOffset = currentOffset + (targetScreenY - convertedMinY)。
    static func jumpOffsetY(currentOffset: CGFloat,
                            convertedMinY: CGFloat,
                            topContentInset: CGFloat,
                            contentHeight: CGFloat,
                            boundsHeight: CGFloat,
                            insetTop: CGFloat,
                            insetBottom: CGFloat,
                            headroom: CGFloat = 10) -> CGFloat {
        let proposed = currentOffset + (topContentInset + headroom - convertedMinY)
        return clampedOffset(proposed, contentHeight: contentHeight, boundsHeight: boundsHeight,
                             insetTop: insetTop, insetBottom: insetBottom)
    }

    // MARK: - 其他兼容纯函数（bottomObstruction 供 ChatView；topGapForItem 供 plan 时间序；idle repaint 守卫）

    static func bottomObstruction(rootHeight: CGFloat,
                                  columnMinYInRoot: CGFloat,
                                  columnHeight: CGFloat,
                                  legacyGap: CGFloat = 0) -> CGFloat {
        let heightPart = max(0, columnHeight)
        guard rootHeight > 0.5, columnMinYInRoot >= 0, columnMinYInRoot < rootHeight else {
            return max(heightPart, max(0, legacyGap))
        }
        return max(rootHeight - columnMinYInRoot, heightPart)
    }

    /// 原时间序（oldest→newest）间距公式，签名与语义保持：调用方（plan）先按时间序算好字典再重排 items。
    /// 每个 item 的返回值即其视觉上方间距，flipped cell 直接 `.padding(.top, topGap)`。
    static func topGapForItem(at index: Int,
                              in items: [GapItem],
                              firstUserID: String? = nil,
                              lastUserID: String? = nil,
                              flowGap: CGFloat = 16,
                              userExtra: CGFloat = 4) -> CGFloat {
        guard index > 0, index < items.count else { return 0 }
        let firstID = firstUserID ?? items.first?.id
        let lastID = lastUserID ?? items.last?.id
        let previous = items[index - 1]
        let current = items[index]
        var gap = flowGap
        if previous.isUser, previous.id != lastID {
            gap += userExtra
        }
        if current.isUser, current.id != firstID {
            gap += userExtra
        }
        return gap
    }

    static func shouldRunIdleRepaint(isUserScrollingActive: Bool,
                                     isProgrammaticScrollAnimating: Bool,
                                     isJumping: Bool,
                                     hasDeferredApply: Bool = false) -> Bool {
        !isUserScrollingActive
            && !isProgrammaticScrollAnimating
            && !isJumping
            && !hasDeferredApply
    }
}
