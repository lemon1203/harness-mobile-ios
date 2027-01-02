import Foundation
import Combine
import SwiftUI
import UIKit

@MainActor
extension RemoteConversationStore {

    // MARK: - 生命周期（由 RemoteChatView 调用）

    func load() async {
        dismissedErrorMessage = nil
        let cold = history.isColdWindow
        await history.load()
        guard !Task.isCancelled else { return }
        if history.errorMessage == nil { clearRemoteAttachmentFailuresAndRemap() }
        startMissingRemoteAttachmentLoads(for: history.items)
        let beforeReconcile = diagnosticSnapshot()
        streamCursor = max(streamCursor, history.lastSeq)
        reconcileOptimisticWithHistory()
        reconcileRuntimeStateWithAuthoritativeHistory("load")
        appendDiagnostic("load done \(diagnosticHistorySummary()) before[\(beforeReconcile)] after[\(diagnosticSnapshot())]")
        if !isReady { isReady = true }
        if cold { scheduleSparseOpeningFill() }
        scheduleStatsRefresh()
        // 目录加载不阻塞 isReady / 首屏历史；失败只记录在模型状态里，不破坏会话。
        startModelCatalogLoad(fresh: false)
    }

    func refreshRemote() async {
        guard !Task.isCancelled else { return }
        // 同一时间只允许一个历史请求：翻页在途时不并发刷新（避免 beginOperation 取消在途翻页）。
        guard !olderLoadInFlight else {
            pendingHistoryRefresh = true
            diagnosticFlag("refreshDeferred(olderLoad)")
            scheduleStatsRefresh()
            reconcileRuntimeStateWithAuthoritativeHistory("refresh-deferred")
            appendDiagnostic("refreshRemote deferred olderLoad=1 \(diagnosticHistorySummary()) \(diagnosticSnapshot())")
            return
        }
        // 新的收尾事件会取消上一条 postTurnRefreshTask，但它的底层 HTTP 可能仍在完成。
        // 请求飞行中再来一次刷新，只安排一次追读；SSE 强制快照已接管时无需重复。
        guard !history.isLoading else { return }
        guard !history.isRefreshing else { pendingHistoryRefresh = true; return }
        defer { drainPendingHistoryRefresh() }
        dismissedErrorMessage = nil
        let beforeReconcile = diagnosticSnapshot()
        let cold = history.isColdWindow
        await history.refresh()
        guard !Task.isCancelled, !history.isLoading else { return }
        if history.errorMessage == nil { clearRemoteAttachmentFailuresAndRemap() }
        startMissingRemoteAttachmentLoads(for: history.items)
        streamCursor = max(streamCursor, history.lastSeq)
        reconcileOptimisticWithHistory()
        reconcileRuntimeStateWithAuthoritativeHistory("refreshRemote")
        appendDiagnostic("refreshRemote done \(diagnosticHistorySummary()) before[\(beforeReconcile)] after[\(diagnosticSnapshot())]")
        if !isReady { isReady = true }
        if cold { scheduleSparseOpeningFill() }
        scheduleStatsRefresh()
        startModelCatalogLoad(fresh: true)
    }

    /// 先交付首批，不阻塞 isReady/SSE；冷入补取也走正常单飞锁、附件补取与取消代次，不从普通前翻递归。
    internal func scheduleSparseOpeningFill() {
        guard history.canContinueSparseOpening else { return }
        let epoch = history.authoritativeGeneration
        let initialCursor = history.olderPagingCursor
        Task { @MainActor [weak self] in
            guard let self, self.history.olderPagingCursor == initialCursor else { return }
            for _ in 0..<HistoryPageLimits.openingFollowUps {
                guard !Task.isCancelled, self.history.authoritativeGeneration == epoch,
                      !self.isOlderHistoryStoreBusy, self.history.canContinueSparseOpening,
                      await self.loadOlderHistory() else { return }
            }
            guard !Task.isCancelled, self.history.authoritativeGeneration == epoch else { return }
            self.history.markOpeningLimit()
        }
    }

    internal func drainPendingHistoryRefresh() {
        guard pendingHistoryRefresh, !olderLoadInFlight, !history.isRefreshing else { return }
        pendingHistoryRefresh = false
        guard !history.isLoading else { return }
        diagnosticFlag("refreshAfterHistoryLoad")
        let epoch = history.authoritativeGeneration
        Task { @MainActor [weak self] in
            // 离开页面、SSE 强制追平或另一次刷新已经接管，不能再由旧 defer 启动请求。
            guard let self, self.history.authoritativeGeneration == epoch else { return }
            await self.refreshRemote()
        }
    }


    // MARK: - 权威终态跟踪 / 运行态对账 / 末尾诊断环

    private static let terminalLifecycleKinds: Set<String> = [
        "completed", "aborted", "error", "max-tokens", "interrupted", "forked",
    ]

    /// 仅接受明确终态；running/缺失/未知不算，且不会覆盖同轮已记录的终态。
    internal func canonicalTerminalKind(_ raw: String?) -> String? {
        let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return Self.terminalLifecycleKinds.contains(value) ? value : nil
    }

    /// 终态 → 过程组 lifecycle：aborted/interrupted/forked 统一 stopped（失败态），其余保留可读 kind。
    internal func mappedTerminalLifecycleState(_ kind: String) -> String {
        switch kind {
        case "completed": return "completed"
        case "error": return "error"
        case "max-tokens": return "max-tokens"
        default: return "stopped"
        }
    }

    /// 该 turn 是否已被权威历史/终态事件收口：显式终态集合命中，或不超过已知最大终态 turn E。
    internal func isFinishedTurnNumber(_ turn: Int) -> Bool {
        if terminalLiveTurns.contains(turn) { return true }
        if let ended = lastEndedLiveTurn, turn <= ended { return true }
        return false
    }

    internal func markTurnTerminal(turn: Int, kind: String, endedAt: Date? = nil) {
        let canonical = canonicalTerminalKind(kind) ?? (kind == "completed" ? "completed" : "error")
        terminalLiveTurns.insert(turn)
        terminalTurnKinds[turn] = canonical
        if let endedAt { terminalTurnEndedAt[turn] = endedAt }
        lastEndedLiveTurn = max(lastEndedLiveTurn ?? turn, turn)
    }

    /// 每轮 history.load/refresh 后从权威条目只按 `item.turn + turnLifecycleState` 种终态（running 不覆盖终态）。
    @discardableResult
    private func seedTerminalTurnsFromAuthoritativeHistory() -> (turn: Int, kind: String, endedAt: Date?)? {
        var latest: (turn: Int, kind: String, seq: Int, endedAt: Date?)?
        for item in history.items {
            guard let turn = item.turn,
                  let kind = canonicalTerminalKind(item.turnLifecycleState) else { continue }
            let endedAt = normalizedDate(item.time)
            terminalLiveTurns.insert(turn)
            historyTerminalTurns.insert(turn)
            // 同一轮若已有 explicit terminal 不被后到的 running/缺省覆盖；终态之间以更晚条目为准。
            terminalTurnKinds[turn] = kind
            if let endedAt { terminalTurnEndedAt[turn] = endedAt }
            lastEndedLiveTurn = max(lastEndedLiveTurn ?? turn, turn)
            if latest == nil
                || turn > (latest?.turn ?? turn)
                || (turn == (latest?.turn ?? turn) && item.seq >= (latest?.seq ?? item.seq)) {
                latest = (turn, kind, item.seq, endedAt)
            }
        }
        return latest.map { ($0.turn, $0.kind, $0.endedAt) }
    }

    /// 权威对账：只在明确终态且不存在更高 turn 的新活动/未决乐观发送时清运行态；
    /// 新 turn/更高 live 证据始终保留。清 raw 后 UI 会自动改用权威历史里的已完成过程组。
    internal func reconcileRuntimeStateWithAuthoritativeHistory(_ reason: String) {
        let before = diagnosticSnapshot()
        let historySummary = diagnosticHistorySummary()
        let latestTerminal = seedTerminalTurnsFromAuthoritativeHistory()
        let highestHistoryTurn = history.items.compactMap(\.turn).max()
        let highestLiveTurn = liveMessages.compactMap(\.turn).max()
        let runtimeTurns = [rawLiveActivityGroup?.turn, streamingDraftTurn].compactMap { $0 }
        let runtimeTurn = runtimeTurns.max()
        var outcome = "noop"

        if let runtimeTurn {
            if isFinishedTurnNumber(runtimeTurn) {
                let kind = terminalTurnKinds[runtimeTurn]
                    ?? (runtimeTurn == latestTerminal?.turn ? latestTerminal?.kind : nil)
                    ?? "completed"
                closeRuntimeForTerminal(turn: runtimeTurn,
                                        kind: kind,
                                        endedAt: terminalTurnEndedAt[runtimeTurn] ?? latestTerminal?.endedAt)
                outcome = "closedActive turn=\(runtimeTurn) kind=\(kind)"
            } else {
                outcome = "keptActive turn=\(runtimeTurn) E=\(lastEndedLiveTurn.map(String.init) ?? "-")"
            }
        } else if let terminal = latestTerminal,
                  optimisticSends.isEmpty,
                  activeSendClientMessageID == nil {
            let higherHistory = highestHistoryTurn.map { $0 > terminal.turn } ?? false
            let higherLive = highestLiveTurn.map { $0 > terminal.turn } ?? false
            let freshUnstartedSend = isSending && optimisticSends.isEmpty
                && activeSendClientMessageID == nil && rawLiveActivityGroup == nil
                && streamingDraftMessageID != nil && streamingDraftTurn == nil
                && turnStartedAt == nil && !hasFinalAssistantForCurrentTurn
            if higherHistory || higherLive {
                outcome = "keptNewerTurn history=\(highestHistoryTurn.map(String.init) ?? "-") live=\(highestLiveTurn.map(String.init) ?? "-") terminal=\(terminal.turn)"
            } else if freshUnstartedSend {
                outcome = "keptFreshUnstartedSend terminal=\(terminal.turn)"
            } else if isSending || rawLiveActivityGroup != nil || streamingDraftTurn != nil
                        || streamingDraftMessageID != nil || hasVisibleOrPendingStreamingText
                        || hasFinalAssistantForCurrentTurn {
                let kind = terminalTurnKinds[terminal.turn] ?? terminal.kind
                closeRuntimeForTerminal(turn: terminal.turn, kind: kind, endedAt: terminal.endedAt)
                outcome = "closedLatest turn=\(terminal.turn) kind=\(kind)"
            } else {
                outcome = "alreadyIdle terminal=\(terminal.turn):\(terminal.kind)"
            }
        } else if !optimisticSends.isEmpty || activeSendClientMessageID != nil {
            outcome = "keptPendingSend optimistic=\(optimisticSends.count) active=\(activeSendClientMessageID != nil ? 1 : 0)"
        }

        let after = diagnosticSnapshot()
        appendDiagnostic("reconcile \(reason) \(historySummary) highestHistory=\(highestHistoryTurn.map(String.init) ?? "-") highestLive=\(highestLiveTurn.map(String.init) ?? "-") outcome=\(outcome) before[\(before)] after[\(after)]")
    }

    /// 收口当前运行态：只清 sending/draft/live 组；最终消息保持在 liveMessages 或权威 history 中。
    private func closeRuntimeForTerminal(turn: Int, kind: String, endedAt: Date?) {
        markTurnTerminal(turn: turn, kind: kind, endedAt: endedAt)
        let canonical = terminalTurnKinds[turn] ?? canonicalTerminalKind(kind) ?? "error"
        isSending = false
        lastTurnFailed = canonical != "completed"
        turnEndedAt = endedAt ?? turnEndedAt ?? Date()
        resetStreamingDraftText()
        streamingDraftMessageID = nil
        streamingDraftTurn = nil
        hasFinalAssistantForCurrentTurn = false
        if activeSendClientMessageID != nil {
            settleActiveSend(accepted: didHandOffActiveSend)
        }
        if let raw = rawLiveActivityGroup, raw.turn == nil || (raw.turn ?? 0) <= turn {
            if historyTerminalTurns.contains(turn) {
                // 权威历史已含该轮终态：清 live 覆盖层，直接改用历史里的已完成过程组与终态元数据。
                rawLiveActivityGroup = nil
            } else {
                // 只有实时 turn/end 证据（历史可能尚未落盘）：就地按终态收口 live 组，避免过程块消失。
                var group = raw
                let completed = canonical == "completed"
                for index in group.steps.indices {
                    let stepState = ConversationActivitySupport.normalizedState(group.steps[index].state)
                    if stepState == nil || stepState == "running" {
                        group.steps[index].state = completed ? "ok" : "stopped"
                    }
                }
                group.lifecycleState = mappedTerminalLifecycleState(canonical)
                group.stayOpen = !completed
                group.stepsTruncated = false
                group.stepsLoadingMore = false
                group.stepsLoadError = nil
                group.stepCount = max(group.stepCount, group.steps.count)
                rawLiveActivityGroup = group
            }
            liveChunkToolCallIDByIndex.removeAll()
            liveChunkActiveToolCallID = nil
            bumpActivityRevision()
        }
    }

    /// 统一收口匹配的 activeSend 运行态。确认受理（accepted=true）时先 `finish(accepted:true)` 释放
    /// submission，再清理无引用暂存文件；未确认受理时不标 accepted，改走 sendTask 回滚恢复草稿。
    /// 仅处理与 activeSend cid / snapshot cid 一致的请求；不匹配说明可能已属新发送，保持原样不动。
    internal func settleActiveSend(clientMessageId expectedCID: String? = nil, accepted: Bool) {
        guard let active = activeSendClientMessageID,
              expectedCID == nil || expectedCID == active else { return }
        if let snapshot = activeRestoreSnapshot {
            guard snapshot.clientMessageId == active else { return }
            if accepted {
                draftStore.finish(snapshot, accepted: true)
                cleanupStagedFiles(snapshot.content.files)
            } else {
                draftStore.finish(snapshot, accepted: false)
            }
        } else if accepted {
            cleanupStagedFiles(activeRestoreFiles)
        }
        if !accepted, !didHandOffActiveSend {
            // PendingSendTask.cancel() 同步触发 rollback 收尾；draftStore.finish 按 attempt 幂等，不会二次回填。
            sendTask?.cancel()
        }
        activeSendClientMessageID = nil
        didHandOffActiveSend = false
        activeRestoreSnapshot = nil
        activeRestoreFiles = []
        sendTask = nil
    }

    // MARK: 诊断环（紧凑、无正文/密钥）

    internal func appendDiagnostic(_ message: String) {
        diagnosticSequence &+= 1
        let elapsed = Int(Date().timeIntervalSince(diagnosticStartedAt) * 1000)
        diagnosticEntries.append("#\(diagnosticSequence) +\(elapsed)ms \(message)")
        if diagnosticEntries.count > diagnosticEntryLimit {
            diagnosticEntries.removeFirst(diagnosticEntries.count - diagnosticEntryLimit)
        }
    }

    internal func diagnosticFlag(_ flag: String) {
        if !diagnosticCurrentEventFlags.contains(flag) {
            diagnosticCurrentEventFlags.append(flag)
        }
    }

    internal func diagnosticSnapshot() -> String {
        let rawTurn = rawLiveActivityGroup?.turn.map(String.init) ?? "-"
        let rawLife = rawLiveActivityGroup?.lifecycleState ?? "-"
        let rawSteps = rawLiveActivityGroup?.steps.count ?? 0
        return "send=\(isSending ? 1 : 0) raw=\(rawTurn):\(rawLife):\(rawSteps) lastEnd=\(lastEndedLiveTurn.map(String.init) ?? "-") terms=\(terminalLiveTurns.count) pending=\(optimisticSends.count) activeSend=\(activeSendClientMessageID != nil ? 1 : 0) handoff=\(didHandOffActiveSend ? 1 : 0) draft=\(streamingDraftMessageID != nil ? 1 : 0) draftTurn=\(streamingDraftTurn.map(String.init) ?? "-") final=\(hasFinalAssistantForCurrentTurn ? 1 : 0)"
    }

    func diagnosticHistorySummary() -> String {
        var latestTerminal: (turn: Int, state: String, seq: Int)?
        var latestLifecycle: (turn: Int, state: String, seq: Int)?
        for item in history.items {
            if let raw = item.turnLifecycleState, !raw.isEmpty {
                let candidate = (item.turn ?? -1, raw.lowercased(), item.seq)
                if latestLifecycle == nil || candidate.0 > (latestLifecycle?.turn ?? -1)
                    || (candidate.0 == latestLifecycle?.turn && candidate.2 > (latestLifecycle?.seq ?? -1)) {
                    latestLifecycle = candidate
                }
                if canonicalTerminalKind(raw) != nil {
                    if latestTerminal == nil || candidate.0 > (latestTerminal?.turn ?? -1)
                        || (candidate.0 == latestTerminal?.turn && candidate.2 > (latestTerminal?.seq ?? -1)) {
                        latestTerminal = candidate
                    }
                }
            }
        }
        let paging = "seq=\(history.oldestSeq ?? -1)...\(history.lastSeq) before=\(history.olderPagingCursor ?? -1) more=\(history.hasMore ? 1 : 0) snapshotExtra=\(history.snapshotExtraPages) olderPages=\(history.olderBatchPages)"
        return "histItems=\(history.items.count) histMaxTurn=\(history.items.compactMap(\.turn).max().map(String.init) ?? "-") life=\(latestLifecycle.map { "\($0.turn):\($0.state)" } ?? "-") terminal=\(latestTerminal.map { "\($0.turn):\($0.state)" } ?? "-") \(paging)"
    }

    func diagnosticErrorSummary(_ error: Error) -> String {
        if let hub = error as? AIHubDirectError {
            switch hub {
            case .invalidBaseURL: return "invalidBaseURL"
            case .invalidTicket: return "invalidTicket"
            case .invalidRequest: return "invalidRequest"
            case .invalidCredentials: return "invalidCredentials"
            case .network: return "network"
            case .http(let status, let code, _, _): return "http:\(status):\(code ?? "-")"
            case .permissionDenied: return "permissionDenied"
            case .outsideAllowed: return "outsideAllowed"
            case .sessionActive: return "sessionActive"
            case .unauthorized: return "unauthorized"
            case .rateLimited: return "rateLimited"
            case .invalidResponse: return "invalidResponse"
            case .decryptionFailed: return "decryptionFailed"
            case .unsupportedCompression: return "unsupportedCompression"
            }
        }
        if error is CancellationError { return "cancelled" }
        return String(describing: type(of: error))
    }

    /// 兼容旧调用；M2a 的 RemoteChatView 不再启动 history 2.8s 轮询。
    func startPolling() { history.startPolling() }
    func stopPolling() { history.stopPolling() }

    func startStreaming() {
        guard streamTask == nil else { return }
        streamCursor = max(streamCursor, history.lastSeq)
        let token = UUID()
        streamTaskToken = token
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runStreamLoop(token: token)
            if self.streamTaskToken == token {
                self.streamTask = nil
            }
        }
        streamTask = task
    }

    func stopStreaming() {
        if streamTask != nil { appendDiagnostic("stream stop \(diagnosticSnapshot())") }
        streamTaskToken = UUID()
        streamTask?.cancel()
        streamTask = nil
        // build 133：停流即未连接：队列权威就绪标记/在途动作令牌清空，旧队列项一并清掉（重连后由新 session/queue 帧重建）。
        isQueueFeedReady = false
        busyQueueActionToken = nil
        busyQueueActionItemID = nil
        queuedBusyItems = []
        clearBusyQueueActionError()
        // build 135：停流即未连接，清空 Goal/Todo 实时投影并作废在途目标动作令牌（重连由 stats 基线/新帧重建）。
        resetGoalProjection(reason: "stopStreaming")
    }

    func cancel() {
        // prompt 已交给电脑端时不要取消 sendTask：让它自然收尾，避免 getDelivery 在取消态失败后误恢复草稿重发。
        // 旧 store 随页面释放，sendTask 的 [weak self] 在 store 释放后自然返回。
        if !didHandOffActiveSend {
            sendTask?.cancel()
            sendTask = nil
            didHandOffActiveSend = false
            activeRestoreSnapshot = nil
            cleanupStagedFiles(activeRestoreFiles)
            activeRestoreFiles = []
            let hadLocalSentImages = !localSentImagesByClientID.isEmpty || !localSentImagesBySeq.isEmpty
            localSentImagesByClientID.removeAll()
            localSentImagesBySeq.removeAll()
            if hadLocalSentImages { remapHistoryUserItems(all: true) }
        }
        postTurnRefreshTask?.cancel()
        postTurnRefreshTask = nil
        modelCatalogTask?.cancel()
        modelCatalogTask = nil
        permissionTask?.cancel()
        permissionTask = nil
        if jumpBatchActive {
            history.cancelOlderJumpBatch()
            jumpBatchActive = false
            olderLoadInFlight = false
        }
        pendingHistoryRefresh = false
        officialLiveTimeline = nil
        officialLiveActiveReasoningID = nil
        officialLiveStreamingReasoningIDs.removeAll()
        resetReasoningDisplayRefresh()
        for task in remoteAttachmentTasks.values { task.cancel() }
        remoteAttachmentTasks.removeAll()
        remoteAttachmentLoading.removeAll()
        attachmentRequestEpoch = UUID()
        officialLivePendingStartIndex = nil
        officialLiveToolArgsByCallID.removeAll()
        officialLiveLastStepNumber = nil
        appendDiagnostic("cancel \(diagnosticSnapshot())")
        statsTask?.cancel()
        statsTask = nil
        statsGeneration = UUID()
        statsSessionID = nil
        sessionStats = SessionStatsSummary()
        teamEnabled = false
        resetGoalProjection(reason: "cancel")
        var resetCaps = capabilities
        resetCaps.canManageTeam = false
        capabilities = resetCaps
        stopStreaming()
        // stopStreaming() 已清空 queuedBusyItems/在途队列动作并置 isQueueFeedReady=false；此处显式兜底，避免旧队列残留。
        queuedBusyItems = []
        history.cancel()
        invalidateActivityRequests()
    }

    internal func bumpActivityRevision() {
        activityRevision &+= 1
    }

    private func invalidateActivityRequests() {
        activityRequestEpoch = UUID()
        let hadLoading = !stepDetailLoadingKeys.isEmpty || !olderStepsLoadingTurns.isEmpty
        stepDetailLoadingKeys.removeAll()
        olderStepsLoadingTurns.removeAll()
        if hadLoading { bumpActivityRevision() }
    }

    internal func makeClient() throws -> AIHubDirectClient {
        if let client { return client }
        guard let baseURL = profile.resolvedBaseURL else { throw AIHubDirectError.invalidBaseURL }
        guard let credentials = AIHubPairedCredentials.load(profileID: profile.id.uuidString) else {
            throw AIHubDirectError.invalidCredentials
        }
        let created = AIHubDirectClient(baseURL: baseURL, credentials: credentials)
        client = created
        return created
    }

    // MARK: - 会话状态

    var currentSessionID: String? { history.sessionID }
    var currentTitle: String { history.title }
    /// 只读展示：远程会话真实 cwd（来自 GET /session）；未取得时为 nil，不猜测路径。
    var currentDirectory: String? { history.subtitle }

    /// 一键复制的精简诊断环：最多最近 200 条，仅事件类型/seq/turn/运行态字段，不含正文、路径、凭据或密钥。
    var diagnosticLogText: String {
        var lines = diagnosticEntries
        lines.append("NOW \(diagnosticSnapshot()) \(diagnosticHistorySummary())")
        return lines.joined(separator: "\n")
    }

    /// 远程标题胶囊第二行：模式用 GET /session 的 agentPreset + 既有 HMPresetDisplay 中文映射；只读展示，不提供切换。
    var headerPresetDisplayName: String? {
        guard let raw = history.sessionDetail?.agentPreset?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return HMPresetDisplay.name(for: raw)
    }

    /// 最近一条带非空 actualModel.model 的历史项；模型名为主，provider 不抢主名、缺失不补假值。
    var latestModelDisplayName: String? {
        history.items.compactMap { item -> (seq: Int, model: String)? in
            guard let raw = item.actualModel?.model.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { return nil }
            return (seq: item.seq, model: raw)
        }
        .max(by: { $0.seq < $1.seq })?.model
    }

    var errorText: String? {
        if let transient = transientErrorText, !transient.isEmpty { return transient }
        if let modelError = modelErrorText, !modelError.isEmpty { return modelError }
        guard let message = history.errorMessage else { return nil }
        return message == dismissedErrorMessage ? nil : message
    }

    // MARK: - 流式正文 75ms 合并刷新

    private var hasVisibleOrPendingStreamingText: Bool {
        !streamingDraftText.isEmpty || !pendingStreamingText.isEmpty
    }

    internal func appendStreamingTextDelta(_ text: String) {
        guard !text.isEmpty else { return }
        pendingStreamingText.append(text)
        guard streamingTextFlushTask == nil else { return }
        streamingTextFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(75))
            guard !Task.isCancelled else { return }
            self?.flushStreamingTextDelta()
        }
    }

    internal func flushStreamingTextDelta() {
        streamingTextFlushTask?.cancel()
        streamingTextFlushTask = nil
        guard !pendingStreamingText.isEmpty else { return }
        streamingDraftText.append(pendingStreamingText)
        pendingStreamingText = ""
    }

    internal func resetStreamingDraftText() {
        streamingTextFlushTask?.cancel()
        streamingTextFlushTask = nil
        pendingStreamingText = ""
        if !streamingDraftText.isEmpty { streamingDraftText = "" }
    }

    // MARK: - 实时思考正文节流刷新（leading + 75ms trailing）

    internal func notifyReasoningDisplayChanged() {
        reasoningDisplayDirty = true
        guard reasoningDisplayFlushTask == nil else { return }
        reasoningDisplayFlushTask = Task { @MainActor [weak self] in
            self?.reasoningDisplayDirty = false
            self?.liveReasoningRevision &+= 1
            try? await Task.sleep(for: .milliseconds(75))
            guard !Task.isCancelled, let self else { return }
            self.reasoningDisplayFlushTask = nil
            if self.reasoningDisplayDirty { self.notifyReasoningDisplayChanged() }
        }
    }

    internal func resetReasoningDisplayRefresh() {
        reasoningDisplayFlushTask?.cancel()
        reasoningDisplayFlushTask = nil
        reasoningDisplayDirty = false
    }

    /// 纯读快照：历史/实时/乐观/草稿任一输入变化时由对应 didSet 或 history items 增量回调重建，
    /// 视图 body、messageIDs、conversationRow 等高频读取不再全量映射 history.items，也不在 getter 写缓存。
    var messages: [ChatMessage] { messagesSnapshot }


    // MARK: - 错误与降级辅助

    internal func downgradeToReadOnly() {
        guard capabilities != .aiHubReadOnly else { return }
        capabilities = .aiHubReadOnly
    }

    internal func setStreamNotice(_ message: String) {
        streamNoticeText = message
        transientErrorText = message
    }

    internal func clearStreamNotice() {
        guard let notice = streamNoticeText else { return }
        if transientErrorText == notice { transientErrorText = nil }
        streamNoticeText = nil
    }

    internal func errorMessage(of error: Error) -> String {
        if let hub = error as? AIHubDirectError { return hub.localizedDescription }
        return error.localizedDescription
    }

    internal func isPendingSend(_ clientMessageId: String) -> Bool {
        optimisticSends.contains { $0.clientMessageId == clientMessageId }
            || activeSendClientMessageID == clientMessageId
    }


}
