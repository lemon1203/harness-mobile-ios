import Foundation
import UIKit

// HMNativeTimelineTableController.swift — build 142 原生固定高度时间线控制器（纯 UIKit/Foundation，不依赖视图框架/数据层）。
//
// 职责：替换旧 HMChatListViewController 的“表格 + 几何 + 滚动”职责；旧 141 路径保留但不再使用。
// 设计（对应只读设计报告）：
// - 普通 UITableViewDataSource（非快照数据源）：显式 insertRows / reloadRows / reloadData；绝不调用快照数据源专用的直接行重配 API。
// - 行高唯一事实源 = geometry（HMNativeTimelineGeometry，heights 已含 topGap）：heightForRowAt / estimatedHeightForRowAt 只做 O(1) 读。
// - 翻转表 scaleY:-1：screenTop(row) = contentOffset + boundsH − prefixHeights[row+1]；row 0 在视觉最底（items 为 newest→oldest）。
//   contentInset.top = 视觉底遮挡（bottomObstruction）；contentInset.bottom = 视觉顶 header（topContentInset + topPaddingConstant）。
// - 贴底 offset = −max(0, insetTop) − 1；短内容（C ≤ H − insetTop − insetBottom）时 maxOffset 收敛到贴底 offset（单页，无 1pt 假滚动）。
// - 所有 table 事务只在 main.async 的 flush 中执行；用户拖动/惯性/程序化动画/跳转等待期间延迟（可延迟的类型见 canApply*）。
// - 热路径无强制布局；heightForRowAt / cellForRowAt / scrollViewDidScroll / viewDidLayoutSubviews 内不测量、不更新表。
// - 行内内容/高度更新走 updateRow(s)；历史页/新消息等结构变化走 applyRows；reveal 只改可见 cell，不碰表。
//
// 与 Kimi 骨架的复用：
// - 使用 HMNativeRowModel / HMNativeRowLayout / HMNativeRowHeightCalculator.layout(model:viewportWidth:)。
// - 使用 HMNativeTimelineGeometry 做账本；使用 HMNativeGeometryTransactionPlanner.bottomOffsetY / clampedOffset 的规则，
//   但补偿/上界由本控制器包一层：补 (H_old − H_new) 项（旋转/分屏）与“短内容单页”maxOffset 规则（骨架 planner.plan 不含这两点，未使用其 plan 输出）。
// - 未使用 HMNativeHeightCache：key 需由 mapper 提供 contentFingerprint，当前模型没有该字段；本轮选择“主线程同步量 + 按 rowID 缓存布局”，
//   并接受可选的预计算 HMNativeRowLayout（applyRows/updateRow 的 precomputedLayouts/precomputedLayout 参数，供后续后台预计算接入）。

// MARK: - Delegate

@MainActor
protocol HMNativeTimelineTableControllerDelegate: AnyObject {
    /// cell 内动作（toggle/copy/open/loadOlderHistory/retryLoadOlderHistory 等）原样上行；控制器不解释动作。
    func didTrigger(_ action: HMNativeRowAction)
    /// follow 模式变化（25pt 阈值/拖动/回底/跳转/会话重置）。异步派发，可在闭包里直接写界面状态。
    func didChangeFollowing(_ following: Bool)
    /// 手指拖动/惯性/程序化动画/跳转等待（用于隐藏回底按钮、暂停其它 UI 动效）。异步派发。
    func didChangeScrolling(_ scrolling: Bool)
    /// 结构事务已提交，rows、表格与 offset 均已更新。同步通知宿主确认历史页。
    func didCommitStructuralUpdate()
    /// 跳转结束（成功/被拖动取消/超时/被回底或切会话取消）。异步派发。
    func didCompleteJump(id: UUID, atBottom: Bool)
    /// 覆盖 store 已结束加载、宿主还在等待历史行提交的时间窗。
    var historyRequestBlocked: Bool { get }
    /// 自动预取（manual=false）或下拉/重试（manual=true）请求加载更早历史。
    func requestOlderHistory(manual: Bool)
    /// 下拉已武装（阈值 56pt）状态变化，用于历史栏 armed 视觉。
    func didChangePullArmed(_ armed: Bool)
    /// 跳转目标尚未在 rows 中：请求桥接/数据层继续加载更早历史（可多次，直到目标到达或超时）。
    func requestLoadForJump(id: UUID)
}

extension HMNativeTimelineTableControllerDelegate {
    func didTrigger(_ action: HMNativeRowAction) {}
    func didChangeFollowing(_ following: Bool) {}
    func didChangeScrolling(_ scrolling: Bool) {}
    func didCommitStructuralUpdate() {}
    func didCompleteJump(id: UUID, atBottom: Bool) {}
    var historyRequestBlocked: Bool { false }
    func requestOlderHistory(manual: Bool) {}
    func didChangePullArmed(_ armed: Bool) {}
    func requestLoadForJump(id: UUID) { requestOlderHistory(manual: false) }
}

// MARK: - 公开枚举

enum HMNativeRowsUpdateReason: Equatable {
    /// 会话首帧（策略重置为 following、清空旧会话状态、贴底）。
    case initial
    /// 结构替换（新消息插入/底部 chrome 增删/空态切换等）：已有行模型与高度保持不变（仅新行量高），可走 insertRows；否则回退 reloadData。
    case replace
    /// 切会话：等价 initial，但先取消旧会话的跳转/动画/行更新并清空缓存。
    case sessionSwitch
    /// 历史页追加（尾部/在 historyBar 前）；与 replace 同一结构路径，语义提示 + 允许惯性中“布局中性”插入。
    case historyAppend
    /// 全量重算（宽度/字号/trait/内容整体变化）：所有行重新量高并 reloadData；已有行内容可变化。
    case reloadAll
}

enum HMNativeTimelineCommand: Equatable {
    case scrollToBottom(animated: Bool)
    case jumpToMessage(UUID)
    case revealInitialBottom
    case retryLoadOlder
}

enum HMNativeScrollAnimationPurpose {
    case scrollToBottom
    case scrollToTop
    case accessibilityPage
}

/// 仅高度变化的提交策略：inPlace（默认，beginUpdates/endUpdates + 原地 configure，不重建 cell/不 reloadRows）；
/// reloadRows / reloadData 仅作回退开关。
enum HMNativeHeightsOnlyUpdateStrategy {
    case inPlace
    case reloadRows
    case reloadData
}

// MARK: - 翻转表（VoiceOver 分页：up=更旧/视觉顶，down=更新/视觉底；不 unflip）

final class HMNativeFlippedTableView: UITableView {
    /// 由控制器处理三指分页：参数为视觉方向上的 offset 增量（+ 更旧/视觉顶，− 更新/视觉底）。
    var onAccessibilityPageRequest: ((CGFloat) -> Bool)?

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard let handler = onAccessibilityPageRequest else {
            return super.accessibilityScroll(direction)
        }
        let pageHeight = bounds.height - contentInset.top - contentInset.bottom
        guard pageHeight > 0.5 else { return false }
        let delta: CGFloat
        switch direction {
        case .up:
            delta = pageHeight
        case .down:
            delta = -pageHeight
        default:
            return super.accessibilityScroll(direction)
        }
        return handler(delta)
    }
}

// MARK: - 控制器

@MainActor
final class HMNativeTimelineTableController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    // MARK: 外部注入

    weak var delegate: HMNativeTimelineTableControllerDelegate?
    var sectionViewFactory: ((HMNativeRowSection.Payload, UUID?, @escaping (HMNativeRowAction) -> Void) -> UIView)?
    /// 由桥接注入：对已挂载的同类型 section 视图原地更新（不新建视图）；透传给 cell，返回 true 表示复用成功。
    /// 签名与 HMNativeSectionViewFactory.configureExisting 对齐：(existingView, payload, rowMessageID, sectionSize, action) -> Bool。
    var sectionViewUpdater: ((UIView, HMNativeRowSection.Payload, UUID?, CGSize, @escaping (HMNativeRowAction) -> Void) -> Bool)?
    var revealApplier: ((UIView, HMNativeRowSection.Payload, [String: Int]?) -> Void)?
    /// 空态行（sections 为空）的宿主视图工厂：HMNativeRowCell 在 emptyStateViewportHeight>0.5 且 sectionFrames 为空时使用；未注入则 cell 放透明占位。
    var emptyStateViewFactory: ((UUID?, @escaping (HMNativeRowAction) -> Void) -> UIView?)?
    /// 字号缩放（Host applyInput 注入）：行高测量与 section 视图渲染必须同一 scale；预计算/缓存按此校验。
    var fontScale: CGFloat = 1
    /// 拖动开始时收起键盘（旧 141 行为；桥接可关）。
    var dismissKeyboardOnDrag = true
    /// 惯性减速期间允许“布局中性”的纯插入（视觉不动）；关闭后一律等停稳再提交。
    var allowsHistoryInsertWhileDecelerating = true
    /// 单次事务中行数超过该阈值时用 reloadData 代替逐行 reloadRows。
    var reloadThreshold = 24
    /// 默认 `.inPlace`；仅当验证 beginUpdates/endUpdates 不重读固定高度时才回退到 `.reloadRows` / `.reloadData`。
    var heightsOnlyUpdateStrategy: HMNativeHeightsOnlyUpdateStrategy = .inPlace
    /// 观测计数：inPlace 高度刷新事务数（随流式高度变化 flush 增长）/ 回退次数（默认应恒 0）。
    var heightsOnlyInPlaceUpdateCount = 0
    var heightsOnlyFallbackCount = 0
    /// 减少动态效果：程序化动画时长归零。
    var reducesMotion = false
    /// 跳转等待超时（秒）：目标未到 rows 时在该时间后取消并回调 didCompleteJump(false)。
    var jumpTimeout: TimeInterval = 2.5
    /// 可选：滚动揭示回调（旧 headerReveal 语义），参数 = distanceFromTop（maxOffset − offset）。会在内部 offset 写入时也触发。
    var onHeaderReveal: ((CGFloat) -> Void)?

    // MARK: 表与数据状态

    let tableView = HMNativeFlippedTableView(frame: .zero, style: .plain)

    /// 当前已提交的 rows（newest→oldest，与 geometry.items 一一对应）。
    var rows: [HMNativeRowModel] = []
    /// 与 rows 对齐的布局缓存。
    var layouts: [HMNativeRowLayout] = []
    /// 行高/前缀和唯一账本；heightForRowAt 只读这里。
    var geometry: HMNativeTimelineGeometry = .empty
    /// 按 rowID 复用布局（同一会话内结构变化时，旧行不再重复量高）。
    var layoutsByID: [HMNativeRowID: HMNativeRowLayout] = [:]

    var policy = HMChatScrollPolicy()

    /// 上一次成功应用布局/几何时的视口宽与 bounds 高（用于旋转/分屏补偿；H 项进锚公式）。
    var appliedViewportWidth: CGFloat = 0
    var appliedBoundsHeight: CGFloat = 0
    /// viewDidLayoutSubviews 最近一次观察到的表 bounds；用于降噪调度。
    var lastSeenBoundsSize: CGSize = .zero

    /// 最近一次应用的历史可用性（预取/下拉门槛）。
    var hasMoreHistory = false
    var canLoadOlderHistory = false
    var historyAvailabilityKnown = false

    /// 外部请求的 insets（updateInsets 记录；实际 inset 以 tableView.contentInset 为准）。
    var requestedBottomObstruction: CGFloat = 0
    var requestedTopContentInset: CGFloat = 0
    var requestedTopPaddingConstant: CGFloat = 12

    /// key = messageID：最近一次 reveal（sectionID == nil 才缓存）；新 cell 配置时回放。
    var revealByMessage: [UUID: [String: Int]] = [:]
    var revealFollowInset: CGFloat = 0

    // MARK: 待处理输入（公开 API → main.async flush）

    struct PendingStructuralUpdate {
        let rows: [HMNativeRowModel]
        let reason: HMNativeRowsUpdateReason
        let following: Bool?
        let precomputed: [HMNativeRowID: HMNativeRowLayout]
        let refresh: Set<HMNativeRowID>
        var waitsForIdle = false
    }

    struct PendingRowUpdate {
        let row: HMNativeRowModel
        let precomputed: HMNativeRowLayout?
    }

    struct JumpSession {
        let targetID: UUID
        let rowID: HMNativeRowID
        let deadline: Date
        let token: Int
    }

    var pendingStructural: PendingStructuralUpdate?
    var pendingRowUpdates: [HMNativeRowID: PendingRowUpdate] = [:]
    var pendingCommands: [HMNativeTimelineCommand] = []

    // MARK: 事务/调度/回放状态（均为瞬时或对象引用；不存手势布尔）

    var flushScheduled = false
    var isFlushing = false
    var drainRetryScheduled = false
    var isPerformingInternalUpdate = false
    var settleScheduled = false
    var prefetchPumpTask: Task<Void, Never>?
    var lastOffsetY: CGFloat = 0

    /// 程序化滚动动画（回底/状态栏回顶/VO 翻页）的唯一所有者；state/存在性即“程序化动画中”。
    var activeAnimator: UIViewPropertyAnimator?
    var activeAnimationPurpose: HMNativeScrollAnimationPurpose = .scrollToBottom
    var animationToken = 0

    /// 等待目标行进入 rows 的跳转（存在即 jump 进行中；无手写 isJumpScrolling）。
    var jumpSession: JumpSession?
    var jumpTimeoutTask: Task<Void, Never>?
    var jumpToken = 0

    var initialPinPending = false
    var initialVerifyToken = 0

    var lastReportedScrolling = false
    var lastReportedFollowing: Bool?
    var lastReportedPullArmed = false

    var notificationObservers: [NSObjectProtocol] = []

    // MARK: 只读状态

    var currentRows: [HMNativeRowModel] { rows }
    var following: Bool { policy.mode == .following }
    var isScrolling: Bool { isUserScrolling || activeAnimator != nil || jumpSession != nil }
    var jumpInProgress: Bool { jumpSession != nil }
    var currentContentHeight: CGFloat { geometry.totalHeight }
    var currentOffsetY: CGFloat { isViewLoaded ? tableView.contentOffset.y : 0 }

    // MARK: 生命周期

    override func loadView() {
        let root = UIView(frame: .zero)
        root.backgroundColor = .clear
        configureTableView()
        root.addSubview(tableView)
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        tableView.register(HMNativeRowCell.self, forCellReuseIdentifier: HMNativeRowCell.reuseIdentifier)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.onAccessibilityPageRequest = { [weak self] delta in
            guard let self else { return false }
            return self.handleAccessibilityPageRequest(delta)
        }
        applyRequestedInsets()
        let center = NotificationCenter.default
        notificationObservers.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleForeground()
            }
        })
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        if tableView.bounds.size != bounds.size
            || abs(tableView.center.x - bounds.midX) > 0.5
            || abs(tableView.center.y - bounds.midY) > 0.5 {
            // 翻转表用 frame/autoresizing + bounds/center 校正（与旧 141 一致，不碰 frame）。
            tableView.bounds = CGRect(origin: tableView.bounds.origin, size: bounds.size)
            tableView.center = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        let size = tableView.bounds.size
        guard size.width > 0.5, size.height > 0.5 else { return }
        let sizeChanged = abs(size.width - lastSeenBoundsSize.width) > 0.5
            || abs(size.height - lastSeenBoundsSize.height) > 0.5
        if sizeChanged {
            lastSeenBoundsSize = size
            scheduleFlush()
        } else if pendingStructural != nil || !pendingRowUpdates.isEmpty || !pendingCommands.isEmpty || initialPinPending {
            scheduleFlush()
        }
    }

    deinit {
        jumpTimeoutTask?.cancel()
        for observer in notificationObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func configureTableView() {
        let list = tableView
        list.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        list.backgroundColor = .clear
        list.separatorStyle = .none
        list.allowsSelection = false
        list.insetsContentViewsToSafeArea = false
        list.contentInsetAdjustmentBehavior = .never
    // 固定高度：不使用自动行高；estimatedRowHeight=0 让 UITableView 以 delegate 精确高度铺满全部行
        // （避免离屏行用估算值撑大 contentSize；estimatedHeightForRowAt 也返回精确高度）。
        list.rowHeight = 44
        list.estimatedRowHeight = 0
        list.sectionHeaderTopPadding = 0
        list.keyboardDismissMode = .none
        list.alwaysBounceVertical = true
        list.showsVerticalScrollIndicator = true
        list.showsHorizontalScrollIndicator = false
        list.decelerationRate = .normal
        list.accessibilityIdentifier = "hm-native-timeline-table"
        // 翻转：row 0 在视觉底部；cell 自身负责 contentView 反翻转（HMNativeRowCell）。
        list.transform = CGAffineTransform(scaleX: 1, y: -1)
    }

    // MARK: 公开数据 API

    /// 全量 rows 提交（结构变化）。`following` 非 nil 时覆盖当前 follow 模式（initial/sessionSwitch 默认 following）。
    /// 结构快照覆盖已排队的同 ID 补丁。存活行变化请列入 refreshRowIDs 或提供预计算布局，后到的 updateRow(s) 仍可覆盖。
    /// `refreshRowIDs`：同一次结构提交里内容可能变化、需要重算高度的已有行（如 historyBar 的 loading/end/armed、底部 runningStatus）。
    /// 布局计算在本控制器内主线程同步完成（HMNativeRowHeightCalculator.layout）；`precomputedLayouts` 可注入后台预计算结果（viewportWidth 匹配才采用）。
    func applyRows(_ rows: [HMNativeRowModel],
                   reason: HMNativeRowsUpdateReason,
                   following: Bool? = nil,
                   precomputedLayouts: [HMNativeRowID: HMNativeRowLayout] = [:],
                   refreshRowIDs: Set<HMNativeRowID> = []) {
        loadViewIfNeeded()
        if reason == .initial || reason == .sessionSwitch { revealFollowInset = 0 }
        let clean = deduplicatedRows(rows)
        let incomingIDs = Set(clean.map(\.id))
        // Host 增量缓存可能已计入这些补丁，改由最新快照刷新对应行，避免沿用提交前的旧布局。
        let supersededIDs = incomingIDs.intersection(pendingRowUpdates.keys)
        let mergedRefreshRowIDs = refreshRowIDs.union(supersededIDs)
        pendingRowUpdates = pendingRowUpdates.filter { !incomingIDs.contains($0.key) }
        if let existing = pendingStructural {
            // 尚未 flush 的多次结构提交合并：更强语义优先（reset > 全量重算 > 结构替换）；行列表取最新；following 取已有非 nil。
            func rank(_ r: HMNativeRowsUpdateReason) -> Int {
                switch r {
                case .initial, .sessionSwitch: return 3
                case .reloadAll: return 2
                case .replace, .historyAppend: return 1
                }
            }
            var mergedPrecomputed = existing.precomputed
            for id in supersededIDs { mergedPrecomputed.removeValue(forKey: id) }
            for (id, layout) in precomputedLayouts { mergedPrecomputed[id] = layout }
            pendingStructural = PendingStructuralUpdate(
                rows: clean,
                reason: rank(existing.reason) > rank(reason) ? existing.reason : reason,
                following: existing.following ?? following,
                precomputed: mergedPrecomputed,
                refresh: existing.refresh.union(mergedRefreshRowIDs).union(Set(precomputedLayouts.keys))
            )
        } else {
            pendingStructural = PendingStructuralUpdate(rows: clean, reason: reason, following: following,
                                                        precomputed: precomputedLayouts,
                                                        refresh: mergedRefreshRowIDs.union(Set(precomputedLayouts.keys)))
        }
        scheduleFlush()
    }

    /// 单行内容/高度更新（流式 75ms flush、展开/收起、图片 aspect 到达、状态变化）。
    /// 高度不变：只原地重配可见 cell（不碰表）；高度变化：更新几何 + beginUpdates/endUpdates 让表重读固定高度（不 reloadRows）
    /// + 原地重配可见 cell（保留 cell 实例）+ 锚/贴底补偿。回退开关见 heightsOnlyUpdateStrategy。
    func updateRow(_ row: HMNativeRowModel, precomputedLayout: HMNativeRowLayout? = nil) {
        loadViewIfNeeded()
        pendingRowUpdates[row.id] = PendingRowUpdate(row: row, precomputed: precomputedLayout)
        scheduleFlush()
    }

    /// 批量行更新（同一 flush 合并）。**只应对实际变化的行调用**（或传 `changedRowIDs` 过滤）：传入未变化行会被视为已更新，
    /// 导致可见 cell 被原地 configure（虽然不重建 cell，但会重建 section views）。`changedRowIDs == nil` 表示 rows 全部视为变化。
    func updateRows(_ rows: [HMNativeRowModel], precomputedLayouts: [HMNativeRowID: HMNativeRowLayout] = [:],
                    changedRowIDs: Set<HMNativeRowID>? = nil) {
        loadViewIfNeeded()
        for row in rows {
            if let changedRowIDs, !changedRowIDs.contains(row.id) { continue }
            pendingRowUpdates[row.id] = PendingRowUpdate(row: row, precomputed: precomputedLayouts[row.id])
        }
        scheduleFlush()
    }

    /// 历史可用性（门控预取/下拉/重试）。旧 hasMore false→true 时重置 policy 的 reachedOldest/暂停状态。
    func updateHistoryAvailability(hasMoreHistory: Bool, canLoadOlderHistory: Bool) {
        let wasMore = self.hasMoreHistory
        self.hasMoreHistory = hasMoreHistory
        self.canLoadOlderHistory = canLoadOlderHistory
        historyAvailabilityKnown = true
        if !wasMore && hasMoreHistory {
            policy.noteHistoryReloaded()
        }
        scheduleFlush()
    }

    /// 只改 reveal：不碰 table、不算高度/不改几何、不写 offset、不 scheduleFlush、不触发布局重算。
    /// sectionID == nil 时按 messageID 缓存，供之后 dequeue 的新 cell 回放；仅当当前 rows 中该消息行含顶层 `.markdown` section 时
    /// 才给可见 cell 调 `applyReveal`（cell 内部也只作用于 `.markdown` section；过程成员内嵌 markdown 不受影响）。
    func applyReveal(messageID: UUID, reveal: [String: Int]?, sectionID: String? = nil) {
        if sectionID == nil {
            if let reveal { revealByMessage[messageID] = reveal } else { revealByMessage.removeValue(forKey: messageID) }
        }
        guard isViewLoaded else { return }
        let targetRowID = HMNativeRowID.message(messageID)
        guard let index = rows.firstIndex(where: { $0.id == targetRowID }), rowHasMarkdownSection(rows[index]) else { return }
        for cell in tableView.visibleCells {
            guard let rowCell = cell as? HMNativeRowCell, rowCell.representedRowID == targetRowID else { continue }
            rowCell.applyReveal(reveal, sectionID: sectionID)
        }
    }

    /// 清除某个已不再由协调器揭示的消息的缓存快照，并把可见 markdown 容器恢复全显。
    /// 防止静止/被淘汰/整段完成的消息被旧的部分揭示字典长期遮住（表现为大块空白或只露前几字）。
    func clearCachedReveal(messageID: UUID) {
        guard revealByMessage[messageID] != nil else { return }
        revealByMessage.removeValue(forKey: messageID)
        guard isViewLoaded else { return }
        let targetRowID = HMNativeRowID.message(messageID)
        for cell in tableView.visibleCells {
            guard let rowCell = cell as? HMNativeRowCell, rowCell.representedRowID == targetRowID else { continue }
            rowCell.applyReveal(nil, sectionID: nil)
        }
    }

    // MARK: Insets（纯 UIKit；不碰数据/不强制布局；旧 following/≤25 保持距底/中段保 offset 规则）

    /// bottomObstruction = 视觉底遮挡（composer/统计条/键盘），写入 contentInset.top；
    /// topContentInset + topPaddingConstant = 视觉顶 header 留白，写入 contentInset.bottom。
    /// 跳转目标落点使用 topContentInset + 10。
    func updateInsets(bottomObstruction: CGFloat, topContentInset: CGFloat, topPaddingConstant: CGFloat = 12) {
        loadViewIfNeeded()
        requestedBottomObstruction = bottomObstruction.isFinite ? bottomObstruction : 0
        requestedTopContentInset = topContentInset.isFinite ? topContentInset : 0
        requestedTopPaddingConstant = topPaddingConstant.isFinite ? topPaddingConstant : 12
        applyRequestedInsets()
    }

    func applyRequestedInsets() {
        guard isViewLoaded else { return }
        let targetTop = max(0, requestedBottomObstruction)
        let targetBottom = max(0, requestedTopContentInset + requestedTopPaddingConstant)
        let current = tableView.contentInset
        let topChanged = abs(targetTop - current.top) > 0.5
        let bottomChanged = abs(targetBottom - current.bottom) > 0.5
        let pair = HMChatScrollPolicy.verticalScrollIndicatorInsets(
            bottomObstruction: targetTop, headerInset: targetBottom, boundsHeight: tableView.bounds.height
        )
        let targetIndicator = UIEdgeInsets(top: pair.top, left: 0, bottom: pair.bottom, right: 0)
        let indicatorNow = tableView.verticalScrollIndicatorInsets
        let indicatorChanged = abs(indicatorNow.top - targetIndicator.top) > 0.5
            || abs(indicatorNow.bottom - targetIndicator.bottom) > 0.5
        guard topChanged || bottomChanged || indicatorChanged else { return }

        let boundsHeight = tableView.bounds.height
        let oldOffset = tableView.contentOffset.y
        let contentHeight = geometry.totalHeight
        var targetOffset: CGFloat?
        if boundsHeight > 0.5, !isUserScrolling, activeAnimator == nil, jumpSession == nil {
            let newBottom = effectiveBottomOffsetY(contentHeight: contentHeight, boundsHeight: boundsHeight, insetTop: targetTop, insetBottom: targetBottom)
            if topChanged {
                if rows.isEmpty {
                    targetOffset = policy.mode == .following
                        ? newBottom
                        : clampOffset(oldOffset, contentHeight: contentHeight, boundsHeight: boundsHeight,
                                      insetTop: targetTop, insetBottom: targetBottom)
                } else {
                    let oldBottom = currentBottomOffsetY()
                    let distanceBefore = oldOffset - oldBottom
                    var proposed = oldOffset
                    if policy.mode == .following || distanceBefore <= HMChatScrollPolicy.bottomThreshold {
                        proposed = newBottom + distanceBefore
                    }
                    targetOffset = clampOffset(proposed, contentHeight: contentHeight, boundsHeight: boundsHeight,
                                               insetTop: targetTop, insetBottom: targetBottom)
                }
            } else {
                let clamped = clampOffset(oldOffset, contentHeight: contentHeight, boundsHeight: boundsHeight,
                                          insetTop: targetTop, insetBottom: targetBottom)
                if abs(clamped - oldOffset) > 0.01 { targetOffset = clamped }
            }
        }

        performInternalUpdate {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            UIView.performWithoutAnimation {
                tableView.contentInset = UIEdgeInsets(top: targetTop, left: current.left, bottom: targetBottom, right: current.right)
                tableView.verticalScrollIndicatorInsets = targetIndicator
                if let targetOffset {
                    tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: targetOffset), animated: false)
                }
                tableView.setNeedsLayout()
            }
            CATransaction.commit()
        }
        if topChanged || bottomChanged {
            // 空态行高/几何依赖 available；交给 flush 判断（空闲时 O(1) 改一行，滚动中延迟）。
            scheduleFlush()
        }
    }

    // MARK: 内部事务辅助

    func performInternalUpdate(_ body: () -> Void) {
        let previous = isPerformingInternalUpdate
        isPerformingInternalUpdate = true
        body()
        isPerformingInternalUpdate = previous
    }

    /// 纯 offset 写入（不 layout）；任何内部写 offset 都经此，didScroll 中被 isPerformingInternalUpdate 识别。
    func setOffsetRaw(_ y: CGFloat) {
        guard isViewLoaded, y.isFinite else { return }
        guard abs(tableView.contentOffset.y - y) > 0.0001 else { return }
        performInternalUpdate {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: y), animated: false)
            CATransaction.commit()
        }
    }

    func deduplicatedRows(_ input: [HMNativeRowModel]) -> [HMNativeRowModel] {
        var seen = Set<HMNativeRowID>()
        var result: [HMNativeRowModel] = []
        result.reserveCapacity(input.count)
        for row in input where seen.insert(row.id).inserted {
            result.append(row)
        }
        return result
    }

    // MARK: 几何（与 HMNativeGeometryTransactionPlanner 同口径；额外含 H 项与短内容单页）

    func bottomOffsetY(insetTop: CGFloat) -> CGFloat {
        HMNativeGeometryTransactionPlanner.bottomOffsetY(insetTop: insetTop)
    }

    /// 短内容（C ≤ H − insetTop − insetBottom）时 maxOffset 收敛到贴底 offset：VO/滚动只有一页，不出现 1pt 假滚动。
    func maxOffsetY(contentHeight: CGFloat, boundsHeight: CGFloat, insetTop: CGFloat, insetBottom: CGFloat) -> CGFloat {
        let safeTop = max(0, insetTop)
        let safeBottom = max(0, insetBottom)
        let bottom = bottomOffsetY(insetTop: safeTop)
        guard boundsHeight > 0.5, contentHeight.isFinite, contentHeight > 0 else { return bottom }
        let available = max(0, boundsHeight - safeTop - safeBottom)
        if contentHeight <= available + 0.5 { return bottom }
        return max(bottom, contentHeight + safeBottom - boundsHeight)
    }

    func clampOffset(_ proposed: CGFloat, contentHeight: CGFloat, boundsHeight: CGFloat,
                     insetTop: CGFloat, insetBottom: CGFloat) -> CGFloat {
        let lower = bottomOffsetY(insetTop: insetTop)
        let upper = max(lower, maxOffsetY(contentHeight: contentHeight, boundsHeight: boundsHeight,
                                         insetTop: insetTop, insetBottom: insetBottom))
        let value = proposed.isFinite ? proposed : lower
        return min(max(value, lower), upper)
    }

    var appliedInsetTop: CGFloat { isViewLoaded ? max(0, tableView.contentInset.top) : 0 }
    var appliedInsetBottom: CGFloat { isViewLoaded ? max(0, tableView.contentInset.bottom) : 0 }

    func currentBottomOffsetY() -> CGFloat { effectiveBottomOffsetY(contentHeight: geometry.totalHeight, boundsHeight: tableView.bounds.height, insetTop: appliedInsetTop, insetBottom: appliedInsetBottom) }

    func currentMaxOffsetY() -> CGFloat {
        maxOffsetY(contentHeight: geometry.totalHeight, boundsHeight: tableView.bounds.height,
                   insetTop: appliedInsetTop, insetBottom: appliedInsetBottom)
    }

    func currentClampOffset(_ proposed: CGFloat) -> CGFloat {
        let lower = policy.mode == .following ? currentBottomOffsetY() : bottomOffsetY(insetTop: appliedInsetTop)
        return min(max(proposed.isFinite ? proposed : lower, lower), max(lower, currentMaxOffsetY()))
    }

    func distanceFromTop() -> CGFloat {
        guard isViewLoaded else { return 0 }
        return currentMaxOffsetY() - tableView.contentOffset.y
    }

    func distanceFromBottom() -> CGFloat {
        guard isViewLoaded else { return 0 }
        return tableView.contentOffset.y - currentBottomOffsetY()
    }

    /// 阅读锚：屏幕 y = insetBottom + 44 所在行（top ≤ y < bottom）。前缀和二分 O(log n)。
    func readingAnchorRowIndex(in geo: HMNativeTimelineGeometry,
                               offsetY: CGFloat,
                               boundsHeight: CGFloat,
                               insetBottom: CGFloat) -> Int? {
        guard !geo.isEmpty, boundsHeight > 0.5 else { return nil }
        let readingY = max(0, insetBottom) + 44
        let x = offsetY + boundsHeight - readingY
        if x <= 0 { return 0 }
        var lo = 1
        var hi = geo.items.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if geo.prefixHeights[mid] >= x { hi = mid } else { lo = mid + 1 }
        }
        // 高错误栏或回弹时锚点可能落在会被挪到新页上方的历史栏。固定在相邻的消息上。
        let index = lo - 1
        return index > 0 && geo.items[index] == .historyBar ? index - 1 : index
    }

    /// 锚行在旧/新账本中的位置：优先原锚行；被删则沿旧顺序向“更新（下）/更旧（上）”找第一个仍存在的行。
    func survivingAnchor(old: HMNativeTimelineGeometry, new: HMNativeTimelineGeometry,
                         preferredOldIndex: Int) -> (oldIndex: Int, newIndex: Int)? {
        guard old.items.indices.contains(preferredOldIndex) else { return nil }
        if let newIndex = new.index(of: old.items[preferredOldIndex]) {
            return (preferredOldIndex, newIndex)
        }
        var distance = 1
        while preferredOldIndex - distance >= 0 || preferredOldIndex + distance < old.items.count {
            let lower = preferredOldIndex - distance
            if lower >= 0, let newIndex = new.index(of: old.items[lower]) {
                return (lower, newIndex)
            }
            let upper = preferredOldIndex + distance
            if upper < old.items.count, let newIndex = new.index(of: old.items[upper]) {
                return (upper, newIndex)
            }
            distance += 1
        }
        return nil
    }

    /// 通用目标 offset：following → 贴底；browsing → 阅读锚 ΔP 补偿（含 H 变化）；锚丢失 → 保 offset 夹紧。
    /// 推导：screenTop = offset + H − prefix[row+1]；令锚行屏幕位置不变 ⇒ offset_new = offset_old + Δprefix + (H_old − H_new)。
    func targetOffsetAfterGeometryChange(oldGeo: HMNativeTimelineGeometry,
                                         oldOffset: CGFloat,
                                         oldBoundsHeight: CGFloat,
                                         newGeo: HMNativeTimelineGeometry,
                                         newBoundsHeight: CGFloat) -> CGFloat {
        let insetTop = appliedInsetTop
        let insetBottom = appliedInsetBottom
        if policy.mode == .following {
            return clampOffset(effectiveBottomOffsetY(contentHeight: newGeo.totalHeight, boundsHeight: newBoundsHeight, insetTop: insetTop, insetBottom: insetBottom),
                               contentHeight: newGeo.totalHeight, boundsHeight: newBoundsHeight, insetTop: insetTop, insetBottom: insetBottom)
        }
        let preferred = readingAnchorRowIndex(in: oldGeo, offsetY: oldOffset,
                                              boundsHeight: oldBoundsHeight, insetBottom: insetBottom)
        if let preferred, let pair = survivingAnchor(old: oldGeo, new: newGeo, preferredOldIndex: preferred) {
            let raw = oldOffset
                + (newGeo.prefixHeights[pair.newIndex + 1] - oldGeo.prefixHeights[pair.oldIndex + 1])
                + (oldBoundsHeight - newBoundsHeight)
            return clampOffset(raw, contentHeight: newGeo.totalHeight, boundsHeight: newBoundsHeight,
                               insetTop: insetTop, insetBottom: insetBottom)
        }
        return clampOffset(oldOffset, contentHeight: newGeo.totalHeight, boundsHeight: newBoundsHeight,
                           insetTop: insetTop, insetBottom: insetBottom)
    }

    // MARK: 布局计算（只允许在 flush/更新事务内调用；heightForRowAt 绝不调用）

    func makeRowLayout(for row: HMNativeRowModel, viewportWidth: CGFloat,
                       precomputed: HMNativeRowLayout? = nil, force: Bool = false,
                       allowCached: Bool = true) -> HMNativeRowLayout {
        if row.id == .emptyState {
            return makeEmptyStateLayout(for: row, viewportWidth: viewportWidth)
        }
        if let precomputed, precomputed.model.id == row.id,
           abs(precomputed.viewportWidth - viewportWidth) <= 0.5,
           abs(precomputed.fontScale - fontScale) <= 0.0001 {
            return precomputed
        }
        if allowCached, !force, let cached = layoutsByID[row.id],
           abs(cached.fontScale - fontScale) <= 0.0001 {
            return cached
        }
        return HMNativeRowHeightCalculator.layout(model: row, viewportWidth: viewportWidth, fontScale: fontScale)
    }

    /// 空态行高 = max(可用视口高, 自然高)；HMNativeRowHeightCalculator 对 emptyStateViewportHeight>0 直接采用该值，
    /// 因此这里用当前 available 覆盖（对齐旧 minHeight = boundsH − insetTop − insetBottom；键盘/多行/旋转后仍铺满）。
    func makeEmptyStateLayout(for row: HMNativeRowModel, viewportWidth: CGFloat) -> HMNativeRowLayout {
        let available = max(0, tableView.bounds.height - appliedInsetTop - appliedInsetBottom)
        let effective = available > 0.5 ? available : row.emptyStateViewportHeight
        let model = HMNativeRowModel(
            id: row.id, role: row.role, topGap: row.topGap,
            contentVisualOffsetY: row.contentVisualOffsetY, sections: row.sections,
            emptyStateViewportHeight: effective
        )
        return HMNativeRowHeightCalculator.layout(model: model, viewportWidth: viewportWidth, fontScale: fontScale)
    }

    /// 旧 rows 是否为 newRows 的保序子序列（只插入、不删除/重排）。
    func canRepresentAsPureInsert(newRows: [HMNativeRowModel]) -> Bool {
        guard newRows.count >= rows.count else { return false }
        if rows.isEmpty { return true }
        var matched = 0
        for row in newRows {
            if matched < rows.count, row.id == rows[matched].id { matched += 1 }
        }
        return matched == rows.count
    }

    /// 新 rows 中需要插入的 index path（旧 rows 保序子序列）；不成立返回 nil。
    func insertIndexPaths(oldItems: [HMNativeRowID], newItems: [HMNativeRowID]) -> [IndexPath]? {
        var result: [IndexPath] = []
        var i = 0
        for (j, id) in newItems.enumerated() {
            if i < oldItems.count, id == oldItems[i] {
                i += 1
            } else {
                result.append(IndexPath(row: j, section: 0))
            }
        }
        guard i == oldItems.count, newItems.count >= oldItems.count else { return nil }
        return result
    }

    /// 惯性中允许插入的保守判据：只插入 + 贴底/阅读锚的 prefix 不变（ΔP = 0）⇒ 不写 offset，视觉完全不动。
    func decelerationInsertIsLayoutNeutral(newRows: [HMNativeRowModel]) -> Bool {
        guard canRepresentAsPureInsert(newRows: newRows) else { return false }
        let oldIDs = rows.map { $0.id }
        let newIDs = newRows.map { $0.id }
        guard let inserted = insertIndexPaths(oldItems: oldIDs, newItems: newIDs) else { return false }
        if inserted.isEmpty { return true }
        let anchor = readingAnchorRowIndex(in: geometry, offsetY: tableView.contentOffset.y,
                                           boundsHeight: tableView.bounds.height, insetBottom: appliedInsetBottom)
        guard let anchor else { return true }
        let anchorID = geometry.items[anchor]
        guard let newAnchor = newIDs.firstIndex(of: anchorID) else { return false }
        return inserted.allSatisfy { $0.row > newAnchor }
    }

    // MARK: 空态高度同步（available 变化）

    func emptyStateHeightNeedsSync() -> Bool {
        guard isViewLoaded, let idx = geometry.index(of: .emptyState), layouts.indices.contains(idx) else { return false }
        let available = max(0, tableView.bounds.height - appliedInsetTop - appliedInsetBottom)
        guard available > 0.5 else { return false }
        // 空态行高 = emptyStateViewportHeight（= 可用视口高）+ topGap（HMNativeRowHeightCalculator.layout 的 552 行口径）。
        let expected = available + max(0, rows[idx].topGap)
        return abs(layouts[idx].rowHeight - expected) > 0.5
    }

    // MARK: 调度（main.async + 幂等活性检查；无“手势中”持久布尔）

    func hasPendingWork() -> Bool {
        if pendingStructural != nil || !pendingRowUpdates.isEmpty || !pendingCommands.isEmpty { return true }
        guard isViewLoaded else { return false }
        let width = tableView.bounds.width
        let height = tableView.bounds.height
        guard width > 0.5, height > 0.5 else { return false }
        if appliedViewportWidth > 0.5, abs(width - appliedViewportWidth) > 0.5 { return true }
        if appliedBoundsHeight > 0.5, abs(height - appliedBoundsHeight) > 0.5 { return true }
        if emptyStateHeightNeedsSync() { return true }
        return false
    }

    func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.flushScheduled = false
            self.flushPending()
        }
    }

    /// 幂等活性检查：pending 未清且当前被 rolling/animation/jump 挡住时，100ms 后重读 UIKit 真实状态再试（不是状态标志）。
    func scheduleDrainRetryIfNeeded() {
        guard !drainRetryScheduled, hasPendingWork() else { return }
        drainRetryScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
            guard let self else { return }
            self.drainRetryScheduled = false
            if self.hasPendingWork() { self.scheduleFlush() }
        }
    }

    // MARK: 提交门控（UIKit 真实状态派生；不存布尔）

    var isUserScrolling: Bool {
        isViewLoaded && (tableView.isTracking || tableView.isDragging || tableView.isDecelerating)
    }

    func canApplyRowUpdates() -> Bool {
        guard isViewLoaded else { return false }
        return !isUserScrolling && activeAnimator == nil && jumpSession == nil
    }

    func canApplyStructural(_ pending: PendingStructuralUpdate) -> Bool {
        guard isViewLoaded else { return false }
        if activeAnimator != nil { return false }
        // 会话切换/首帧：立即生效（旧 141 也是切会话直接 reset+apply；可打断拖动/惯性）。
        if pending.reason == .initial || pending.reason == .sessionSwitch { return true }
        // 视口宽度变化后旧行布局全部失效：先等 flush 的 syncViewport（idle 时）重算，再谈结构/插入。
        if appliedViewportWidth > 0.5, abs(tableView.bounds.width - appliedViewportWidth) > 0.5 { return false }
        let insertOnly = pending.reason != .reloadAll && canRepresentAsPureInsert(newRows: pending.rows)
        if isUserScrolling {
            guard policy.mode == .browsing else { return false }
            guard layouts.first?.fontScale == fontScale, pending.following != true else { return false }
            if tableView.isDecelerating && !allowsHistoryInsertWhileDecelerating { return false }
            // 不在橡皮筋区改变上界。回到合法范围的第一帧由 didScroll 调度重试。
            guard distanceFromTop() >= -0.5 else { return false }
            guard insertOnly, abs(tableView.bounds.height - appliedBoundsHeight) <= 0.5 else { return false }
            return decelerationInsertIsLayoutNeutral(newRows: pending.rows)
                && scrollInsertKeepsSurvivorHeights(pending)
        }
        if jumpSession != nil {
            // 跳转等待目标：只放行纯插入（历史页到达），其余等跳转结束。
            return insertOnly
        }
        return true
    }

    // MARK: flush（唯一提交入口：view 就绪 + main.async tick）

    func flushPending() {
        guard isViewLoaded, !isFlushing else { return }
        let width = tableView.bounds.width
        let height = tableView.bounds.height
        guard width > 0.5, height > 0.5 else {
            scheduleDrainRetryIfNeeded()
            return
        }
        isFlushing = true
        defer { isFlushing = false }

        // 1) 视口宽/高变化（旋转/分屏/首次布局）：空闲时先同步旧 rows 几何，再处理其它输入。
        // 跳转等待中若宽度/高度变化也先同步视口（只 reloadData/补偿 offset，不取消 jump；随后 resolve 用新几何定位）。
        let canSyncViewport = !isUserScrolling && activeAnimator == nil
        if canSyncViewport, appliedViewportWidth > 0.5,
           abs(width - appliedViewportWidth) > 0.5 || abs(height - appliedBoundsHeight) > 0.5 {
            syncViewport(width: width, height: height)
        }

        // 2) 结构变化（结构先于单行更新：完整列表是权威顺序；单行更新随后覆盖同 ID 内容）。
        if let pending = pendingStructural, !pending.waitsForIdle || !isUserScrolling {
            if canApplyStructural(pending) {
                pendingStructural = nil
                applyStructural(pending, width: width, height: height)
            } else if let insert = isolatedHistoryInsert(pending), canApplyStructural(insert) {
                // 本批余下的流式/状态更新等停稳再处理，不逐帧重试。新快照默认重新放行。
                pendingStructural?.waitsForIdle = true
                applyStructural(insert, width: width, height: height)
            }
        }

        // 3) 空态行高随 available（inset/键盘/旋转）同步：O(1) 高度、不重测文本。
        if pendingStructural == nil, canApplyRowUpdates(), emptyStateHeightNeedsSync(),
           let idx = geometry.index(of: .emptyState), rows.indices.contains(idx) {
            applyRowUpdates([.emptyState: PendingRowUpdate(row: rows[idx], precomputed: nil)], width: width, height: height)
        }

        // 4) 单行内容/高度更新。
        if !pendingRowUpdates.isEmpty, canApplyRowUpdates() {
            let updates = pendingRowUpdates
            pendingRowUpdates.removeAll()
            applyRowUpdates(updates, width: width, height: height)
        }

        // 5) 跳转等待（目标已到）→ 一次几何定位。
        resolvePendingJumpIfPossible()

        // 6) 一次性命令（拖动中不处理：等松手/停稳后的 drain）。
        processPendingCommandsIfPossible(width: width, height: height)
        resolvePendingJumpIfPossible()

        // 7) 可用性可能晚于落表恢复。滚动中也重读已提交几何，宿主持锁时不消耗预取节流。
        if isUserScrolling || (pendingStructural == nil && pendingRowUpdates.isEmpty) {
            evaluatePrefetchIfNeeded()
        }

        // 8) 无 rows / 无 pending 时也记录视口（供下一次宽度/高度变化的 H 项补偿）。
        if pendingStructural == nil, rows.isEmpty, pendingCommands.isEmpty, appliedViewportWidth <= 0.5 {
            appliedViewportWidth = width
            appliedBoundsHeight = height
        }

        if hasPendingWork() {
            scheduleDrainRetryIfNeeded()
        }
    }

    // MARK: 结构事务

    func applyStructural(_ pending: PendingStructuralUpdate, width: CGFloat, height: CGFloat) {
        let isReset = pending.reason == .initial || pending.reason == .sessionSwitch
        let force = pending.reason == .reloadAll
        // 宽度变化 ⇒ 旧行缓存布局全部失效（必须按新宽重算并 reloadData；不能沿用旧宽 section frames）。
        let widthChanged = appliedViewportWidth > 0.5 && abs(width - appliedViewportWidth) > 0.5
        let recomputeAll = force || widthChanged || isReset
        let refresh = pending.refresh
        let newRows = pending.rows

        if isReset {
            prepareForSessionReset()
            pendingRowUpdates.removeAll()
            revealByMessage.removeAll()
            let resetCommands = policy.resetForSessionChange()
            executePolicyCommands(resetCommands, allowPin: false)
            if pending.following == false {
                let browse = policy.handleDragBegan(makeMetrics(offsetDelta: 0))
                executePolicyCommands(browse, allowPin: false)
            }
        } else if let hint = pending.following {
            applyFollowingHint(hint)
        }

        let oldRows = rows
        let oldGeo = geometry
        let oldOffset = isViewLoaded ? tableView.contentOffset.y : 0
        let oldH = appliedBoundsHeight > 0.5 ? appliedBoundsHeight : height
        let newH = height

        var newLayouts: [HMNativeRowLayout] = []
        var newCache: [HMNativeRowID: HMNativeRowLayout] = [:]
        newLayouts.reserveCapacity(newRows.count)
        for row in newRows {
            let needsRefresh = refresh.contains(row.id)
            let layout = makeRowLayout(for: row, viewportWidth: width,
                                       precomputed: pending.precomputed[row.id],
                                       force: recomputeAll || needsRefresh,
                                       allowCached: !(recomputeAll || needsRefresh))
            newLayouts.append(layout)
            newCache[row.id] = layout
        }
        let newGeo = HMNativeTimelineGeometry(items: newRows.map { $0.id }, heights: newLayouts.map { $0.rowHeight })

        let resetLike = oldRows.isEmpty || isReset
        let target: CGFloat
        if resetLike {
            if policy.mode == .following {
                target = clampOffset(effectiveBottomOffsetY(contentHeight: newGeo.totalHeight, boundsHeight: newH, insetTop: appliedInsetTop, insetBottom: appliedInsetBottom),
                                     contentHeight: newGeo.totalHeight, boundsHeight: newH, insetTop: appliedInsetTop, insetBottom: appliedInsetBottom)
            } else {
                target = clampOffset(oldOffset, contentHeight: newGeo.totalHeight, boundsHeight: newH,
                                     insetTop: appliedInsetTop, insetBottom: appliedInsetBottom)
            }
        } else {
            target = targetOffsetAfterGeometryChange(oldGeo: oldGeo, oldOffset: oldOffset,
                                                     oldBoundsHeight: oldH, newGeo: newGeo, newBoundsHeight: newH)
        }

        var needsReload = false
        var insertedPaths: [IndexPath] = []
        var reloadPaths: [IndexPath] = []
        var needsHeightRefresh = false
        var inPlaceIndexSet = Set<Int>()
        if resetLike || widthChanged {
            needsReload = true
        } else if oldGeo.items == newGeo.items {
            if recomputeAll {
                needsReload = true
            } else {
                var changedRows: [Int] = []
                for idx in newGeo.heights.indices where abs(oldGeo.heights[idx] - newGeo.heights[idx]) > 0.5 {
                    changedRows.append(idx)
                }
                var reloadRowSet = Set<Int>()
                if !changedRows.isEmpty {
                    switch heightsOnlyUpdateStrategy {
                    case .inPlace:
                        // 同 ID 仅高度变化（如 refresh 行/空态行）：不 reloadRows；geometry 已更新，
                        // begin/endUpdates 让 UITableView 重读固定高度；可见 cell 之后原地 configure（保留 cell 实例）。
                        needsHeightRefresh = true
                        inPlaceIndexSet.formUnion(changedRows)
                    case .reloadRows:
                        heightsOnlyFallbackCount += 1
                        if changedRows.count > reloadThreshold {
                            needsReload = true
                        } else {
                            reloadPaths = changedRows.map { IndexPath(row: $0, section: 0) }
                            reloadRowSet = Set(changedRows)
                        }
                    case .reloadData:
                        heightsOnlyFallbackCount += 1
                        needsReload = true
                    }
                }
                // refresh 行里高度未变（或已由 reloadRows 处理）之外的行：原地重配可见 cell（不碰表）。
                if !needsReload {
                    for id in refresh {
                        if let idx = newGeo.index(of: id), !reloadRowSet.contains(idx) {
                            inPlaceIndexSet.insert(idx)
                        }
                    }
                }
            }
        } else {
            var inserted: [IndexPath] = []
            var heightsOfSurvivorsUnchanged = true
            if !recomputeAll, let candidate = insertIndexPaths(oldItems: oldGeo.items, newItems: newGeo.items), !candidate.isEmpty {
                inserted = candidate
                for (newIdx, id) in newGeo.items.enumerated() {
                    if let oldIdx = oldGeo.index(of: id), abs(oldGeo.heights[oldIdx] - newGeo.heights[newIdx]) > 0.5 {
                        heightsOfSurvivorsUnchanged = false
                        break
                    }
                }
            }
            if !recomputeAll, heightsOfSurvivorsUnchanged, !inserted.isEmpty {
                insertedPaths = inserted
                for id in refresh {
                    if let idx = newGeo.index(of: id) { inPlaceIndexSet.insert(idx) }
                }
            } else {
                needsReload = true
            }
        }

        // 先写状态（高度/数据/几何），再让 UITableView 查询/提交。
        rows = newRows
        layouts = newLayouts
        geometry = newGeo
        layoutsByID = newCache
        appliedViewportWidth = width
        appliedBoundsHeight = newH
        if pendingStructural == nil {
            pendingRowUpdates = pendingRowUpdates.filter { newGeo.index(of: $0.key) != nil }
        }
        if isReset { pendingRowUpdates.removeAll() }

        performInternalUpdate {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            UIView.performWithoutAnimation {
                if needsReload {
                    tableView.reloadData()
                } else {
                    if needsHeightRefresh {
                        // 固定高度原地刷新：不 reloadRows/reloadData；cell 实例保留，仅让表重读 heightForRowAt 并重排。
                        heightsOnlyInPlaceUpdateCount += 1
                        tableView.beginUpdates()
                        tableView.endUpdates()
                    } else if !insertedPaths.isEmpty {
                        tableView.performBatchUpdates({
                            tableView.insertRows(at: insertedPaths, with: .none)
                        }, completion: nil)
                    } else if !reloadPaths.isEmpty {
                        tableView.performBatchUpdates({
                            tableView.reloadRows(at: reloadPaths, with: .none)
                        }, completion: nil)
                    }
                    if !inPlaceIndexSet.isEmpty {
                        for idx in inPlaceIndexSet.sorted() {
                            guard let cell = tableView.cellForRow(at: IndexPath(row: idx, section: 0)) as? HMNativeRowCell else { continue }
                            configureCell(cell, at: idx)
                        }
                    }
                }
                if abs(tableView.contentOffset.y - target) > 0.01 {
                    tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: target), animated: false)
                }
            }
            CATransaction.commit()
        }

        if resetLike {
            initialPinPending = policy.mode == .following && !newRows.isEmpty
            if initialPinPending { scheduleInitialPinVerificationIfNeeded() }
        }
        reportScrollingStateIfNeeded()
        delegate?.didCommitStructuralUpdate()
    }

    // MARK: 单行/批量行更新事务

    func applyRowUpdates(_ updates: [HMNativeRowID: PendingRowUpdate], width: CGFloat, height: CGFloat) {
        guard !rows.isEmpty, !updates.isEmpty else { return }
        let oldGeo = geometry
        let oldOffset = tableView.contentOffset.y
        let oldH = appliedBoundsHeight > 0.5 ? appliedBoundsHeight : height
        let newH = height

        var newRows = rows
        var newLayouts = layouts
        var newCache = layoutsByID
        var updatedIndices: [Int] = []
        var heightChangedIndices: [Int] = []
        var didChange = false

        for (id, update) in updates {
            guard let idx = oldGeo.index(of: id), newRows.indices.contains(idx) else { continue }
            let row = update.row
            let layout: HMNativeRowLayout
            if id == .emptyState {
                layout = makeEmptyStateLayout(for: row, viewportWidth: width)
            } else if let pre = update.precomputed, pre.model.id == id, abs(pre.viewportWidth - width) <= 0.5,
                      abs(pre.fontScale - fontScale) <= 0.0001 {
                layout = pre
            } else {
                layout = HMNativeRowHeightCalculator.layout(model: row, viewportWidth: width, fontScale: fontScale)
            }
            if abs(layout.rowHeight - newLayouts[idx].rowHeight) > 0.5 {
                heightChangedIndices.append(idx)
            }
            newRows[idx] = row
            newLayouts[idx] = layout
            newCache[id] = layout
            updatedIndices.append(idx)
            didChange = true
        }
        guard didChange else { return }

        let newGeo = HMNativeTimelineGeometry(items: newRows.map { $0.id }, heights: newLayouts.map { $0.rowHeight })
        let target = targetOffsetAfterGeometryChange(oldGeo: oldGeo, oldOffset: oldOffset,
                                                     oldBoundsHeight: oldH, newGeo: newGeo, newBoundsHeight: newH)

        // 高度变化默认不 reloadRows：geometry 已先更新；beginUpdates/endUpdates 让 UITableView 重读固定高度并重排，
        // 可见 cell 随后原地 configure（保留 cell 实例）。reloadRows/reloadData 仅作回退开关（heightsOnlyUpdateStrategy）。
        var needsReload = false
        var reloadPaths: [IndexPath] = []
        var needsHeightRefresh = false
        var inPlaceIndexSet = Set<Int>()
        if heightChangedIndices.isEmpty {
            // A 类：只内容变化，完全不碰表，仅原地重配可见 cell。
            inPlaceIndexSet.formUnion(updatedIndices)
        } else {
            switch heightsOnlyUpdateStrategy {
            case .inPlace:
                needsHeightRefresh = true
                inPlaceIndexSet.formUnion(updatedIndices)
            case .reloadRows:
                heightsOnlyFallbackCount += 1
                if heightChangedIndices.count > reloadThreshold {
                    needsReload = true
                } else {
                    reloadPaths = heightChangedIndices.map { IndexPath(row: $0, section: 0) }
                    let reloadSet = Set(heightChangedIndices)
                    for idx in updatedIndices where !reloadSet.contains(idx) {
                        inPlaceIndexSet.insert(idx)
                    }
                }
            case .reloadData:
                heightsOnlyFallbackCount += 1
                needsReload = true
            }
        }

        rows = newRows
        layouts = newLayouts
        geometry = newGeo
        layoutsByID = newCache
        appliedBoundsHeight = newH

        performInternalUpdate {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            UIView.performWithoutAnimation {
                if needsReload {
                    tableView.reloadData()
                } else {
                    if needsHeightRefresh {
                        // 固定高度原地刷新：不 reloadRows/reloadData；cell 实例保留，只让表重读 heightForRowAt 并重排。
                        // 若真机/模拟器验证翻转表上 beginUpdates/endUpdates 不重读高度，把 heightsOnlyUpdateStrategy
                        // 切到 .reloadRows（旧路径，重建 cell）或 .reloadData；heightsOnlyFallbackCount 会记录次数。
                        heightsOnlyInPlaceUpdateCount += 1
                        tableView.beginUpdates()
                        tableView.endUpdates()
                    } else if !reloadPaths.isEmpty {
                        tableView.performBatchUpdates({
                            tableView.reloadRows(at: reloadPaths, with: .none)
                        }, completion: nil)
                    }
                    // 可见受影响 cell 原地更新：当前调用 configureCell → HMNativeRowCell.configure(layout:rowMessageID:viewportWidth:)。
                    // 过渡实现会重建 section views（但保留 cell 实例/contentView）；后续 native-row-cell 提供增量 update 入口后在此替换。
                    if !inPlaceIndexSet.isEmpty {
                        for idx in inPlaceIndexSet.sorted() {
                            guard let cell = tableView.cellForRow(at: IndexPath(row: idx, section: 0)) as? HMNativeRowCell else { continue }
                            configureCell(cell, at: idx)
                        }
                    }
                }
                if abs(tableView.contentOffset.y - target) > 0.01 {
                    tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: target), animated: false)
                }
            }
            CATransaction.commit()
        }
        reportScrollingStateIfNeeded()
    }

    // UITableViewDataSource / Delegate 与 configureCell / reveal 回放已拆到 HMNativeTimelineTableController+DataSource.swift。
}
