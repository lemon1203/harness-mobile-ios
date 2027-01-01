import Foundation

// HMChatTimelinePolicy.swift — build 136 Wave 1-B：UIKit 时间线（HMChatListViewController）的滚动 / 跟随 / 预取 / 锚定
// 纯状态机 + 纯几何公式。Foundation-only（只用 CGFloat / TimeInterval），不 import SwiftUI/UIKit，不依赖
// ChatMessage / ChatMetrics，可直接编入 unhosted HarnessMobileTests 闭包（Wave 3 起替换旧窗口模型）。

/// 时间线滚动策略（值类型，`Equatable` + `Sendable`，默认 `.following`）。
///
/// UIKit 容器持有 `var policy = HMChatScrollPolicy()`；每个滚动 / 停稳 / inset / 内容应用回调构造 `Metrics` 调
/// `handle*`，再按返回的 `[Command]` 执行副作用（贴底 / 请求更早历史 / 下拉指示复位）。策略不持有 offset、
/// 不触碰视图与 Store，测试可直接纯值驱动。
///
/// 语义（沿用 build 123–135 的 ChatBottomFollow / ChatOlderLoadGate，按 UIKit 容器重建）：
/// - `distanceFromBottom = contentHeight + insetBottom - (offsetY + boundsHeight)`；距底 `bottomThreshold`（25pt）
///   内视为底部（负值也算）。
/// - 跟随是用户意图：手指一按住拖动即 `browsing`（`handleDragBegan`，不等越过 25pt）；`browsing` 只在用户向下滚到
///   距底 ≤25pt、停稳在 ≤25pt、回底按钮或跳转落底时恢复 `following`。内容应用 / inset 变化 / 程序化滚动 /
///   `isJumping` 期间的几何变化不改变意图。
/// - `following`：inset 变化、内容应用 → `.pinBottom`（容器无动画贴底）；`browsing`：不贴底，容器用 `anchorDelta`
///   自行补偿锚定（策略不替它算 offset）。
/// - 自动预取更早历史只在 `browsing` 且 `prefetchArmed`（仅真实用户上滑置 true）后生效：距顶
///   `offsetY + insetTop < prefetchLookaheadScreens × boundsHeight`、`canLoadOlder`、非 `isJumping` / 非 `isInitialLanding`、
///   0.35s 节流、空页 1.2s 退避、连续 2 次空页暂停自动、出错即停（等新手势 / 手动重试）；`hasMore == false` 后本会话不再请求。
/// - 下拉手动加载：`pullOverscroll >= manualPullThreshold`（56）且 `canLoadOlder` 且非 `isJumping` →
///   `[.setPullArmed(true), .requestOlderHistory]`；拉回阈值以下 / 停稳 → `[.setPullArmed(false)]`；
///   同一次 `handleScrolled` 最多一个 `.requestOlderHistory`（手动优先于自动）。
struct HMChatScrollPolicy: Equatable, Sendable {
    // MARK: - 纯值类型

    /// 跟随意图：`.following` 贴住最新消息；`.browsing` 用户正在读历史（显示回底按钮）。
    enum Mode: Equatable, Sendable {
        case following
        case browsing
    }

    /// 容器每次回调上报的几何 / 状态快照（不依赖 UIKit 类型；全部字段有默认值，便于测试构造）。
    struct Metrics: Equatable, Sendable {
        /// 当前 contentOffset.y（含 overscroll，可为负）。
        var offsetY: CGFloat
        var contentHeight: CGFloat
        var boundsHeight: CGFloat
        var insetTop: CGFloat
        /// 滚动视图底部 inset（键盘 / composer 浮动列 / Safe Area 合计）。
        var insetBottom: CGFloat
        /// 本次回调相对上一次的 offset 增量（负 = 内容向更早处移动 / 用户上滑）。
        var offsetDelta: CGFloat
        /// 真实用户拖动或惯性滚动中（程序化滚动 / 内容补偿为 false）。
        var isUserScrolling: Bool
        /// 容器认为还可以请求更早历史（请求在途 / 已到最早 / 出错时为 false）。
        var canLoadOlder: Bool
        var isJumping: Bool
        var isInitialLanding: Bool
        /// 容器侧可选的额外武装位（与策略内部 armed 取并集；通常传 `policy.prefetchArmed` 或 false）。
        var prefetchArmed: Bool
        /// 当前时间（秒，单调时钟即可）；用于 0.35s 节流与 1.2s 退避。
        var now: TimeInterval

        init(offsetY: CGFloat = 0,
             contentHeight: CGFloat = 0,
             boundsHeight: CGFloat = 0,
             insetTop: CGFloat = 0,
             insetBottom: CGFloat = 0,
             offsetDelta: CGFloat = 0,
             isUserScrolling: Bool = false,
             canLoadOlder: Bool = true,
             isJumping: Bool = false,
             isInitialLanding: Bool = false,
             prefetchArmed: Bool = false,
             now: TimeInterval = 0) {
            self.offsetY = offsetY
            self.contentHeight = contentHeight
            self.boundsHeight = boundsHeight
            self.insetTop = insetTop
            self.insetBottom = insetBottom
            self.offsetDelta = offsetDelta
            self.isUserScrolling = isUserScrolling
            self.canLoadOlder = canLoadOlder
            self.isJumping = isJumping
            self.isInitialLanding = isInitialLanding
            self.prefetchArmed = prefetchArmed
            self.now = now
        }
    }

    /// 策略输出：容器按顺序执行。
    enum Command: Equatable, Sendable {
        /// 同步跟随意图（驱动回底按钮显隐 / 旧 follow 状态）。
        case setFollowing(Bool)
        /// 无动画贴底：contentOffset.y = `bottomOffsetY(...)`。
        case pinBottom
        /// 可选：拖动开始收起键盘（`handleDragBegan` 当前只返回 `.setFollowing(false)`，容器可自行 resign 或使用本命令）。
        case dismissKeyboard
        /// 请求更早历史（自动预取或下拉手动加载）；容器负责去重并在途时置 `canLoadOlder = false`。
        case requestOlderHistory
        /// 下拉越界指示：true = 已过阈值并触发；false = 回弹 / 松手复位。
        case setPullArmed(Bool)
    }

    /// `topGapForItem` 计算用的纯角色（不引入 ChatMessage）。
    enum ItemRole: Equatable, Sendable {
        case user
        case assistant
        case chrome
    }

    /// 一行消息的间距输入：稳定 id + 角色。chrome（header / 分隔 / 尾部占位）不参与 user 额外 4pt。
    struct GapItem: Equatable, Sendable {
        var id: String
        var role: ItemRole

        init(id: String, role: ItemRole) {
            self.id = id
            self.role = role
        }

        var isUser: Bool { role == .user }
    }

    // MARK: - 阈值常量（蓝图 API：容器用 HMChatScrollPolicy.bottomThreshold 等访问）

    /// 距底 ≤25pt 视为底部（沿用 ChatBottomFollow / build 123–135 语义）。
    static let bottomThreshold: CGFloat = 25
    /// 自动预取触发距离：距内容顶 < 2.2 屏（boundsHeight 倍数）。
    static let prefetchLookaheadScreens: CGFloat = 2.2
    /// compositional layout 的估算行高（新插入、尚未测量的行按此估算；与容器 layout 的 `.estimated` 一致）。
    static let estimatedRowHeight: CGFloat = 120
    /// 两次自动预取请求的最小间隔（秒）。
    static let prefetchMinInterval: TimeInterval = 0.35
    /// 空页 / 出错后的退避（秒）；出错时同时置 `prefetchPaused`。
    static let prefetchEmptyBackoff: TimeInterval = 1.2
    /// 下拉越界触发手动加载更早历史的阈值（pt，沿用 ChatRemotePullOlderModifier 的 56）。
    static let manualPullThreshold: CGFloat = 56
    /// 连续「空页但 hasMore」达到该次数 → 暂停自动预取（防风暴）。
    static let prefetchEmptyPageLimit: Int = 2
    /// 方向判定噪声带：|offsetDelta| ≤ 0.5 视为无方向（亚点抖动）。
    static let directionEpsilon: CGFloat = 0.5
    /// 停稳时负距离阈值：following 且 distance < -0.5 → force 贴底（键盘收起后视口变高 / 内容收缩）。
    static let overshootEpsilon: CGFloat = 0.5

    // MARK: - 状态

    /// 当前跟随意图。
    private(set) var mode: Mode = .following
    /// 下拉已过阈值、等待回弹 / 松手复位。
    private(set) var pullArmed = false
    /// 本次浏览中已由真实用户上滑武装预取（仅 `handleScrolled` 的真实上滑或 `noteUserScrolledUp()` 置 true）。
    private(set) var prefetchArmed = false
    /// 最近一次请求更早历史的开始时间（节流基准）。
    private(set) var lastPrefetchAt: TimeInterval = 0
    /// 下一次自动预取最早允许时间（节流 / 空页退避）。
    private(set) var nextPrefetchAllowedAt: TimeInterval = 0
    /// 连续「空页但 hasMore」次数（达到 `prefetchEmptyPageLimit` 暂停自动预取）。
    private(set) var emptyStreak = 0
    /// 自动预取暂停：出错或连续空页后为 true；`handleDragBegan` / `noteManualPrefetchRetry` / `resetForSessionChange` 解除。
    private(set) var prefetchPaused = false
    /// 已确认到达最早（`notePrefetchCompleted(hasMore: false)`）：本会话不再请求更早历史。
    private(set) var reachedOldest = false

    /// 回底按钮显隐（旧 `!followBottom`：following 隐、browsing 显）。
    var showsJumpButton: Bool { mode == .browsing }

    /// 自动预取是否处于可触发状态（不看单次 Metrics 的 lookahead / canLoadOlder；容器或测试可轻量观察）。
    var canAutoPrefetch: Bool {
        (mode == .browsing && prefetchArmed && !prefetchPaused && !reachedOldest
            && emptyStreak < Self.prefetchEmptyPageLimit)
    }

    /// 全部取默认阈值与 following 状态。
    init() {}

    // MARK: - 渲染回调（mutating，返回命令）

    /// 手指开始拖动（scrollViewWillBeginDragging）：立即退出跟随（不看 25pt），并开启一次新的浏览手势。
    /// 新拖动清空页计数与错误 / 空页暂停（用户重新上滑 = 手动重试信号；0.35s / 1.2s 节流与退避仍生效）。
    /// 返回 `[.setFollowing(false)]`；键盘收起由容器自行 resign（或按需使用 `.dismissKeyboard`）。
    @discardableResult
    mutating func handleDragBegan(_ m: Metrics) -> [Command] {
        mode = .browsing
        pullArmed = false
        emptyStreak = 0
        prefetchPaused = false
        return [.setFollowing(false)]
    }

    /// 滚动中（scrollViewDidScroll / 惯性每帧）：模式切换、下拉手动加载、自动预取。
    /// `pullOverscroll` = 顶部越界距离（`max(0, -(offsetY + insetTop))`），非下拉时为 0。
    @discardableResult
    mutating func handleScrolled(_ m: Metrics, pullOverscroll: CGFloat = 0) -> [Command] {
        var commands: [Command] = []
        let distance = Self.distanceFromBottom(m)
        let upward = m.offsetDelta < -Self.directionEpsilon
        let downward = m.offsetDelta > Self.directionEpsilon

        // 1) 真实用户上滑：武装预取；following 下越过 25pt 才退出跟随（拖动首帧已由 handleDragBegan 退出）。
        //    错误 / 空页暂停期间不武装（等新手势或手动重试），已到最早后也不再武装。
        if !m.isJumping, m.isUserScrolling, upward {
            if !prefetchPaused, !reachedOldest {
                prefetchArmed = true
            }
            if mode == .following, distance > Self.bottomThreshold {
                mode = .browsing
                commands.append(.setFollowing(false))
            }
        }

        // 2) 浏览中用户向下滚回真正的底部：恢复跟随（不在此处硬 pin，交给惯性自然结束/停稳收口，
        //    避免向下惯性被一帧 offset 写入打断；对齐旧 ChatBottomFollow 只置 atBottom=true 的语义）。
        if !m.isJumping, mode == .browsing, downward, distance <= Self.bottomThreshold {
            mode = .following
            prefetchArmed = false
            if pullArmed {
                pullArmed = false
                commands.append(.setPullArmed(false))
            }
            commands.append(.setFollowing(true))
            return commands
        }

        // 3) 下拉越界手动加载（一次下拉只触发一次；拉回阈值以下复位）。
        //    触发只看调用方上报的 pullOverscroll；复位则要求「上报值」与「offset 真实越界距离」都低于阈值：
        //    容器在预取完成后的评估调用会传 pullOverscroll: 0（offset 仍可处于越界中），不能据此提前复位下拉指示。
        let topDistance = m.offsetY + m.insetTop
        let actualOverscroll = max(0, -topDistance)
        let pullAllowed = m.canLoadOlder && !m.isJumping
        if pullOverscroll >= Self.manualPullThreshold, pullAllowed {
            if !pullArmed {
                pullArmed = true
                commands.append(.setPullArmed(true))
                commands.append(.requestOlderHistory)
                notePrefetchStarted(now: m.now)
            }
        } else if pullArmed, pullOverscroll < Self.manualPullThreshold, actualOverscroll < Self.manualPullThreshold {
            pullArmed = false
            commands.append(.setPullArmed(false))
        }

        // 4) 自动续页：本次调用若已发手动请求则不重复（一次调用最多一个 requestOlderHistory）。
        if !commands.contains(.requestOlderHistory), let request = takePrefetchCommand(m) {
            commands.append(request)
        }
        return commands
    }

    /// 手势 / 惯性停稳（scrollViewDidEndDragging 无惯性 / scrollViewDidEndDecelerating）：按 25pt 语义收口。
    /// - `browsing` 且 distance ≤ 25 → `following` + `.setFollowing(true)` + `.pinBottom`；
    /// - `following` 且 distance < -0.5 → `.pinBottom`（键盘收起视口变高 / 内容收缩）；
    /// - `following` 且 distance ≥ -0.5 → 不改模式（distance > 25 也不强拉，等待 inset / 内容回调或用户动作）；
    /// - `browsing` 且仍在历史中 → 若已 armed 且静止在顶部 2.2 屏内则自动续页（不要求还在手势）。
    /// - `isJumping` 期间整个回调短路（跳转位置由容器接管，`noteJumpEnded` 收口）。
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

        // following：停稳在底部（含小幅回弹）保持；只有负距离才 force 贴底。
        prefetchArmed = false
        if distance < -Self.overshootEpsilon {
            commands.append(.pinBottom)
        }
        return commands
    }

    /// 底部 inset 变化（键盘 / composer 浮动列 / Safe Area；scrollViewDidChangeAdjustedContentInset）。
    /// `following` → `.pinBottom`（内容底被 inset 顶起或让出更多空间）；`browsing` → 不动 offset（保持阅读位置）。
    /// `m` 当前不参与判定（保留签名供容器统一传参）。
    @discardableResult
    mutating func handleInsetChanged(oldBottom: CGFloat,
                                     newBottom: CGFloat,
                                     _ m: Metrics = Metrics()) -> [Command] {
        guard mode == .following else { return [] }
        return [.pinBottom]
    }

    /// 内容已应用（snapshot apply / 行高变化 / prepend 完成后的布局事务末尾）。
    /// `following` → `.pinBottom`；`browsing` → `[]`，容器用 `anchorDelta`（锚行屏幕 y 残差）自行补偿 offset。
    /// 本方法不武装预取、不改模式；预取由 `handleScrolled` / `handleSettled` 或完成回调后的下一次检查触发。
    @discardableResult
    mutating func handleContentApplied(anchorDelta: CGFloat,
                                        _ m: Metrics = Metrics()) -> [Command] {
        guard mode == .following else { return [] }
        return [.pinBottom]
    }

    /// 回底按钮：显式恢复跟随并贴底；清下拉 / 预取武装（用户可再次上滑重新进入 browsing）。
    /// 返回固定 `[.setFollowing(true), .pinBottom]`（`pullArmed` 仅静默清零）。
    @discardableResult
    mutating func resumeFollowFromButton(_ m: Metrics) -> [Command] {
        mode = .following
        pullArmed = false
        prefetchArmed = false
        return [.setFollowing(true), .pinBottom]
    }

    /// 切会话 / 新建会话：彻底复位（跟随、清武装、清节流 / 退避 / 暂停 / 到最早标记）。
    /// 容器同时清空并重建列表。返回 `[.setFollowing(true), .setPullArmed(false)]`。
    @discardableResult
    mutating func resetForSessionChange() -> [Command] {
        mode = .following
        pullArmed = false
        prefetchArmed = false
        lastPrefetchAt = 0
        nextPrefetchAllowedAt = 0
        emptyStreak = 0
        prefetchPaused = false
        reachedOldest = false
        return [.setFollowing(true), .setPullArmed(false)]
    }

    // MARK: - 预取记账

    /// 请求更早历史已发出（自动或手动）：记节流基准（`next = now + 0.35`）。
    /// 策略自己在发出 `.requestOlderHistory` 时已代为调用（自动与下拉两条路径）；容器可再调一次（幂等）。
    mutating func notePrefetchStarted(now: TimeInterval) {
        lastPrefetchAt = now
        nextPrefetchAllowedAt = now + Self.prefetchMinInterval
    }

    /// 请求更早历史返回（容器在完成回调里调用）：
    /// - `hasError` → 暂停自动预取、清武装、退避 1.2s（清空页计数）；等新手势真实上滑 / 手动重试 / reset。
    /// - `hasMore == false` → 到达最早：`reachedOldest = true`、清武装，本会话不再请求。
    /// - 成功新增行（`addedRows == true`）→ `emptyStreak = 0`，解除暂停（保留武装，可连续续页）。
    /// - 空页但 `hasMore == true` → `emptyStreak += 1`、退避 1.2s；连续达到 `prefetchEmptyPageLimit`（2）→ 暂停自动并清武装。
    mutating func notePrefetchCompleted(addedRows: Bool, hasError: Bool, hasMore: Bool, now: TimeInterval) {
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

    // MARK: - 容器便捷输入

    /// 真实用户向更早内容滚动（容器检测到 `offsetDelta < -0.5` 且拖动 / 惯性中时调用；等价 `handleScrolled` 内建武装）。
    /// 不解除错误 / 空页暂停，也不改变模式（那由 `handleDragBegan` / `noteManualPrefetchRetry` / `handleScrolled` 负责）。
    mutating func noteUserScrolledUp() {
        guard !prefetchPaused, !reachedOldest else { return }
        prefetchArmed = true
    }

    /// 轮次跳转开始：程序化定位不算用户上滑 → 进入 `browsing`、清预取 / 下拉武装。返回 `[.setFollowing(false)]`。
    @discardableResult
    mutating func noteJumpStarted() -> [Command] {
        mode = .browsing
        prefetchArmed = false
        pullArmed = false
        return [.setFollowing(false)]
    }

    /// 轮次跳转结束：`atBottom`（落点距底 ≤25pt）才恢复 `following` 并贴底，返回 `[.setFollowing(true), .pinBottom]`；
    /// 落在历史中保持 `browsing` 并返回 `[]`（交给后续滚动 / 停稳回调）。
    @discardableResult
    mutating func noteJumpEnded(atBottom: Bool) -> [Command] {
        guard atBottom else { return [] }
        mode = .following
        prefetchArmed = false
        return [.setFollowing(true), .pinBottom]
    }

    /// 手动重试更早历史（错误卡 / 重试按钮）：解除暂停、空页计数与「已到最早」结论，重新武装，并立即放行节流窗口
    /// （`nextPrefetchAllowedAt` 不晚于 `now`）——下一拍 `handleScrolled` / `handleSettled` 即可触发。
    /// 容器应只在可加载（`hasMoreHistory`）时提供重试入口。
    mutating func noteManualPrefetchRetry(now: TimeInterval) {
        prefetchPaused = false
        emptyStreak = 0
        reachedOldest = false
        prefetchArmed = true
        if nextPrefetchAllowedAt > now {
            nextPrefetchAllowedAt = now
        }
    }

    /// 同一会话内历史数据被重新装载（刷新 / resync 后可能重新出现更早页）：解除「已到最早」、暂停、空页计数与退避。
    /// 保留模式，不武装预取（程序化刷新不算用户上滑；用户随后真实上滑会重新武装）；容器在重新装载历史后调用。
    mutating func noteHistoryReloaded() {
        reachedOldest = false
        prefetchPaused = false
        emptyStreak = 0
        nextPrefetchAllowedAt = 0
    }

    // MARK: - 自动预取判定（内部）

    /// 自动续页：全部条件满足才返回 `.requestOlderHistory` 并记账（`now + 0.35`）；一次调用最多取一次。
    private mutating func takePrefetchCommand(_ m: Metrics) -> Command? {
        guard mode == .browsing, prefetchArmed || m.prefetchArmed else { return nil }
        guard !prefetchPaused, !reachedOldest, emptyStreak < Self.prefetchEmptyPageLimit else { return nil }
        guard m.canLoadOlder, !m.isJumping, !m.isInitialLanding else { return nil }
        guard m.boundsHeight > 0, m.now >= nextPrefetchAllowedAt else { return nil }
        guard m.offsetY + m.insetTop < Self.prefetchLookaheadScreens * m.boundsHeight else { return nil }
        notePrefetchStarted(now: m.now)
        return Command.requestOlderHistory
    }

    // MARK: - 纯几何（static，不依赖策略状态）

    /// 前插预补偿位移（纯函数）：阅读锚之前、本次新增的 item 按 `estimatedRowHeight` 累加。
    /// 容器在 diffable apply 前先把 contentOffset 加上该位移，使尚未测量的前插行在首次布局时
    /// 就落在视口上方，而不是落进视口被创建/测量、随后又被锚定补偿丢弃。
    /// - oldIDs/newIDs：apply 前后有序 item 的稳定 id（`HMChatListItem.swiftIdentity`）
    /// - anchorID：apply 后仍在列表中的阅读锚 id；nil / 不在新列表中 / 已在首位时返回 0
    static func estimatedPrependShift(oldIDs: [String],
                                      newIDs: [String],
                                      anchorID: String?,
                                      estimatedRowHeight: CGFloat = HMChatScrollPolicy.estimatedRowHeight) -> CGFloat {
        guard let anchorID, let anchorIndex = newIDs.firstIndex(of: anchorID) else { return 0 }
        let oldSet = Set(oldIDs)
        var inserted = 0
        for id in newIDs[..<anchorIndex] where !oldSet.contains(id) {
            inserted += 1
        }
        return CGFloat(inserted) * estimatedRowHeight
    }

    /// 距内容底部的距离：0 = 正好贴底；>0 = 在底部上方；<0 = 内容底高于视口底（短内容 / 视口变高 / overscroll）。
    static func distanceFromBottom(_ m: Metrics) -> CGFloat {
        m.contentHeight + m.insetBottom - (m.offsetY + m.boundsHeight)
    }

    /// 贴底时的 contentOffset.y：`contentHeight + insetBottom - boundsHeight`，不低于 `-insetTop`（短内容 / inset 让位）。
    static func bottomOffsetY(contentHeight: CGFloat,
                              boundsHeight: CGFloat,
                              insetBottom: CGFloat,
                              insetTop: CGFloat) -> CGFloat {
        max(-insetTop, contentHeight + insetBottom - boundsHeight)
    }

    /// 顶部 inset 公式：`pinsToBottom` 时把短内容推到底部（顶部留白取
    /// `max(baseTopInset, boundsHeight - insetBottom - contentHeight)`）；否则保持 `baseTopInset`。
    static func shortContentTopInset(contentHeight: CGFloat,
                                     boundsHeight: CGFloat,
                                     insetBottom: CGFloat,
                                     baseTopInset: CGFloat,
                                     pinsToBottom: Bool) -> CGFloat {
        guard pinsToBottom else { return baseTopInset }
        return max(baseTopInset, boundsHeight - insetBottom - contentHeight)
    }

    /// UIKit 时间线底部遮挡高度（contentInset.bottom / bottomObstruction）合成：
    /// 列表忽略 container 底部安全区铺到根容器底，因此遮挡 = 根容器底 − 列顶 = `rootHeight - columnMinYInRoot`
    /// （两者必须来自同一命名坐标空间）。与列高 `columnHeight` 取 max 避免几何回调先后更新时少算；
    /// 旧 `legacyGap` 仅在命名空间几何尚未就绪时作兜底（不混入稳态 max，避免旧 .global 值污染）。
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

    /// 底部 inset（遮挡）变化后的目标 contentOffset.y：
    /// - `isFollowing`：贴底 `bottomOffsetY`；
    /// - 非 following 但改动前距底 `<= bottomThreshold`（近底）：按 inset 增量补偿并夹在 `[-insetTop, bottomOffset]`，
    ///   保证列高增加 Δ 时内容同步上移 Δ，不被新升起的 composer 顶边盖住；
    /// - 阅读历史中（距底 > bottomThreshold）：保持 `oldOffsetY` 不动。
    static func offsetAfterBottomInsetChange(oldOffsetY: CGFloat,
                                             oldInsetBottom: CGFloat,
                                             newInsetBottom: CGFloat,
                                             contentHeight: CGFloat,
                                             boundsHeight: CGFloat,
                                             insetTop: CGFloat,
                                             isFollowing: Bool) -> CGFloat {
        let bottomOffset = bottomOffsetY(contentHeight: contentHeight,
                                         boundsHeight: boundsHeight,
                                         insetBottom: newInsetBottom,
                                         insetTop: insetTop)
        guard boundsHeight > 0 else { return bottomOffset }
        if isFollowing { return bottomOffset }
        let distanceBefore = contentHeight + oldInsetBottom - (oldOffsetY + boundsHeight)
        guard distanceBefore <= bottomThreshold else { return oldOffsetY }
        let proposed = oldOffsetY + (newInsetBottom - oldInsetBottom)
        return min(max(proposed, -insetTop), bottomOffset)
    }

    /// 底部纵向滚动指示条 insets：top 固定 `baseTopInset`（不随短内容 `shortContentTopInset` 放大），
    /// bottom 随底部遮挡；极端横屏/大字号下列高过大时夹紧 bottom，保证轨道至少 `minTrackLength` 不翻转。
    static func verticalScrollIndicatorInsets(baseTopInset: CGFloat,
                                              obstruction: CGFloat,
                                              boundsHeight: CGFloat,
                                              minTrackLength: CGFloat = 80) -> (top: CGFloat, bottom: CGFloat) {
        let top = max(0, baseTopInset)
        let rawBottom = max(0, obstruction)
        guard boundsHeight > 0 else { return (top, rawBottom) }
        let maxBottom = max(0, boundsHeight - top - minTrackLength)
        return (top, min(rawBottom, maxBottom))
    }

    // MARK: - idle repaint 守卫与跨 cell 高度缓存判定（build 138 性能第二批纯函数）

    /// 跨 cell 高度缓存容量上限与裁剪目标（达到上限时一次性按最近使用时间裁到目标值，摊还 O(1)）。
    static let rowHeightCacheMaxEntries: Int = 240
    static let rowHeightCachePruneTarget: Int = 180

    /// idle repaint（600ms 延迟 `reloadItems`）准入：与 `policy.mode` 无关——following 和 browsing 下，
    /// 只要用户拖动/惯性减速、程序化动画滚动、轮次跳转或前插暂挂/锚点稳定进行中就不执行，避免 reload 丢测量缓存并在滚动中写 offset。
    static func shouldRunIdleRepaint(isUserScrollingActive: Bool,
                                     isProgrammaticScrollAnimating: Bool,
                                     isJumping: Bool,
                                     hasPendingPrepend: Bool = false) -> Bool {
        !isUserScrollingActive
            && !isProgrammaticScrollAnimating
            && !isJumping
            && !hasPendingPrepend
    }

    /// 跨 cell 高度缓存命中条件（纯值判定，token 比较由调用方完成后传入）：
    /// 宽度差 < 0.5pt、布局 epoch 完全一致、内容 diffToken 等价、topGap 一致。
    static func shouldReuseCachedRowHeight(entryWidth: CGFloat,
                                           offeredWidth: CGFloat,
                                           entryEpoch: String,
                                           currentEpoch: String,
                                           tokenMatches: Bool,
                                           topGapMatches: Bool) -> Bool {
        guard tokenMatches, topGapMatches else { return false }
        guard offeredWidth > 0, abs(entryWidth - offeredWidth) < 0.5 else { return false }
        return entryEpoch == currentEpoch
    }

    /// 跳转到目标行的 contentOffset.y：让目标行顶部落在 header 下方约 `headroom`（默认 10pt），不高于内容最顶 `-insetTop`。
    /// 等价旧 `applyRemoteAnchorScroll` 的 `max(-insetTop, frameMinY - (topContentInset + 10))`。
    static func jumpOffsetY(frameMinY: CGFloat,
                            topContentInset: CGFloat,
                            insetTop: CGFloat,
                            headroom: CGFloat = 10) -> CGFloat {
        max(-insetTop, frameMinY - (topContentInset + headroom))
    }

    /// 行顶部间距（旧 `timelineRowGaps` 的 top 部分在 UIKit 列表里的等价公式）：
    /// 第 0 项为 0；其后 `flowGap(16) + prevBottomExtra + curTopExtra`。
    /// - prevBottomExtra：前一行是 user 且前一行不是最后可见行（`previous.id != lastUserID`）→ `userExtra`（4）；
    /// - curTopExtra：当前行是 user 且当前行不是首个可见行（`current.id != firstUserID`）→ `userExtra`（4）。
    ///
    /// `firstUserID` / `lastUserID` 是**可见行首 / 末行的 id**（等价旧 `timelineRowGaps` 的 firstID / lastID；
    /// 故末条 user 与其后 assistant 回复之间仍是 20pt）；nil 时按 `items.first` / `items.last` 推导。
    /// 越界 / 空数组 / 第 0 项返回 0。chrome 行按非 user 处理。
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
}
