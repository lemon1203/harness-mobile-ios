import Foundation
import UIKit

// HMNativeTimelineTableController+Scrolling.swift — 滚动状态机 / 命令 / 跳转 / 程序化动画 / VoiceOver 分页 / 前后台。
// 状态全部从 UIKit 真实状态派生：isTracking/isDragging/isDecelerating、activeAnimator（UIViewPropertyAnimator）、
// jumpSession（带 deadline 的等待对象）。不存 isUserGestureActive / isProgrammaticScrollAnimating / isJumpScrolling。
// 注意：本文件是 HMNativeTimelineTableController 的跨文件 extension，所以共享成员在 .swift 主文件中都是 internal（非 private）。

extension HMNativeTimelineTableController {

    // MARK: - 动作 -> delegate

    func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    // MARK: - 流式正文：跟随物理表底。不能靠 offset 隐藏未揭示区（短会话会被夹紧，且移不动后续节）。

    typealias SectionFactory = (HMNativeRowSection.Payload, UUID?, @escaping (HMNativeRowAction) -> Void) -> UIView

    /// 绑定到本表而非全局协调器；只在创建顶层正文容器时建立，随换行/复用一起释放。
    var sectionViewFactory: SectionFactory? {
        get { boundSectionFactory }
        set {
            guard let factory = newValue else { boundSectionFactory = nil; return }
            boundSectionFactory = { [weak self] payload, id, action in
                let view = factory(payload, id, action)
                if case .markdown = payload, let id, let body = view as? HMNativeProjectedMarkdownView {
                    body.committedReveal = { [weak self] in self?.replayReveal(for: id) }
                }
                return view
            }
        }
    }

    /// 同行只改绘制；跨行/块连同 glyph 一起等待行高事务。只保留最后一帧（nil 也是有效期望值）。
    func updateStreamingReveal(messageID: UUID, reveal: [String: Int]?) {
        desiredRevealByMessage[messageID] = reveal
        guard pendingStructural?.reason != .initial, pendingStructural?.reason != .sessionSwitch else { return }
        let id = HMNativeRowID.message(messageID)
        guard let index = geometry.index(of: id), rowHasMarkdownSection(rows[index]) else { return } // 首帧/折叠由行提交读取。
        let layout = layouts[index]
        if layout.revealHeightChange(for: reveal) != nil || !layout.containsRevealUnits(reveal) {
            if pendingRevealRows.insert(id).inserted { scheduleFlush() }
            return
        }
        // 同拍又退回已提交行时，取消旧的跨行请求；不必等停稳才显形。
        commitReveal(for: rows[index])
        applyReveal(messageID: messageID)
    }

    func commitReveal(for row: HMNativeRowModel) {
        guard let id = row.messageUUID else { return }
        revealByMessage[id] = desiredRevealByMessage[id]
        pendingRevealRows.remove(row.id)
    }

    func pruneReveals() {
        revealByMessage = revealByMessage.filter { geometry.index(of: .message($0.key)) != nil }
        desiredRevealByMessage = desiredRevealByMessage.filter { geometry.index(of: .message($0.key)) != nil }
        pendingRevealRows = pendingRevealRows.filter { geometry.index(of: $0) != nil }
    }

    func replayReveal(for id: UUID) -> [String: Int]? {
        if let state = revealByMessage[id] { return state }
        // teardown 清空两份快照后 UIKit 仍可能交付迟到的预取 cell。旧短投影绝不能把缺缓存当成全显。
        if layoutsByID[.message(id)]?.isRevealProjection == true { return [:] }
        return nil
    }

    /// 结构已刷新的行已同步消费；新 chunk 的预计算布局优先，剩余项只按 ID 取当前模型。
    func mergePendingRevealRows() {
        for id in pendingRevealRows where pendingRowUpdates[id] == nil {
            guard let index = geometry.index(of: id) else { continue }
            pendingRowUpdates[id] = PendingRowUpdate(row: rows[index], precomputed: layouts[index])
        }
        pendingRevealRows.removeAll(keepingCapacity: true)
    }

    /// 快照入队前的补丁已被 applyRows 清理；此后同 ID 的补丁更新，首帧也只提交最新模型一次。
    /// 手势/跳转中放行的纯插入须保持存活行原高，不在通过高度检查后再混入内容变化。
    func mergingRowUpdates(into pending: PendingStructuralUpdate) -> PendingStructuralUpdate {
        guard canApplyRowUpdates() || pending.reason == .initial || pending.reason == .sessionSwitch else {
            return preservingFrozenReveals(in: pending)
        }
        guard !pendingRowUpdates.isEmpty else { return pending }
        var models = pending.rows
        var precomputed = pending.precomputed
        var refresh = pending.refresh
        for (index, row) in pending.rows.enumerated() {
            guard let patch = pendingRowUpdates.removeValue(forKey: row.id) else { continue }
            models[index] = patch.row
            precomputed[row.id] = patch.precomputed // 没有新预计算也必须移除旧布局。
            refresh.insert(row.id)
        }
        return PendingStructuralUpdate(rows: models, reason: pending.reason, following: pending.following,
                                       precomputed: precomputed, refresh: refresh)
    }

    /// 跳转/滚动放行的插入若夹带新 chunk，不能用旧游标配新正文。保留旧行，停稳时按最后补丁一起提交。
    private func preservingFrozenReveals(in pending: PendingStructuralUpdate) -> PendingStructuralUpdate {
        let frozen = pending.refresh.intersection(pendingRevealRows)
        guard !frozen.isEmpty else { return pending }
        var models = pending.rows
        var precomputed = pending.precomputed
        for (index, row) in pending.rows.enumerated() where frozen.contains(row.id) {
            guard let old = geometry.index(of: row.id) else { continue }
            if pendingRowUpdates[row.id] == nil {
                pendingRowUpdates[row.id] = PendingRowUpdate(row: row, precomputed: precomputed[row.id])
            }
            models[index] = rows[old]
            precomputed[row.id] = nil
        }
        return PendingStructuralUpdate(rows: models, reason: pending.reason, following: pending.following,
                                       precomputed: precomputed, refresh: pending.refresh.subtracting(frozen))
    }

    /// UIKit 可提前创建 cell；离屏时错过的同一行进度（含落定的 nil）也须在实际显示前补齐。
    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard let cell = cell as? HMNativeRowCell, rows.indices.contains(indexPath.row) else { return }
        let row = rows[indexPath.row]
        guard row.id == cell.representedRowID, let id = row.messageUUID else { return }
        if cell.mountedLayout !== layouts[indexPath.row] {
            configureCell(cell, at: indexPath.row) // 预取后离屏错过高度/正文事务：先换成已提交 frame。
            return
        }
        guard rowHasMarkdownSection(row) else { return }
        cell.applyReveal(replayReveal(for: id), sectionID: nil)
    }

    // MARK: - 策略 Metrics / 命令执行

    func makeMetrics(offsetDelta: CGFloat) -> HMChatScrollPolicy.Metrics {
        let offset = isViewLoaded ? tableView.contentOffset.y : 0
        let boundsHeight = isViewLoaded ? tableView.bounds.height : 0
        // 手势首帧在 handleScrolled 武装前就能触发。纯跳转或向新消息拖动不启动整串补页。
        let wantsHistory = policy.prefetchArmed || offsetDelta > HMChatScrollPolicy.directionEpsilon
        return HMChatScrollPolicy.Metrics(
            offsetY: offset,
            contentHeight: geometry.totalHeight,
            boundsHeight: boundsHeight,
            insetTop: appliedInsetTop,
            insetBottom: appliedInsetBottom,
            offsetDelta: offsetDelta,
            isUserScrolling: isUserScrolling,
            isUserTracking: isViewLoaded && tableView.isTracking,
            canLoadOlder: wantsHistory && hasMoreHistory && canLoadOlderHistory && delegate?.historyRequestBlocked != true,
            canManualLoadOlder: hasMoreHistory,
            isJumping: jumpSession != nil,
            isInitialLanding: initialPinPending,
            prefetchArmed: policy.prefetchArmed,
            now: Date().timeIntervalSinceReferenceDate
        )
    }

    /// 执行 HMChatScrollPolicy 命令。allowPin=false 用于“这次先别写 offset，稍后由几何事务统一 pin/补偿”的调用点。
    func executePolicyCommands(_ commands: [HMChatScrollPolicy.Command], allowPin: Bool) {
        guard !commands.isEmpty else { return }
        for command in commands {
            switch command {
            case .setFollowing(let value):
                guard lastReportedFollowing != value else { continue }
                lastReportedFollowing = value
                let callback = delegate
                DispatchQueue.main.async { callback?.didChangeFollowing(value) }
            case .pinBottom:
                if allowPin, isViewLoaded, !isUserScrolling, activeAnimator == nil, jumpSession == nil {
                    setOffsetRaw(currentClampOffset(currentBottomOffsetY()))
                }
            case .dismissKeyboard:
                if dismissKeyboardOnDrag { dismissKeyboard() }
            case .requestOlderHistory:
                delegate?.requestOlderHistory(manual: false)
            case .setPullArmed(let armed):
                guard lastReportedPullArmed != armed else { continue }
                lastReportedPullArmed = armed
                let callback = delegate
                DispatchQueue.main.async { callback?.didChangePullArmed(armed) }
            case .requestManualPullLoad:
                delegate?.requestOlderHistory(manual: true)
            }
        }
    }

    /// applyRows(following:) 的显式模式提示：只改策略模式（不写 offset；随后几何事务统一 pin/补偿）。
    func applyFollowingHint(_ following: Bool) {
        if following {
            if policy.mode != .following {
                let commands = policy.resumeFollowFromButton(makeMetrics(offsetDelta: 0))
                executePolicyCommands(commands, allowPin: false)
            }
        } else if policy.mode == .following {
            let commands = policy.handleDragBegan(makeMetrics(offsetDelta: 0))
            executePolicyCommands(commands, allowPin: false)
        }
    }

    func reportScrollingStateIfNeeded() {
        let active = isScrolling
        guard active != lastReportedScrolling else { return }
        lastReportedScrolling = active
        let callback = delegate
        DispatchQueue.main.async { callback?.didChangeScrolling(active) }
    }

    func notifyJumpCompleted(id: UUID, atBottom: Bool, aborted: Bool = false) {
        let generation = jumpToken
        DispatchQueue.main.async { [weak self] in
            // 不同原始目标可能映射到同一个 user 锚；仅比 anchor 无法拒绝上一拍排队的完成事件。
            guard let self, self.jumpToken == generation else { return }
            if aborted { self.delegate?.didAbortJump(id: id) }
            else { self.delegate?.didCompleteJump(id: id, atBottom: atBottom) }
        }
    }

    /// 宿主换代：已排队的定位、目标等待以及已排队的回调一起作废，其它外部命令不丢。
    func invalidateHostJump() {
        jumpToken &+= 1
        pendingCommands.removeAll { if case .jumpToMessage = $0 { return true }; return false }
        if jumpSession != nil {
            cancelPendingJumpSession(notify: false)
            let commands = policy.noteJumpInterrupted()
            executePolicyCommands(commands, allowPin: false)
            scheduleFlush()
        }
    }

    // MARK: - 对外命令（main.async 落地；不在视图更新/布局回调里做事）

    func executeExternalCommand(_ command: HMNativeTimelineCommand) {
        loadViewIfNeeded()
        pendingCommands.append(command)
        scheduleFlush()
    }

    func processPendingCommandsIfPossible(width: CGFloat, height: CGFloat) {
        guard isViewLoaded, !pendingCommands.isEmpty else { return }
        // 手指按住（含未产生拖动的触摸）：命令延后到松手/停稳后的 drain；避免与手指抢 offset。
        guard !tableView.isTracking, !tableView.isDragging else { return }
        let commands = pendingCommands
        pendingCommands.removeAll()
        for command in commands {
            switch command {
            case .scrollToBottom(let animated):
                handleScrollToBottom(animated: animated)
            case .jumpToMessage(let id):
                handleJumpCommand(id)
            case .revealInitialBottom:
                startInitialReveal()
            case .retryLoadOlder:
                handleRetryLoadOlder()
            }
        }
    }

    func cancelQueuedJumpCommands() {
        guard !pendingCommands.isEmpty else { return }
        var remaining: [HMNativeTimelineCommand] = []
        var cancelledIDs: [UUID] = []
        for command in pendingCommands {
            if case .jumpToMessage(let id) = command {
                cancelledIDs.append(id)
            } else {
                remaining.append(command)
            }
        }
        pendingCommands = remaining
        for id in cancelledIDs {
            notifyJumpCompleted(id: id, atBottom: false, aborted: true)
        }
    }

    func handleRetryLoadOlder() {
        let now = Date().timeIntervalSinceReferenceDate
        policy.noteManualPrefetchRetry(now: now)
        policy.notePrefetchStarted(now: now)
        delegate?.requestOlderHistory(manual: true)
    }

    /// 旧页和流式尾行变高、状态行增删或本机末页移除历史栏同时到达时，先只拼已提交边界之外的消息。
    /// 复用每个存活行的原模型和布局，完整快照仍在 pendingStructural，后续新快照可继续覆盖它。
    func isolatedHistoryInsert(_ pending: PendingStructuralUpdate) -> PendingStructuralUpdate? {
        guard isUserScrolling, pending.reason == .historyAppend, pending.following == nil,
              activeAnimator == nil, jumpSession == nil, distanceFromTop() >= -0.5 else { return nil }
        let end = rows.count - (rows.last?.id == .historyBar ? 1 : 0)
        guard end > 0, rows[end - 1].messageUUID != nil,
              let boundary = pending.rows.lastIndex(where: { $0.id == rows[end - 1].id }) else { return nil }
        let newEnd = pending.rows.count - (pending.rows.last?.id == .historyBar ? 1 : 0)
        guard boundary + 1 < newEnd else { return nil }
        let older = pending.rows[(boundary + 1)..<newEnd]
        guard older.allSatisfy({ $0.messageUUID != nil && geometry.index(of: $0.id) == nil }) else { return nil }
        var appended = rows
        appended.insert(contentsOf: older, at: end)
        var layouts: [HMNativeRowID: HMNativeRowLayout] = [:]
        for row in older { layouts[row.id] = pending.precomputed[row.id] }
        return PendingStructuralUpdate(rows: appended, reason: .historyAppend, following: nil,
                                       precomputed: layouts, refresh: [])
    }

    /// 调用方已确认旧序列完整保序且行 ID 唯一。此时锚点仍在同一下标 ⇔ 所有插入都在锚点之后。
    func decelerationInsertIsLayoutNeutral(newRows: [HMNativeRowModel]) -> Bool {
        let anchor = readingAnchorRowIndex(in: geometry, offsetY: tableView.contentOffset.y,
                                           boundsHeight: tableView.bounds.height, insetBottom: appliedInsetBottom)
        guard let anchor else { return true }
        return newRows.indices.contains(anchor) && newRows[anchor].id == geometry.items[anchor]
    }

    /// 滚动中（拖动/惯性）只允许“纯插入且存活行高度不变”的结构更新：否则 applyStructural 会走
    /// reloadData（整体重建可见 cell），不仅掉帧，还可能让当前页在指下跳位。刷新集合里任何存活行
    /// 的高度变化（如历史错误栏变高、展开行变化）都留到停稳/空闲后再提交。
    func scrollInsertKeepsSurvivorHeights(_ pending: PendingStructuralUpdate) -> Bool {
        guard isViewLoaded, pending.reason != .reloadAll else { return false }
        let width = tableView.bounds.width
        guard width > 0.5, appliedViewportWidth > 0.5,
              abs(width - appliedViewportWidth) <= 0.5 else { return false }
        // 纯旧页通常只有新增行；不为此再分配整表 ID→index 字典。
        guard pending.refresh.contains(where: { geometry.index(of: $0) != nil }) else { return true }
        for row in pending.rows where pending.refresh.contains(row.id) {
            guard let oldIndex = geometry.index(of: row.id) else { continue }
            let layout = makeRowLayout(for: row, viewportWidth: width,
                                       precomputed: pending.precomputed[row.id],
                                       force: true, allowCached: false)
            if abs(layout.rowHeight - geometry.heights[oldIndex]) > 0.5 { return false }
        }
        return true
    }

    // MARK: - 回底

    func handleScrollToBottom(animated: Bool) {
        guard isViewLoaded else { return }
        if jumpSession != nil {
            cancelPendingJumpSession(notify: true)
        }
        clearInitialPinPending()
        let commands = policy.resumeFollowFromButton(makeMetrics(offsetDelta: 0))
        executePolicyCommands(commands, allowPin: false)
        let target = currentClampOffset(currentBottomOffsetY())
        if animated, !reducesMotion {
            startProgrammaticScroll(to: target, duration: 0.22, purpose: .scrollToBottom)
        } else {
            stopProgrammaticAnimation(restorePresentation: false)
            setOffsetRaw(target)
            reportScrollingStateIfNeeded()
            scheduleFlush()
        }
    }

    // MARK: - 跳转（目标已存在：几何一次定位；目标未到：等待 rows 更新，超时/拖动/回底取消）

    func jumpOffsetY(forRowAt index: Int) -> CGFloat {
        // 目标行视觉顶 = topContentInset + 10；screenTop = offset + H − prefix[row+1]。
        let H = tableView.bounds.height
        let prefixEnd = min(index + 1, geometry.prefixHeights.count - 1)
        let topBoundary = geometry.prefixHeights[prefixEnd]
        let desired = requestedTopContentInset + 10 - H + topBoundary
        return currentClampOffset(desired)
    }

    func handleJumpCommand(_ id: UUID) {
        guard isViewLoaded else { return }
        let rowID = HMNativeRowID.message(id)
        if let existing = jumpSession {
            if existing.targetID == id { return }
            cancelPendingJumpSession(notify: true)
        }
        stopProgrammaticAnimation(restorePresentation: false)
        clearInitialPinPending()
        if let index = geometry.index(of: rowID) {
            let commands = policy.noteJumpStarted()
            executePolicyCommands(commands, allowPin: false)
            finishJump(toRowAt: index, targetID: id)
            return
        }
        jumpToken &+= 1
        let token = jumpToken
        let timeout = max(0.1, jumpTimeout)
        let session = HMNativeTimelineTableController.JumpSession(
            targetID: id, rowID: rowID, deadline: Date().addingTimeInterval(timeout), token: token
        )
        jumpSession = session
        let commands = policy.noteJumpStarted()
        executePolicyCommands(commands, allowPin: false)
        reportScrollingStateIfNeeded()
        scheduleJumpTimeout(token: token, id: id, timeout: timeout)
        delegate?.requestLoadForJump(id: id)
        resolvePendingJumpIfPossible()
    }

    func scheduleJumpTimeout(token: Int, id: UUID, timeout: TimeInterval) {
        jumpTimeoutTask?.cancel()
        jumpTimeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(Int(timeout * 1000)))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            guard let session = self.jumpSession, session.token == token else { return }
            self.cancelPendingJumpSession(notify: true)
            let commands = self.policy.noteJumpInterrupted()
            self.executePolicyCommands(commands, allowPin: false)
            self.scheduleFlush()
        }
    }

    func resolvePendingJumpIfPossible() {
        guard let session = jumpSession, isViewLoaded else { return }
        guard !tableView.isTracking, !tableView.isDragging else { return }
        guard let index = geometry.index(of: session.rowID) else { return }
        stopProgrammaticAnimation(restorePresentation: false)
        jumpSession = nil
        jumpTimeoutTask?.cancel()
        jumpTimeoutTask = nil
        jumpToken &+= 1
        finishJump(toRowAt: index, targetID: session.targetID)
    }

    func finishJump(toRowAt index: Int, targetID: UUID) {
        guard isViewLoaded else { return }
        // 单次定位：目标行存在（高度已入几何）时 O(1)；不再 40×50ms 收敛/3×40ms 稳定/行矩形换算。
        setOffsetRaw(jumpOffsetY(forRowAt: index))
        let atBottom = distanceFromBottom() <= HMChatScrollPolicy.bottomThreshold
        let commands = policy.noteJumpEnded(atBottom: atBottom)
        executePolicyCommands(commands, allowPin: false)
        if atBottom {
            setOffsetRaw(currentClampOffset(currentBottomOffsetY()))
        } else {
            setOffsetRaw(currentClampOffset(tableView.contentOffset.y))
        }
        reportScrollingStateIfNeeded()
        notifyJumpCompleted(id: targetID, atBottom: atBottom)
        scheduleSettle()
    }

    /// 只清等待对象/超时任务并（可选）回调失败；不改 policy 模式（调用方按场景决定 noteJumpInterrupted / resume / reset）。
    func cancelPendingJumpSession(notify: Bool) {
        guard let session = jumpSession else { return }
        jumpSession = nil
        jumpTimeoutTask?.cancel()
        jumpTimeoutTask = nil
        jumpToken &+= 1
        reportScrollingStateIfNeeded()
        if notify {
            notifyJumpCompleted(id: session.targetID, atBottom: false, aborted: true)
        }
    }

    // MARK: - 初始贴底（一次；验证一拍后清 pending，无 5×40ms 轮播）

    func clearInitialPinPending() {
        initialPinPending = false
        initialVerifyToken &+= 1
    }

    func startInitialReveal() {
        guard isViewLoaded else { return }
        guard policy.mode == .following, jumpSession == nil, activeAnimator == nil else { return }
        guard tableView.bounds.height > 0.5 else {
            initialPinPending = true
            return
        }
        initialPinPending = true
        setOffsetRaw(currentClampOffset(currentBottomOffsetY()))
        scheduleInitialPinVerificationIfNeeded()
        reportScrollingStateIfNeeded()
    }

    func scheduleInitialPinVerificationIfNeeded() {
        guard initialPinPending, isViewLoaded else { return }
        initialVerifyToken &+= 1
        let token = initialVerifyToken
        let callback = delegate
        DispatchQueue.main.async { [weak self] in
            guard let self, self.initialVerifyToken == token, self.initialPinPending else { return }
            if self.policy.mode == .following, !self.isUserScrolling,
               self.activeAnimator == nil, self.jumpSession == nil,
               self.tableView.bounds.height > 0.5 {
                let target = self.currentClampOffset(self.currentBottomOffsetY())
                if abs(self.tableView.contentOffset.y - target) > 0.5 {
                    self.setOffsetRaw(target)
                }
            }
            self.initialPinPending = false
            self.reportScrollingStateIfNeeded()
            // 若桥接在首帧同步写了 followBottom=false，policy 模式已变，回调保持一致。
            if self.policy.mode == .browsing, self.lastReportedFollowing != false {
                self.lastReportedFollowing = false
                DispatchQueue.main.async { callback?.didChangeFollowing(false) }
            }
            self.scheduleFlush()
        }
    }

    // MARK: - 会话重置的前置清理（被主文件 applyStructural 调用，早于 policy.resetForSessionChange）

    func prepareForSessionReset() {
        cancelPrefetchPump()
        if jumpSession != nil {
            cancelPendingJumpSession(notify: true)
        }
        // 注意：不丢弃排队命令。applyRows(.initial/.sessionSwitch) 的同一 flush 里，桥接可能已经排了
        // 新会话的 jumpToMessage（深链）或 scrollToBottom；旧会话命令由桥接的 generation 守卫拦截。
        // 仍在等待目标的旧 jumpSession 已在上面的分支取消并回调 false。
        if activeAnimator != nil {
            stopProgrammaticAnimation(restorePresentation: false)
        }
        initialPinPending = false
        initialVerifyToken &+= 1
    }

    // MARK: - 前后台 / 销毁

    func handleForeground() {
        guard isViewLoaded else { return }
        if activeAnimator != nil {
            stopProgrammaticAnimation(restorePresentation: true)
        }
        if let session = jumpSession, session.deadline <= Date() {
            cancelPendingJumpSession(notify: true)
            let commands = policy.noteJumpInterrupted()
            executePolicyCommands(commands, allowPin: false)
        }
        if policy.mode == .following, !isUserScrolling, activeAnimator == nil, jumpSession == nil {
            setOffsetRaw(currentClampOffset(currentBottomOffsetY()))
        } else if !isUserScrolling, activeAnimator == nil, jumpSession == nil {
            setOffsetRaw(currentClampOffset(tableView.contentOffset.y))
        }
        scheduleFlush()
        evaluatePrefetchIfNeeded()
        reportScrollingStateIfNeeded()
    }

    /// 视图离场/桥接 teardown：取消进行中的跳转（回调 false）、程序化动画、排队跳转命令与初始贴底等待；保留 rows/待处理数据。
    func cancel() {
        pendingRevealRows.removeAll()
        desiredRevealByMessage.removeAll()
        revealByMessage.removeAll()
        cancelPrefetchPump()
        if jumpSession != nil {
            cancelPendingJumpSession(notify: true)
            let commands = policy.noteJumpInterrupted()
            executePolicyCommands(commands, allowPin: false)
        }
        cancelQueuedJumpCommands()
        if activeAnimator != nil {
            stopProgrammaticAnimation(restorePresentation: true)
        }
        clearInitialPinPending()
        reportScrollingStateIfNeeded()
    }

    // MARK: - 程序化动画（唯一所有者 activeAnimator；state/存在性即“程序化滚动中”）

    func startProgrammaticScroll(to rawTarget: CGFloat, duration: TimeInterval, purpose: HMNativeScrollAnimationPurpose) {
        guard isViewLoaded else { return }
        stopProgrammaticAnimation(restorePresentation: true)
        guard !tableView.isTracking, !tableView.isDragging else { return }
        let target = currentClampOffset(rawTarget)
        let current = tableView.contentOffset.y
        if duration <= 0.001 || reducesMotion || abs(target - current) < 0.5 {
            setOffsetRaw(target)
            programmaticScrollDidFinish(purpose: purpose)
            return
        }
        animationToken &+= 1
        let token = animationToken
        activeAnimationPurpose = purpose
        let animator = UIViewPropertyAnimator(
            duration: duration,
            timingParameters: UICubicTimingParameters(animationCurve: .easeOut)
        )
        activeAnimator = animator
        // 动画块在 startAnimation 时执行（模型值先到目标，展示层插值）；期间 scrollViewDidScroll 由 activeAnimator != nil 挡下策略变更。
        animator.addAnimations { [weak self] in
            guard let self else { return }
            self.tableView.contentOffset = CGPoint(x: self.tableView.contentOffset.x, y: target)
        }
        animator.addCompletion { [weak self] _ in
            guard let self, self.animationToken == token, self.activeAnimator === animator else { return }
            self.activeAnimator = nil
            self.programmaticScrollDidFinish(purpose: purpose)
        }
        animator.startAnimation()
        reportScrollingStateIfNeeded()
    }

    /// 中断/替换程序化动画。restorePresentation=true 时把模型 offset 对齐到当前展示层位置（避免拖拽从目标值起跳），
    /// 然后由 UIKit 真实手势接管；completion 因 token 已变被忽略。
    func stopProgrammaticAnimation(restorePresentation: Bool) {
        guard let animator = activeAnimator else { return }
        activeAnimator = nil
        animationToken &+= 1
        var presented: CGFloat?
        if restorePresentation, let presentation = tableView.layer.presentation() {
            let y = presentation.bounds.origin.y
            if y.isFinite { presented = y }
        }
        animator.stopAnimation(true)
        if let presented, abs(presented - tableView.contentOffset.y) > 0.5 {
            setOffsetRaw(presented)
        }
    }

    func programmaticScrollDidFinish(purpose: HMNativeScrollAnimationPurpose) {
        switch purpose {
        case .scrollToBottom:
            if policy.mode == .following, !isUserScrolling, activeAnimator == nil, jumpSession == nil {
                setOffsetRaw(currentClampOffset(currentBottomOffsetY()))
            }
        case .accessibilityPage:
            UIAccessibility.post(notification: .pageScrolled, argument: accessibilityPageStatusText())
        case .scrollToTop:
            break
        }
        reportScrollingStateIfNeeded()
        scheduleSettle()
    }

    // MARK: - VoiceOver 三指分页（页目标在表 subclass 的 accessibilityScroll 里算方向，目标这里用几何/inset 算）

    func accessibilityPageStatusText() -> String {
        let pageHeight = isViewLoaded ? tableView.bounds.height - appliedInsetTop - appliedInsetBottom : 0
        guard pageHeight > 0.5 else { return "第 1 页" }
        let distance = max(0, tableView.contentOffset.y - currentBottomOffsetY())
        let page = Int((distance / pageHeight).rounded(.up)) + 1
        return "第 \(page) 页"
    }

    func handleAccessibilityPageRequest(_ delta: CGFloat) -> Bool {
        guard isViewLoaded, tableView.bounds.height > 0.5 else { return false }
        let pageHeight = tableView.bounds.height - appliedInsetTop - appliedInsetBottom
        guard pageHeight > 0.5 else { return false }
        if activeAnimator != nil {
            stopProgrammaticAnimation(restorePresentation: true)
        }
        let current = tableView.contentOffset.y
        let target = currentClampOffset(current + delta)
        // 短内容/空态（单页）或已在端点：无副作用消费，仅播报当前页（不启动动画、不改模式、不打断 initial pin）。
        if abs(target - current) < 1.0 {
            UIAccessibility.post(notification: .pageScrolled, argument: accessibilityPageStatusText())
            return true
        }
        if jumpSession != nil {
            cancelPendingJumpSession(notify: true)
            let commands = policy.noteJumpInterrupted()
            executePolicyCommands(commands, allowPin: false)
        }
        clearInitialPinPending()
        let commands = policy.handleDragBegan(makeMetrics(offsetDelta: 0))
        if target > current { policy.noteUserScrolledTowardTop() }
        executePolicyCommands(commands, allowPin: false)
        startProgrammaticScroll(to: target, duration: reducesMotion ? 0 : 0.25, purpose: .accessibilityPage)
        return true
    }

    // MARK: - 预取评估（滚动、停稳、落表与定时唤醒共用同一策略）

    func evaluatePrefetchIfNeeded() {
        guard isViewLoaded, activeAnimator == nil, jumpSession == nil else { return }
        let metrics = makeMetrics(offsetDelta: 0)
        guard let delay = policy.prefetchDelay(metrics) else { return }
        if delay > 0 {
            schedulePrefetchPumpIfNeeded(after: delay)
        } else if let request = policy.takePrefetchCommand(metrics) {
            executePolicyCommands([request], allowPin: false)
        }
    }

    /// Host 在目标消息已落表或确认空页时才回调。下一拍按新几何评估，避免在表格事务内嵌套加载。
    func reportHistoryLoadOutcome(addedRows: Bool, hasError: Bool, hasMore: Bool) {
        let now = Date().timeIntervalSinceReferenceDate
        policy.notePrefetchCompleted(addedRows: addedRows, hasError: hasError, hasMore: hasMore, now: now)
        cancelPrefetchPump()
        guard policy.canAutoPrefetch else { return }
        schedulePrefetchPumpIfNeeded(after: max(0, policy.nextPrefetchAllowedAt - now))
    }

    func cancelPrefetchPump() {
        prefetchPumpTask?.cancel()
        prefetchPumpTask = nil
    }

    /// 下拉 armed 胶囊要在拖动中即时显示：全量 rebuild 会被滚动门禁延后，而松手时 policy 立刻撤销
    /// armed，导致胶囊永远看不到。这里只做同高（32pt）历史栏原地视觉更新：不碰表、不改几何/offset、
    /// 不触发 flush；下一次完整模型提交仍以 Store/桥接为准。
    func applyPullArmedPresentation(_ armed: Bool) {
        guard isViewLoaded, activeAnimator == nil, jumpSession == nil,
              pendingStructural == nil,
              let idx = geometry.index(of: .historyBar),
              layouts.indices.contains(idx), rows[idx].sections.count == 1,
              case .historyBar(let bar) = rows[idx].sections[0].payload,
              bar.mode == .transparentPlaceholder || bar.mode == .armed else { return }
        let mode: HMNativeHistoryBarModel.Mode = armed ? .armed : .transparentPlaceholder
        guard mode != bar.mode else { return }
        let newBar = HMNativeHistoryBarModel(mode: mode, errorMessage: bar.errorMessage,
                                             showsManualLoad: bar.showsManualLoad)
        let newRow = HMNativeRowModel(
            id: rows[idx].id, role: rows[idx].role, topGap: rows[idx].topGap,
            contentVisualOffsetY: rows[idx].contentVisualOffsetY,
            sections: [HMNativeRowSection(id: rows[idx].sections[0].id, payload: .historyBar(newBar))],
            emptyStateViewportHeight: rows[idx].emptyStateViewportHeight)
        let layout = HMNativeRowHeightCalculator.layout(
            model: newRow, viewportWidth: tableView.bounds.width, fontScale: fontScale)
        guard abs(layout.rowHeight - layouts[idx].rowHeight) <= 0.5 else { return }
        rows[idx] = newRow
        layouts[idx] = layout
        layoutsByID[.historyBar] = layout
        if let cell = tableView.cellForRow(at: IndexPath(row: idx, section: 0)) as? HMNativeRowCell {
            configureCell(cell, at: idx)
        }
    }

    func schedulePrefetchPumpIfNeeded(after delay: TimeInterval) {
        guard prefetchPumpTask == nil else { return }
        prefetchPumpTask = Task { @MainActor [weak self] in
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
            guard let self, !Task.isCancelled else { return }
            self.prefetchPumpTask = nil
            self.evaluatePrefetchIfNeeded()
        }
    }

    // MARK: - Settle（拖动/惯性/动画结束后的唯一收口；幂等）

    func scheduleSettle() {
        guard !settleScheduled else { return }
        settleScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.settleScheduled = false
            self.settleUserScroll()
        }
    }

    func settleUserScroll() {
        guard isViewLoaded else { return }
        guard !tableView.isTracking, !tableView.isDragging, !tableView.isDecelerating else { return }
        guard activeAnimator == nil else { return }
        // 停稳后先把滚动期间积压的数据落下（following→pin；browsing→阅读锚），再让 policy 收口模式。
        flushPending()
        guard !tableView.isTracking, !tableView.isDragging, !tableView.isDecelerating, activeAnimator == nil else {
            reportScrollingStateIfNeeded()
            return
        }
        if jumpSession == nil {
            let commands = policy.handleSettled(makeMetrics(offsetDelta: 0))
            executePolicyCommands(commands, allowPin: true)
        }
        evaluatePrefetchIfNeeded()
        reportScrollingStateIfNeeded()
        flushPending()
        if hasPendingWork() {
            scheduleDrainRetryIfNeeded()
        }
    }

    // MARK: - UIScrollViewDelegate

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        delegate?.didBeginUserDrag()
        clearInitialPinPending()
        // 拖动取消正在等待的跳转（目标未到）与排队中的跳转命令。
        if jumpSession != nil {
            cancelPendingJumpSession(notify: true)
        }
        cancelQueuedJumpCommands()
        if activeAnimator != nil {
            stopProgrammaticAnimation(restorePresentation: true)
        }
        lastOffsetY = scrollView.contentOffset.y
        let commands = policy.handleDragBegan(makeMetrics(offsetDelta: 0))
        executePolicyCommands(commands, allowPin: false)
        if dismissKeyboardOnDrag { dismissKeyboard() }
        reportScrollingStateIfNeeded()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard isViewLoaded else { return }
        let offset = scrollView.contentOffset.y
        let previousOffset = lastOffsetY
        let delta = offset - previousOffset
        lastOffsetY = offset
        onHeaderReveal?(distanceFromTop())
        // 内部 offset 写入 / 程序化动画 / 跳转等待期间不把滚动喂给 follow-prefetch 策略（由各自 completion/settle 收口）。
        if isPerformingInternalUpdate || activeAnimator != nil || jumpSession != nil { return }
        if pendingStructural != nil, previousOffset > currentMaxOffsetY() + 0.5, distanceFromTop() >= -0.5 {
            scheduleFlush()
        }
        guard tableView.isTracking || tableView.isDragging || tableView.isDecelerating else { return }
        let pull = tableView.isTracking ? max(0, offset - currentMaxOffsetY()) : 0
        let commands = policy.handleScrolled(makeMetrics(offsetDelta: delta), pullOverscroll: pull)
        executePolicyCommands(commands, allowPin: false)
        reportScrollingStateIfNeeded()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        let now = Date().timeIntervalSinceReferenceDate
        let release = policy.handlePullReleased(now: now)
        executePolicyCommands(release, allowPin: false)
        if !decelerate {
            scheduleSettle()
        }
        reportScrollingStateIfNeeded()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        reportScrollingStateIfNeeded()
        scheduleSettle()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        // 仅 UIKit 自身 setContentOffset(animated:) 会触发；本控制器不依赖它（动画由 activeAnimator completion 收口），保留为兜底收口。
        reportScrollingStateIfNeeded()
        scheduleSettle()
    }

    /// 状态栏点按：翻转表默认会去视觉底，这里拦截并滚到视觉顶（更早历史）。返回 false 阻止系统默认滚动。
    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        guard isViewLoaded else { return false }
        clearInitialPinPending()
        cancelQueuedJumpCommands()
        if jumpSession != nil {
            cancelPendingJumpSession(notify: true)
            let commands = policy.noteJumpInterrupted()
            executePolicyCommands(commands, allowPin: false)
        }
        if activeAnimator != nil {
            stopProgrammaticAnimation(restorePresentation: true)
        }
        let commands = policy.handleDragBegan(makeMetrics(offsetDelta: 0))
        policy.noteUserScrolledTowardTop()
        executePolicyCommands(commands, allowPin: false)
        let target = currentMaxOffsetY()
        if abs(tableView.contentOffset.y - target) > 0.5 {
            startProgrammaticScroll(to: target, duration: reducesMotion ? 0 : 0.25, purpose: .scrollToTop)
        } else {
            reportScrollingStateIfNeeded()
            scheduleSettle()
        }
        return false
    }

    // MARK: - 视口同步（旋转/分屏；宽度变化重算全部高度 → reloadData；高度变化含 H 项锚补偿）

    func syncViewport(width: CGFloat, height: CGFloat) {
        guard isViewLoaded else { return }
        let oldH = appliedBoundsHeight > 0.5 ? appliedBoundsHeight : height
        let newH = height
        let widthChanged = appliedViewportWidth > 0.5 && abs(width - appliedViewportWidth) > 0.5
        let heightChanged = abs(newH - oldH) > 0.5
        guard widthChanged || heightChanged else {
            appliedViewportWidth = width
            appliedBoundsHeight = newH
            return
        }
        guard !rows.isEmpty else {
            appliedViewportWidth = width
            appliedBoundsHeight = newH
            return
        }
        let oldGeo = geometry
        let oldOffset = tableView.contentOffset.y

        if widthChanged {
            var newLayouts: [HMNativeRowLayout] = []
            var newCache: [HMNativeRowID: HMNativeRowLayout] = [:]
            newLayouts.reserveCapacity(rows.count)
            for row in rows {
                let layout = makeRowLayout(for: row, viewportWidth: width, precomputed: nil, force: true, allowCached: false)
                newLayouts.append(layout)
                newCache[row.id] = layout
            }
            let newGeo = HMNativeTimelineGeometry(items: rows.map { $0.id }, heights: newLayouts.map { $0.rowHeight })
            let target = targetOffsetAfterGeometryChange(oldGeo: oldGeo, oldOffset: oldOffset,
                                                         oldBoundsHeight: oldH, newGeo: newGeo, newBoundsHeight: newH)
            layouts = newLayouts
            geometry = newGeo
            layoutsByID = newCache
            appliedViewportWidth = width
            appliedBoundsHeight = newH
            performInternalUpdate {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                UIView.performWithoutAnimation {
                    tableView.reloadData()
                    if abs(tableView.contentOffset.y - target) > 0.01 {
                        tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: target), animated: false)
                    }
                }
                CATransaction.commit()
            }
            return
        }

        // 高度-only：空态行高 = available；其余高度不变。
        if let idx = geometry.index(of: .emptyState), rows.indices.contains(idx) {
            let layout = makeEmptyStateLayout(for: rows[idx], viewportWidth: width)
            if abs(layout.rowHeight - layouts[idx].rowHeight) > 0.5 {
                var newLayouts = layouts
                var newCache = layoutsByID
                newLayouts[idx] = layout
                newCache[.emptyState] = layout
                let newGeo = HMNativeTimelineGeometry(items: rows.map { $0.id }, heights: newLayouts.map { $0.rowHeight })
                let target = targetOffsetAfterGeometryChange(oldGeo: oldGeo, oldOffset: oldOffset,
                                                             oldBoundsHeight: oldH, newGeo: newGeo, newBoundsHeight: newH)
                layouts = newLayouts
                geometry = newGeo
                layoutsByID = newCache
                appliedViewportWidth = width
                appliedBoundsHeight = newH
                performInternalUpdate {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    UIView.performWithoutAnimation {
                        switch heightsOnlyUpdateStrategy {
                        case .inPlace:
                            heightsOnlyInPlaceUpdateCount += 1
                            tableView.beginUpdates()
                            tableView.endUpdates()
                            if let cell = tableView.cellForRow(at: IndexPath(row: idx, section: 0)) as? HMNativeRowCell {
                                configureCell(cell, at: idx)
                            }
                        case .reloadRows:
                            heightsOnlyFallbackCount += 1
                            tableView.performBatchUpdates({
                                tableView.reloadRows(at: [IndexPath(row: idx, section: 0)], with: .none)
                            }, completion: nil)
                        case .reloadData:
                            heightsOnlyFallbackCount += 1
                            tableView.reloadData()
                        }
                        if abs(tableView.contentOffset.y - target) > 0.01 {
                            tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: target), animated: false)
                        }
                    }
                    CATransaction.commit()
                }
                return
            }
        }
        // 仅 H 变化：锚补偿包含 (H_old − H_new)。
        let target = targetOffsetAfterGeometryChange(oldGeo: oldGeo, oldOffset: oldOffset,
                                                     oldBoundsHeight: oldH, newGeo: geometry, newBoundsHeight: newH)
        appliedViewportWidth = width
        appliedBoundsHeight = newH
        if abs(tableView.contentOffset.y - target) > 0.01 {
            setOffsetRaw(target)
        }
    }
}
