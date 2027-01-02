import Foundation
import Combine
import SwiftUI
import UIKit

@MainActor
extension ConversationStore {

    struct StreamAttempt {
        let id: String
        let turn: Int
        let step: Int
        let startedAfterSeq: Int
        var nextIndex: Int
        let groupBefore: ConversationActivityGroup?
        let activityBefore: [ActivityItem]
        let reasoningBefore: Int?
        let orderBefore: [String: Int]
        var restoredReplyID: UUID?
        var replyID: UUID?
        var staged: JSONObject?
        var committed: (seq: Int, type: String)?

        func matches(_ event: JSONObject) -> Bool {
            guard let seq = ConversationStore.eventSeq(event), seq > startedAfterSeq,
                  let data = event["data"] as? JSONObject,
                  (data["turn"] as? NSNumber)?.intValue == turn,
                  (data["step"] as? NSNumber)?.intValue == step else { return false }
            if let named = data["attemptId"] as? String, named != id { return false }
            let surface = event["surfaceOp"]
            let isAppend: Bool
            if surface == nil || surface is NSNull {
                isAppend = true
            } else if let op = surface as? String {
                isAppend = op == "append"
            } else if let obj = surface as? JSONObject {
                isAppend = ((obj["op"] as? String) ?? (obj["kind"] as? String)) == "append"
            } else {
                isAppend = false
            }
            switch event["type"] as? String {
            case "assistant/message": return isAppend
            case "assistant/attempt": return surface == nil || surface is NSNull
            default: return false
            }
        }
    }

    internal func resetStreamAttempt() {
        settlementTimeout?.cancel()
        settlementTimeout = nil
        streamAttempt = nil
        liveAssistantId = nil
        discardLocalStreamBuffers()
    }

    private func abandonStreamAttempt() {
        guard let attempt = streamAttempt else { return }
        resetStreamAttempt()
        if let id = attempt.replyID {
            messages.removeAll { $0.id == id && $0.sourceSeq == nil && $0.turn == attempt.turn }
            officialLiveOrderByReplyID.removeValue(forKey: id.uuidString)
        }
        processGroupsByTurn[attempt.turn] = attempt.groupBefore
        activityItems = attempt.activityBefore
        reasoningIndex = attempt.reasoningBefore
        officialLiveOrderByStepID = attempt.orderBefore
        liveThinkStepIDsByBlockIndex.removeAll()
        liveThinkRawByID.removeAll()
        liveChunkToolCallIDByIndex.removeAll()
        liveChunkActiveToolCallID = nil
    }

    internal func finishStreamAtTurnEnd(_ turn: Int) {
        guard let attempt = streamAttempt, attempt.turn == turn else { return }
        flushLocalStreamBuffers()
        if let staged = attempt.staged, attempt.matches(staged) {
            if attempt.committed != nil {
                settleAssistantIfReady()
            } else {
                // turn/end 先于 stream end：保留 staged/live 文本与 UUID，宽限期内等 end，逾期直接按已落盘 staged 收口。
                armSettlementTimeout(for: attempt)
            }
            return
        }
        if attempt.committed != nil {
            // stream end 已到、落盘事件在路上：保留 live 气泡，不先删后闪。
            armSettlementTimeout(for: attempt)
            return
        }
        abandonStreamAttempt()
    }

    private func armSettlementTimeout(for attempt: StreamAttempt) {
        guard settlementTimeout == nil else { return }
        settlementTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.streamAttempt?.id == attempt.id else { return }
            self.settlementTimeout = nil
            self.resolveStalledStreamAttempt(attempt)
        }
    }

    private func resolveStalledStreamAttempt(_ attempt: StreamAttempt) {
        guard let current = streamAttempt, current.id == attempt.id else { return }
        let turnClosed = turnEndDates[attempt.turn] != nil || localRun.closedThrough >= attempt.turn
            || localRun.inactiveThrough >= attempt.turn
        if let staged = current.staged, current.matches(staged), turnClosed,
           current.committed == nil || (Self.eventSeq(staged) == current.committed?.seq
                                        && staged["type"] as? String == current.committed?.type) {
            commitStagedAssistant(current, event: staged)
            return
        }
        handleSettlementMismatch("流式落定缺少匹配的持久事件/end")
    }

    private func handleSettlementMismatch(_ detail: String) {
        settlementReconnectCount += 1
        guard settlementReconnectCount <= 3 else {
            LocalConnectionDiagnostics.record("assistant stream 结算中止：\(detail)，保留当前显示并停止自动重开")
            errorText = errorText ?? "回复结算同步未完成，已保留当前内容；请稍后重进会话核对。"
            return
        }
        scheduleReconnect()
    }

    private func handleStreamBaselineFailure(_ detail: String) {
        streamBaselineFailures += 1
        guard streamBaselineFailures <= 3 else {
            LocalConnectionDiagnostics.record("assistantStream baseline 连续不符：\(detail)，已停止自动重开")
            errorText = errorText ?? "会话流式快照与事件流不一致，已暂停自动重连；请稍后重进会话。"
            return
        }
        scheduleReconnect()
    }

    private func commitStagedAssistant(_ attempt: StreamAttempt, event: JSONObject) {
        flushLocalStreamBuffers()
        guard let current = streamAttempt, current.id == attempt.id else { return }
        let replyID = current.replyID // 首次 flush 可能刚创建气泡，入参是刷新前的值副本。
        let message = (event["data"] as? JSONObject)?["message"] as? JSONObject
        if textBlocks(message?["content"]).isEmpty, let replyID {
            messages.removeAll { $0.id == replyID && $0.sourceSeq == nil }
            officialLiveOrderByReplyID.removeValue(forKey: replyID.uuidString)
        }
        resetStreamAttempt()
        settlementReconnectCount = 0
        applyEvent(event, fromSnapshot: false, settlementID: replyID)
        applyTurnTailMetadata(attempt.turn)
        refreshLocalSending()
    }

    /// turn/end 已先到时记录时间，并在最终助手消息落位（或已到）后统一补写 footer/tail/changedFiles/presented。
    internal func applyTurnTailMetadata(_ turn: Int) {
        guard let date = turnEndDates[turn],
              let messageID = lastAssistantByTurn[turn],
              let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
        messages[index].footer = TurnUsageFooter(totalTokens: turnUsage[turn]?.total ?? 0, time: date)
        messages[index].isTurnTail = true
        messages[index].changedFiles = finalizedChangedFiles(for: turn)
        applyPresentedFiles(turn: turn)
    }

    private func beginAttempt(_ value: JSONObject, nextIndex: Int, restoring: Bool) -> Bool {
        guard let id = value["attemptId"] as? String, !id.isEmpty,
              let turn = ConversationActivitySupport.intValue(value["turn"]),
              let step = ConversationActivitySupport.intValue(value["step"]), step >= 0,
              let after = ConversationActivitySupport.intValue(value["startedAfterSeq"]),
              after >= -1, after <= localCursor, turn > max(localRun.closedThrough, localRun.inactiveThrough),
              localRun.turn == nil || localRun.turn == turn,
              localRun.startSeq.map({ after >= $0 }) ?? true,
              localRun.stepStartSeq.map({ after >= $0 }) ?? true,
              localRun.step == nil || localRun.step == step, streamAttempt == nil else { return false }
        let attempt = StreamAttempt(id: id, turn: turn, step: step, startedAfterSeq: after,
                                    nextIndex: nextIndex, groupBefore: processGroupsByTurn[turn],
                                    activityBefore: activityItems, reasoningBefore: reasoningIndex,
                                    orderBefore: officialLiveOrderByStepID)
        if restoring, historyEventsByTurn[turn]?.contains(where: attempt.matches) == true {
            // snapshot 横跨落盘和 end 时已经发布了这一步，不能再挂上瞬态前缀。
            return false
        }
        localRun.turn = turn
        localRun.step = step
        localRun.attemptID = id
        activeProcessTurn = turn
        turnEndedAt = nil
        lastTurnFailed = false
        liveAssistantId = nil
        streamAttempt = attempt
        return true
    }

    /// 压缩记录里的 index 是内容块号，nextIndex 计的是展开后的帧数。
    private func unpackAssistantRecords(_ records: [JSONObject], count: Int) -> [JSONObject]? {
        var chunks: [JSONObject] = []
        var position = 0
        for record in records {
            let type = record["type"] as? String
            if type == "chunk" {
                guard let chunk = record["chunk"] as? JSONObject else { return nil }
                chunks.append(chunk)
                position += 1
                continue
            }
            guard let index = ConversationActivitySupport.intValue(record["index"]), index >= 0,
                  let parts = record[type == "tool-call-chunks" ? "args" : "texts"] as? [String],
                  !parts.isEmpty, (record["dt"] as? [NSNumber])?.count == parts.count - 1 else { return nil }
            position += parts.count
            var chunk: JSONObject = ["index": index]
            switch type {
            case "text-chunks", "reasoning-chunks":
                chunk["type"] = type == "text-chunks" ? "text-delta" : "reasoning-delta"
                chunk["text"] = parts.joined()
            case "tool-call-chunks":
                guard let callID = record["id"] as? String else { return nil }
                chunk["type"] = "tool-call-delta"
                chunk["id"] = callID
                chunk["name"] = record["name"]
                chunk["argumentsDelta"] = parts.joined()
            default: return nil
            }
            chunks.append(chunk)
        }
        return position == count ? chunks : nil
    }

    internal func restoreAssistantBaseline(_ baseline: JSONObject?, previous: StreamAttempt?, previousRevision: Int) {
        assistantRevision = ConversationActivitySupport.intValue(baseline?["revision"]) ?? 0
        if baseline?["activeAttempt"] == nil || baseline?["activeAttempt"] is NSNull {
            streamBaselineFailures = 0
            return
        }
        guard let value = baseline?["activeAttempt"] as? JSONObject,
              let count = ConversationActivitySupport.intValue(value["nextIndex"]), count >= 0,
              assistantRevision > count, let records = value["stream"] as? [JSONObject],
              let chunks = unpackAssistantRecords(records, count: count) else {
            handleStreamBaselineFailure("activeAttempt/nextIndex/stream 字段不符")
            return
        }
        if let previous, value["attemptId"] as? String == previous.id {
            guard assistantRevision >= previousRevision, count >= previous.nextIndex,
                  ConversationActivitySupport.intValue(value["turn"]) == previous.turn,
                  ConversationActivitySupport.intValue(value["step"]) == previous.step,
                  ConversationActivitySupport.intValue(value["startedAfterSeq"]) == previous.startedAfterSeq else {
                handleStreamBaselineFailure("activeAttempt 与先前流身份/游标不符")
                return
            }
        }
        guard beginAttempt(value, nextIndex: count, restoring: true), let attempt = streamAttempt else {
            handleStreamBaselineFailure("activeAttempt 无法归属当前轮次")
            return
        }
        streamBaselineFailures = 0
        if let previous, previous.id == attempt.id { streamAttempt?.restoredReplyID = previous.replyID }
        for chunk in chunks { applyValidatedChunk(chunk, turn: attempt.turn) }
        flushLocalStreamBuffers()
        checkLocalState(after: 15)
    }

    internal func applyStream(_ frame: JSONObject) {
        guard let revision = ConversationActivitySupport.intValue(frame["revision"]),
              revision > assistantRevision else { return }
        guard revision == assistantRevision + 1, let id = frame["attemptId"] as? String else {
            scheduleReconnect()
            return
        }
        let type = frame["type"] as? String
        if type == "start" {
            guard beginAttempt(frame, nextIndex: 0, restoring: false) else {
                scheduleReconnect()
                return
            }
            assistantRevision = revision
            checkLocalState(after: 15)
            refreshLocalSending()
            return
        }
        guard let attempt = streamAttempt else {
            // 开场已包含落盘，或监听晚于 start。跳过无法归属的后缀，仍保持连接 revision 连续。
            assistantRevision = revision
            return
        }
        // turn/end 先到且保留 staged 等待结算时，localRun.turn/step 已复位，仍允许尾帧 end 完成正常结算。
        guard attempt.id == id,
              localRun.turn == attempt.turn || localRun.closedThrough >= attempt.turn
                || localRun.inactiveThrough >= attempt.turn,
              localRun.step == nil || localRun.step == attempt.step,
              attempt.committed == nil else { return }
        guard ConversationActivitySupport.intValue(frame["index"]) == attempt.nextIndex,
              frame["turn"] == nil || ConversationActivitySupport.intValue(frame["turn"]) == attempt.turn,
              frame["step"] == nil || ConversationActivitySupport.intValue(frame["step"]) == attempt.step else {
            scheduleReconnect()
            return
        }
        if type == "chunk", let chunk = frame["chunk"] as? JSONObject {
            assistantRevision = revision
            streamAttempt?.nextIndex += 1
            applyValidatedChunk(chunk, turn: attempt.turn)
            return
        }
        guard type == "end", let outcome = frame["outcome"] as? JSONObject else {
            scheduleReconnect()
            return
        }
        if outcome["kind"] as? String == "abandoned" {
            assistantRevision = revision
            abandonStreamAttempt()
            if attempt.staged != nil { scheduleReconnect() }
            return
        }
        guard outcome["kind"] as? String == "committed",
              let seq = ConversationActivitySupport.intValue(outcome["seq"]), seq > attempt.startedAfterSeq,
              let eventType = outcome["eventType"] as? String,
              eventType == "assistant/message" || eventType == "assistant/attempt" else {
            handleSettlementMismatch("stream end outcome 字段不符")
            return
        }
        assistantRevision = revision
        streamAttempt?.committed = (seq, eventType)
        settleAssistantIfReady()
    }

    internal func isStagedSettlement(_ event: JSONObject) -> Bool {
        guard let staged = streamAttempt?.staged else { return false }
        return Self.eventSeq(staged) == Self.eventSeq(event)
    }

    /// 落盘和 end 走两路。只有二者都到且 seq/type 对齐才允许接管此 attempt 的气泡。
    private func settleAssistantIfReady() {
        guard let attempt = streamAttempt else { return }
        guard let event = attempt.staged, let commit = attempt.committed else {
            armSettlementTimeout(for: attempt)
            return
        }
        guard attempt.matches(event), Self.eventSeq(event) == commit.seq,
              event["type"] as? String == commit.type else {
            handleSettlementMismatch("落盘事件与 stream end 的 seq/type 不一致")
            return
        }
        if commit.type == "assistant/attempt" {
            abandonStreamAttempt()
            settlementReconnectCount = 0
            refreshLocalSending()
        } else {
            commitStagedAssistant(attempt, event: event)
        }
    }

    internal func receiveDurableEvent(_ event: JSONObject) {
        guard let seq = Self.eventSeq(event), let type = event["type"] as? String else { return }
        if seq <= localCursor {
            // 已结束轮的迟到回显仍可补齐映射；其它迟到事件不能再次推进过程状态。
            guard type == "user/message", let data = event["data"] as? JSONObject,
                  let source = data["source"] as? JSONObject, let id = source["rpcId"] as? String,
                  promptLedger[id]?.echoed == false, !historyEvents.contains(where: { Self.eventSeq($0) == seq }) else { return }
            let index = historyEvents.firstIndex { (Self.eventSeq($0) ?? -1) > seq } ?? historyEvents.endIndex
            historyEvents.insert(event, at: index)
            rebuildHistoryEventIndexes()
            applyUserMessage(data, seq: seq, fromSnapshot: false)
            return
        }
        if type == "turn/start" || type == "turn/end" {
            guard observeLocalBoundary(event, replay: false) else { return }
        } else if type == "step/start" {
            observeLocalBoundary(event, replay: false)
        }
        appendLiveHistoryEvent(event)
        if type == "assistant/message" || type == "assistant/attempt", let attempt = streamAttempt {
            guard attempt.matches(event), attempt.staged == nil else {
                // 不相关的持久化记录不得触碰当前流的气泡和过程索引；冲突走有界重开而非无限重连。
                handleSettlementMismatch("持久化 assistant 事件与当前流 attempt 冲突")
                return
            }
            streamAttempt?.staged = event
            settleAssistantIfReady()
            return
        }
        applyEvent(event, fromSnapshot: false)
    }

    private func applyValidatedChunk(_ chunk: JSONObject, turn: Int) {
        let chunkType = chunk["type"] as? String ?? ""
        if chunkType == "reasoning-delta" {
            if let delta = chunk["text"] as? String, !delta.isEmpty {
                let blockIndex = ConversationActivitySupport.intValue(chunk["index"])
                    ?? ConversationActivitySupport.intValue(chunk["blockIndex"])
                    ?? 0
                // 正文先于推理落定（保持到达序），推理本身进 75ms 缓冲。
                flushLocalStreamText()
                appendLocalReasoningDelta(delta, blockIndex: blockIndex)
            }
            return
        }
        if chunkType == "tool-call-delta" {
            // 工具 delta 保持即时：先落定缓冲，保证 reply/reasoning 的到达顺序与落定语义不变。
            flushLocalStreamBuffers()
            finishLocalStreamingReasoning()
            ingestLiveToolCallDelta(chunk)
            recordOfficialLiveToolOrder(chunk: chunk)
            return
        }
        guard chunkType == "text-delta", let delta = chunk["text"] as? String, !delta.isEmpty else { return }
        // 推理必须先于正文落定：否则 finish 之后回放推理会把已 ok 的思考步复活为 running。
        flushLocalReasoningDeltas()
        finishLocalStreamingReasoning()
        if pendingLocalStreamText.isEmpty {
            pendingLocalStreamTarget = liveAssistantId
            pendingLocalStreamTurn = turn
        }
        pendingLocalStreamText += delta
        scheduleLocalStreamFlush()
    }

    // MARK: - 本机流式 75ms 合并（P0-1；对照远程 appendStreamingTextDelta/flushStreamingTextDelta）

    /// 追加推理 delta 缓冲；相邻同 blockIndex 合并（ingest 按全量 raw 重算，合并与逐条回放终态一致）。
    internal func appendLocalReasoningDelta(_ delta: String, blockIndex: Int) {
        if let last = pendingLocalReasoningDeltas.last, last.blockIndex == blockIndex {
            pendingLocalReasoningDeltas[pendingLocalReasoningDeltas.count - 1].text += delta
        } else {
            pendingLocalReasoningDeltas.append((text: delta, blockIndex: blockIndex))
        }
        scheduleLocalStreamFlush()
    }

    /// 75ms trailing 定时：已有定时器不重排（固定批窗，连续 delta 不会无限推迟 flush）。
    internal func scheduleLocalStreamFlush() {
        guard localStreamFlushTask == nil else { return }
        localStreamFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(75))
            guard !Task.isCancelled else { return }
            self?.flushLocalStreamBuffers()
        }
    }

    /// 一次性落定推理与正文缓冲（定时器/落定事件/流边界调用）。
    internal func flushLocalStreamBuffers() {
        localStreamFlushTask?.cancel()
        localStreamFlushTask = nil
        flushLocalReasoningDeltas()
        flushLocalStreamText()
    }

    /// 按到达顺序回放推理缓冲：appendReasoning → ingestLiveReasoningDelta → 记录顺序，与逐 delta 语义一致。
    internal func flushLocalReasoningDeltas() {
        guard !pendingLocalReasoningDeltas.isEmpty else { return }
        localStreamFlushTask?.cancel()
        localStreamFlushTask = nil
        let deltas = pendingLocalReasoningDeltas
        pendingLocalReasoningDeltas.removeAll()
        for item in deltas {
            appendReasoning(item.text)
            ingestLiveReasoningDelta(item.text, blockIndex: item.blockIndex)
            recordOfficialLiveReasoningOrder(blockIndex: item.blockIndex)
        }
    }

    /// 一次性把正文缓冲写进目标助手消息；目标已不存在（落定替换/会话清理）则丢弃，绝不串会话。
    internal func flushLocalStreamText() {
        guard !pendingLocalStreamText.isEmpty else { return }
        localStreamFlushTask?.cancel()
        localStreamFlushTask = nil
        let text = pendingLocalStreamText
        let turn = pendingLocalStreamTurn
        let target = pendingLocalStreamTarget
        pendingLocalStreamText = ""
        pendingLocalStreamTurn = nil
        pendingLocalStreamTarget = nil
        guard let attempt = streamAttempt, attempt.turn == turn, attempt.replyID == target else { return }
        if let target {
            guard target == liveAssistantId, let index = messages.firstIndex(where: { $0.id == target }),
                  messages[index].turn == turn, messages[index].sourceSeq == nil else { return }
            messages[index].text += text
            recordOfficialLiveReplyOrder(target)
            return
        }
        guard liveAssistantId == nil else { return }
        let message = ChatMessage(role: .assistant, text: text, id: attempt.restoredReplyID ?? UUID(), turn: turn)
        streamAttempt?.replyID = message.id
        liveAssistantId = message.id
        messages.append(message)
        recordOfficialLiveReplyOrder(message.id)
    }

    /// 会话切换/新建/回滚/快照重建：取消定时器并丢弃缓冲（messages 即将清空，flush 反而会串会话）。
    internal func discardLocalStreamBuffers() {
        localStreamFlushTask?.cancel()
        localStreamFlushTask = nil
        pendingLocalStreamText = ""
        pendingLocalStreamTarget = nil
        pendingLocalStreamTurn = nil
        pendingLocalReasoningDeltas.removeAll()
    }

    private func finishLocalStreamingReasoning() {
        guard let turn = activeProcessTurn ?? processGroupsByTurn.keys.max(),
              var group = processGroupsByTurn[turn] else { return }
        var changed = false
        for index in group.steps.indices where group.steps[index].isThink {
            let state = ConversationActivitySupport.normalizedState(group.steps[index].state)
            if state == "running" {
                group.steps[index].state = "ok"
                group.steps[index].live = false
                changed = true
            }
        }
        if changed { saveProcessGroup(group, turn: turn) }
    }

    internal func applyEvent(_ event: JSONObject, fromSnapshot: Bool, settlementID: UUID? = nil) {
        // 任何权威事件（assistant/message 落定、turn/start、turn/end、user/message 回显等）处理前
        // 先落定缓冲：保证不丢字、footer/落定替换看到完整正文、用户气泡顺序不漂移。
        flushLocalStreamBuffers()
        let type = event["type"] as? String ?? ""
        let data = event["data"] as? JSONObject ?? [:]
        switch type {
        case "turn/start":
            if let turnNumber = data["turn"] as? NSNumber {
                fileAccumulator(for: turnNumber.intValue).complete = true
            }
            if fromSnapshot {
                activityItems = []
                activityIndexByCallId = [:]
                reasoningIndex = nil
            } else {
                liveAssistantId = nil
                if turnStartedAt == nil || turnEndedAt != nil { resetActivity(at: eventDate(event)) }
            }
        case "agent/inbox/spliced":
            if !fromSnapshot, let seq = Self.eventSeq(event) {
                observeLocalInbox(data, seq: seq)
                refreshLocalSending()
                checkLocalState(after: 1)
            }
        case "user/message":
            applyUserMessage(data, seq: Self.eventSeq(event), fromSnapshot: fromSnapshot)
        case "assistant/message":
            let message = data["message"] as? JSONObject ?? [:]
            let text = textBlocks(message["content"])
            if let blocks = message["content"] as? [JSONObject] {
                let reasoning = blocks.compactMap { block -> String? in
                    let kind = block["type"] as? String ?? ""
                    guard kind == "reasoning" || kind == "thinking" else { return nil }
                    return block["text"] as? String
                }.joined()
                if !reasoning.isEmpty, reasoningIndex == nil { appendReasoning(reasoning) }
            }
            var assistantMessageID: UUID?
            let assistantTurn = (data["turn"] as? NSNumber)?.intValue
            if !text.isEmpty {
                let seq = Self.eventSeq(event)
                if let live = settlementID, let index = messages.firstIndex(where: { $0.id == live }),
                   messages[index].turn == assistantTurn, messages[index].sourceSeq == nil {
                    messages[index].text = text
                    if messages[index].turn == nil { messages[index].turn = assistantTurn ?? activeProcessTurn }
                    if let seq {
                        messages[index].sourceSeq = seq
                        historyMessageIDs[seq] = live
                    }
                    assistantMessageID = live
                } else if let seq, let existing = messages.firstIndex(where: { $0.sourceSeq == seq }) {
                    // 同一持久化 seq 重放/迟到只更新原气泡，绝不重复追加。
                    messages[existing].text = text
                    assistantMessageID = messages[existing].id
                } else {
                    let stableID = seq.map { stableHistoryMessageID(for: $0) } ?? UUID()
                    let appended = ChatMessage(role: .assistant,
                                               text: text,
                                               id: stableID,
                                               sourceSeq: seq,
                                               turn: assistantTurn ?? activeProcessTurn)
                    messages.append(appended)
                    if let seq { historyMessageIDs[seq] = appended.id }
                    assistantMessageID = appended.id
                }
            }
            if let turnNumber = data["turn"] as? NSNumber {
                let turn = turnNumber.intValue
                if let assistantMessageID { lastAssistantByTurn[turn] = assistantMessageID }
                if let usage = (data["usage"] as? JSONObject) ?? (message["usage"] as? JSONObject) {
                    var totals = turnUsage[turn] ?? TurnUsageTotals()
                    totals.uncachedInput += integerValue(usage["inputTokens"])
                    totals.output += integerValue(usage["outputTokens"])
                    totals.cacheRead += integerValue(usage["cacheReadTokens"])
                    totals.cacheWrite += integerValue(usage["cacheWriteTokens"])
                    turnUsage[turn] = totals
                }
                if turnEndDates[turn] != nil {
                    applyTurnTailMetadata(turn)
                    applyPresentedFiles(turn: turn)
                }
            }
            if !fromSnapshot { scheduleStatsRefresh() }
        case "tool/call":
            let callId = data["callId"] as? String ?? ""
            let name = data["name"] as? String ?? "tool"
            let detail = describeTool(data["arguments"] as? String)
            toolCalls[callId] = (name, detail)
            let item = ActivityItem(id: UUID(), kind: .tool, name: name, detail: detail, text: "", status: .running, callId: callId)
            activityIndexByCallId[callId] = activityItems.count
            activityItems.append(item)
            if !callId.isEmpty, let turnNumber = data["turn"] as? NSNumber, name == "write" || name == "edit" {
                recordFileCall(callId: callId, turn: turnNumber.intValue, name: name, rawArguments: data["arguments"] as? String)
            }
        case "tool/result":
            let message = data["message"] as? JSONObject ?? [:]
            let callId = message["toolCallId"] as? String ?? ""
            let isError = (message["isError"] as? Bool) == true || data["error"] != nil
            if let index = activityIndexByCallId[callId], index < activityItems.count {
                activityItems[index].status = isError ? .failed : .succeeded
            }
            recordFileResult(callId: callId, data: data, isError: isError)
            if !fromSnapshot { scheduleStatsRefresh() }
        case "step/end":
            if !fromSnapshot { scheduleStatsRefresh() }
        case "turn/end":
            if !fromSnapshot, ordinaryRequestID == nil {
                turnEndedAt = Date()
                let reason = data["reason"] as? JSONObject
                let kind = reason?["kind"] as? String ?? "unknown"
                lastTurnFailed = kind != "completed"
                if kind != "completed" {
                    let error = reason?["error"] as? JSONObject
                    errorText = error?["message"] as? String ?? "本轮未正常完成（\(kind)）"
                }
            }
            if let turnNumber = data["turn"] as? NSNumber {
                let turn = turnNumber.intValue
                turnEndDates[turn] = eventDate(event)
                applyTurnTailMetadata(turn)
            } else if let index = messages.lastIndex(where: { $0.role == .assistant && !$0.text.isEmpty }) {
                // 旧快照缺失 turn 号时仍按 turn/end 收口最后一条助手回复，避免复制/时间入口消失。
                messages[index].isTurnTail = true
                if messages[index].footer == nil {
                    messages[index].footer = TurnUsageFooter(totalTokens: 0, time: eventDate(event))
                }
            }
            if !fromSnapshot { scheduleStatsRefresh() }
        case "permission/preset":
            if let preset = data["preset"] as? String, !preset.isEmpty { currentPermission = preset }
        case "sandbox/mode", "approval/policy":
            break
        case "deliverables/presented":
            recordPresentedFiles(data)
        case "session/title":
            if let title = data["title"] as? String, !title.isEmpty {
                currentTitle = title
                if let sid = sessionId, let index = sessions.firstIndex(where: { $0.id == sid }) {
                    let old = sessions[index]
                    sessions[index] = SessionRow(id: old.id, title: title, running: old.running, cwd: old.cwd, updatedAt: old.updatedAt, blank: old.blank)
                }
            }
        default:
            break
        }
        ingestProcessEvent(event)
    }

    /// 解析 user/message 事件正文中的文本与图片块：图片块是 `{type:"image", attachment:{attachmentId,...}}`，
    /// 历史图片按 attachmentId 调官方 `session/attachment` 读取；读取前/失败保持占位，不归到 Agent 侧。
    private func parseUserMessageEvent(_ data: JSONObject,
                                       messageID: UUID = UUID(),
                                       sourceSeq: Int? = nil,
                                       turn: Int? = nil) -> ChatMessage? {
        let text = textBlocks(data["content"])
        let blocks = data["content"] as? [JSONObject] ?? []
        var images: [ChatImageAttachment] = []
        for block in blocks where (block["type"] as? String) == "image" {
            if let attachment = block["attachment"] as? JSONObject,
               let attachmentId = attachment["attachmentId"] as? String,
               !attachmentId.isEmpty {
                let mediaType = attachment["mediaType"] as? String ?? "image/jpeg"
                let rawName = (attachment["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                images.append(ChatImageAttachment(
                    id: UUID().uuidString,
                    attachmentId: attachmentId,
                    mediaType: mediaType,
                    name: rawName.isEmpty ? nil : rawName,
                    width: (attachment["width"] as? NSNumber)?.intValue,
                    height: (attachment["height"] as? NSNumber)?.intValue,
                    bytes: (attachment["bytes"] as? NSNumber)?.intValue,
                    data: attachmentCache[attachmentId],
                    failed: attachmentFailed.contains(attachmentId)
                ))
            } else if let base64 = block["data"] as? String, let decoded = Data(base64Encoded: base64) {
                let mediaType = block["mediaType"] as? String ?? "image/jpeg"
                let rawName = (block["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                images.append(ChatImageAttachment.local(data: decoded,
                                                        name: rawName.isEmpty ? nil : rawName,
                                                        mediaType: mediaType))
            }
        }
        guard !text.isEmpty || !images.isEmpty else { return nil }
        return ChatMessage(role: .user,
                           text: text,
                           imageAttachments: images,
                           id: messageID,
                           sourceSeq: sourceSeq,
                           turn: turn)
    }

    /// 同一 rpcId 始终复用同一个 UUID。旧日志无 rpcId 时仅按持久化 seq 识别。
    private func applyUserMessage(_ data: JSONObject, seq: Int?, fromSnapshot: Bool) {
        guard let source = data["source"] as? JSONObject, source["kind"] as? String == "user" else { return }
        let id = source["rpcId"] as? String
        let local = id.flatMap { promptLedger[$0] }
        let explicitTurn = ConversationActivitySupport.intValue(data["turn"])
        // 无显式 turn 时按 seq 所在 turn/start..turn/end 区间归属，避免把提前到达的回显错挂到当前轮。
        let intervalTurn = turnIntervalOwner(forSeq: seq, explicit: explicitTurn)
        let fallbackTurn = local == nil && fromSnapshot ? activeProcessTurn : nil
        let turn = intervalTurn ?? local?.turn ?? fallbackTurn
        var message: ChatMessage
        if let local {
            message = local.message
            message.turn = turn
            message.sourceSeq = seq
            if !fromSnapshot {
                observePromptEcho(local.scope.requestID, seq: seq, turn: turn)
                refreshLocalSending()
                if !local.ended { checkLocalState(after: 1) }
            }
        } else {
            let stableID = seq.map { stableHistoryMessageID(for: $0) } ?? UUID()
            guard let parsed = parseUserMessageEvent(data, messageID: stableID, sourceSeq: seq, turn: turn) else { return }
            message = parsed
        }
        if let seq { historyMessageIDs[seq] = message.id }
        if local != nil, let index = messages.lastIndex(where: { $0.id == message.id }) {
            if messages[index].sourceSeq == nil { messages[index] = message }
        } else if fromSnapshot {
            messages.append(message)
        } else {
            insertLocalUserMessage(message)
            if !message.images.isEmpty, let sessionId { loadMissingAttachments(sessionID: sessionId) }
        }
    }

    /// 为当前会话消息里尚未读取的历史图片逐个调官方 `session/attachment`；结果进缓存并回填消息。
    internal func loadMissingAttachments(sessionID: String) {
        guard let client else { return }
        for messageIndex in messages.indices where messages[messageIndex].role == .user {
            for attachment in messages[messageIndex].images {
                guard let attachmentId = attachment.attachmentId, !attachmentId.isEmpty,
                      attachmentCache[attachmentId] == nil,
                      !attachmentFailed.contains(attachmentId),
                      !attachmentLoading.contains(attachmentId),
                      let payload = attachment.refPayload else { continue }
                attachmentLoading.insert(attachmentId)
                Task { [weak self] in
                    guard let self else { return }
                    do {
                        let value = try await client.call("session/attachment", args: [
                            "request": ["sessionId": sessionID, "attachment": payload],
                        ]) as? JSONObject
                        guard let base64 = value?["data"] as? String,
                              let data = Data(base64Encoded: base64), !data.isEmpty else {
                            throw WebEngineError(message: "图片数据为空")
                        }
                        self.attachmentLoading.remove(attachmentId)
                        self.attachmentCache[attachmentId] = data
                        self.attachmentFailed.remove(attachmentId)
                        self.applyLoadedAttachment(attachmentId: attachmentId, data: data, sessionID: sessionID)
                    } catch {
                        self.attachmentLoading.remove(attachmentId)
                        self.attachmentFailed.insert(attachmentId)
                        self.applyFailedAttachment(attachmentId: attachmentId, sessionID: sessionID)
                    }
                }
            }
        }
    }

    private func applyLoadedAttachment(attachmentId: String, data: Data, sessionID: String) {
        guard sessionId == sessionID else { return }
        for messageIndex in messages.indices where messages[messageIndex].role == .user {
            var images = messages[messageIndex].images
            var changed = false
            for imageIndex in images.indices where images[imageIndex].attachmentId == attachmentId {
                images[imageIndex].data = data
                images[imageIndex].failed = false
                changed = true
            }
            if changed { messages[messageIndex].images = images }
        }
    }

    private func applyFailedAttachment(attachmentId: String, sessionID: String) {
        guard sessionId == sessionID else { return }
        for messageIndex in messages.indices where messages[messageIndex].role == .user {
            var images = messages[messageIndex].images
            var changed = false
            for imageIndex in images.indices where images[imageIndex].attachmentId == attachmentId {
                images[imageIndex].failed = true
                changed = true
            }
            if changed { messages[messageIndex].images = images }
        }
    }

    private func textBlocks(_ value: Any?) -> String {
        guard let blocks = value as? [JSONObject] else { return value as? String ?? "" }
        return blocks.compactMap { block -> String? in
            guard block["type"] as? String == "text" else { return nil }
            return block["text"] as? String
        }.joined()
    }

    private func integerValue(_ value: Any?) -> Int {
        (value as? NSNumber)?.intValue ?? 0
    }

    private func describeTool(_ rawArguments: String?) -> String {
        guard let rawArguments, let data = rawArguments.data(using: .utf8),
              let args = try? JSONSerialization.jsonObject(with: data) as? JSONObject else { return "" }
        for key in ["file_path", "path", "command", "query", "url"] {
            if let value = args[key] as? String, !value.isEmpty { return value }
        }
        return ""
    }

    private func parsedArguments(_ raw: String?) -> JSONObject? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? JSONObject
    }

    private func fileAccumulator(for turn: Int) -> TurnFileAccumulator {
        if let existing = turnFiles[turn] { return existing }
        let created = TurnFileAccumulator()
        turnFiles[turn] = created
        return created
    }

    private func keepChangeText(_ value: String?, accumulator: TurnFileAccumulator) -> String? {
        guard let value else { return nil }
        if value.count > 200_000 || accumulator.textSize + value.count > 1_000_000 {
            accumulator.truncated = true
            return nil
        }
        accumulator.textSize += value.count
        return value
    }

    /// 只记录会改动文件的工具参数；真实前后正文以 tool/result 的官方 meta.diffs 为准。
    private func recordFileCall(callId: String, turn: Int, name: String, rawArguments: String?) {
        let args = parsedArguments(rawArguments) ?? [:]
        let path = (args["file_path"] as? String) ?? (args["path"] as? String) ?? ""
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var newText: String?
        if name == "write", let content = args["content"] as? String {
            newText = keepChangeText(content, accumulator: fileAccumulator(for: turn))
        }
        let noChange: Bool
        if name == "edit", let oldString = args["old_string"] as? String, let newString = args["new_string"] as? String {
            noChange = oldString == newString
        } else {
            noChange = false
        }
        pendingFileCalls[callId] = PendingFileCall(turn: turn, name: name, path: trimmed, newText: newText, noChange: noChange)
    }

    private func recordFileResult(callId: String, data: JSONObject, isError: Bool) {
        let pending = pendingFileCalls.removeValue(forKey: callId)
        let turn: Int? = (data["turn"] as? NSNumber)?.intValue ?? pending?.turn
        guard let turn else { return }
        if isError { return }
        let accumulator = fileAccumulator(for: turn)
        var diffPaths = Set<String>()
        if let meta = data["meta"] as? JSONObject, let diffs = meta["diffs"] as? [JSONObject] {
            for diff in diffs {
                guard let path = diff["path"] as? String else { continue }
                let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let rawOld = diff["oldText"]
                let rawNew = diff["newText"]
                let oldKnown: String? = rawOld is NSNull ? "" : rawOld as? String
                let newKnown: String? = rawNew is NSNull ? "" : rawNew as? String
                let oldText = keepChangeText(oldKnown, accumulator: accumulator)
                let newText = keepChangeText(newKnown, accumulator: accumulator)
                diffPaths.insert(trimmed)
                if let oldText, let newText, oldText == newText { continue }
                addFileChange(turn: turn, path: trimmed, oldText: oldText, newText: newText)
            }
        }
        guard let pending, !pending.path.isEmpty, !pending.noChange else { return }
        if !diffPaths.contains(pending.path) {
            if pending.name == "write" {
                addFileChange(turn: turn, path: pending.path, oldText: nil, newText: pending.newText)
            } else if pending.name == "edit" {
                addFileChange(turn: turn, path: pending.path, oldText: nil, newText: nil)
            }
        }
    }

    private func addFileChange(turn: Int, path: String, oldText: String?, newText: String?) {
        let accumulator = fileAccumulator(for: turn)
        if var state = accumulator.states[path] {
            // 中间版本缺失或前后对不上时保留路径，但不以片段冒充整份文件计算净行数。
            if state.newText == nil || oldText == nil || state.newText != oldText {
                state.oldText = nil
            }
            state.newText = newText
            accumulator.states[path] = state
        } else {
            accumulator.states[path] = TurnFileState(oldText: oldText, newText: newText)
            accumulator.order.append(path)
        }
    }

    private func finalizedChangedFiles(for turn: Int) -> [TurnChangedFile] {
        guard let accumulator = turnFiles[turn] else { return [] }
        var result: [TurnChangedFile] = []
        for path in accumulator.order {
            guard let state = accumulator.states[path] else { continue }
            if let old = state.oldText, let new = state.newText, old == new { continue }
            var added: Int?
            var removed: Int?
            if accumulator.complete, !accumulator.truncated,
               let old = state.oldText, let new = state.newText,
               let counts = lineDiffCounts(old: old, new: new),
               counts.added > 0 || counts.removed > 0 {
                added = counts.added
                removed = counts.removed
            }
            result.append(TurnChangedFile(path: path, added: added, removed: removed))
        }
        return result
    }

    /// `deliverables/presented.data = {turn, files:[{path,description?}]}`：同一轮同路径后声明覆盖先声明。
    private func recordPresentedFiles(_ data: JSONObject) {
        guard let turn = ConversationActivitySupport.intValue(data["turn"]),
              let rawFiles = data["files"] as? [JSONObject] else { return }
        var bucket = turnPresentedFiles[turn] ?? []
        for raw in rawFiles {
            guard let rawPath = raw["path"] as? String else { continue }
            let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { continue }
            let rawDescription = (raw["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let file = TurnPresentedFile(path: path, description: rawDescription.isEmpty ? nil : rawDescription)
            if let index = bucket.firstIndex(where: { $0.path == path }) {
                bucket[index] = file
            } else {
                bucket.append(file)
            }
        }
        guard !bucket.isEmpty else { return }
        turnPresentedFiles[turn] = bucket
        applyPresentedFiles(turn: turn)
    }

    /// 交付文件挂在本轮最后一条助手消息（失败/无文字时回退到最后一条用户消息），同轮旧挂载清除避免重复。
    internal func applyPresentedFiles(turn: Int) {
        guard let files = turnPresentedFiles[turn], !files.isEmpty else { return }
        let targetIndex = messages.lastIndex(where: { $0.role == .assistant && $0.turn == turn })
            ?? messages.lastIndex(where: { $0.role == .user && $0.turn == turn })
        guard let targetIndex else { return }
        for index in messages.indices where messages[index].turn == turn {
            let next = index == targetIndex ? files : []
            if messages[index].presentedFiles != next {
                messages[index].presentedFiles = next
            }
        }
    }

    /// 按行求最短增删数：去公共首尾，剩余部分做 LCS；过大文本返回 nil 只显示路径。
    private func lineDiffCounts(old: String, new: String) -> (added: Int, removed: Int)? {
        if old == new { return (0, 0) }
        func lines(_ text: String) -> [Substring] {
            if text.isEmpty { return [] }
            var parts = text.split(separator: "\n", omittingEmptySubsequences: false)
            if text.hasSuffix("\n") { parts.removeLast() }
            return parts
        }
        let oldLines = lines(old)
        let newLines = lines(new)
        var start = 0
        while start < oldLines.count, start < newLines.count, oldLines[start] == newLines[start] {
            start += 1
        }
        var oldEnd = oldLines.count
        var newEnd = newLines.count
        while oldEnd > start, newEnd > start, oldLines[oldEnd - 1] == newLines[newEnd - 1] {
            oldEnd -= 1
            newEnd -= 1
        }
        let removed = oldEnd - start
        let added = newEnd - start
        if removed == 0, added == 0, old.hasSuffix("\n") != new.hasSuffix("\n") {
            return (1, 1)
        }
        if removed == 0 || added == 0 { return (added, removed) }
        if removed * added > 2_000_000 { return nil }
        var row = [Int](repeating: 0, count: added + 1)
        for i in start..<oldEnd {
            var diagonal = 0
            for j in 1...added {
                let previous = row[j]
                if oldLines[i] == newLines[start + j - 1] {
                    row[j] = diagonal + 1
                } else {
                    row[j] = max(row[j], row[j - 1])
                }
                diagonal = previous
            }
        }
        let common = row[added]
        return (added - common, removed - common)
    }


}
