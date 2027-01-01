// UIKit 时间线主容器：build 140 完整切换为 Element X 式 flipped UITableView（scaleY:-1）+ automaticDimension。
// - 数据源 items 由 plan 提供显示序 newest→oldest（index 0 视觉底，historyBar 末尾视觉顶）；加载更早 = 尾部 append。
// - 无 compositional layout、无 preferredLayoutAttributesFitting、无跨 cell 高度缓存、无前插预补偿/稳定循环。
// - 所有被动 apply 合并且避开滚动（手指 tracking/dragging 与惯性 decelerating 中均不 apply，停稳后 flush）；
//   SwiftUI update 与布局回调内绝不调用 layoutIfNeeded，切会话 reset+apply 也在 main.async 中按 generation 执行。

import SwiftUI
import UIKit

/// flipped UITableView：修正 VoiceOver 三指分页方向（默认 UIKit 分页方向在 scaleY:-1 下相反）。
final class HMChatFlippedTableView: UITableView {
    var isAccessibilityScrolling = false
    var onAccessibilityPageScrollStart: (() -> Void)?
    var onAccessibilityPageScrollEnd: (() -> Void)?
    private var accessibilityScrollToken = 0

    private var pageHeight: CGFloat {
        bounds.height - contentInset.top - contentInset.bottom
    }

    private var accessibilityPageStatus: String {
        guard pageHeight > 0 else { return "第 1 页" }
        let bottomOffset = HMChatScrollPolicy.bottomOffsetY(insetTop: contentInset.top)
        let distance = max(0, contentOffset.y - bottomOffset)
        let page = Int((distance / pageHeight).rounded(.up)) + 1
        return "第 \(page) 页"
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard pageHeight > 0 else { return false }
        let delta: CGFloat
        // 依据 Element X TimelineTableViewController（commit 6e68c5b）：UIKit 默认分页忽略 transform 翻转，
        // flipped 表中 .up 必须映射 +pageHeight（视觉顶/更早），.down 映射 -pageHeight（视觉底/更新）。
        switch direction {
        case .up:
            delta = pageHeight
        case .down:
            delta = -pageHeight
        default:
            return super.accessibilityScroll(direction)
        }
        let newestOffset = HMChatScrollPolicy.bottomOffsetY(insetTop: contentInset.top)
        let oldestOffset = max(newestOffset, contentSize.height + contentInset.bottom - bounds.height)
        let target = min(max(contentOffset.y + delta, newestOffset), oldestOffset)

        // 空页/已在端点：无副作用消费（不取消 initial pin、不闪断 followBottom），仅播报当前页。
        if abs(target - contentOffset.y) < 1 {
            UIAccessibility.post(notification: .pageScrolled, argument: accessibilityPageStatus)
            return true
        }

        isAccessibilityScrolling = true
        accessibilityScrollToken &+= 1
        let token = accessibilityScrollToken
        onAccessibilityPageScrollStart?()

        setContentOffset(CGPoint(x: contentOffset.x, y: target), animated: true)
        // 兜底：部分系统版本对 accessibilityScroll 的 setContentOffset(animated:) 不回调 DidEndScrollingAnimation。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
            guard let self, self.isAccessibilityScrolling, self.accessibilityScrollToken == token else { return }
            self.accessibilityScrollDidEnd()
        }
        return true
    }

    func accessibilityScrollDidEnd() {
        guard isAccessibilityScrolling else { return }
        isAccessibilityScrolling = false
        accessibilityScrollToken &+= 1
        onAccessibilityPageScrollEnd?()
        UIAccessibility.post(notification: .pageScrolled, argument: accessibilityPageStatus)
    }

    func cancelAccessibilityScroll() {
        isAccessibilityScrolling = false
        accessibilityScrollToken &+= 1
    }
}

@MainActor
final class HMChatListViewController: UIViewController, UITableViewDelegate {

    var tableView: HMChatFlippedTableView!
    var dataSource: UITableViewDiffableDataSource<HMChatListSection, HMChatListItem>!
    var policy = HMChatScrollPolicy()
    var config: HMChatListConfiguration = .empty
    var callbacks = HMChatListCallbacks()
    var headerReveal: HMChatHeaderReveal?

    var lastAppliedItems: [HMChatListItem] = []
    var lastDiffKeys: [HMChatListItem: HMChatRowDiffToken] = [:]
    var lastTopGaps: [HMChatListItem: CGFloat] = [:]
    var currentSessionKey: String?
    var requestedSessionKey: String?
    var hasAppliedOnce = false

    var pendingConfiguration: HMChatListConfiguration?
    var updateScheduled = false
    var sessionSwitchScheduled = false
    var layoutFollowUpScheduled = false
    var settleScheduled = false

    var isApplyingSnapshot = false
    var isMovingOffset = false
    var isExecutingCommands = false
    var isUpdatingInsets = false
    var isUpdatingRowHeights = false
    var isInitialLanding = false
    var hasPendingInitialPin = false
    var isUserGestureActive = false
    var isProgrammaticScrollAnimating = false
    var isJumpScrolling = false
    var prefetchInFlight = false

    var lastConfiguredHasMoreHistory = false
    var lastOffsetY: CGFloat = 0
    var lastAppliedInsetTop: CGFloat = 0
    var lastAppliedInsetBottom: CGFloat = 0
    var lastBoundsHeight: CGFloat = 0
    var lastReportedScrolling = false
    var lastReportedFollowing: Bool?

    var sessionChangeGeneration = 0
    var jumpToken = 0
    var activeJumpMessageID: UUID?
    var lastHandledCommandSerial: Int = Int.min

    var initialPinTask: Task<Void, Never>?
    var jumpTask: Task<Void, Never>?
    var idleRepaintTask: Task<Void, Never>?
    var prefetchRetryTask: Task<Void, Never>?

    var heightRecheckScheduled = false
    var heightRecheckRetryScheduled = false
    var pendingHeightRecheckItems = Set<HMChatListItem>()
    var lastHeightRecheckAt: CFTimeInterval = 0
    var recentlyReconfiguredAt: [HMChatListItem: CFTimeInterval] = [:]
    var notificationObservers: [NSObjectProtocol] = []

    override func loadView() {
        let root = UIView(frame: .zero)
        root.backgroundColor = .clear

        let listView = HMChatFlippedTableView(frame: root.bounds, style: .plain)
        // 带 scaleY:-1 transform 的 view 不用 Auto Layout 钉 anchor（frame 语义在翻转下易歧义）；
        // 与 Element X 一致用 frame + autoresizing，viewDidLayoutSubviews 里用 bounds/center 校正（不碰 frame）。
        listView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        listView.backgroundColor = .clear
        listView.separatorStyle = .none
        listView.allowsSelection = false
        listView.insetsContentViewsToSafeArea = false
        listView.contentInsetAdjustmentBehavior = .never
        listView.rowHeight = UITableView.automaticDimension
        listView.estimatedRowHeight = HMChatScrollPolicy.estimatedRowHeight
        listView.sectionHeaderTopPadding = 0
        listView.keyboardDismissMode = .none
        listView.alwaysBounceVertical = true
        listView.showsVerticalScrollIndicator = true
        listView.showsHorizontalScrollIndicator = false
        listView.decelerationRate = .normal
        listView.bottomEdgeEffect.isHidden = true
        // 核心：整个 table 垂直翻转，newest（index 0）位于视觉底部；cell.contentView 在配置时反向翻转。
        listView.transform = CGAffineTransform(scaleX: 1, y: -1)
        listView.onAccessibilityPageScrollStart = { [weak self] in
            guard let self else { return }
            self.initialPinTask?.cancel()
            self.initialPinTask = nil
            self.hasPendingInitialPin = false
            self.isInitialLanding = false
            self.isProgrammaticScrollAnimating = true
            self.execute(self.policy.handleDragBegan(self.makeScrollMetrics(offsetDelta: 0)))
            self.reportScrollingStateIfNeeded()
        }
        listView.onAccessibilityPageScrollEnd = { [weak self] in
            guard let self else { return }
            self.isProgrammaticScrollAnimating = false
            self.reportScrollingStateIfNeeded()
            self.scheduleSettle()
        }

        root.addSubview(listView)
        tableView = listView
        view = root
        configureDataSource()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        tableView.register(HMChatHostingCell.self, forCellReuseIdentifier: HMChatHostingCell.reuseIdentifier)
        tableView.delegate = self
        lastAppliedInsetTop = max(0, config.bottomObstruction)
        lastAppliedInsetBottom = headerContentInset()
        applyBottomObstructionImmediately()

        let center = NotificationCenter.default
        notificationObservers.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleWillEnterForeground()
            }
        })
    }

    deinit {
        initialPinTask?.cancel()
        jumpTask?.cancel()
        idleRepaintTask?.cancel()
        prefetchRetryTask?.cancel()
        for observer in notificationObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if tableView.bounds.size != view.bounds.size || abs(tableView.center.x - view.bounds.midX) > 0.5
            || abs(tableView.center.y - view.bounds.midY) > 0.5 {
            tableView.bounds = CGRect(origin: tableView.bounds.origin, size: view.bounds.size)
            tableView.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        }
        let boundsChanged = abs(tableView.bounds.height - lastBoundsHeight) > 0.5
        lastBoundsHeight = tableView.bounds.height
        // 布局回调内不嵌套 layoutIfNeeded / 滚动命令；bounds 变化后的贴底与重排统一排下一 main 异步拍。
        guard boundsChanged || (hasPendingInitialPin && tableView.bounds.height > 0) else { return }
        scheduleLayoutFollowUp()
    }

    func scheduleLayoutFollowUp() {
        guard !layoutFollowUpScheduled else { return }
        layoutFollowUpScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.layoutFollowUpScheduled = false
            self.handleAsyncLayoutFollowUp()
        }
    }

    func configureDataSource() {
        tableView.register(HMChatHostingCell.self, forCellReuseIdentifier: HMChatHostingCell.reuseIdentifier)
        dataSource = UITableViewDiffableDataSource<HMChatListSection, HMChatListItem>(
            tableView: tableView
        ) { [weak self] tableView, indexPath, item in
            let cell = tableView.dequeueReusableCell(
                withIdentifier: HMChatHostingCell.reuseIdentifier, for: indexPath
            ) as! HMChatHostingCell
            self?.configureCell(cell, for: item)
            return cell
        }
    }

    func configureCell(_ cell: HMChatHostingCell, for item: HMChatListItem) {
        if cell.representedItem != item {
            cell.lastReportedHeight = 0
            cell.lastHeightRecheckValue = 0
        }
        cell.representedItem = item
        cell.alpha = 1
        cell.contentView.alpha = 1
        cell.clipsToBounds = false
        cell.contentView.clipsToBounds = false
        cell.backgroundConfiguration = UIBackgroundConfiguration.clear()
        cell.backgroundColor = .clear
        cell.contentView.backgroundColor = .clear
        cell.accessibilityIdentifier = item.swiftIdentity
        cell.onSelfHeightChange = { [weak self] cellRef, height in
            self?.noteReportedRowHeight(height, from: cellRef)
        }
        cell.onTraitSizeChange = { [weak self] cellRef in
            guard let self, let item = cellRef.representedItem else { return }
            self.pendingHeightRecheckItems.insert(item)
            self.scheduleHeightRecheck()
        }
        let topGap = config.topGaps[item] ?? 0
        let content = config.decorateContent(config.contentBuilder(item))
        // 空态（pinsToBottom=false 的 .emptyState）行高铺满 header 至 composer 之间视口：内容顶部对齐且 Spacer 居中展开，
        // 避免 flipped 短内容欢迎页被压到 composer 上方。此时 maxOffsetY == bottomOffsetY，顶/底目标一致。
        let availableHeight = max(0, tableView.bounds.height - tableView.contentInset.top - tableView.contentInset.bottom)
        let minHeight = (item == .emptyState && availableHeight > 0.5) ? availableHeight : 0
        cell.contentConfiguration = UIHostingConfiguration {
            HMChatCellRootView(item: item, topGap: topGap, content: content, minHeight: minHeight) { [weak cell] height in
                guard let cell, cell.representedItem == item else { return }
                cell.onSelfHeightChange?(cell, height)
            }
        }.margins(.all, 0)
        // 每次配置后确保 contentView 反向翻转（固定赋 scaleY:-1，不连乘，重复配置幂等）。
        cell.contentView.transform = CGAffineTransform(scaleX: 1, y: -1)
    }

    // MARK: - 外部更新入口（SwiftUI 栈内绝不强制 layout；apply 全部在下一 main 异步拍）

    func applyInitial(configuration: HMChatListConfiguration,
                      callbacks: HMChatListCallbacks,
                      headerReveal: HMChatHeaderReveal?) {
        loadViewIfNeeded()
        self.callbacks = callbacks
        self.headerReveal = headerReveal
        sessionChangeGeneration &+= 1
        currentSessionKey = configuration.sessionKey
        requestedSessionKey = configuration.sessionKey
        self.config = configuration
        policy = HMChatScrollPolicy()
        lastReportedFollowing = nil
        isInitialLanding = true
        hasPendingInitialPin = true
        hasAppliedOnce = false
        lastOffsetY = HMChatScrollPolicy.bottomOffsetY(insetTop: max(0, configuration.bottomObstruction))
        applyBottomObstructionImmediately()
        // makeUIViewController 内允许无 layoutIfNeeded 的首帧数据写入；强制 layout + 精确贴底放下一异步拍。
        applyConfigurationNow(configuration, isInitialForSession: true, allowImmediateLayout: false)
    }

    func update(configuration: HMChatListConfiguration,
                callbacks: HMChatListCallbacks,
                headerReveal: HMChatHeaderReveal?) {
        loadViewIfNeeded()
        self.callbacks = callbacks
        self.headerReveal = headerReveal
        pendingConfiguration = configuration

        if configuration.sessionKey != requestedSessionKey {
            sessionChangeGeneration &+= 1
            cancelSessionScopedWork()
            requestedSessionKey = configuration.sessionKey
        }

        if configuration.sessionKey != currentSessionKey {
            scheduleSessionSwitchCommit()
            return
        }

        self.config = configuration
        applyBottomObstructionImmediately()
        schedulePendingConfigurationFlush()
    }

    func schedulePendingConfigurationFlush() {
        guard !updateScheduled else { return }
        updateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.updateScheduled = false
            // flushPendingConfiguration 内部按 currentSessionKey/requestedSessionKey 幂等过滤，旧块多跑一次无害且不会丢新配置。
            self.flushPendingConfiguration(force: false)
        }
    }

    func scheduleSessionSwitchCommit() {
        guard !sessionSwitchScheduled else { return }
        sessionSwitchScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.sessionSwitchScheduled = false
            // commit 内部校验 pending.sessionKey == requestedSessionKey，支持 B→C / B→A 快速连切收敛到最终目标会话。
            self.commitPendingSessionSwitchIfNeeded()
        }
    }

    /// 在 main 异步拍（非 SwiftUI 更新栈）提交会话 reset+apply；带 target session 与 generation 守卫并去重。
    func commitPendingSessionSwitchIfNeeded() {
        guard let pending = pendingConfiguration, pending.sessionKey == requestedSessionKey else { return }
        guard pending.sessionKey != currentSessionKey else {
            schedulePendingConfigurationFlush()
            return
        }
        pendingConfiguration = nil
        updateScheduled = false
        resetForSessionChange(to: pending.sessionKey)
        config = pending
        applyConfigurationNow(pending, isInitialForSession: true, allowImmediateLayout: true)
    }

    func flushPendingConfiguration(force: Bool = false) {
        guard isViewLoaded else { return }
        if !force, isProgrammaticScrollAnimating { return }
        guard HMChatScrollPolicy.canApplySnapshot(
            isTracking: tableView.isTracking,
            isDragging: tableView.isDragging,
            isDecelerating: tableView.isDecelerating,
            isApplying: isApplyingSnapshot,
            isJumping: isJumpScrolling,
            force: force
        ) else { return }
        guard let pending = pendingConfiguration else { return }
        guard pending.sessionKey == currentSessionKey else {
            // 仅当它不是仍在等待切换的目标会话时丢弃；会话提交块会消费目标会话配置。
            if pending.sessionKey != requestedSessionKey {
                pendingConfiguration = nil
            }
            return
        }
        pendingConfiguration = nil
        applyConfigurationNow(pending, isInitialForSession: false, allowImmediateLayout: true)
    }

    func deduplicatedItems(_ items: [HMChatListItem]) -> [HMChatListItem] {
        var seen = Set<HMChatListItem>()
        var result: [HMChatListItem] = []
        result.reserveCapacity(items.count)
        for item in items where item != .bottomAnchor && seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    func headerContentInset() -> CGFloat {
        max(0, config.topContentInset + config.topPaddingConstant)
    }

    // MARK: - flipped inset：contentInset.top=视觉底遮挡，contentInset.bottom=视觉顶 header

    func applyBottomObstructionImmediately() {
        guard isViewLoaded, !isUpdatingInsets else { return }
        let targetInsetTop = max(0, config.bottomObstruction)
        let targetInsetBottom = headerContentInset()
        let inset = tableView.contentInset
        let topChanged = abs(inset.top - targetInsetTop) > 0.5
        let bottomChanged = abs(inset.bottom - targetInsetBottom) > 0.5

        let pair = HMChatScrollPolicy.verticalScrollIndicatorInsets(
            bottomObstruction: targetInsetTop,
            headerInset: targetInsetBottom,
            boundsHeight: tableView.bounds.height
        )
        let targetIndicator = UIEdgeInsets(top: pair.top, left: 0, bottom: pair.bottom, right: 0)
        let indicatorNow = tableView.verticalScrollIndicatorInsets
        let indicatorChanged = abs(indicatorNow.top - targetIndicator.top) > 0.5
            || abs(indicatorNow.bottom - targetIndicator.bottom) > 0.5
        guard topChanged || bottomChanged || indicatorChanged else { return }

        let targetOffset: CGFloat? = {
            guard topChanged, tableView.bounds.height > 0,
                  !isUserScrollingActive, !isJumpScrolling else { return nil }
            return HMChatScrollPolicy.offsetAfterBottomInsetChange(
                oldOffsetY: tableView.contentOffset.y,
                oldInsetTop: inset.top,
                newInsetTop: targetInsetTop,
                contentHeight: tableView.contentSize.height,
                boundsHeight: tableView.bounds.height,
                insetBottom: targetInsetBottom,
                isFollowing: policy.mode == .following
            )
        }()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            self.isUpdatingInsets = true
            self.tableView.contentInset = UIEdgeInsets(
                top: targetInsetTop, left: inset.left, bottom: targetInsetBottom, right: inset.right
            )
            self.tableView.verticalScrollIndicatorInsets = targetIndicator
            self.isUpdatingInsets = false
            if let targetOffset {
                self.moveOffset(to: targetOffset)
            }
            self.tableView.setNeedsLayout()
        }
        CATransaction.commit()
        lastAppliedInsetTop = targetInsetTop
        lastAppliedInsetBottom = targetInsetBottom
        // composer 多行/统计条只改 inset 不改 bounds 时，空态 minHeight 也要在下一异步拍按新可用高度重算。
        if (topChanged || bottomChanged), lastAppliedItems.contains(.emptyState) {
            scheduleLayoutFollowUp()
        }
    }

    // MARK: - 会话重置（仅由异步路径调用；自身不嵌套 layoutIfNeeded）

    func cancelSessionScopedWork() {
        initialPinTask?.cancel()
        jumpTask?.cancel()
        idleRepaintTask?.cancel()
        prefetchRetryTask?.cancel()
        initialPinTask = nil
        jumpTask = nil
        idleRepaintTask = nil
        prefetchRetryTask = nil
        heightRecheckRetryScheduled = false
    }

    func resetForSessionChange(to newSessionKey: String) {
        cancelSessionScopedWork()
        tableView.cancelAccessibilityScroll()
        tableView.layer.removeAllAnimations()
        pendingConfiguration = nil
        updateScheduled = false
        settleScheduled = false

        currentSessionKey = newSessionKey
        requestedSessionKey = newSessionKey
        isApplyingSnapshot = false
        isMovingOffset = false
        isExecutingCommands = false
        isUpdatingInsets = false
        isUpdatingRowHeights = false
        isInitialLanding = true
        hasPendingInitialPin = true
        isUserGestureActive = false
        isProgrammaticScrollAnimating = false
        isJumpScrolling = false
        prefetchInFlight = false
        lastConfiguredHasMoreHistory = false
        activeJumpMessageID = nil
        lastReportedScrolling = false
        lastReportedFollowing = nil
        pendingHeightRecheckItems.removeAll()
        heightRecheckScheduled = false
        heightRecheckRetryScheduled = false
        recentlyReconfiguredAt.removeAll()
        let scrollingCB = callbacks.onScrollingChange
        DispatchQueue.main.async { scrollingCB(false) }

        policy = HMChatScrollPolicy()
        execute(policy.resetForSessionChange())

        for view in tableView.subviews {
            if let cell = view as? HMChatHostingCell {
                cell.contentConfiguration = nil
                cell.representedItem = nil
                cell.onSelfHeightChange = nil
            }
        }

        var emptySnapshot = NSDiffableDataSourceSnapshot<HMChatListSection, HMChatListItem>()
        emptySnapshot.appendSections([.main])
        dataSource.apply(emptySnapshot, animatingDifferences: false)
        lastAppliedItems = []
        lastDiffKeys = [:]
        lastTopGaps = [:]
        hasAppliedOnce = false
        applyBottomObstructionImmediately()
        moveOffset(to: bottomOffsetY())
        tableView.setNeedsLayout()
    }

    func handleWillEnterForeground() {
        guard isViewLoaded else { return }
        tableView.layoutIfNeeded()
        if policy.mode == .following, !isUserScrollingActive, !isJumpScrolling {
            pinBottomNow()
        } else {
            moveOffset(to: clampedContentOffsetY(tableView.contentOffset.y))
        }
        evaluatePrefetchDirectly()
    }
}
