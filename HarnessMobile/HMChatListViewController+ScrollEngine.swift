// 时间线滚动引擎：UIScrollViewDelegate → HMChatScrollPolicy（25pt/拖动暂停/键盘/预取策略）→ UIKit 命令执行与有限收敛。
import UIKit

extension HMChatListViewController {

    var isUserScrollingActive: Bool {
        collectionView.isTracking || collectionView.isDragging || collectionView.isDecelerating
    }

    func currentBottomDistance() -> CGFloat {
        let inset = collectionView.adjustedContentInset
        return collectionView.contentSize.height + inset.bottom - (collectionView.contentOffset.y + collectionView.bounds.height)
    }

    func pinBottomSynchronously() {
        guard isViewLoaded, collectionView.bounds.height > 0 else { return }
        // 纯 offset 写入、不嵌套 layout：viewDidLayoutSubviews 等布局回调内调用绝对安全。
        moveOffset(to: bottomOffsetY())
    }

    /// 非布局回调入口（外部回底命令 / 动画 completion 等）专用：先 flush 布局拿到最新 contentSize 再贴底。
    func layoutAndPinBottom() {
        guard isViewLoaded, collectionView.bounds.height > 0 else { return }
        collectionView.layoutIfNeeded()
        moveOffset(to: bottomOffsetY())
    }

    func makeScrollMetrics(offsetDelta: CGFloat) -> HMChatScrollPolicy.Metrics {
        let inset = collectionView.adjustedContentInset
        return HMChatScrollPolicy.Metrics(
            offsetY: collectionView.contentOffset.y,
            contentHeight: collectionView.contentSize.height,
            boundsHeight: collectionView.bounds.height,
            insetTop: inset.top,
            insetBottom: inset.bottom,
            offsetDelta: offsetDelta,
            isUserScrolling: isUserScrollingActive,
            canLoadOlder: config.canLoadOlderHistory && !prefetchInFlight,
            isJumping: isJumpScrolling,
            isInitialLanding: isInitialLanding || hasPendingInitialPin,
            prefetchArmed: policy.prefetchArmed,
            now: Date().timeIntervalSinceReferenceDate
        )
    }

    // MARK: - 策略命令执行（所有写 SwiftUI 状态的回调均异步派发）

    func execute(_ commands: [HMChatScrollPolicy.Command]) {
        guard !commands.isEmpty else { return }
        let wasExecuting = isExecutingCommands
        isExecutingCommands = true
        defer { isExecutingCommands = wasExecuting }
        for command in commands {
            switch command {
            case .setFollowing(let value):
                let cb = callbacks.onFollowBottomChange
                DispatchQueue.main.async { cb(value) }
            case .pinBottom:
                pinBottomSynchronously()
            case .dismissKeyboard:
                dismissKeyboardNow()
            case .requestOlderHistory:
                triggerPrefetchFromPolicy()
            case .setPullArmed(let armed):
                let cb = callbacks.onPullArmedChange
                DispatchQueue.main.async { cb(armed) }
            default:
                break
            }
        }
    }

    func dismissKeyboardNow() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
        )
    }

    func reportScrollingStateIfNeeded() {
        let active = isUserScrollingActive || isProgrammaticScrollAnimating
        guard active != lastReportedScrolling else { return }
        lastReportedScrolling = active
        let cb = callbacks.onScrollingChange
        DispatchQueue.main.async { cb(active) }
    }

    // MARK: - 外部一次性命令（回底按钮 / 发送 scrollRequest / 跳转）

    func executeExternalCommand(_ command: HMChatListCommand) {
        // 回底 / 跳转 / 重试等显式命令前，先强制落掉惯性中暂挂的前插配置，避免命令作用在旧 items 上。
        flushPendingConfiguration(force: true)
        switch command {
        case .scrollToBottom(let animated):
            // 先同步落掉同一轮 store 更新（如刚发送的用户消息），再算目标底部，避免先滚旧底再等下一拍补滚。
            requestScrollToBottom(animated: animated && !config.reduceMotion)
        case .revealInitialBottom:
            startInitialBottomReveal()
        case .jumpToMessage(let id):
            performJump(to: id)
        case .retryLoadOlder:
            _ = policy.noteManualPrefetchRetry(now: Date().timeIntervalSinceReferenceDate)
            startOlderLoadTask(forceManual: true)
        }
    }

    func requestScrollToBottom(animated: Bool) {
        initialPinTask?.cancel()
        hasPendingInitialPin = false
        isInitialLanding = false
        let metrics = makeScrollMetrics(offsetDelta: 0)
        // resumeFollowFromButton 同步 policy 内部 mode=.following 并恢复武装；动画分支由我们执行 0.2s easeOut，避免被瞬时 pin 抢先。
        let commands = policy.resumeFollowFromButton(metrics)
        execute(commands.filter { command in
            if case .pinBottom = command { return !animated }
            return true
        })
        if animated {
            animateToBottom()
        } else {
            layoutAndPinBottom()
        }
    }

    func animateToBottom() {
        let targetY = bottomOffsetY()
        isProgrammaticScrollAnimating = true
        reportScrollingStateIfNeeded()
        let generation = sessionChangeGeneration
        UIView.animate(
            withDuration: 0.2,
            delay: 0,
            options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
            animations: {
                self.collectionView.contentOffset = CGPoint(x: self.collectionView.contentOffset.x, y: targetY)
            },
            completion: { [weak self] _ in
                guard let self, self.sessionChangeGeneration == generation else { return }
                self.isProgrammaticScrollAnimating = false
                if self.policy.mode == .following, !self.isUserScrollingActive, !self.isJumpScrolling {
                    self.layoutAndPinBottom()
                }
                self.reportScrollingStateIfNeeded()
            }
        )
    }

    // MARK: - 初始贴底（首帧先同步贴，再用有限 40ms 收敛吸收 .estimated 高度替换）

    func startInitialBottomReveal() {
        initialPinTask?.cancel()
        hasPendingInitialPin = true
        isInitialLanding = true
        guard policy.mode == .following else {
            hasPendingInitialPin = false
            isInitialLanding = false
            return
        }
        // bounds 尚未撑开时不误判 distance≈0 贴底成功，也不清 pending/landing 锁：
        // viewDidLayoutSubviews 在 boundsChanged 到非零高度时下一 runloop 异步重启本 reveal（不在布局回调内嵌套 layout）。
        guard isViewLoaded, collectionView.bounds.height > 0 else { return }
        let generation = sessionChangeGeneration
        collectionView.layoutIfNeeded()
        syncShortContentTopInset()
        collectionView.layoutIfNeeded()
        pinBottomSynchronously()
        if currentBottomDistance() <= 1.5 {
            hasPendingInitialPin = false
            isInitialLanding = false
            return
        }

        initialPinTask = Task { @MainActor [weak self] in
            for _ in 0..<6 {
                if Task.isCancelled { return }
                guard let self else { return }
                guard self.sessionChangeGeneration == generation,
                      self.policy.mode == .following,
                      !self.isUserScrollingActive else { return }
                self.collectionView.layoutIfNeeded()
                self.syncShortContentTopInset()
                self.collectionView.layoutIfNeeded()
                self.pinBottomSynchronously()
                if self.currentBottomDistance() <= 1.5 {
                    self.hasPendingInitialPin = false
                    self.isInitialLanding = false
                    return
                }
                try? await Task.sleep(for: .milliseconds(40))
            }
            guard !Task.isCancelled, let self, self.sessionChangeGeneration == generation else { return }
            // 有限收敛结束无论是否完美到 1.5pt 内都解除 landing 锁，避免永久禁止预取。
            self.hasPendingInitialPin = false
            self.isInitialLanding = false
        }
    }

    // MARK: - 轮次跳转（全部已加载行已在数据源，scrollTo/offset 后按真实 layout frame 有限精修）

    func performJump(to targetUUID: UUID) {
        let targetItem = HMChatListItem.message(targetUUID)
        jumpToken &+= 1
        let token = jumpToken
        let generation = sessionChangeGeneration
        jumpTask?.cancel()
        initialPinTask?.cancel()
        collectionView.layer.removeAllAnimations()

        isJumpScrolling = true
        activeJumpMessageID = targetUUID
        hasPendingInitialPin = false
        isInitialLanding = false
        isProgrammaticScrollAnimating = false
        pendingPrependAnchor = nil
        reportScrollingStateIfNeeded()
        execute(policy.noteJumpStarted())

        // 目标可能刚由 store 拉页发布、SwiftUI 尚未把新 plan apply 到 dataSource：有限等待其出现后再精修；
        // 全程最多 12 轮（首拍后立即，其后约 40ms/拍，最长约 0.45s），超时仍安全复位并回调清理外部 binding。
        jumpTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for attempt in 0..<12 {
                if Task.isCancelled { return }
                guard self.sessionChangeGeneration == generation, self.jumpToken == token else { return }
                self.collectionView.layoutIfNeeded()
                var converged = false
                if let indexPath = self.dataSource.indexPath(for: targetItem),
                   let frame = self.collectionView.collectionViewLayout.layoutAttributesForItem(at: indexPath)?.frame {
                    let desired = HMChatScrollPolicy.jumpOffsetY(
                        frameMinY: frame.minY,
                        topContentInset: self.config.topContentInset,
                        insetTop: self.collectionView.adjustedContentInset.top
                    )
                    self.moveOffset(to: self.clampedContentOffsetY(desired))
                    self.collectionView.layoutIfNeeded()

                    if let refreshed = self.collectionView.collectionViewLayout.layoutAttributesForItem(at: indexPath)?.frame {
                        let refreshedDesired = self.clampedContentOffsetY(HMChatScrollPolicy.jumpOffsetY(
                            frameMinY: refreshed.minY,
                            topContentInset: self.config.topContentInset,
                            insetTop: self.collectionView.adjustedContentInset.top
                        ))
                        if abs(self.collectionView.contentOffset.y - refreshedDesired) <= 1.0,
                           self.collectionView.cellForItem(at: indexPath) != nil {
                            converged = true
                        }
                    }
                }
                if converged { break }
                if attempt < 11 {
                    do {
                        try await Task.sleep(for: .milliseconds(attempt == 0 ? 32 : 40))
                    } catch {
                        return
                    }
                }
            }
            guard !Task.isCancelled, self.sessionChangeGeneration == generation, self.jumpToken == token else { return }
            self.finishJump(targetUUID: targetUUID)
        }
    }

    func finishJump(targetUUID: UUID) {
        isJumpScrolling = false
        activeJumpMessageID = nil
        let atBottom = currentBottomDistance() <= HMChatScrollPolicy.bottomThreshold
        execute(policy.noteJumpEnded(atBottom: atBottom))
        if atBottom {
            pinBottomSynchronously()
        }
        let cb = callbacks.onJumpCompleted
        DispatchQueue.main.async { cb(targetUUID, atBottom) }
    }

    // MARK: - 历史预取（近顶 2.2 屏 lookahead 由 policy 决策；VC 负责单飞/执行/完成反馈）

    func evaluatePrefetchDirectly() {
        guard isViewLoaded, !isJumpScrolling, !deferredPrependPending else { return }
        let commands = policy.handleScrolled(makeScrollMetrics(offsetDelta: 0), pullOverscroll: 0)
        execute(commands)
    }

    func triggerPrefetchFromPolicy() {
        guard canStartOlderLoadNow() else { return }
        startOlderLoadTask()
    }

    func canStartOlderLoadNow() -> Bool {
        !prefetchInFlight && config.canLoadOlderHistory && !isJumpScrolling
            && !isInitialLanding && !hasPendingInitialPin && isViewLoaded
            && !deferredPrependPending
    }

    func startOlderLoadTask(forceManual: Bool = false) {
        if forceManual {
            guard !prefetchInFlight, config.hasMoreHistory, !isJumpScrolling, isViewLoaded else { return }
        } else {
            guard canStartOlderLoadNow() else { return }
        }
        let generation = sessionChangeGeneration
        prefetchInFlight = true
        let now = Date().timeIntervalSinceReferenceDate
        _ = policy.notePrefetchStarted(now: now)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let added = await self.callbacks.loadOlderHistory()
            guard self.sessionChangeGeneration == generation else { return }
            self.prefetchInFlight = false
            let doneNow = Date().timeIntervalSinceReferenceDate
            // hasError 经下一次 config.canLoadOlderHistory 传入（error != nil 时 Wave2 置 false）；
            // 此处 added=false 且无 error 时传 hasError:false 触发策略的空页退避（1.2s），不制造假错误。
            _ = self.policy.notePrefetchCompleted(
                addedRows: added,
                hasError: false,
                hasMore: self.config.hasMoreHistory,
                now: doneNow
            )
            self.schedulePrefetchReevaluation(generation: generation)
            DispatchQueue.main.async { [weak self] in
                self?.evaluatePrefetchDirectly()
            }
        }
    }

    /// 请求完成时若仍在 0.35s 节流/1.2s 空页退避窗口内，完成回调的立即评估会被拒绝；
    /// 在 nextPrefetchAllowedAt 到期后补一次评估，静止不滚动也能继续把跑道填满（不依赖新手势）。
    func schedulePrefetchReevaluation(generation: Int) {
        prefetchRetryTask?.cancel()
        let now = Date().timeIntervalSinceReferenceDate
        let delay = policy.nextPrefetchAllowedAt - now
        guard delay > 0.01, delay <= 3.0 else { return }
        prefetchRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(delay * 1000) + 20))
            guard let self, !Task.isCancelled, self.sessionChangeGeneration == generation else { return }
            self.evaluatePrefetchDirectly()
        }
    }

    // MARK: - UIScrollViewDelegate

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        // 手指接管：取消进行中的初始贴底 / 程序化动画滚动；若正在轮次跳转则终止跳转并清外部 jump binding。
        initialPinTask?.cancel()
        hasPendingInitialPin = false
        isInitialLanding = false
        isProgrammaticScrollAnimating = false
        collectionView.layer.removeAllAnimations()

        if isJumpScrolling {
            jumpToken &+= 1
            jumpTask?.cancel()
            isJumpScrolling = false
            execute(policy.noteJumpEnded(atBottom: currentBottomDistance() <= HMChatScrollPolicy.bottomThreshold))
            if let interruptedID = activeJumpMessageID {
                activeJumpMessageID = nil
                let cb = callbacks.onJumpCompleted
                DispatchQueue.main.async { cb(interruptedID, false) }
            }
        }

        isUserGestureActive = true
        pendingPrependAnchor = nil
        lastOffsetY = scrollView.contentOffset.y
        reportScrollingStateIfNeeded()

        if deferredPrependPending {
            flushPendingConfiguration(force: true)
        }
        execute(policy.handleDragBegan(makeScrollMetrics(offsetDelta: 0)))
        // 保证任意方向手指一开始拖动即收键盘（不依赖 policy 是否发出 dismissKeyboard）。
        dismissKeyboardNow()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // 顶部渐进模糊揭示：与旧 KVO 桥同口径（offset.y + adjustedContentInset.top），只写小背板订阅的 reveal 对象。
        headerReveal?.scrolled(
            scrollView.contentOffset.y + scrollView.adjustedContentInset.top,
            revealDistance: 24
        )

        let offsetDelta = scrollView.contentOffset.y - lastOffsetY
        lastOffsetY = scrollView.contentOffset.y

        guard !isMovingOffset, !isApplyingSnapshot, !isStabilizingPrependAnchor, !isUpdatingInsets else { return }
        guard isUserScrollingActive || isUserGestureActive else { return }
        if isProgrammaticScrollAnimating { return }

        // 读者真实接管滚动后，上一轮 prepend 的屏幕坐标锚定不再锁屏（否则 0.45s 内会被拉回旧位置）。
        if abs(offsetDelta) > 0.5 { pendingPrependAnchor = nil }
        if offsetDelta < -0.5 {
            _ = policy.noteUserScrolledUp()
        }
        lastRealOffsetDelta = offsetDelta
        let inset = scrollView.adjustedContentInset
        let pullOverscroll = max(0, -(scrollView.contentOffset.y + inset.top))
        execute(policy.handleScrolled(makeScrollMetrics(offsetDelta: offsetDelta), pullOverscroll: pullOverscroll))
        reportScrollingStateIfNeeded()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard !decelerate else { return }
        DispatchQueue.main.async { [weak self, weak scrollView] in
            guard let self, let scrollView else { return }
            guard !scrollView.isTracking, !scrollView.isDecelerating else { return }
            self.settleUserScroll()
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if deferredPrependPending {
            flushPendingConfiguration(force: true)
        }
        settleUserScroll()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        isProgrammaticScrollAnimating = false
        reportScrollingStateIfNeeded()
    }

    func settleUserScroll() {
        guard !collectionView.isTracking, !collectionView.isDecelerating else { return }
        if deferredPrependPending {
            flushPendingConfiguration(force: true)
        }
        isUserGestureActive = false
        execute(policy.handleSettled(makeScrollMetrics(offsetDelta: 0)))
        reportScrollingStateIfNeeded()
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        // 状态栏点按回顶属于读者主动离开底部：policy 转 browsing（过滤 dismissKeyboard 以便键盘状态由用户手势决定）。
        let commands = policy.handleDragBegan(makeScrollMetrics(offsetDelta: 0))
        execute(commands.filter { command in
            if case .dismissKeyboard = command { return false }
            return true
        })
        reportScrollingStateIfNeeded()
        return true
    }

    func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView) {
        let newBottom = scrollView.adjustedContentInset.bottom
        let oldBottom = lastAppliedInsetBottom
        lastAppliedInsetBottom = newBottom
        guard hasLaidOutContent, !isApplyingSnapshot, !isUpdatingInsets, !isMovingOffset,
              abs(newBottom - oldBottom) > 0.5 else { return }
        execute(policy.handleInsetChanged(oldBottom: oldBottom, newBottom: newBottom, makeScrollMetrics(offsetDelta: 0)))
    }
}
