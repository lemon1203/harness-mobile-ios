// UIKit 时间线主容器：非倒置 UICollectionView + compositional section(.estimated) + diffable data source（全部已加载可见行）。
// Wave2 集成约定：
// - contentBuilder 返回该行完整 SwiftUI 内容（行级 gutter/readableWidth 可放在 contentBuilder 内）；
//   VC 在外层统一包 HMChatCellRootView（topGap + .id(item.swiftIdentity) + HMChatRowHeightReporter），
//   并在调用 contentBuilder 前先调用 config.decorateContent（可用它统一注入 settings 等 R1 环境，见 HMChatCellRootView 注释）。
// - 同会话更新默认合并到下一 runloop 一次 apply；切会话立即重置并同步应用新会话首帧，保证首屏即贴底。

import SwiftUI
import UIKit
import Combine

@MainActor
final class HMChatListViewController: UIViewController, UICollectionViewDelegate {

    var collectionView: UICollectionView!
    var dataSource: UICollectionViewDiffableDataSource<HMChatListSection, HMChatListItem>!
    var policy = HMChatScrollPolicy()
    var config: HMChatListConfiguration = .empty
    var callbacks = HMChatListCallbacks()
    var headerReveal: HMChatHeaderReveal?

    var lastAppliedItems: [HMChatListItem] = []
    var lastDiffKeys: [HMChatListItem: HMChatRowDiffToken] = [:]
    var lastTopGaps: [HMChatListItem: CGFloat] = [:]
    var currentSessionKey: String?
    var hasAppliedOnce = false

    var pendingConfiguration: HMChatListConfiguration?
    var updateScheduled = false
    /// 惯性减速期间到达的前插配置暂挂：写 offset 会打断减速，等 settle / 手指接管再一次性应用。
    var deferredPrependPending = false

    var isApplyingSnapshot = false
    var isMovingOffset = false
    var isExecutingCommands = false
    var isStabilizingPrependAnchor = false
    var isUpdatingInsets = false

    var hasLaidOutContent = false
    var isInitialLanding = false
    var hasPendingInitialPin = false
    var isUserGestureActive = false
    var isProgrammaticScrollAnimating = false
    var isJumpScrolling = false
    var prefetchInFlight = false
    var prefetchRetryTask: Task<Void, Never>?
    var lastConfiguredHasMoreHistory = false

    var lastOffsetY: CGFloat = 0
    var lastRealOffsetDelta: CGFloat = 0
    var lastAppliedInsetBottom: CGFloat = 0
    var lastAppliedInsetTop: CGFloat = 0
    var lastBoundsHeight: CGFloat = 0
    var lastReportedScrolling = false

    var sessionChangeGeneration = 0
    var jumpToken = 0
    var activeJumpMessageID: UUID?
    var lastHandledCommandSerial: Int = Int.min

    var initialPinTask: Task<Void, Never>?
    var jumpTask: Task<Void, Never>?
    var idleRepaintTask: Task<Void, Never>?
    var heightInvalidationScheduled = false
    var recentlyReconfiguredAt: [HMChatListItem: CFTimeInterval] = [:]
    var pendingHeightInvalidationItems = Set<HMChatListItem>()

    var pendingPrependAnchor: HMChatPendingPrependAnchor?
    var notificationObservers: [NSObjectProtocol] = []

    override func loadView() {
        let layout = makeCompositionalLayout()
        let listView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        listView.backgroundColor = .clear
        listView.alwaysBounceVertical = true
        listView.contentInsetAdjustmentBehavior = .never
        listView.showsVerticalScrollIndicator = true
        listView.showsHorizontalScrollIndicator = false
        listView.decelerationRate = .normal
        // 收键盘统一由 scrollViewWillBeginDragging 主动 resignFirstResponder（任意方向拖动即收），避免系统交互拖拽二次冲突。
        listView.keyboardDismissMode = .none
        // iOS 26 在浮动 composer 下方默认绘制灰色 bottom edge slab，本项目已有 HMComposerBackdrop 渐进模糊，关闭系统灰板。
        listView.bottomEdgeEffect.isHidden = true
        collectionView = listView
        view = listView
        configureDataSource()
    }

    func makeCompositionalLayout() -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { (_: Int, _: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection? in
            let itemSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0),
                heightDimension: .estimated(HMChatScrollPolicy.estimatedRowHeight)
            )
            let item = NSCollectionLayoutItem(layoutSize: itemSize)
            item.edgeSpacing = NSCollectionLayoutEdgeSpacing(
                leading: .fixed(0), top: .fixed(0), trailing: .fixed(0), bottom: .fixed(0)
            )
            let groupSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0),
                heightDimension: .estimated(HMChatScrollPolicy.estimatedRowHeight)
            )
            let group = NSCollectionLayoutGroup.vertical(layoutSize: groupSize, subitems: [item])
            let section = NSCollectionLayoutSection(group: group)
            // flowGap / turnGap 差值全部折算进每项的 topGap（cell 根视图 padding），实现像素级等价且自撑开包含间距。
            section.interGroupSpacing = 0
            section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 2, trailing: 0)
            return section
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        collectionView.delegate = self
        lastAppliedInsetBottom = config.bottomObstruction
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
        let boundsChanged = abs(collectionView.bounds.height - lastBoundsHeight) > 0.5
        lastBoundsHeight = collectionView.bounds.height
        super.viewDidLayoutSubviews()
        guard !isUpdatingInsets else { return }

        stabilizePendingPrependAnchorIfNeeded()

        if collectionView.contentSize.height > 0.5, collectionView.bounds.height > 0 {
            hasLaidOutContent = true
        }
        if boundsChanged, policy.mode == .following, !isUserScrollingActive, !isJumpScrolling {
            pinBottomSynchronously()
        } else if policy.mode == .following, !isUserScrollingActive, !isApplyingSnapshot,
                  !isExecutingCommands, !isInitialLanding, !isProgrammaticScrollAnimating,
                  !hasPendingInitialPin {
            let distance = currentBottomDistance()
            if distance > 0.5 || distance < -0.5 {
                pinBottomSynchronously()
            }
        }
    }

    func configureDataSource() {
        let registration = UICollectionView.CellRegistration<HMChatHostingCell, HMChatListItem> { [weak self] cell, _, item in
            self?.configureCell(cell, for: item)
        }
        dataSource = UICollectionViewDiffableDataSource<HMChatListSection, HMChatListItem>(
            collectionView: collectionView
        ) { collectionView, indexPath, item in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: item)
        }
    }

    func configureCell(_ cell: HMChatHostingCell, for item: HMChatListItem) {
        cell.invalidateMeasurement()
        cell.representedItem = item
        cell.lastReportedHeight = 0
        cell.alpha = 1
        cell.contentView.alpha = 1
        cell.backgroundConfiguration = UIBackgroundConfiguration.clear()
        cell.backgroundColor = .clear
        cell.contentView.backgroundColor = .clear
        cell.accessibilityIdentifier = item.swiftIdentity
        cell.onSelfHeightChange = { [weak self] cellRef, height in
            self?.noteReportedRowHeight(height, from: cellRef)
        }
        let topGap = config.topGaps[item] ?? 0
        let content = config.decorateContent(config.contentBuilder(item))
        cell.contentConfiguration = UIHostingConfiguration {
            HMChatCellRootView(item: item, topGap: topGap, content: content) { [weak cell] height in
                guard let cell, cell.representedItem == item else { return }
                cell.onSelfHeightChange?(cell, height)
            }
        }.margins(.all, 0)
    }

    // MARK: - 外部更新入口

    func applyInitial(configuration: HMChatListConfiguration,
                      callbacks: HMChatListCallbacks,
                      headerReveal: HMChatHeaderReveal?) {
        loadViewIfNeeded()
        self.callbacks = callbacks
        self.headerReveal = headerReveal
        self.config = configuration
        currentSessionKey = configuration.sessionKey
        sessionChangeGeneration &+= 1
        isInitialLanding = true
        hasPendingInitialPin = true
        hasLaidOutContent = false
        lastOffsetY = -baseTopInset()
        applyConfigurationNow(configuration, isInitialForSession: true)
    }

    func update(configuration: HMChatListConfiguration,
                callbacks: HMChatListCallbacks,
                headerReveal: HMChatHeaderReveal?) {
        loadViewIfNeeded()
        self.callbacks = callbacks
        self.headerReveal = headerReveal
        if configuration.sessionKey != currentSessionKey {
            resetForSessionChange(to: configuration.sessionKey)
            self.config = configuration
            applyConfigurationNow(configuration, isInitialForSession: true)
            return
        }
        let bottomChanged = abs(configuration.bottomObstruction - config.bottomObstruction) > 0.5
        self.config = configuration
        if bottomChanged {
            applyBottomObstructionImmediately()
        }
        // 同会话普通更新合并到下一 runloop 一次 apply：合并 store 同帧多次发布与 topGap/config 抖动。
        pendingConfiguration = configuration
        guard !updateScheduled else { return }
        updateScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.flushPendingConfiguration()
        }
    }

    /// 新配置是否在旧列表前方插入了新行（本机/远程更早历史页）。用于判断是否需要在惯性中暂挂。
    func configurationPrepends(_ configuration: HMChatListConfiguration) -> Bool {
        guard lastAppliedItems.contains(where: { $0.messageID != nil }) else { return false }
        let newItems = deduplicatedItems(configuration.items)
        let newSet = Set(newItems)
        guard let oldAnchor = lastAppliedItems.first(where: { $0.messageID != nil && newSet.contains($0) }) else { return false }
        return HMChatScrollPolicy.estimatedPrependShift(
            oldIDs: lastAppliedItems.map(\.swiftIdentity),
            newIDs: newItems.map(\.swiftIdentity),
            anchorID: oldAnchor.swiftIdentity
        ) > 0
    }

    func flushPendingConfiguration(force: Bool = false) {
        updateScheduled = false
        guard let pending = pendingConfiguration else { return }
        pendingConfiguration = nil
        guard pending.sessionKey == currentSessionKey else {
            deferredPrependPending = false
            return
        }
        // 惯性减速中：diffable apply / 预补偿 / 锚定都要写 offset，会打断减速。只挂起「前插」，
        // 用户拖动中（isTracking）仍即时应用以保证连续取历史；前插以外的流式/配置更新照旧。
        if !force, collectionView.isDecelerating, !collectionView.isTracking,
           configurationPrepends(pending) {
            pendingConfiguration = pending
            deferredPrependPending = true
            return
        }
        deferredPrependPending = false
        applyConfigurationNow(pending, isInitialForSession: false)
    }

    func applyConfigurationNow(_ configuration: HMChatListConfiguration, isInitialForSession: Bool) {
        loadViewIfNeeded()
        // 首帧/切会话时 viewDidLoad 里的 config 还是旧值（.empty 的 bottomObstruction=0）：
        // 在布局前先按新 config 同步底部 inset，避免首帧贴底按 composer 之下计算后再闪回。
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
            applyPreservingPosition(
                snapshot,
                reconfigured: reconfigured,
                reloaded: reloadArray,
                isInitialForSession: isInitialForSession
            )
            lastAppliedItems = orderedItems
            lastDiffKeys = configuration.itemDiffKeys
            lastTopGaps = configuration.topGaps
            markRecentlyReconfigured(reconfigured)
        } else {
            // items 与 diff key 均未变，但 bottomObstruction/可见性短内容状态可能变化：仍需同步 inset 与贴底。
            collectionView.layoutIfNeeded()
            syncShortContentTopInset()
        }

        lastAppliedInsetBottom = collectionView.adjustedContentInset.bottom
        hasAppliedOnce = true

        if isInitialForSession || hasPendingInitialPin {
            startInitialBottomReveal()
        } else if policy.mode == .following, !isUserScrollingActive, !isJumpScrolling {
            pinBottomSynchronously()
        }
        evaluatePrefetchDirectly()
    }

    func deduplicatedItems(_ items: [HMChatListItem]) -> [HMChatListItem] {
        var seen = Set<HMChatListItem>()
        var result: [HMChatListItem] = []
        result.reserveCapacity(items.count)
        for item in items where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    func baseTopInset() -> CGFloat {
        config.topPaddingConstant + config.topContentInset
    }

    // MARK: - 底部 obstruction 与短内容 inset

    func applyBottomObstructionImmediately() {
        guard isViewLoaded else { return }
        let targetBottom = max(0, config.bottomObstruction)
        let inset = collectionView.contentInset
        guard abs(inset.bottom - targetBottom) > 0.5 else { return }
        isUpdatingInsets = true
        collectionView.contentInset = UIEdgeInsets(top: inset.top, left: inset.left, bottom: targetBottom, right: inset.right)
        collectionView.verticalScrollIndicatorInsets = collectionView.contentInset
        isUpdatingInsets = false
        lastAppliedInsetBottom = collectionView.adjustedContentInset.bottom
        if policy.mode == .following, !isUserScrollingActive, hasLaidOutContent, !isJumpScrolling {
            pinBottomSynchronously()
        }
    }

    /// 同步短内容顶部留白；返回是否真的改了 contentInset（调用方据此决定是否还要再 layout 一次）。
    @discardableResult
    func syncShortContentTopInset() -> Bool {
        guard isViewLoaded, collectionView.bounds.height > 0, !isUpdatingInsets else { return false }
        let baseTop = baseTopInset()
        let targetTop = HMChatScrollPolicy.shortContentTopInset(
            contentHeight: collectionView.contentSize.height,
            boundsHeight: collectionView.bounds.height,
            insetBottom: collectionView.contentInset.bottom,
            baseTopInset: baseTop,
            pinsToBottom: config.pinsToBottom
        )
        let inset = collectionView.contentInset
        guard abs(inset.top - targetTop) > 0.5 else { return false }
        isUpdatingInsets = true
        collectionView.contentInset = UIEdgeInsets(top: targetTop, left: inset.left, bottom: inset.bottom, right: inset.right)
        collectionView.verticalScrollIndicatorInsets = collectionView.contentInset
        isUpdatingInsets = false
        lastAppliedInsetTop = collectionView.adjustedContentInset.top
        return true
    }

    // MARK: - 会话重置

    func resetForSessionChange(to newSessionKey: String) {
        sessionChangeGeneration &+= 1
        initialPinTask?.cancel()
        jumpTask?.cancel()
        idleRepaintTask?.cancel()
        prefetchRetryTask?.cancel()
        collectionView.layer.removeAllAnimations()

        currentSessionKey = newSessionKey
        isApplyingSnapshot = false
        isMovingOffset = false
        isExecutingCommands = false
        isStabilizingPrependAnchor = false
        isInitialLanding = true
        hasPendingInitialPin = true
        hasLaidOutContent = false
        isUserGestureActive = false
        isProgrammaticScrollAnimating = false
        isJumpScrolling = false
        lastConfiguredHasMoreHistory = false
        prefetchInFlight = false
        pendingPrependAnchor = nil
        pendingHeightInvalidationItems.removeAll()
        heightInvalidationScheduled = false
        recentlyReconfiguredAt.removeAll()
        activeJumpMessageID = nil
        lastRealOffsetDelta = 0
        lastReportedScrolling = false
        pendingConfiguration = nil
        updateScheduled = false
        deferredPrependPending = false
        callbacks.onScrollingChange(false)

        _ = policy.resetForSessionChange()
        policy = HMChatScrollPolicy()

        // 释放复用池内旧会话 cell 的 SwiftUI 托管内容（含池中未挂载 cell），避免跨会话残影与内存囤积。
        for view in collectionView.subviews {
            if let cell = view as? HMChatHostingCell {
                cell.contentConfiguration = nil
                cell.measurement = nil
                cell.representedItem = nil
            }
        }

        var emptySnapshot = NSDiffableDataSourceSnapshot<HMChatListSection, HMChatListItem>()
        emptySnapshot.appendSections([.main])
        dataSource.apply(emptySnapshot, animatingDifferences: false)
        lastAppliedItems = []
        lastDiffKeys = [:]
        lastTopGaps = [:]
        lastAppliedInsetTop = baseTopInset()
        collectionView.contentInset = UIEdgeInsets(top: baseTopInset(), left: 0, bottom: max(0, config.bottomObstruction), right: 0)
        collectionView.verticalScrollIndicatorInsets = collectionView.contentInset
        moveOffset(to: -collectionView.adjustedContentInset.top)
    }

    // MARK: - 高度自报告驱动局部失效（打字机换行 / 图片异步加载 / 冷解析回填）

    func noteReportedRowHeight(_ height: CGFloat, from cell: HMChatHostingCell) {
        guard height > 0.5, let item = cell.representedItem, !isApplyingSnapshot else { return }
        guard abs(height - cell.lastReportedHeight) > 0.5 else { return }
        cell.lastReportedHeight = height
        guard let indexPath = dataSource.indexPath(for: item),
              let frame = collectionView.collectionViewLayout.layoutAttributesForItem(at: indexPath)?.frame,
              abs(frame.height - height) > 0.5 else { return }
        cell.invalidateMeasurement()
        pendingHeightInvalidationItems.insert(item)
        guard !heightInvalidationScheduled else { return }
        heightInvalidationScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.performPendingHeightInvalidations()
        }
    }

    func performPendingHeightInvalidations() {
        heightInvalidationScheduled = false
        guard isViewLoaded, !pendingHeightInvalidationItems.isEmpty, !isApplyingSnapshot else {
            pendingHeightInvalidationItems.removeAll()
            return
        }
        let items = pendingHeightInvalidationItems
        pendingHeightInvalidationItems.removeAll()
        var indexPaths: [IndexPath] = []
        for item in items {
            for case let cell as HMChatHostingCell in collectionView.visibleCells where cell.representedItem == item {
                cell.invalidateMeasurement()
            }
            if let ip = dataSource.indexPath(for: item) {
                indexPaths.append(ip)
            }
        }
        guard !indexPaths.isEmpty else { return }

        // 非跟随模式下先捕获阅读锚：锚行上方图片/异步块长高时同步补偿 offset，屏幕阅读位置不动。
        let holdAnchor = (policy.mode == .browsing || isUserScrollingActive) ? capturePositionAnchor() : nil
        let offsetBefore = collectionView.contentOffset.y
        let context = UICollectionViewLayoutInvalidationContext()
        context.invalidateItems(at: indexPaths)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            collectionView.collectionViewLayout.invalidateLayout(with: context)
            collectionView.layoutIfNeeded()
        }
        CATransaction.commit()

        syncShortContentTopInset()
        if policy.mode == .following, !isUserScrollingActive, !isJumpScrolling {
            pinBottomSynchronously()
        } else if let holdAnchor {
            _ = convergeOffsetPreservingAnchor(holdAnchor, offsetBefore: offsetBefore, maxPasses: 8)
        }
    }

    // MARK: - 闲置近屏 reload（修 reconfigure 残影 / 无障碍旧像素，OpenCode 生产经验）

    func markRecentlyReconfigured(_ items: [HMChatListItem]) {
        guard !items.isEmpty else { return }
        let now = CACurrentMediaTime()
        for item in items {
            recentlyReconfiguredAt[item] = now
        }
        scheduleIdleRepaint()
    }

    func scheduleIdleRepaint() {
        idleRepaintTask?.cancel()
        idleRepaintTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self else { return }
            self.performIdleRepaint()
        }
    }

    func performIdleRepaint() {
        guard isViewLoaded, !isApplyingSnapshot, !isJumpScrolling else { return }
        let now = CACurrentMediaTime()
        recentlyReconfiguredAt = recentlyReconfiguredAt.filter { now - $0.value < 2.0 }
        guard !recentlyReconfiguredAt.isEmpty, policy.mode != .following || !isUserScrollingActive else { return }
        let inset = collectionView.adjustedContentInset
        let visibleRect = CGRect(
            x: 0,
            y: collectionView.contentOffset.y - inset.top - collectionView.bounds.height * 0.5,
            width: collectionView.bounds.width,
            height: collectionView.bounds.height * 2.0 + inset.top + inset.bottom
        )
        let currentSnapshot = dataSource.snapshot()
        var reloadTargets: [HMChatListItem] = []
        var staleItems: [HMChatListItem] = []
        for (item, _) in recentlyReconfiguredAt {
            guard currentSnapshot.indexOfItem(item) != nil else {
                staleItems.append(item)
                continue
            }
            guard let ip = dataSource.indexPath(for: item),
                  let frame = collectionView.collectionViewLayout.layoutAttributesForItem(at: ip)?.frame,
                  frame.intersects(visibleRect) else { continue }
            if let cell = collectionView.cellForItem(at: ip), cellIsPresentingSheet(cell) { continue }
            reloadTargets.append(item)
        }
        for item in staleItems {
            recentlyReconfiguredAt.removeValue(forKey: item)
        }
        guard !reloadTargets.isEmpty else { return }
        for item in reloadTargets {
            recentlyReconfiguredAt.removeValue(forKey: item)
        }
        var snapshot = currentSnapshot
        let present = reloadTargets.filter { snapshot.indexOfItem($0) != nil }
        guard !present.isEmpty else { return }
        snapshot.reloadItems(present)
        applyPreservingPosition(snapshot, reconfigured: [], reloaded: present, isInitialForSession: false)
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

    func handleWillEnterForeground() {
        guard isViewLoaded else { return }
        collectionView.layoutIfNeeded()
        syncShortContentTopInset()
        if policy.mode == .following {
            pinBottomSynchronously()
        } else {
            moveOffset(to: clampedContentOffsetY(collectionView.contentOffset.y))
        }
    }
}
