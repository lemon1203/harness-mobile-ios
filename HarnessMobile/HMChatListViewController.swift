// UIKit 时间线主容器：非倒置 UICollectionView + compositional section(.estimated) + diffable data source（全部已加载可见行）。
// Wave2 集成约定：
// - contentBuilder 返回该行完整 SwiftUI 内容（行级 gutter/readableWidth 可放在 contentBuilder 内）；
//   VC 在外层统一包 HMChatCellRootView（topGap + .id(item.swiftIdentity) + HMChatRowHeightReporter），
//   并在调用 contentBuilder 前先调用 config.decorateContent（可用它统一注入 settings 等 R1 环境，见 HMChatCellRootView 注释）。
// - 同会话更新默认合并到下一 runloop 一次 apply；切会话立即重置并同步应用新会话首帧，保证首屏即贴底。

import SwiftUI
import UIKit
import Combine

/// 跨 cell 高度缓存条目：绑定 item 宽度、topGap、布局 epoch 与内容 diffToken，带最近使用时间供有界裁剪。
struct HMChatRowHeightCacheEntry {
    var width: CGFloat
    var size: CGSize
    var topGap: CGFloat
    var layoutEpoch: String
    var diffToken: HMChatRowDiffToken?
    var lastUsedAt: UInt64
}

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

    /// VC 级跨 cell SwiftUI 高度缓存（同 item + 同宽度 + 同 layoutEpoch + 同 diffToken + 同 topGap 才命中）。
    var rowHeightCache: [HMChatListItem: HMChatRowHeightCacheEntry] = [:]
    var rowHeightCacheClock: UInt64 = 0
    var resolvedHeightCacheEpoch = ""
    var heightCacheInvalidationCancellable: AnyCancellable?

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
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self]) {
            (controller: HMChatListViewController, _: UITraitCollection) in
            controller.refreshHeightCacheEpochIfNeeded()
        }
        resolvedHeightCacheEpoch = currentHeightCacheEpoch()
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
        if boundsChanged, collectionView.bounds.height > 0, hasPendingInitialPin {
            // 0 尺寸时 startInitialBottomReveal 保留了 pending；bounds 到位后在下一 runloop（布局外）重启 reveal。
            let generation = sessionChangeGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sessionChangeGeneration == generation,
                      self.hasPendingInitialPin else { return }
                self.startInitialBottomReveal()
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
        cell.reusesMeasurement = false
        refreshHeightCacheEpochIfNeeded()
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
        let token = config.itemDiffKeys[item]
        let epoch = resolvedHeightCacheEpoch
        let content = config.decorateContent(config.contentBuilder(item))
        cell.contentConfiguration = UIHostingConfiguration {
            HMChatCellRootView(item: item, topGap: topGap, content: content) { [weak cell] height in
                guard let cell, cell.representedItem == item else { return }
                cell.onSelfHeightChange?(cell, height)
            }
        }.margins(.all, 0)
        cell.onMeasuredSize = { [weak self] cellRef, size, measuredWidth in
            guard let self, cellRef.representedItem == item else { return }
            self.storeRowHeightMeasurement(
                size, width: measuredWidth, for: item, topGap: topGap, epoch: epoch, token: token
            )
        }

        // 跨 cell 高度缓存命中：预填 measurement 并置独立标记，preferredLayoutAttributesFitting 直接复用、不调 super。
        // 不影响 reusesMeasurement（apply 窗口临时标志）；未命中或宽度/epoch/token/topGap 不符则照常 super 实测并回写。
        let offeredWidth = collectionView.bounds.width
        if offeredWidth > 0.5, let entry = rowHeightCache[item] {
            let tokenMatches = entry.diffToken?.isEqual(to: token) ?? (token == nil)
            let topGapMatches = abs(entry.topGap - topGap) < 0.5
            if HMChatScrollPolicy.shouldReuseCachedRowHeight(
                entryWidth: entry.width,
                offeredWidth: offeredWidth,
                entryEpoch: entry.layoutEpoch,
                currentEpoch: epoch,
                tokenMatches: tokenMatches,
                topGapMatches: topGapMatches
            ) {
                cell.measurement = (width: entry.width, size: entry.size)
                cell.reusesPrefilledMeasurement = true
                rowHeightCacheClock &+= 1
                var touched = entry
                touched.lastUsedAt = rowHeightCacheClock
                rowHeightCache[item] = touched
            }
        }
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
        self.config = configuration
        // 内部按 bottom/indicator 实际变化自守卫；baseTopInset 变化而遮挡未变时也立即同步 indicator top。
        applyBottomObstructionImmediately()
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
        refreshHeightCacheEpochIfNeeded()
        bindHeightCacheInvalidation(from: configuration)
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
        // reconfigure / reload 对应 item 的跨 cell 高度缓存一律先失效，待本次布局 super 实测后回写新高度。
        for item in Set(reconfigured).union(configuration.reloadItems) {
            rowHeightCache.removeValue(forKey: item)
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
            if syncShortContentTopInset() {
                collectionView.layoutIfNeeded()
            }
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

    /// indicator 轨道 top 固定 baseTopInset（不随短内容 contentInset.top 放大），bottom 随当前底部遮挡。
    private func currentVerticalScrollIndicatorInsets(bottom: CGFloat? = nil) -> UIEdgeInsets {
        let pair = HMChatScrollPolicy.verticalScrollIndicatorInsets(
            baseTopInset: baseTopInset(),
            obstruction: bottom ?? collectionView.contentInset.bottom,
            boundsHeight: collectionView.bounds.height
        )
        return UIEdgeInsets(top: pair.top, left: 0, bottom: pair.bottom, right: 0)
    }

    func applyBottomObstructionImmediately() {
        guard isViewLoaded else { return }
        let targetBottom = max(0, config.bottomObstruction)
        let inset = collectionView.contentInset
        let oldBottom = inset.bottom
        let targetIndicator = currentVerticalScrollIndicatorInsets(bottom: targetBottom)
        let indicatorNow = collectionView.verticalScrollIndicatorInsets
        let bottomChanged = abs(oldBottom - targetBottom) > 0.5
        let indicatorChanged = abs(indicatorNow.top - targetIndicator.top) > 0.5
            || abs(indicatorNow.bottom - targetIndicator.bottom) > 0.5
        guard bottomChanged || indicatorChanged else { return }

        // 先 flush 未提交布局再读 contentSize / 距底，避免按过期高度贴底或误判近底；offset 决策走纯函数策略。
        collectionView.layoutIfNeeded()
        let freshInset = collectionView.contentInset
        let offsetBefore = collectionView.contentOffset.y
        let contentHeight = collectionView.contentSize.height
        let boundsHeight = collectionView.bounds.height
        let insetTop = freshInset.top
        let shouldAdjustOffset = bottomChanged && boundsHeight > 0
            && !isUserScrollingActive && !isJumpScrolling
        let targetOffsetY = shouldAdjustOffset
            ? HMChatScrollPolicy.offsetAfterBottomInsetChange(
                oldOffsetY: offsetBefore,
                oldInsetBottom: oldBottom,
                newInsetBottom: targetBottom,
                contentHeight: contentHeight,
                boundsHeight: boundsHeight,
                insetTop: insetTop,
                isFollowing: policy.mode == .following
            )
            : nil

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            self.isUpdatingInsets = true
            self.collectionView.contentInset = UIEdgeInsets(
                top: freshInset.top, left: freshInset.left, bottom: targetBottom, right: freshInset.right
            )
            self.collectionView.verticalScrollIndicatorInsets = targetIndicator
            self.isUpdatingInsets = false
            self.collectionView.layoutIfNeeded()
            if let targetOffsetY {
                self.moveOffset(to: targetOffsetY)
            }
        }
        CATransaction.commit()
        lastAppliedInsetBottom = collectionView.adjustedContentInset.bottom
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
        collectionView.verticalScrollIndicatorInsets = currentVerticalScrollIndicatorInsets()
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
        rowHeightCache.removeAll()
        rowHeightCacheClock = 0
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
        collectionView.verticalScrollIndicatorInsets = currentVerticalScrollIndicatorInsets()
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
        // 实际行高已偏离 layout frame（图片加载/异步块/disclosure 等）：旧跨 cell 缓存一并作废，待 super 实测回写。
        rowHeightCache.removeValue(forKey: item)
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
            rowHeightCache.removeValue(forKey: item)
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

    // MARK: - 跨 cell 高度缓存维护（epoch / 失效 / 有界裁剪）

    /// 布局 epoch：settings 布局签名（ChatView 侧计算）+ 当前 trait 动态字号类别 / 粗体 legibility / 屏幕缩放。
    func currentHeightCacheEpoch() -> String {
        let category = traitCollection.preferredContentSizeCategory.rawValue
        let legibility = String(describing: traitCollection.legibilityWeight)
        let scale = traitCollection.displayScale
        return "\(config.layoutEpoch)|\(category)|\(legibility)|\(scale)"
    }

    func refreshHeightCacheEpochIfNeeded() {
        let epoch = currentHeightCacheEpoch()
        guard epoch != resolvedHeightCacheEpoch else { return }
        let hadEpoch = !resolvedHeightCacheEpoch.isEmpty
        resolvedHeightCacheEpoch = epoch
        // 首次建立 epoch 时缓存尚为空；后续 epoch 变化（字号/动态类型/粗体/过程策略等）清全量缓存与可见 cell 预填状态。
        guard hadEpoch else { return }
        rowHeightCache.removeAll()
        for case let cell as HMChatHostingCell in collectionView.visibleCells {
            cell.invalidateMeasurement()
        }
    }

    func bindHeightCacheInvalidation(from configuration: HMChatListConfiguration) {
        heightCacheInvalidationCancellable = configuration.heightCacheInvalidationPublisher?.sink { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.rowHeightCache.removeAll()
                // 可见 cell 若上一轮来自跨 cell 预填，撤掉预填复用标记让它下次 sizing 走 super 实测；
                // 保留 cell.measurement 与 reusesMeasurement，不额外清空、不主动触发布局或 offset 写入。
                guard self.isViewLoaded else { return }
                for case let cell as HMChatHostingCell in self.collectionView.visibleCells {
                    cell.reusesPrefilledMeasurement = false
                }
            }
        }
    }

    func storeRowHeightMeasurement(_ size: CGSize,
                                   width: CGFloat,
                                   for item: HMChatListItem,
                                   topGap: CGFloat,
                                   epoch: String,
                                   token: HMChatRowDiffToken?) {
        guard width > 0.5, size.height > 0.5, epoch == resolvedHeightCacheEpoch else { return }
        rowHeightCacheClock &+= 1
        rowHeightCache[item] = HMChatRowHeightCacheEntry(
            width: width, size: size, topGap: topGap,
            layoutEpoch: epoch, diffToken: token, lastUsedAt: rowHeightCacheClock
        )
        let maxEntries = HMChatScrollPolicy.rowHeightCacheMaxEntries
        guard rowHeightCache.count > maxEntries else { return }
        let target = HMChatScrollPolicy.rowHeightCachePruneTarget
        let oldestFirst = rowHeightCache.sorted { $0.value.lastUsedAt < $1.value.lastUsedAt }.map(\.key)
        for key in oldestFirst.prefix(max(0, rowHeightCache.count - target)) {
            rowHeightCache.removeValue(forKey: key)
        }
    }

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
            try? await Task.sleep(for: .milliseconds(Int(delay * 1000)))
            guard !Task.isCancelled, let self else { return }
            self.performIdleRepaint()
        }
    }

    func performIdleRepaint() {
        guard isViewLoaded, !isApplyingSnapshot else { return }
        let now = CACurrentMediaTime()
        let hasActivePrependAnchor = pendingPrependAnchor.map { $0.expiresAt > now } ?? false
        guard HMChatScrollPolicy.shouldRunIdleRepaint(
            isUserScrollingActive: isUserScrollingActive || isUserGestureActive,
            isProgrammaticScrollAnimating: isProgrammaticScrollAnimating,
            isJumping: isJumpScrolling,
            hasPendingPrepend: deferredPrependPending || hasActivePrependAnchor
        ) else {
            // 滚动/动画/跳转/前插锚定中：刷新待刷条目时间戳（防 >2s 持续阻塞被 TTL 丢弃），0.45s 后短重试直至空闲一次处理。
            recentlyReconfiguredAt = recentlyReconfiguredAt.mapValues { _ in now }
            if !recentlyReconfiguredAt.isEmpty {
                scheduleIdleRepaint(delay: 0.45)
            }
            return
        }
        recentlyReconfiguredAt = recentlyReconfiguredAt.filter { now - $0.value < 2.0 }
        guard !recentlyReconfiguredAt.isEmpty else { return }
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
            rowHeightCache.removeValue(forKey: item)
        }
        guard !reloadTargets.isEmpty else { return }
        for item in reloadTargets {
            recentlyReconfiguredAt.removeValue(forKey: item)
        }
        var snapshot = currentSnapshot
        let present = reloadTargets.filter { snapshot.indexOfItem($0) != nil }
        guard !present.isEmpty else { return }
        // idle reload 的目的就是刷新像素与高度：对应 item 不走跨 cell 预填，强制 super 实测。
        for item in present {
            rowHeightCache.removeValue(forKey: item)
        }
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
