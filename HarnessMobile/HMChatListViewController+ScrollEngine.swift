// flipped 时间线滚动引擎：UIScrollViewDelegate → HMChatScrollPolicy（flipped 25pt / 下拉松手 / 2.8 屏预取）→ UIKit 执行。
// 跳转使用转换后的 row 视觉 frame 直接收敛，无前插 preShift / converge / stabilize 逻辑。
import UIKit

extension HMChatListViewController {

    var isUserScrollingActive: Bool {
        tableView.isTracking || tableView.isDragging || tableView.isDecelerating
    }

    func currentBottomDistance() -> CGFloat {
        HMChatScrollPolicy.distanceFromBottom(offsetY: tableView.contentOffset.y, insetTop: tableView.contentInset.top)
    }

    func currentDistanceFromTop() -> CGFloat {
        HMChatScrollPolicy.distanceFromTop(
            offsetY: tableView.contentOffset.y,
            contentHeight: tableView.contentSize.height,
            boundsHeight: tableView.bounds.height,
            insetTop: tableView.contentInset.top,
            insetBottom: tableView.contentInset.bottom
        )
    }

    func currentPullOverscroll() -> CGFloat {
        HMChatScrollPolicy.pullOverscroll(
            offsetY: tableView.contentOffset.y,
            contentHeight: tableView.contentSize.height,
            boundsHeight: tableView.bounds.height,
            insetTop: tableView.contentInset.top,
            insetBottom: tableView.contentInset.bottom
        )
    }

    /// 纯 offset 写入、不嵌套 layout（布局/滚动回调内也安全）。
    func pinBottomNow() {
        guard isViewLoaded, tableView.bounds.height > 0 else { return }
        moveOffset(to: bottomOffsetY())
    }

    /// 非布局回调入口（命令 / 异步停稳 / 首帧异步 reveal 等）专用。
    func layoutAndPinBottom() {
        guard isViewLoaded, tableView.bounds.height > 0 else { return }
        tableView.layoutIfNeeded()
        pinBottomNow()
    }

    func handleAsyncLayoutFollowUp() {
        guard isViewLoaded, !isApplyingSnapshot else { return }
        // bounds/宽度变化后允许所有可见行重新核对一次自报告高度。
        for case let hosted as HMChatHostingCell in tableView.visibleCells {
            hosted.lastHeightRecheckValue = 0
        }
        // 空态 minHeight 随可用视口尺寸更新（异步路径，非布局回调；仅行高目标变化时才走 diffable reconfigure）。
        if lastAppliedItems.contains(.emptyState),
           let emptyPath = dataSource.indexPath(for: .emptyState),
           emptyPath.section < tableView.numberOfSections,
           emptyPath.row < tableView.numberOfRows(inSection: emptyPath.section) {
            let availableHeight = max(0, tableView.bounds.height - tableView.contentInset.top - tableView.contentInset.bottom)
            if abs(tableView.rectForRow(at: emptyPath).height - availableHeight) > 0.5 {
                var snapshot = dataSource.snapshot()
                if snapshot.indexOfItem(.emptyState) != nil {
                    snapshot.reconfigureItems([.emptyState])
                    applySnapshotWithPositionRestore(
                        snapshot,
                        preserveAnchor: false,
                        isInitialOrPin: hasPendingInitialPin,
                        allowImmediateLayout: true
                    )
                }
            }
        }
        if hasPendingInitialPin, tableView.bounds.height > 0 {
            if initialPinTask == nil {
                startInitialBottomReveal()
            }
            return
        }
        if policy.mode == .following, !isUserScrollingActive, !isJumpScrolling, !isProgrammaticScrollAnimating {
            layoutAndPinBottom()
        } else if !isUserScrollingActive, !isJumpScrolling, !isProgrammaticScrollAnimating {
            moveOffset(to: clampedContentOffsetY(tableView.contentOffset.y))
        }
    }

    func makeScrollMetrics(offsetDelta: CGFloat) -> HMChatScrollPolicy.Metrics {
        let inset = tableView.contentInset
        return HMChatScrollPolicy.Metrics(
            offsetY: tableView.contentOffset.y,
            contentHeight: tableView.contentSize.height,
            boundsHeight: tableView.bounds.height,
            insetTop: inset.top,
            insetBottom: inset.bottom,
            offsetDelta: offsetDelta,
            isUserScrolling: isUserScrollingActive,
            isUserTracking: tableView.isTracking,
            canLoadOlder: config.canLoadOlderHistory && config.hasMoreHistory && !prefetchInFlight,
            isJumping: isJumpScrolling,
            isInitialLanding: isInitialLanding || hasPendingInitialPin,
            prefetchArmed: policy.prefetchArmed,
            now: Date().timeIntervalSinceReferenceDate
        )
    }

    // MARK: - 策略命令执行（写 SwiftUI 状态的回调均异步派发）

    func execute(_ commands: [HMChatScrollPolicy.Command]) {
        guard !commands.isEmpty else { return }
        let wasExecuting = isExecutingCommands
        isExecutingCommands = true
        defer { isExecutingCommands = wasExecuting }
        for command in commands {
            switch command {
            case .setFollowing(let value):
                guard value != lastReportedFollowing else { continue }
                lastReportedFollowing = value
                let cb = callbacks.onFollowBottomChange
                DispatchQueue.main.async { cb(value) }
            case .pinBottom:
                pinBottomNow()
            case .dismissKeyboard:
                dismissKeyboardNow()
            case .requestOlderHistory:
                triggerPrefetchFromPolicy()
            case .setPullArmed(let armed):
                let cb = callbacks.onPullArmedChange
                DispatchQueue.main.async { cb(armed) }
            case .requestManualPullLoad:
                triggerManualPullLoad()
            }
        }
    }

    func dismissKeyboardNow() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
        )
    }

    func reportScrollingStateIfNeeded() {
        let active = isUserScrollingActive || isProgrammaticScrollAnimating || isJumpScrolling
        guard active != lastReportedScrolling else { return }
        lastReportedScrolling = active
        let cb = callbacks.onScrollingChange
        DispatchQueue.main.async { cb(active) }
    }

    // MARK: - 外部一次性命令（Bridge 已 main.async；这里 force flush 仍在异步拍）

    func executeExternalCommand(_ command: HMChatListCommand,
                                expectedSessionKey: String? = nil,
                                expectedGeneration: Int? = nil) {
        loadViewIfNeeded()
        if let expectedGeneration, sessionChangeGeneration != expectedGeneration {
            // 命令排队期间已发生会话切换（含 A→B→A）：直接丢弃旧会话命令。
            return
        }
        if let expectedSessionKey {
            let targetSession = requestedSessionKey ?? currentSessionKey
            guard targetSession == expectedSessionKey else { return }
        }
        if requestedSessionKey != currentSessionKey {
            commitPendingSessionSwitchIfNeeded()
        }
        flushPendingConfiguration(force: true)
        switch command {
        case .scrollToBottom(let animated):
            requestScrollToBottom(animated: animated && !config.reduceMotion)
        case .revealInitialBottom:
            startInitialBottomReveal()
        case .jumpToMessage(let id):
            performJump(to: id)
        case .retryLoadOlder:
            policy.noteManualPrefetchRetry(now: Date().timeIntervalSinceReferenceDate)
            startOlderLoadTask(forceManual: true)
        }
    }

    func requestScrollToBottom(animated: Bool) {
        if isJumpScrolling {
            interruptJumpForUser()
        }
        initialPinTask?.cancel()
        initialPinTask = nil
        hasPendingInitialPin = false
        isInitialLanding = false
        let commands = policy.resumeFollowFromButton(makeScrollMetrics(offsetDelta: 0))
        execute(commands.filter { command in
            if case .pinBottom = command { return !animated }
            return true
        })
        if animated {
            tableView.layoutIfNeeded()
            animateToBottom()
        } else {
            layoutAndPinBottom()
        }
        reportScrollingStateIfNeeded()
    }

    func animateToBottom() {
        guard isViewLoaded else { return }
        let targetY = bottomOffsetY()
        if abs(tableView.contentOffset.y - targetY) <= 0.5 {
            pinBottomNow()
            return
        }
        isProgrammaticScrollAnimating = true
        reportScrollingStateIfNeeded()
        let generation = sessionChangeGeneration
        UIView.animate(
            withDuration: 0.2,
            delay: 0,
            options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
            animations: {
                self.tableView.contentOffset = CGPoint(x: self.tableView.contentOffset.x, y: targetY)
            },
            completion: { [weak self] _ in
                guard let self, self.sessionChangeGeneration == generation else { return }
                self.isProgrammaticScrollAnimating = false
                if self.policy.mode == .following, !self.isUserScrollingActive, !self.isJumpScrolling {
                    self.layoutAndPinBottom()
                }
                self.scheduleSettle()
                self.reportScrollingStateIfNeeded()
            }
        )
    }

    // MARK: - 初始贴底（异步首帧 layoutIfNeeded + 有限收敛吸收自撑开行首测修正）

    func startInitialBottomReveal() {
        initialPinTask?.cancel()
        hasPendingInitialPin = true
        isInitialLanding = true
        guard policy.mode == .following else {
            hasPendingInitialPin = false
            isInitialLanding = false
            initialPinTask = nil
            return
        }
        guard isViewLoaded, tableView.bounds.height > 0 else { return }
        let generation = sessionChangeGeneration
        initialPinTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for pass in 0..<5 {
                if pass > 0 {
                    do {
                        try await Task.sleep(for: .milliseconds(40))
                    } catch {
                        return
                    }
                }
                guard !Task.isCancelled, self.sessionChangeGeneration == generation,
                      self.policy.mode == .following, !self.isUserScrollingActive, !self.isJumpScrolling else {
                    return
                }
                self.tableView.layoutIfNeeded()
                self.applyBottomObstructionImmediately()
                self.pinBottomNow()
                self.headerReveal?.scrolled(self.currentDistanceFromTop(), revealDistance: 24)
            }
            guard !Task.isCancelled, self.sessionChangeGeneration == generation else { return }
            self.hasPendingInitialPin = false
            self.isInitialLanding = false
            self.initialPinTask = nil
            self.reportScrollingStateIfNeeded()
            self.evaluatePrefetchDirectly()
        }
    }

    // MARK: - 轮次跳转（目标在 table 中后按转换后的视觉 row frame 收敛到 topContentInset + 10）

    func performJump(to targetUUID: UUID) {
        let targetItem = HMChatListItem.message(targetUUID)
        jumpToken &+= 1
        let token = jumpToken
        let generation = sessionChangeGeneration
        jumpTask?.cancel()
        initialPinTask?.cancel()
        initialPinTask = nil
        tableView.layer.removeAllAnimations()

        isJumpScrolling = true
        activeJumpMessageID = targetUUID
        hasPendingInitialPin = false
        isInitialLanding = false
        isProgrammaticScrollAnimating = false
        reportScrollingStateIfNeeded()
        execute(policy.noteJumpStarted())

        jumpTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var foundTarget = false
            // 目标可能正由 store 拉页发布、SwiftUI 尚未把新 plan 送达到 update：最长等待约 2s（40 × 50ms）。
            for attempt in 0..<40 {
                if Task.isCancelled { return }
                guard self.sessionChangeGeneration == generation, self.jumpToken == token, self.isJumpScrolling else {
                    return
                }
                if self.tableView.isTracking {
                    self.interruptJumpForUser()
                    return
                }
                self.flushPendingConfiguration(force: true)
                self.tableView.layoutIfNeeded()

                var converged = false
                if let indexPath = self.dataSource.indexPath(for: targetItem),
                   indexPath.section < self.tableView.numberOfSections,
                   indexPath.row < self.tableView.numberOfRows(inSection: indexPath.section) {
                    let convertedY = self.tableView.convert(self.tableView.rectForRow(at: indexPath), to: self.view).minY
                    let desired = HMChatScrollPolicy.jumpOffsetY(
                        currentOffset: self.tableView.contentOffset.y,
                        convertedMinY: convertedY,
                        topContentInset: self.config.topContentInset,
                        contentHeight: self.tableView.contentSize.height,
                        boundsHeight: self.tableView.bounds.height,
                        insetTop: self.tableView.contentInset.top,
                        insetBottom: self.tableView.contentInset.bottom,
                        headroom: 10
                    )
                    self.moveOffset(to: desired)
                    foundTarget = true
                    self.tableView.layoutIfNeeded()

                    let refreshedY = self.tableView.convert(
                        self.tableView.rectForRow(at: indexPath), to: self.view
                    ).minY
                    let targetScreenY = self.config.topContentInset + 10
                    let residual = targetScreenY - refreshedY
                    // residual 为 0 或目标撞到内容顶/底 clamp 边界（offset 已到边界目标值）均视为定位完成。
                    let boundaryY = self.maxContentOffsetY()
                    let bottomY = self.bottomOffsetY()
                    let hitBoundary = (abs(desired - bottomY) <= 0.5 || abs(desired - boundaryY) <= 0.5)
                        && abs(self.tableView.contentOffset.y - desired) <= 1.0
                    if abs(residual) <= 1.0 || hitBoundary {
                        converged = true
                    }
                }
                if converged { break }
                if attempt < 39 {
                    do {
                        try await Task.sleep(for: .milliseconds(50))
                    } catch {
                        return
                    }
                }
            }
            guard !Task.isCancelled, self.sessionChangeGeneration == generation,
                  self.jumpToken == token, self.isJumpScrolling else { return }
            // 定位后再做最多 3 拍 self-size 稳定校验（图片/Markdown 晚到重排后残差仍按 convert 帧校正）。
            if foundTarget {
                for _ in 0..<3 {
                    do {
                        try await Task.sleep(for: .milliseconds(40))
                    } catch {
                        return
                    }
                    guard !Task.isCancelled, self.sessionChangeGeneration == generation,
                          self.jumpToken == token, self.isJumpScrolling, !self.tableView.isTracking else {
                        return
                    }
                    self.tableView.layoutIfNeeded()
                    guard let indexPath = self.dataSource.indexPath(for: targetItem),
                          indexPath.section < self.tableView.numberOfSections,
                          indexPath.row < self.tableView.numberOfRows(inSection: indexPath.section) else { break }
                    let convertedY = self.tableView.convert(self.tableView.rectForRow(at: indexPath), to: self.view).minY
                    let residual = (self.config.topContentInset + 10) - convertedY
                    guard abs(residual) > 1.0 else { continue }
                    let desired = HMChatScrollPolicy.jumpOffsetY(
                        currentOffset: self.tableView.contentOffset.y,
                        convertedMinY: convertedY,
                        topContentInset: self.config.topContentInset,
                        contentHeight: self.tableView.contentSize.height,
                        boundsHeight: self.tableView.bounds.height,
                        insetTop: self.tableView.contentInset.top,
                        insetBottom: self.tableView.contentInset.bottom,
                        headroom: 10
                    )
                    self.moveOffset(to: desired)
                    self.tableView.layoutIfNeeded()
                }
            }
            guard !Task.isCancelled, self.sessionChangeGeneration == generation,
                  self.jumpToken == token, self.isJumpScrolling else { return }
            self.finishJump(targetUUID: targetUUID)
        }
    }

    func interruptJumpForUser() {
        guard isJumpScrolling else { return }
        jumpToken &+= 1
        jumpTask?.cancel()
        jumpTask = nil
        isJumpScrolling = false
        let interruptedID = activeJumpMessageID
        activeJumpMessageID = nil
        execute(policy.noteJumpInterrupted())
        reportScrollingStateIfNeeded()
        if let interruptedID {
            let cb = callbacks.onJumpCompleted
            DispatchQueue.main.async { cb(interruptedID, false) }
        }
        if pendingConfiguration != nil {
            schedulePendingConfigurationFlush()
        }
    }

    func finishJump(targetUUID: UUID) {
        isJumpScrolling = false
        activeJumpMessageID = nil
        jumpTask = nil
        let atBottom = HMChatScrollPolicy.isAtBottom(
            offsetY: tableView.contentOffset.y, insetTop: tableView.contentInset.top
        )
        execute(policy.noteJumpEnded(atBottom: atBottom))
        if atBottom {
            pinBottomNow()
        } else {
            moveOffset(to: clampedContentOffsetY(tableView.contentOffset.y))
        }
        reportScrollingStateIfNeeded()
        if pendingConfiguration != nil {
            schedulePendingConfigurationFlush()
        }
        if !pendingHeightRecheckItems.isEmpty {
            scheduleHeightRecheck()
        }
        let cb = callbacks.onJumpCompleted
        DispatchQueue.main.async { cb(targetUUID, atBottom) }
    }

    // MARK: - 历史预取（视觉顶 2.8 屏 lookahead；单飞、冷却、空页退避/暂停、错误暂停）

    func evaluatePrefetchDirectly() {
        guard isViewLoaded, !isJumpScrolling, !isApplyingSnapshot else { return }
        let commands = policy.handleScrolled(makeScrollMetrics(offsetDelta: 0), pullOverscroll: 0)
        execute(commands)
    }

    func triggerPrefetchFromPolicy() {
        guard canStartOlderLoadNow() else { return }
        startOlderLoadTask()
    }

    func triggerManualPullLoad() {
        guard !prefetchInFlight, !isJumpScrolling, isViewLoaded else { return }
        // 与手动按钮一致走 manualLoadOlder 回调（plan 侧接 store.loadOlderHistory），并立即记预取节流防双发。
        policy.notePrefetchStarted(now: Date().timeIntervalSinceReferenceDate)
        prefetchInFlight = true
        let generation = sessionChangeGeneration
        let manual = callbacks.manualLoadOlder
        Task { @MainActor [weak self] in
            // manualLoadOlder 返回 Void：给 store 状态（isLoadingOlderHistory）一拍传播时间后释放本地单飞锁。
            manual()
            do {
                try await Task.sleep(for: .milliseconds(450))
            } catch {
                return
            }
            guard let self, self.sessionChangeGeneration == generation else { return }
            self.prefetchInFlight = false
            self.evaluatePrefetchDirectly()
        }
    }

    func canStartOlderLoadNow() -> Bool {
        !prefetchInFlight && config.canLoadOlderHistory && config.hasMoreHistory
            && !isJumpScrolling && !isInitialLanding && !hasPendingInitialPin && isViewLoaded
    }

    func startOlderLoadTask(forceManual: Bool = false) {
        if forceManual {
            guard !prefetchInFlight, !isJumpScrolling, isViewLoaded else { return }
        } else {
            guard canStartOlderLoadNow() else { return }
        }
        let generation = sessionChangeGeneration
        let load = callbacks.loadOlderHistory
        prefetchInFlight = true
        _ = policy.notePrefetchStarted(now: Date().timeIntervalSinceReferenceDate)
        Task { @MainActor [weak self] in
            let added = await load()
            guard let self, self.sessionChangeGeneration == generation else { return }
            self.prefetchInFlight = false
            let doneNow = Date().timeIntervalSinceReferenceDate
            // 错误态会经 config.canLoadOlderHistory=false 抑制自动预取；added=false 且有 hasMore 走 1.2s 空页退避/2 次暂停兜底。
            _ = self.policy.notePrefetchCompleted(
                addedRows: added,
                hasError: false,
                hasMore: self.config.hasMoreHistory,
                now: doneNow
            )
            self.schedulePrefetchReevaluation(generation: generation)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sessionChangeGeneration == generation else { return }
                self.evaluatePrefetchDirectly()
            }
        }
    }

    func schedulePrefetchReevaluation(generation: Int) {
        prefetchRetryTask?.cancel()
        let now = Date().timeIntervalSinceReferenceDate
        let delay = policy.nextPrefetchAllowedAt - now
        guard delay > 0.01, delay <= 3.0 else { return }
        prefetchRetryTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(Int(delay * 1000) + 20))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.sessionChangeGeneration == generation else { return }
            self.evaluatePrefetchDirectly()
        }
    }

    // MARK: - UITableViewDelegate 行高/section header

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
        HMChatScrollPolicy.estimatedRowHeight
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat { 0 }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? { nil }

    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat { 0 }

    func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? { nil }

    // MARK: - UIScrollViewDelegate（offset 增大=向视觉顶/更早，减小=向视觉底/更新）

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        initialPinTask?.cancel()
        initialPinTask = nil
        hasPendingInitialPin = false
        isInitialLanding = false
        if isProgrammaticScrollAnimating {
            isProgrammaticScrollAnimating = false
            tableView.layer.removeAllAnimations()
        }
        tableView.cancelAccessibilityScroll()

        if isJumpScrolling {
            interruptJumpForUser()
        }

        isUserGestureActive = true
        lastOffsetY = scrollView.contentOffset.y
        // 手指拖动中绝不 flush pending 快照；保留到停稳后的 settleUserScroll。
        execute(policy.handleDragBegan(makeScrollMetrics(offsetDelta: 0)))
        dismissKeyboardNow()
        reportScrollingStateIfNeeded()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // header 渐进模糊：视觉顶部时 distanceFromTop=0（揭示归零），贴底时为大值→满模糊；不受 moveOffset guard 影响。
        headerReveal?.scrolled(currentDistanceFromTop(), revealDistance: 24)

        let offsetDelta = scrollView.contentOffset.y - lastOffsetY
        lastOffsetY = scrollView.contentOffset.y

        guard !isMovingOffset, !isApplyingSnapshot, !isUpdatingInsets, !isUpdatingRowHeights,
              !isExecutingCommands, !isProgrammaticScrollAnimating, !isJumpScrolling else { return }
        guard isUserScrollingActive || isUserGestureActive else { return }

        let pull = scrollView.isTracking ? currentPullOverscroll() : 0
        execute(policy.handleScrolled(makeScrollMetrics(offsetDelta: offsetDelta), pullOverscroll: pull))
        reportScrollingStateIfNeeded()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        let releaseCommands = policy.handlePullReleased(now: Date().timeIntervalSinceReferenceDate)
        execute(releaseCommands)
        guard !decelerate else { return }
        scheduleSettle()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        scheduleSettle()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        tableView.accessibilityScrollDidEnd()
        isProgrammaticScrollAnimating = false
        reportScrollingStateIfNeeded()
        scheduleSettle()
    }

    func scheduleSettle() {
        guard !settleScheduled else { return }
        settleScheduled = true
        let generation = sessionChangeGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.settleScheduled = false
            guard self.sessionChangeGeneration == generation else { return }
            self.settleUserScroll()
        }
    }

    func settleUserScroll() {
        guard isViewLoaded, !tableView.isTracking, !tableView.isDragging, !tableView.isDecelerating else { return }
        isUserGestureActive = false
        // 停稳后统一落掉滚动期间积压的快照更新（跟随则贴底，浏览则恢复阅读锚）。
        flushPendingConfiguration(force: false)
        execute(policy.handleSettled(makeScrollMetrics(offsetDelta: 0)))
        if !pendingHeightRecheckItems.isEmpty {
            performPendingHeightRechecks()
        }
        evaluatePrefetchDirectly()
        reportScrollingStateIfNeeded()
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        // 状态栏点按应去视觉顶部（更早历史），不能走默认的 contentOffset=-insetTop（flipped 下那是视觉底）。
        if isJumpScrolling {
            interruptJumpForUser()
        }
        tableView.cancelAccessibilityScroll()
        execute(policy.handleDragBegan(makeScrollMetrics(offsetDelta: 0)))
        tableView.layoutIfNeeded()
        let targetY = maxContentOffsetY()
        isProgrammaticScrollAnimating = true
        reportScrollingStateIfNeeded()
        let generation = sessionChangeGeneration
        UIView.animate(
            withDuration: config.reduceMotion ? 0 : 0.25,
            delay: 0,
            options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
            animations: {
                self.tableView.contentOffset = CGPoint(x: self.tableView.contentOffset.x, y: targetY)
            },
            completion: { [weak self] _ in
                guard let self, self.sessionChangeGeneration == generation else { return }
                self.isProgrammaticScrollAnimating = false
                self.scheduleSettle()
                self.reportScrollingStateIfNeeded()
            }
        )
        return false
    }

    func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView) {
        let newInsetTop = scrollView.contentInset.top
        let oldInsetTop = lastAppliedInsetTop
        lastAppliedInsetTop = newInsetTop
        guard hasAppliedOnce, !isApplyingSnapshot, !isUpdatingInsets, !isMovingOffset,
              abs(newInsetTop - oldInsetTop) > 0.5 else { return }
        execute(policy.handleInsetChanged(oldInsetTop: oldInsetTop, newInsetTop: newInsetTop, makeScrollMetrics(offsetDelta: 0)))
    }
}
