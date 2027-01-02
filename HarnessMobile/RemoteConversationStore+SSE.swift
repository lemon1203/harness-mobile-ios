import Foundation
import SwiftUI

@MainActor
extension RemoteConversationStore {

    // MARK: - SSE 生命周期与重连

    internal func runStreamLoop(token: UUID) async {
        var attempt = 0
        var serverRetryMs: Int?
        var needsTeamBaseline = false
        while !Task.isCancelled, streamTaskToken == token {
            var receivedAny = false
            var needsResync = false
            var severeFailure = false
            var endedCleanly = false
            isQueueFeedReady = false
            do {
                let client = try makeClient()
                let cursor = streamCursor > 0 ? streamCursor : nil
                appendDiagnostic("stream connect cursor=\(cursor.map(String.init) ?? "0") attempt=\(attempt)")
                let stream = client.sessionStream(sessionId: sessionID, lastSeq: cursor)
                for try await event in stream {
                    if Task.isCancelled || streamTaskToken != token { return }
                    if needsTeamBaseline {
                        needsTeamBaseline = false
                        if event.type != "session/projection" { scheduleStatsRefresh() }
                    }
                    receivedAny = true
                    if let retry = event.retryMs, retry > 0 { serverRetryMs = retry }
                    // build 135 不变量：只有真实会话事件的 seq 才能推进续传游标。`session/projection` 顶层 seq 是
                    // 投影 asOfSeq（控制流独立下发），不是本连接已交付的事件水位；推进它会让重连跳过真实事件。
                    if let seq = AIHubGoalRules.cursorAdvancingSeq(type: event.type, payloadSeq: event.seq), seq > streamCursor {
                        streamCursor = seq
                    }
                    clearStreamNotice()
                    let result = applyStreamEvent(event)
                    if result == .resyncRequired {
                        needsResync = true
                        break
                    }
                    if result == .reconnectOnly {
                        endedCleanly = true
                        break
                    }
                }
                if Task.isCancelled || streamTaskToken != token { return }
                appendDiagnostic("stream EOF endedCleanly=\(endedCleanly ? 1 : 0) needsResync=\(needsResync ? 1 : 0) received=\(receivedAny ? 1 : 0) cursor=\(streamCursor)")
                if needsResync {
                    isQueueFeedReady = false
                    await recoverFromResync(token: token)
                    if Task.isCancelled || streamTaskToken != token { return }
                    if history.errorMessage == nil {
                        attempt = 0
                        continue
                    }
                    // 保留旧水位时会再次收到相同缺口。沿用连接退避，避免失败后立即空转重试。
                    receivedAny = false
                }
                // 正常 EOF：连接被服务端关闭/收尾，按退避重连。
                if !endedCleanly, transientErrorText == nil || streamNoticeText != nil {
                    setStreamNotice(Self.reconnectNotice)
                }
            } catch {
                if Task.isCancelled || streamTaskToken != token { return }
                if error is CancellationError { return }
                appendDiagnostic("stream error \(diagnosticErrorSummary(error)) cursor=\(streamCursor)")
                severeFailure = handleStreamFailure(error)
            }
            if Task.isCancelled || streamTaskToken != token { return }
            isQueueFeedReady = false
            // 不让断线前的任务板和开关留在新连接；同会话的观察记录不随网络抖动丢失。
            invalidateTeamProjection()
            needsTeamBaseline = true
            let retryAttempt = receivedAny ? 0 : attempt
            let delayMs = reconnectDelayMs(attempt: retryAttempt,
                                           serverRetryMs: serverRetryMs,
                                           severe: severeFailure)
            appendDiagnostic("stream reconnect delay=\(delayMs) attempt=\(retryAttempt) severe=\(severeFailure ? 1 : 0) cursor=\(streamCursor)")
            attempt = receivedAny ? 1 : attempt + 1
            try? await Task.sleep(nanoseconds: UInt64(delayMs) * 1_000_000)
        }
    }

    private func handleStreamFailure(_ error: Error) -> Bool {
        guard let hub = error as? AIHubDirectError else {
            setStreamNotice("实时连接异常：\(error.localizedDescription)")
            return false
        }
        switch hub {
        case .unauthorized, .invalidCredentials, .invalidBaseURL, .invalidTicket:
            setStreamNotice("实时连接鉴权失败：\(hub.localizedDescription)")
            return true
        case .http(let status, _, _, _) where status == 403:
            downgradeToReadOnly()
            setStreamNotice("实时连接被拒绝：\(hub.localizedDescription)")
            return true
        case .permissionDenied:
            downgradeToReadOnly()
            setStreamNotice("实时连接被拒绝：\(hub.localizedDescription)")
            return true
        case .network:
            setStreamNotice(Self.reconnectNotice)
            return false
        default:
            setStreamNotice("实时连接异常：\(hub.localizedDescription)")
            return false
        }
    }

    private func reconnectDelayMs(attempt: Int, serverRetryMs: Int?, severe: Bool) -> Int {
        let cap = severe ? 60_000 : 15_000
        let floor = severe ? 10_000 : 500
        var delay = min(max(serverRetryMs ?? 1_000, floor), cap)
        let doublings = min(max(attempt, 0), 5)
        for _ in 0..<doublings {
            delay = min(delay * 2, cap)
            if delay == cap { break }
        }
        return max(delay, 500)
    }

    /// resync-required：丢弃 live/draft overlay，回退权威快照并用最新 lastSeq 继续重连。
    private func recoverFromResync(token: UUID) async {
        let before = diagnosticSnapshot()
        appendDiagnostic("resync begin \(diagnosticSnapshot())")
        discardReplyWindows()
        // 已落定的 live 行在快照补齐前仍属于阅读窗口；新快照到达时先由 seq / UUID 基线去重。
        let previousLiveIDs = Set(liveMessages.map(\.id))
        rawLiveActivityGroup = nil
        officialLiveTimeline = nil
        officialLiveActiveReasoningID = nil
        officialLiveStreamingReasoningIDs.removeAll()
        resetReasoningDisplayRefresh()
        officialLivePendingStartIndex = nil
        officialLiveToolArgsByCallID.removeAll()
        officialLiveLastStepNumber = nil
        liveChunkToolCallIDByIndex.removeAll()
        liveChunkActiveToolCallID = nil
        // resync 会按最新游标重连，插件接入时会补发真正仍挂起的卡；本地悬挂的卡、错误与在途令牌一并清掉，避免重连后残留幽灵卡。
        pendingApproval = nil
        approvalErrorText = nil
        approvalRespondToken = nil
        isRespondingApproval = false
        pendingQuestion = nil
        questionErrorText = nil
        questionRespondToken = nil
        isRespondingQuestion = false
        // 队列是实时投影：resync 清空旧队列并作废在途动作令牌；重连后由最新 `session/queue` 帧权威重建。
        busyQueueActionToken = nil
        busyQueueActionItemID = nil
        queuedBusyItems = []
        clearBusyQueueActionError()
        isQueueFeedReady = false
        // 目标/待办投影同为实时投影：resync 清空旧值并作废在途目标动作令牌；重连后由新投影帧/统计基线权威重建。
        resetGoalProjection(reason: "resync")
        steerInterruptBaselineTurn = nil
        bumpActivityRevision()
        resetStreamingDraftText()
        streamingDraftMessageID = nil
        streamingDraftTurn = nil
        hasFinalAssistantForCurrentTurn = false
        clearStreamNotice()
        let cold = history.isColdWindow
        await history.load()
        guard !Task.isCancelled, streamTaskToken == token else { return }
        guard history.errorMessage == nil else {
            appendDiagnostic("resync history deferred \(diagnosticHistorySummary())")
            return
        }
        let delivered = history.lastSeq
        liveMessages.removeAll { previousLiveIDs.contains($0.id) && ($0.sourceSeq ?? 0) <= delivered }
        appendDiagnostic("resync history loaded \(diagnosticHistorySummary())")
        streamCursor = max(streamCursor, history.lastSeq)
        reconcileOptimisticWithHistory()
        // 快照是权威：若没有仍在等确认的乐观发送，就把实时轮次状态交还给后续流事件重建，避免 resync 后卡在“生成中”。
        let awaitingOptimistic = !optimisticSends.isEmpty
        isSending = awaitingOptimistic
        if !awaitingOptimistic {
            turnStartedAt = nil
            turnEndedAt = nil
        }
        reconcileRuntimeStateWithAuthoritativeHistory("resync")
        scheduleStatsRefresh()
        if cold { scheduleSparseOpeningFill() }
        appendDiagnostic("resync done \(diagnosticHistorySummary()) before[\(before)] after[\(diagnosticSnapshot())]")
    }

    // MARK: - SSE reducer（裸事件；仅消费正文/轮次相关类型，其余安全忽略）

    private func applyStreamEvent(_ event: AIHubSSEEvent) -> StreamApplyResult {
        diagnosticCurrentEventFlags.removeAll()
        let before = diagnosticSnapshot()
        let payload = event.payload
        let type = event.type ?? "-"
        let data = payload["data"] as? JSONObject ?? [:]
        let dataTurn = ConversationActivitySupport.intValue(data["turn"]).map(String.init) ?? "-"
        let payloadTurn = ConversationActivitySupport.intValue(payload["turn"]).map(String.init) ?? "-"
        let full = ConversationActivitySupport.boolValue(payload["full"]).map { $0 ? "1" : "0" } ?? "-"
        let chunkType = (data["chunk"] as? JSONObject).flatMap { $0["type"] as? String } ?? "-"
        let reasonKind = (data["reason"] as? JSONObject).flatMap { $0["kind"] as? String } ?? "-"
        let result = applyStreamEventBody(event)
        let after = diagnosticSnapshot()
        let flags = diagnosticCurrentEventFlags.isEmpty ? "-" : diagnosticCurrentEventFlags.joined(separator: ",")
        let resultName: String
        switch result {
        case .applied: resultName = "applied"
        case .reconnectOnly: resultName = "reconnectOnly"
        case .resyncRequired: resultName = "resyncRequired"
        }
        appendDiagnostic("ev type=\(type) chunk=\(chunkType) endKind=\(reasonKind) seq=\(event.seq.map(String.init) ?? "-") dataTurn=\(dataTurn) payloadTurn=\(payloadTurn) full=\(full) result=\(resultName) flags=\(flags) cursor=\(streamCursor) before[\(before)] after[\(after)]")
        return result
    }

    internal func discardReplyWindows() {
        let removed = Set(sealedReplies.keys)
        if !removed.isEmpty {
            liveMessages.removeAll { removed.contains($0.id) }
            removeOfficialReplies(removed)
        }
        sealedReplies.removeAll()
        if let current = streamingReply {
            removeOfficialReplies([current.id])
            streamingReply = nil
            resetStreamingDraftText()
            streamingDraftMessageID = nil
        }
        replyBoundarySeq = nil
        latestTurnEventSeq = nil
        supersededTurn = nil
        lastLiveAssistantID = nil
        currentTurnFinalAssistantID = nil
        // resync / 切会话 / 停流统一重置：终态轮集合与发送对账态不跨轮/跨会话残留。
        terminalLiveTurns.removeAll()
        historyTerminalTurns.removeAll()
        terminalTurnKinds.removeAll()
        terminalTurnEndedAt.removeAll()
        lastEndedLiveTurn = nil
        clearPendingRetry()
        pendingBusySends.removeAll()
        busySendBaselineSeq.removeAll()
    }

    /// 当前轮只取已观察到的轮号。迟到的旧轮终态可以登记，但不能操作当前任务或缓冲。
    private var observedTurn: Int? {
        [streamingDraftTurn, rawLiveActivityGroup?.turn].compactMap { $0 }.max()
    }

    private func shouldCloseTurn(_ turn: Int?, seq: Int?, kind: String, at time: Date?) -> Bool {
        let current = observedTurn
        if let turn, let current, turn < current {
            if !isFinishedTurnNumber(turn) { markTurnTerminal(turn: turn, kind: kind, endedAt: time) }
            return false
        }
        if let turn, isFinishedTurnNumber(turn) { return false }
        if let turn, current == nil {
            if let old = supersededTurn, turn <= old { return false }
            if let baseline = steerInterruptBaselineTurn, turn <= baseline { return false }
        }
        if let seq, let latestTurnEventSeq, seq <= latestTurnEventSeq { return false }
        // 缺 turn 且缺 seq 的结束帧无法证明属于当前新轮（旧轮迟到帧可能同形）；交给权威历史收口。
        if turn == nil, seq == nil, isSending, latestTurnEventSeq != nil {
            schedulePostTurnHistoryRefresh()
            return false
        }
        if activeSendClientMessageID != nil, !didHandOffActiveSend { return false }
        // 新发送尚无本轮证据，或有轮号的流收到无号/不同轮号的结束帧。等待权威历史，不猜轮号。
        if isSending, (current != nil && turn != current)
            || (current == nil && streamingReply == nil && turnStartedAt == nil && !hasFinalAssistantForCurrentTurn) {
            schedulePostTurnHistoryRefresh()
            return false
        }
        if !isSending, current != nil, turn != current { return false }
        return isSending || turn != nil
    }

    /// steer、漏掉 start、下一轮先到时，先保存旧段，再分配新的草稿身份。
    private func advanceReplyTurn(_ turn: Int?, seq: Int?, at time: Date?) {
        guard let turn, let old = observedTurn, turn > old else { return }
        supersededTurn = max(supersededTurn ?? old, old)
        lastLiveAssistantID = nil
        currentTurnFinalAssistantID = nil
        streamingReply?.nextSeq = seq
        sealStreamingReply(turn: streamingDraftTurn, endSeq: nil, at: time)
        noteReplyBoundary(seq)
        resetStreamingDraftText()
        streamingDraftMessageID = nil
        streamingDraftTurn = turn
        hasFinalAssistantForCurrentTurn = false
        turnStartedAt = time ?? Date()
        turnEndedAt = nil
        lastTurnFailed = false
        beginLiveActivityTurn(turn: turn)
        officialLiveReset(turn: turn, startedAt: turnStartedAt)
    }

    /// 迟到的落定正文只能更新原临时行。真实历史到达后仍由原历史 UUID 接管。
    /// 无论 turn 是否已知都先按 seq 检查窗口边界；命中后记录 assistant/message 的最终身份。
    private func updateSealedReply(text: String, turn: Int?, seq: Int?, rawID: String?) -> Bool {
        guard !sealedReplies.isEmpty else { return false }
        for index in liveMessages.indices.reversed() {
            let row = liveMessages[index]
            guard let window = sealedReplies[row.id] else { continue }
            if let seq {
                if let first = window.firstSeq, seq < first { continue }
                if window.firstSeq == nil && seq <= window.afterSeq { continue }
                if let next = window.nextSeq, seq >= next { continue }
                if let end = window.endSeq, seq > end { continue }
                if let turn, let owner = row.turn, owner != turn { continue }
            } else {
                guard let turn, let owner = row.turn, owner == turn else { continue }
            }
            if let seq { sealedReplies[row.id]?.finalSeq = seq }
            if let rawID, !rawID.isEmpty { sealedReplies[row.id]?.finalWireID = rawID }
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                liveMessages[index].text = text
                removeOfficialReplies([row.id])
            }
            return true
        }
        return false
    }

    private func applyStreamEventBody(_ event: AIHubSSEEvent) -> StreamApplyResult {
        let payload = event.payload
        let type = event.type ?? ""
        let data = payload["data"] as? JSONObject ?? [:]
        let seq = event.seq
        let eventTime = normalizedDate(numberValue(payload["time"]))
        let dataTurn = intValue(data["turn"])
        let payloadTurn = intValue(payload["turn"])
        let wireTurn = dataTurn ?? payloadTurn
        if let dataTurn, let payloadTurn, dataTurn != payloadTurn,
           ["turn/start", "turn/end", "assistant/chunk", "assistant/message", "user/message"].contains(type) {
            diagnosticFlag("conflictingTurns")
            if type == "turn/end" { schedulePostTurnHistoryRefresh() }
            return .applied
        }

        if let wireTurn, let old = supersededTurn, wireTurn <= old, observedTurn == nil,
           type == "turn/start" || type == "assistant/chunk" || type == "session/live-steps" {
            return .applied
        }

        switch type {
        case "session/resync-required":
            // 三种语义：普通缺口（重建快照）、oldestSeq=0 译文更新（按缺口重建）、final=true 流正常收尾（只重连）。
            let rawFinal: Any?
            if let value = payload["final"] {
                rawFinal = value
            } else {
                rawFinal = data["final"]
            }
            let isFinal = (rawFinal as? Bool) ?? (((numberValue(rawFinal) ?? 0) != 0))
            return isFinal ? .reconnectOnly : .resyncRequired

        case "turn/start":
            let incomingTurn = wireTurn
            if let incomingTurn, let current = observedTurn, incomingTurn < current { break }
            if let seq, let latestTurnEventSeq, seq < latestTurnEventSeq { break }
            if let incomingTurn, isFinishedTurnNumber(incomingTurn) {
                // 重放/迟到的旧轮 turn/start：turn/end 已权威收口，直接忽略。
                break
            }
            // P2-5：缺 turn 的 start 不 supersede 当前轮、不封掉当前流式窗口、不清 streamingDraftTurn。
            if let incomingTurn, let old = observedTurn, incomingTurn != old, streamingReply != nil || turnStartedAt != nil {
                supersededTurn = max(supersededTurn ?? old, old)
            }
            if incomingTurn == nil, observedTurn != nil || turnStartedAt != nil || streamingReply != nil {
                // 当前轮仍在进行（含 assistant/message 已封口中间步但无新轮证据）：缺 turn start 不重置任何轮次字段。
                if let seq { latestTurnEventSeq = max(latestTurnEventSeq ?? seq, seq) }
                isSending = true
                if turnStartedAt == nil { turnStartedAt = eventTime ?? Date() }
                break
            }
            if streamingReply != nil {
                if incomingTurn == nil || incomingTurn == streamingDraftTurn {
                    if let seq { latestTurnEventSeq = max(latestTurnEventSeq ?? seq, seq) }
                    isSending = true
                    if turnStartedAt == nil { turnStartedAt = eventTime ?? Date() }
                    break
                }
                streamingReply?.nextSeq = seq
                sealStreamingReply(turn: streamingDraftTurn, endSeq: nil, at: eventTime)
                streamingDraftMessageID = nil
            }
            if let seq { latestTurnEventSeq = seq }
            lastLiveAssistantID = nil
            currentTurnFinalAssistantID = nil
            noteReplyBoundary(seq)
            isSending = true
            lastTurnFailed = false
            turnStartedAt = eventTime ?? Date()
            turnEndedAt = nil
            activityItems = []
            resetStreamingDraftText()
            let turn = incomingTurn ?? streamingDraftTurn
            if streamingDraftMessageID == nil
                || (streamingDraftTurn != nil && turn != nil && streamingDraftTurn != turn)
                || hasFinalAssistantForCurrentTurn {
                streamingDraftMessageID = UUID()
            }
            streamingDraftTurn = turn
            hasFinalAssistantForCurrentTurn = false
            transientErrorText = nil
            streamNoticeText = nil
            beginLiveActivityTurn(turn: turn)
            officialLiveReset(turn: turn ?? streamingDraftTurn ?? rawLiveActivityGroup?.turn,
                              startedAt: turnStartedAt)

        case "assistant/chunk":
            guard let chunk = data["chunk"] as? JSONObject else { break }
            let chunkType = chunk["type"] as? String
            let chunkTurn = wireTurn
            if let chunkTurn, let current = observedTurn, chunkTurn < current { break }
            if let seq, let latestTurnEventSeq, seq < latestTurnEventSeq { break }
            if let chunkTurn, isFinishedTurnNumber(chunkTurn) { break }
            advanceReplyTurn(chunkTurn, seq: seq, at: eventTime)
            if let seq { latestTurnEventSeq = seq }
            if chunkType == "tool-call-delta" {
                applyLiveToolCallDelta(chunk, turn: chunkTurn)
                officialLiveApplyToolDelta(chunk, turn: chunkTurn, at: eventTime)
                break
            }
            if chunkType == "reasoning-delta" {
                if !isFinishedLiveTurn(chunkTurn) {
                    officialLiveApplyReasoningDelta(chunk, turn: chunkTurn, at: eventTime)
                }
                break
            }
            guard chunkType == "text-delta",
                  let text = chunk["text"] as? String, !text.isEmpty else { break }
            let turn = chunkTurn ?? streamingDraftTurn
            if turn == nil, !isSending, turnEndedAt != nil { break }
            if !isSending {
                clearLiveActivityForNewSendIfNeeded()
                isSending = true
                lastTurnFailed = false
                turnEndedAt = nil
                if turnStartedAt == nil { turnStartedAt = eventTime ?? Date() }
            }
            if hasFinalAssistantForCurrentTurn || streamingReply?.sawEmptyMessage == true {
                // 同一轮里新的步骤开始重新流式输出：分配新的草稿 UUID，避免复用已落定的 assistant 消息。
                hasFinalAssistantForCurrentTurn = false
                resetStreamingDraftText()
                streamingDraftMessageID = UUID()
                streamingDraftTurn = turn
            } else if streamingDraftMessageID == nil {
                streamingDraftMessageID = UUID()
                streamingDraftTurn = turn
            } else if let turn, streamingDraftTurn == nil {
                streamingDraftTurn = turn
            }
            if streamingReply == nil, officialLiveTimeline?.isOpen == false {
                officialLiveReset(turn: turn, startedAt: turnStartedAt)
            }
            beginStreamingReply(seq: seq)
            appendStreamingTextDelta(text)
            if streamingReply?.historyReplyID == nil {
                officialLiveApplyTextDelta(text, turn: turn, messageID: streamingDraftMessageID, at: eventTime)
            }

        case "assistant/message":
            guard let messageObject = data["message"] as? JSONObject else { break }
            let text = textFromBlocks(messageObject["content"])
            let rawMessageID = stringValue(messageObject["id"]) ?? stringValue(data["id"])
            if updateSealedReply(text: text, turn: wireTurn, seq: seq, rawID: rawMessageID) { break }
            if let wireTurn, let old = supersededTurn, wireTurn <= old, observedTurn == nil { break }
            if let wireTurn, let current = observedTurn, wireTurn < current { break }
            if let wireTurn, isFinishedTurnNumber(wireTurn) { break }
            if let seq, let latestTurnEventSeq, seq < latestTurnEventSeq { break }
            if wireTurn == nil, !isSending, turnEndedAt != nil { break }
            advanceReplyTurn(wireTurn, seq: seq, at: eventTime)
            if let seq { latestTurnEventSeq = seq }
            let turn = wireTurn ?? streamingDraftTurn
            if let seq { noteReplyBoundary(seq) }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // R2：任何 assistant/message（含空文本/纯工具）都封口当前步骤/窗口。
                // 后续 text-delta 必分配独立草稿 UUID 与新 ReplyWindow，绝不复用空步骤的 historyReplyID。
                if let window = streamingReply {
                    let streamed = streamingDraftText + pendingStreamingText
                    streamingReply = nil
                    resetStreamingDraftText()
                    if !streamed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        var sealedWindow = window
                        sealedWindow.historyReplyID = nil
                        if let seq {
                            if let next = sealedWindow.nextSeq {
                                if seq < next { sealedWindow.nextSeq = seq }
                            } else {
                                sealedWindow.nextSeq = seq
                            }
                        }
                        var row = ChatMessage(role: .assistant, text: streamed, id: window.id,
                                              sourceSeq: nil, turn: turn)
                        row.isTurnTail = false
                        sealedReplies[row.id] = sealedWindow
                        upsertLiveMessage(row, seq: nil)
                    } else {
                        removeOfficialReplies([window.id])
                    }
                }
                streamingDraftMessageID = nil
                streamingDraftTurn = turn
                hasFinalAssistantForCurrentTurn = false
                officialLiveApplyAssistantMessage(data, messageObject: messageObject, turn: turn,
                                                  at: eventTime, replyMessageID: nil)
                schedulePostTurnHistoryRefresh(delayMilliseconds: 400)
                break
            }
            // 非空最终 assistant：historyReplyID 仅在 finalSeq/正文身份与本次一致时才复用。
            hasFinalAssistantForCurrentTurn = true
            let boundID = validatedHistoryReplyID(streamingReply, seq: seq, text: text)
            let finalID = boundID ?? finalMessageID(seq: seq, rawID: rawMessageID, preferDraft: true)
            var message = ChatMessage(role: .assistant, text: text, id: finalID, sourceSeq: seq, turn: turn)
            if let eventTime {
                let usageSource: Any? = data["usage"] ?? messageObject["usage"]
                message.footer = TurnUsageFooter(totalTokens: usageTotal(usageSource), time: eventTime)
            }
            if boundID == nil { upsertLiveMessage(message, seq: seq) }
            lastLiveAssistantID = finalID
            currentTurnFinalAssistantID = finalID
            officialLiveApplyAssistantMessage(data, messageObject: messageObject, turn: turn,
                                               at: eventTime, replyMessageID: finalID)
            streamingReply = nil
            resetStreamingDraftText()
            streamingDraftMessageID = nil
            streamingDraftTurn = turn
            if isSending || data["usage"] != nil || messageObject["usage"] != nil {
                // turn/end 可能丢失/乱序/在收尾时断流：最终 assistant/message 后短延迟拉权威历史与终态对账。
                schedulePostTurnHistoryRefresh(delayMilliseconds: 400)
            }

        case "tool/call":
            officialLiveApplyToolCall(data, at: eventTime)

        case "llm/retry":
            officialLiveApplyRetry(data, started: false, at: eventTime)

        case "llm/retry-started":
            officialLiveApplyRetry(data, started: true, at: eventTime)

        case "step/start", "step/end":
            if let step = intValue(data["step"]) {
                officialLiveLastStepNumber = max(officialLiveLastStepNumber ?? step, step)
                if type == "step/end" { officialLiveCloseStep(step) }
            }

        case "user/message":
            if let role = stringValue(data["role"]), role != "user" { break }
            let messageObject: JSONObject
            if data["role"] != nil {
                messageObject = data
            } else if let nested = data["message"] as? JSONObject {
                messageObject = nested
            } else {
                messageObject = data
            }
            let source = (messageObject["source"] as? JSONObject) ?? (data["source"] as? JSONObject)
            if let kind = stringValue(source?["kind"]), !kind.isEmpty, kind != "user" {
                // 非用户来源（上下文注入/提醒/插件）不当作远程用户气泡。
                break
            }
            let text = userVisibleText(messageObject["content"])
            let turn = wireTurn
            let userBoundary = max(streamCursor, history.lastSeq)
            if let turn, !isFinishedTurnNumber(turn) {
                advanceReplyTurn(turn, seq: seq, at: eventTime)
            }
            if streamingReply == nil, let seq, seq >= (latestTurnEventSeq ?? 0) {
                noteReplyBoundary(seq)
                latestTurnEventSeq = seq
            }
            if !(officialLiveTimeline?.entries.isEmpty ?? true) {
                officialLiveTimeline?.hasInterleavedInput = true
            }
            let clientID = clientMessageIdentity(message: messageObject, source: source)
            // 忙时发送（queue/steer）落位：移除对应待发条；不改 optimistic / activeSend 等普通发送状态。
            reconcilePendingBusySendOnLiveUserMessage(clientMessageId: clientID.flatMap { normalizedClientMessageID($0) },
                                                      text: text,
                                                      seq: seq)
            if let cid = clientID,
               let normalizedCID = normalizedClientMessageID(cid),
               let index = optimisticSends.firstIndex(where: { $0.clientMessageId == normalizedCID }) {
                let optimistic = optimisticSends.remove(at: index)
                let id: UUID
                if let seq, let existing = seqMessageIDs[seq] {
                    id = existing
                } else {
                    id = optimistic.message.id
                    if let seq { seqMessageIDs[seq] = id }
                }
                if activeSendClientMessageID == optimistic.clientMessageId {
                    if let snapshot = activeRestoreSnapshot { draftStore.finish(snapshot, accepted: true) }
                    activeSendClientMessageID = nil
                    activeRestoreSnapshot = nil
                    activeRestoreFiles = []
                    didHandOffActiveSend = false
                    sendTask = nil
                    if let turn, streamingDraftTurn == nil, !isFinishedTurnNumber(turn) {
                        streamingDraftTurn = turn
                    }
                }
                if pendingRetry?.clientMessageId == optimistic.clientMessageId { clearPendingRetry() }
                let finalText = text.isEmpty ? optimistic.text : text
                let localImages = localSentImagesByClientID[optimistic.clientMessageId]
                    ?? optimistic.message.images
                if !localImages.isEmpty, let seq {
                    localSentImagesBySeq[seq] = localImages
                    remapHistoryUserItems(seq: seq)
                }
                let live = ChatMessage(role: .user,
                                       text: finalText,
                                       imageAttachments: localImages,
                                       id: id,
                                       sourceSeq: seq,
                                       turn: turn)
                upsertLiveMessage(live, seq: seq)
                noteLiveUserIdentity(live, clientMessageID: optimistic.clientMessageId,
                                     boundary: optimistic.boundarySeq ?? userBoundary)
            } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let rawID = stringValue(messageObject["id"]) ?? stringValue(data["id"])
                let id = finalMessageID(seq: seq, rawID: rawID, preferDraft: false)
                let localImages: [ChatImageAttachment]
                if let cid = clientID.flatMap({ normalizedClientMessageID($0) }),
                   let cached = localSentImagesByClientID[cid] {
                    localImages = cached
                } else if let seq, let cached = localSentImagesBySeq[seq] {
                    localImages = cached
                } else {
                    localImages = []
                }
                if !localImages.isEmpty, let seq {
                    localSentImagesBySeq[seq] = localImages
                    remapHistoryUserItems(seq: seq)
                }
                let live = ChatMessage(role: .user,
                                       text: text,
                                       imageAttachments: localImages,
                                       id: id,
                                       sourceSeq: seq,
                                       turn: turn)
                upsertLiveMessage(live, seq: seq)
                noteLiveUserIdentity(live, clientMessageID: clientID, boundary: userBoundary)
            }
            // 历史可能已先到（或本轮 assistant 已到）：立即按 cid/UUID/正文对账，避免用户气泡重复或落到 assistant 之后。
            reconcileUnsequencedUsersWithHistory()

        case "turn/end":
            let reason = data["reason"] as? JSONObject
            let kind = stringValue(reason?["kind"]) ?? "completed"
            let endedTurn = wireTurn
            guard shouldCloseTurn(endedTurn, seq: seq, kind: kind, at: eventTime) else { break }
            if let endedTurn {
                markTurnTerminal(turn: endedTurn, kind: kind, endedAt: eventTime)
                if var raw = rawLiveActivityGroup, raw.turn == nil {
                    raw.turn = endedTurn
                    rawLiveActivityGroup = raw
                }
            }
            turnEndedAt = eventTime ?? Date()
            let hadStreamingReply = streamingReply != nil
            sealStreamingReply(turn: endedTurn, endSeq: seq, at: turnEndedAt)
            if let seq {
                latestTurnEventSeq = seq
                noteReplyBoundary(seq)
            }
            isSending = false
            lastTurnFailed = kind != "completed"
            if kind == "error" {
                let err = reason?["error"] as? JSONObject
                let message = stringValue(err?["message"])
                // 持久错误横幅：不写 streamNoticeText，避免随后的心跳/重连提示把本轮错误清掉。
                if let message, !message.isEmpty {
                    setActionError(message)
                } else {
                    setActionError("本轮执行出错（error）。")
                }
            } else if kind == "max-tokens" {
                setActionError("本轮达到最大输出长度（max-tokens），未完整完成。")
            }
            finishLiveActivityTurn(kind: kind)
            officialLiveClose(turn: endedTurn, kind: kind, reason: reason, at: eventTime)
            if !hadStreamingReply {
                markFinalAssistantTail(forTurn: endedTurn ?? streamingDraftTurn, at: turnEndedAt)
            }
            lastLiveAssistantID = nil
            currentTurnFinalAssistantID = nil
            if rawLiveActivityGroup != nil || hadStreamingReply {
                // 历史刷新完成时 refreshRemote() 会拉取权威统计，无需再发一次。
                schedulePostTurnHistoryRefresh()
            } else {
                scheduleStatsRefresh(delayMilliseconds: 320)
            }
            resetStreamingDraftText()
            streamingDraftMessageID = nil
            streamingDraftTurn = nil
            hasFinalAssistantForCurrentTurn = false
            // 轮次已结束：不再等待发送请求的阶段标记；若有未对账的乐观行，保留到 user/message 或权威快照去重。
            if let active = activeSendClientMessageID,
               optimisticSends.contains(where: { $0.clientMessageId == active }) {
                // user/message 未到达（或 clientMessageId 未匹配上）：用权威历史快照对账，避免用户气泡停留在助手回复之后。
                Task { @MainActor [weak self] in
                    await self?.refreshRemote()
                }
            }
            if didHandOffActiveSend, let snapshot = activeRestoreSnapshot {
                draftStore.finish(snapshot, accepted: true)
                cleanupStagedFiles(snapshot.content.files)
            }
            activeSendClientMessageID = nil
            didHandOffActiveSend = false
            activeRestoreSnapshot = nil
            activeRestoreFiles = []
            sendTask = nil
            // steer 后的新一轮（编号大于被打断旧轮）正常收口：退出旧轮迟到保护窗口。
            if let steerBaseline = steerInterruptBaselineTurn, let endedTurn, endedTurn > steerBaseline {
                steerInterruptBaselineTurn = nil
            }

        case "session/live-steps":
            guard let sid = ConversationActivitySupport.stringValue(payload["sessionId"]),
                  sid == sessionID else { break }
            let full = ConversationActivitySupport.boolValue(payload["full"]) ?? false
            let turn = wireTurn
            if let turn, let current = observedTurn, turn < current { break }
            if let turn, !isFinishedTurnNumber(turn) {
                advanceReplyTurn(turn, seq: seq, at: eventTime)
            }
            let rawSteps = payload["steps"] as? [JSONObject] ?? []
            applyLiveStepsFrame(full: full, turn: turn, rawSteps: rawSteps)
            if let turn, !isFinishedTurnNumber(turn), streamingDraftTurn == nil, isSending {
                streamingDraftTurn = turn
            }

        case "session/queue":
            // 插件整帧转发 `{type, sessionId, items}`（无 seq、非会话事件）：只认本会话，权威重建排队项。
            guard let sid = stringValue(payload["sessionId"]), sid == sessionID else { break }
            applyBusyQueueFrame(payload["items"])

        case "session/projection":
            // 插件整帧 `{type, sessionId, seq, values}`：seq 为投影 asOfSeq，不推进 streamCursor（见上）。
            // 只认本会话、seq 单调；整帧覆盖 values.goal / values.todos / values.agentTeam。
            applyGoalProjectionFrame(payload)

        case "tool/result":
            applyLiveToolResult(data)

        case "permission/preset":
            if let value = RemotePermissionSupport.permissionValue(from: event) {
                remotePermissionValue = value
                remotePermissionErrorText = nil
                diagnosticFlag("permissionPreset")
            }

        case "approval/requested":
            // 插件 SSE 帧：payload 顶层即卡帧（无 data 包装）；只认本会话的卡。
            guard let sid = stringValue(payload["sessionId"]), sid == sessionID else { break }
            let approvalRPC = stringValue(payload["rpcId"]) ?? ""
            guard !approvalRPC.isEmpty else { break }
            let newApprovalID = stringValue(payload["approvalId"])
            // 换卡：若在途提交绑定的是另一张卡，作废旧令牌并复位提交态/错误，旧 Task 返回后不得影响新卡。
            if let current = approvalRespondToken,
               current.rpcID != approvalRPC || current.approvalID != (newApprovalID ?? "") {
                approvalRespondToken = nil
                isRespondingApproval = false
                approvalErrorText = nil
            }
            pendingApproval = ApprovalInfo(
                requestId: approvalRPC,
                toolName: stringValue(payload["toolName"]) ?? "tool",
                callId: nil,
                detail: nil,
                reason: stringValue(payload["reason"]),
                approvalId: newApprovalID,
                fact: stringValue(payload["fact"]),
                factHighlight: ConversationActivitySupport.boolValue(payload["factHighlight"]) ?? false,
                command: stringValue(payload["command"])
            )
            if approvalRespondToken == nil { isRespondingApproval = false }
            approvalErrorText = nil
            diagnosticFlag("approvalRequested")

        case "approval/resolved":
            guard let sid = stringValue(payload["sessionId"]), sid == sessionID else { break }
            // 结算：无论是否匹配，作废在途令牌并复位提交态，避免旧 Task 返回后误清/误写。
            if approvalRespondToken != nil {
                approvalRespondToken = nil
                isRespondingApproval = false
            }
            let resolvedApprovalID = stringValue(payload["approvalId"])
            let resolvedRequestID = stringValue(payload["rpcId"])
            if let current = pendingApproval {
                let approvalMatches = resolvedApprovalID.map { current.approvalId == $0 } ?? false
                let requestMatches = resolvedRequestID.map { $0 == current.requestId } ?? false
                if approvalMatches || requestMatches {
                    pendingApproval = nil
                    approvalErrorText = nil
                    diagnosticFlag("approvalResolved")
                }
            }

        case "question/requested":
            guard let sid = stringValue(payload["sessionId"]), sid == sessionID else { break }
            guard let questionRPC = stringValue(payload["rpcId"]), !questionRPC.isEmpty else { break }
            let items = parseQuestionItems(payload["questions"])
            guard !items.isEmpty else { break }
            // 换卡：在途提交绑定的是另一批题时作废旧令牌并复位提交态/错误。
            if let current = questionRespondToken, current.rpcID != questionRPC {
                questionRespondToken = nil
                isRespondingQuestion = false
                questionErrorText = nil
            }
            pendingQuestion = PendingQuestionRequest(rpcId: questionRPC, sessionId: sid, questions: items)
            if questionRespondToken == nil { isRespondingQuestion = false }
            questionErrorText = nil
            diagnosticFlag("questionRequested")

        case "question/resolved":
            guard let sid = stringValue(payload["sessionId"]), sid == sessionID else { break }
            if questionRespondToken != nil {
                questionRespondToken = nil
                isRespondingQuestion = false
            }
            guard let resolvedRPC = stringValue(payload["questionRpcId"]) else { break }
            if pendingQuestion?.rpcId == resolvedRPC {
                pendingQuestion = nil
                questionErrorText = nil
                diagnosticFlag("questionResolved")
            }

        default:
            // heartbeat / 投影/工作流/未知事件：M2a 安全忽略（session/queue 已在上面处理）。
            break
        }
        return .applied
    }


    // MARK: - 权威排队项（session/queue）对账

    /// 应用一帧 `session/queue`：只展示 `placement == queued`；命中 clientMessageId 的本地乐观待发项被消费
    /// （队列项取代它显示/操作，避免同一句话两条）。steering 仅回执，不进排队条。
    internal func applyBusyQueueFrame(_ rawItems: Any?) {
        let items = AIHubQueueRules.parseItems(rawItems)
        let localIDs = pendingBusySends.filter { $0.sessionID == sessionID }.map(\.id)
        let reconciled = AIHubQueueRules.reconcile(items: items, localPendingIDs: localIDs)
        queuedBusyItems = reconciled.queued
        isQueueFeedReady = true
        guard !reconciled.consumedLocalIDs.isEmpty else { return }
        let consumed = reconciled.consumedLocalIDs
        pendingBusySends.removeAll { consumed.contains($0.id) }
        for id in consumed { busySendBaselineSeq.removeValue(forKey: id) }
    }

    // MARK: - 排队项动作（session/queue/update：编辑 / 撤回 / 提前插话）

    /// 队列动作是否可用：实时流在线（无重连/异常提示）且能力位/会话就绪；不支持或未连接时 UI 隐藏按钮。
    var busyQueueActionsAvailable: Bool {
        capabilities.supportsBusySend
            && (capabilities.supportsBusyQueueCancel || capabilities.supportsBusyQueueEdit)
            && streamNoticeText == nil
            && streamTask != nil
            && isQueueFeedReady
            && !sessionID.isEmpty
    }

    @discardableResult
    func editQueuedBusyItem(id: String, text: String) async -> Bool {
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            setBusyQueueError("编辑排队消息失败：内容不能为空。")
            return false
        }
        return await performBusyQueueAction(itemID: id, action: .edit(text: text))
    }

    @discardableResult
    func removeQueuedBusyItem(id: String) async -> Bool {
        await performBusyQueueAction(itemID: id, action: .remove)
    }

    @discardableResult
    func steerQueuedBusyItem(id: String) async -> Bool {
        guard isSending else {
            setBusyQueueError("提前插话失败：当前没有正在生成的回复；可撤回后重新发送。")
            return false
        }
        return await performBusyQueueAction(itemID: id, action: .steer)
    }

    private func performBusyQueueAction(itemID: String, action: AIHubQueueUpdateAction) async -> Bool {
        let name = action.displayName
        switch action {
        case .edit:
            guard capabilities.supportsBusyQueueEdit else {
                setBusyQueueError("当前连接不支持编辑排队消息。")
                return false
            }
            guard let item = queuedBusyItems.first(where: { $0.id == itemID }), item.canEditText else {
                setBusyQueueError("编辑排队消息失败：这条消息含图片或已不在队列中，请以最新队列为准。")
                return false
            }
        case .steer:
            guard capabilities.supportsBusyQueueEdit else {
                setBusyQueueError("当前连接不支持提前插话。")
                return false
            }
            guard let item = queuedBusyItems.first(where: { $0.id == itemID }), item.isQueued else {
                setBusyQueueError("提前插话失败：这条消息已不在队列中，请以最新队列为准。")
                return false
            }
        case .remove:
            guard capabilities.supportsBusyQueueCancel else {
                setBusyQueueError("当前连接不支持撤回排队消息。")
                return false
            }
            guard queuedBusyItems.contains(where: { $0.id == itemID }) else {
                setBusyQueueError("撤回排队消息失败：这条消息已不在队列中，请以最新队列为准。")
                return false
            }
        }
        guard busyQueueActionItemID == nil else { return false }
        let sid = sessionID
        guard !sid.isEmpty else {
            setBusyQueueError("\(name)失败：会话尚未就绪。")
            return false
        }
        let token = UUID()
        busyQueueActionToken = token
        busyQueueActionItemID = itemID
        clearBusyQueueActionError()
        do {
            let client = try makeClient()
            let reply = try await client.queueUpdate(sessionId: sid, itemId: itemID, action: action)
            guard busyQueueActionToken == token, sessionID == sid else { return false }
            guard (reply["ok"] as? Bool) != false, (reply["accepted"] as? Bool) == true else {
                throw AIHubDirectError.invalidResponse
            }
            applyAcceptedBusyQueueAction(action, itemID: itemID)
            busyQueueActionToken = nil
            busyQueueActionItemID = nil
            clearBusyQueueActionError()
            return true
        } catch is CancellationError {
            if busyQueueActionToken == token {
                busyQueueActionToken = nil
                busyQueueActionItemID = nil
            }
            return false
        } catch {
            guard busyQueueActionToken == token, sessionID == sid else { return false }
            busyQueueActionToken = nil
            busyQueueActionItemID = nil
            handleBusyQueueActionFailure(error, action: action, itemID: itemID)
            return false
        }
    }

    /// 宿主已回执 accepted：先按回执本地生效（真实确认，非猜测）；随后的 `session/queue` 帧再权威校正。
    private func applyAcceptedBusyQueueAction(_ action: AIHubQueueUpdateAction, itemID: String) {
        switch action {
        case .edit(let text):
            guard let index = queuedBusyItems.firstIndex(where: { $0.id == itemID }) else { return }
            let old = queuedBusyItems[index]
            queuedBusyItems[index] = AIHubQueuedMessage(id: old.id,
                                                        text: text,
                                                        placement: old.placement,
                                                        clientMessageID: old.clientMessageID,
                                                        imageCount: 0,
                                                        hasOtherBlocks: false)
        case .steer:
            // 与忙时插话发送（acceptBusySend）同一保护：旧轮迟到的 turn/end 不得关闭已开始的新轮流式状态。
            // build 135：直接复用 recordSteerInterruptBaseline（同口径：无轮号时不设基线，避免 Int.max 残留）。
            recordSteerInterruptBaseline()
            queuedBusyItems.removeAll { $0.id == itemID }
        case .remove:
            queuedBusyItems.removeAll { $0.id == itemID }
        }
    }

    /// 队列动作失败：保留真实错误（宿主 400+`error.code` / 403 / 网络 / 5xx·408 结果未确认等），不静默成功；仅宿主明确 item 已不在队列时才移除该行。
    private func handleBusyQueueActionFailure(_ error: Error, action: AIHubQueueUpdateAction, itemID: String) {
        let name = action.displayName
        guard let hub = error as? AIHubDirectError else {
            setBusyQueueError("\(name)失败：\(errorMessage(of: error))")
            return
        }
        switch hub {
        case .permissionDenied:
            downgradeToReadOnly()
            setBusyQueueError("\(name)被拒绝：\(hub.localizedDescription)")
        case .http(let status, let code, _, _):
            // 5xx / 408：结果不明（保行、不判成功、不丢项），与网络/不可解码同口径；后续以权威队列帧为准。
            if status >= 500 || status == 408 {
                setBusyQueueError("\(name)结果尚未确认（\(errorMessage(of: error))）；请以最新队列状态为准。")
                return
            }
            if status == 403 { downgradeToReadOnly() }
            switch code {
            case "session/queue-item-not-found":
                queuedBusyItems.removeAll { $0.id == itemID }
                setBusyQueueError("\(name)失败：这条排队消息已不在队列中（可能已发送、已撤回或已在电脑端处理）。")
            case "session/steer-unavailable":
                setBusyQueueError("提前插话失败：当前回复已结束或不接受插话；这条消息仍在队列中。")
            case "session/attachment-invalid":
                setBusyQueueError("编辑排队消息失败：编辑仅支持纯文本内容。")
            default:
                if status == 404 {
                    setBusyQueueError("\(name)失败：会话或排队消息已不存在（\(hub.localizedDescription)）。")
                } else {
                    setBusyQueueError("\(name)失败（HTTP \(status)）：\(hub.localizedDescription)")
                }
            }
        case .network, .invalidResponse, .invalidTicket, .decryptionFailed, .unsupportedCompression:
            // 结果不明（网络/响应不可解码）：不猜成功也不丢项；真实队列以后续 session/queue 帧为准。
            setBusyQueueError("\(name)结果尚未确认（\(errorMessage(of: error))）；请以最新队列状态为准。")
        default:
            setBusyQueueError("\(name)失败：\(hub.localizedDescription)")
        }
    }

    /// 写队列动作错误到统一错误横幅；记录自己写入的文案，成功后只清自己写的。
    private func setBusyQueueError(_ message: String) {
        lastBusyQueueErrorText = message
        setActionError(message)
    }

    internal func clearBusyQueueActionError() {
        if let last = lastBusyQueueErrorText {
            if transientErrorText == last { transientErrorText = nil }
            lastBusyQueueErrorText = nil
        }
    }

    func respondApproval(allow: Bool) {
        guard !isRespondingApproval else { return }
        guard let approval = pendingApproval else { return }
        let approvalID = approval.approvalId ?? ""
        guard !approvalID.isEmpty else {
            approvalErrorText = "这张审批卡缺少审批编号，无法提交，请回桌面端处理。"
            return
        }
        let sid = sessionID
        guard !sid.isEmpty else {
            approvalErrorText = "会话尚未就绪，无法提交审批。"
            return
        }
        let rpcID = approval.requestId
        let outcome = allow ? "allowed-once" : "rejected"
        let token = ApprovalRespondToken(id: UUID(), sessionID: sid, rpcID: rpcID, approvalID: approvalID)
        approvalRespondToken = token
        isRespondingApproval = true
        approvalErrorText = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                // 只有令牌仍当前（未被换卡/结算/resync 作废）才复位本次 busy。
                if self.approvalRespondToken == token {
                    self.approvalRespondToken = nil
                    self.isRespondingApproval = false
                }
            }
            guard self.approvalRespondToken == token, self.sessionID == sid else { return }
            do {
                let client = try self.makeClient()
                let reply = try await client.respondApproval(sessionId: sid,
                                                             rpcId: rpcID,
                                                             approvalId: approvalID,
                                                             outcome: outcome)
                try Task.checkCancellation()
                guard self.approvalRespondToken == token, self.sessionID == sid else { return }
                guard (reply["ok"] as? Bool) != false,
                      (reply["accepted"] as? Bool) == true else {
                    throw AIHubDirectError.invalidResponse
                }
                // 只有令牌仍当前且当前卡与发起时一致，才清卡。
                guard self.pendingApproval?.requestId == rpcID,
                      self.pendingApproval?.approvalId == approvalID else { return }
                self.pendingApproval = nil
                self.approvalErrorText = nil
            } catch is CancellationError {
                // 取消：保留卡片，令牌与 busy 由 defer 复位。
            } catch {
                guard self.approvalRespondToken == token, self.sessionID == sid else { return }
                guard self.pendingApproval?.requestId == rpcID,
                      self.pendingApproval?.approvalId == approvalID else { return }
                self.approvalErrorText = "提交审批失败：\(self.errorMessage(of: error))"
                appendDiagnostic("approval respond failed \(diagnosticErrorSummary(error))")
            }
        }
    }

    /// 提交远程提问答案（POST `question/respond`）。校验答案数/题号与请求一一对应；
    /// 仅 `accepted: true` 才清卡；409/400/网络等错误保留卡片并写入真实错误。
    /// 在途 Task 绑定本次令牌与卡身份，换卡/resync/结算后旧 Task 返回不得影响新卡。
    func respondQuestion(_ answers: [UserQuestionAnswerItem]) {
        guard !isRespondingQuestion, let request = pendingQuestion else { return }
        let sid = sessionID
        guard !sid.isEmpty else {
            questionErrorText = "会话尚未就绪，无法提交回答。"
            return
        }
        let questionIDs = request.questions.map(\.id)
        guard answers.count == questionIDs.count else {
            questionErrorText = "回答数量与题目数量不一致，请重新提交。"
            return
        }
        guard Set(answers.map(\.id)) == Set(questionIDs) else {
            questionErrorText = "回答缺少题目或包含未知题目，请重新提交。"
            return
        }
        let payload: [[String: Any]] = answers.map { item in
            var entry: [String: Any] = ["id": item.id, "selected": item.selected]
            if let custom = item.custom, !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                entry["custom"] = custom
            }
            return entry
        }
        let rpcID = request.rpcId
        let token = QuestionRespondToken(id: UUID(), sessionID: sid, rpcID: rpcID)
        questionRespondToken = token
        isRespondingQuestion = true
        questionErrorText = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.questionRespondToken == token {
                    self.questionRespondToken = nil
                    self.isRespondingQuestion = false
                }
            }
            guard self.questionRespondToken == token, self.sessionID == sid else { return }
            do {
                let client = try self.makeClient()
                let reply = try await client.respondQuestion(sessionId: sid,
                                                             rpcId: rpcID,
                                                             answers: payload)
                try Task.checkCancellation()
                guard self.questionRespondToken == token, self.sessionID == sid else { return }
                guard (reply["ok"] as? Bool) != false,
                      (reply["accepted"] as? Bool) == true else {
                    throw AIHubDirectError.invalidResponse
                }
                guard self.pendingQuestion?.rpcId == rpcID else { return }
                self.pendingQuestion = nil
                self.questionErrorText = nil
            } catch is CancellationError {
                // 取消：保留卡片，令牌与 busy 由 defer 复位。
            } catch {
                guard self.questionRespondToken == token, self.sessionID == sid else { return }
                guard self.pendingQuestion?.rpcId == rpcID else { return }
                self.questionErrorText = "提交回答失败：\(self.errorMessage(of: error))"
                appendDiagnostic("question respond failed \(diagnosticErrorSummary(error))")
            }
        }
    }


}
