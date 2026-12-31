import Foundation
import SwiftUI

@MainActor
extension RemoteConversationStore {

    // MARK: - 官方过程时间线（远程历史确定性近似 + 实时 SSE 顺序）

    private func officialHistoryDate(_ raw: Double?) -> Date? {
        normalizedDate(raw)
    }

    private func officialRemoteRawArgs(_ value: Any?) -> String? {
        if let text = value as? String { return text.isEmpty ? nil : text }
        guard let value, JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    private func officialToolResultText(_ raw: Any?) -> String? {
        if let text = raw as? String { return text.isEmpty ? nil : text }
        guard let blocks = raw as? [JSONObject] else { return nil }
        let text = blocks.filter { ($0["type"] as? String) == "text" }
            .compactMap { $0["text"] as? String }.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }

    private func officialRemoteStep(for raw: RemoteTurnStep,
                                    turn: Int,
                                    open: Bool,
                                    inline: RemoteToolCall?) -> ConversationActivityStep {
        let isThink = raw.kind == "think"
        var state = raw.state ?? inline?.state
        // build 133：历史里的思考都来自已落定的 assistant/message（当前流式思考只在 live timeline），
        // 不能因本轮仍 open 就把 attach 前已完成的思考标成 running。
        if isThink, state == nil { state = "ok" }
        if !isThink, state == nil { state = open ? "running" : "ok" }
        let name = raw.name ?? inline?.name
        let argsRaw = isThink ? nil : inline?.argsRaw
        let output = isThink ? nil : inline?.output
        let kind = isThink ? "think" : "tool"
        let callID = isThink ? nil : (raw.callId ?? inline?.callId)
        let summary: String?
        if isThink {
            summary = raw.summary
        } else {
            let detail = OfficialToolDetail.summary(toolName: name, rawArgs: argsRaw)
            summary = detail ?? (raw.summary?.isEmpty == false ? raw.summary : inline?.phase?.displayText ?? name)
        }
        let step = ConversationActivityStep(
            kind: kind,
            name: name,
            summary: summary,
            state: state,
            callID: callID,
            turn: turn,
            index: raw.index,
            seq: raw.seq,
            resultSeq: raw.resultSeq,
            detailAvailable: isThink ? false : (argsRaw != nil || output != nil),
            canLoadDetail: isThink ? raw.index != nil : !(callID ?? "").isEmpty,
            argsRaw: argsRaw,
            output: output,
            errorText: (!isThink && (state == "error" || state == "failed")) ? output : nil
        )
        return step
    }

    /// 远程历史：不声称同 assistant/message 内严格原始交织；用 blocks 相对序 + steps.seq/index + 回复分隔，
    /// 同 seq 同时含过程与正文时采用稳定近似并写入 degradationNotes（须插件补 sourceIndex 才能严格）。
    private func buildOfficialRemoteHistoryFlow(turn targetTurn: Int) -> OfficialTurnFlow? {
        let historyRevision = turnFlowHistoryRevision[targetTurn, default: 0]
        let draftTurn = streamingDraftTurn ?? rawLiveActivityGroup?.turn
        let hasDraftForTurn = isSending && !hasFinalAssistantForCurrentTurn
            && !streamingDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && draftTurn == targetTurn
        let liveEvidence = liveMessages.contains(where: { $0.turn == targetTurn }) || hasDraftForTurn
        if let cached = officialHistoryFlowCache[targetTurn],
           cached.historyRevision == historyRevision,
           cached.activityRevision == activityRevision,
           cached.liveEvidence == liveEvidence {
            return cached.flow
        }
        // 按 turn 分桶（含 lifecycle "turn-N" 行），顺序为 (seq,id)；不再全量过滤/排序 history.items。
        let targetItems = historyItemsByFlowTurn[targetTurn] ?? []
        guard !targetItems.isEmpty || liveEvidence else {
            officialHistoryFlowCache[targetTurn] = OfficialHistoryFlowCacheEntry(flow: nil,
                                                                                 historyRevision: historyRevision,
                                                                                 activityRevision: activityRevision,
                                                                                 liveEvidence: liveEvidence)
            return nil
        }

        var timeline = OfficialTurnTimeline(turn: targetTurn, startedAt: nil, endedAt: nil,
                                            terminalKind: nil, isOpen: false, entries: [],
                                            hasInterleavedInput: false, degradationNotes: [])
        var lifecycleStates: [(item: RemoteHistoryItem, state: String)] = []
        for item in targetItems {
            if let raw = item.turnLifecycleState?.lowercased(), !raw.isEmpty {
                lifecycleStates.append((item, raw))
                if timeline.startedAt == nil {
                    timeline.startedAt = officialHistoryDate(item.turnLifecycleStartedAt)
                }
                if let ended = officialHistoryDate(item.turnLifecycleEndedAt) { timeline.endedAt = ended }
            }
        }
        let terminalStates: Set<String> = ["completed", "aborted", "error", "max-tokens", "interrupted", "forked"]
        if let terminal = lifecycleStates.last(where: { terminalStates.contains($0.state) }) {
            timeline.terminalKind = terminal.state
            timeline.isOpen = false
        } else if lifecycleStates.contains(where: { $0.state == "running" }) {
            timeline.isOpen = true
        } else if !targetItems.isEmpty {
            // 旧宿主/缺生命周期字段：保持过程可见，标记降级，不用工具/正文时间冒充官方起止时间。
            timeline.terminalKind = "completed"
            timeline.isOpen = false
            timeline.degradationNotes.append("远程历史缺少 turnLifecycle，按已完成展示且不显示耗时")
        }

        // 所有 inline tool-call（可能只带三张轮尾卡参数；其余在 /session/step 按需取）。
        var inlineTools: [String: RemoteToolCall] = [:]
        for item in targetItems {
            for call in item.toolCalls where !call.callId.isEmpty {
                inlineTools[call.callId] = call
            }
        }

        // turnProcess 摘要工具统一来源：steps 按 seq/index 归位；无 seq 的步骤稳定放最前。
        let processSteps = targetItems.flatMap { $0.turnProcess?.steps ?? [] }
        var stepsBySeq: [Int: [(index: Int, step: RemoteTurnStep)]] = [:]
        var seqlessSteps: [(index: Int, step: RemoteTurnStep)] = []
        for (index, raw) in processSteps.enumerated() {
            if let seq = raw.seq { stepsBySeq[seq, default: []].append((index, raw)) }
            else { seqlessSteps.append((index, raw)) }
        }
        for seq in stepsBySeq.keys {
            stepsBySeq[seq]?.sort {
                let leftIndex = $0.step.index ?? Int.max
                let rightIndex = $1.step.index ?? Int.max
                return leftIndex == rightIndex ? $0.index < $1.index : leftIndex < rightIndex
            }
        }
        let usesProcessSteps = !processSteps.isEmpty
        if !usesProcessSteps, targetItems.contains(where: { !$0.toolCalls.isEmpty }) {
            timeline.degradationNotes.append("远程历史缺少 turnProcess 步骤清单：工具行按所属消息块稳定近似排序")
        }
        var usedStepKeys = Set<String>()
        var mixedSeqs = Set<Int>()
        var replyMeta: [(messageID: String, hasToolCall: Bool, seq: Int)] = []
        var seenRetryIDs = Set<String>()
        var structuredTurnError = false
        var structuredMaxTokens = false
        var structuredAborted = false

        func appendProcessStep(_ raw: RemoteTurnStep) {
            let inline = raw.callId.flatMap { inlineTools[$0] }
            var step = officialRemoteStep(for: raw, turn: targetTurn, open: timeline.isOpen, inline: inline)
            applyDetailOverlay(&step, key: activityDetailKey(for: step))
            if step.isThink {
                timeline.entries.append(.reasoning(step))
            } else {
                let order = timeline.entries.count
                timeline.entries.append(.tool(OfficialToolRecord(step: step, startedAt: nil, order: order)))
            }
        }

        if !seqlessSteps.isEmpty {
            for (_, raw) in seqlessSteps { appendProcessStep(raw) }
            timeline.degradationNotes.append("部分远程过程步骤缺少 seq：按返回顺序前置")
        }

        // build 126：步骤只能出现在所属回复/消息位置之前。未匹配到 item.seq 的步骤按 seq 顺序在
        // 下一个可见 item 之前 flush（thin 入口快照裁掉纯工具步骤项时，不能把整轮过程组追加到最终回复之后；user 前 flush 的 hasInterleavedInput 属低风险边界未扩范围）。
        let sortedStepSeqs = stepsBySeq.keys.sorted()
        var stepSeqCursor = 0
        func appendStepIfUnused(_ raw: RemoteTurnStep) {
            let key = "\(raw.kind)|\(raw.callId ?? "")|\(raw.seq ?? -1)|\(raw.index ?? -1)"
            if usedStepKeys.insert(key).inserted { appendProcessStep(raw) }
        }
        func flushProcessSteps(before seq: Int?) {
            while stepSeqCursor < sortedStepSeqs.count {
                let stepSeq = sortedStepSeqs[stepSeqCursor]
                if let seq, stepSeq >= seq { break }
                stepSeqCursor += 1
                for (_, raw) in stepsBySeq[stepSeq] ?? [] {
                    appendStepIfUnused(raw)
                }
            }
        }

        for item in targetItems {
            flushProcessSteps(before: item.seq)
            let seqSteps = stepsBySeq[item.seq] ?? []

            if item.kind == "retry" {
                let retryID = item.id
                guard seenRetryIDs.insert(retryID).inserted else { continue }
                let status = item.status?.lowercased()
                let phase: OfficialRetryChain.Phase = status == "started" ? .started
                    : (status == "cancelled" ? .cancelled : .scheduled)
                let chain = OfficialRetryChain(
                    retryId: retryID,
                    turn: item.turn ?? targetTurn,
                    step: item.step,
                    retry: item.retry ?? 1,
                    maxRetries: item.maxRetries,
                    mode: nil,
                    delayMs: item.delayMs,
                    phase: phase,
                    failureCode: item.retryFailureCode,
                    failureMessage: item.retryFailureMessage ?? item.errorText,
                    scheduledAt: item.time.map { Date(timeIntervalSince1970: $0 > 100_000_000_000 ? $0 / 1000 : $0) },
                    updatedAt: nil,
                    confirmedFailed: nil
                )
                timeline.entries.append(.retry(chain))
                continue
            }
            if item.kind == "turn-error" {
                structuredTurnError = true
                let detail = OfficialRetryPresentation.localizedFailure(
                    code: item.errorCode, message: item.errorText ?? item.detailMessage ?? item.text)
                    ?? item.errorText ?? item.detailMessage ?? item.text
                let stoppedTitle = item.errorCode == "ACCOUNT_SIGNED_OUT" || item.errorCode == "INTERRUPTED"
                timeline.entries.append(.notice(OfficialTurnNotice(
                    id: item.id, kind: .error,
                    title: stoppedTitle ? OfficialCopy.taskStopped : OfficialCopy.turnError,
                    detail: detail, code: item.errorCode)))
                continue
            }
            if item.kind == "max-tokens" {
                structuredMaxTokens = true
                timeline.entries.append(.notice(OfficialTurnNotice(id: item.id, kind: .maxTokens,
                                                                   title: OfficialCopy.maxTokens,
                                                                   detail: OfficialCopy.maxTokensHint, code: nil)))
                continue
            }
            if item.kind == "turn-aborted" {
                structuredAborted = true
                timeline.entries.append(.notice(OfficialTurnNotice(id: item.id, kind: .stopped,
                                                                   title: OfficialCopy.stoppedLabel,
                                                                   detail: nil, code: nil)))
                continue
            }
            if item.role == "user" {
                // 远程历史可见输入出现在过程开始之后（steering）：整轮保持展开；不伪造排序之外的细节。
                if !timeline.entries.isEmpty { timeline.hasInterleavedInput = true }
                continue
            }
            guard item.role == "assistant" else { continue }
            let hasText = !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let messageID = baselineMessageID(for: item).uuidString

            // 有 turnProcess 时步骤由清单给顺序；否则退回 item 自身 tool-call 块（老宿主降级）。
            // build 128：历史也按 item.blocks 内容块顺序：think 先出；text→reply；tool-call 按 callId 匹配
            // seqSteps 的 tool step 在该位置出；未匹配 block 的 seqSteps（含 thin 剥块）在第一条 text reply 前补出（不越过回复，
            // 与 live officialLiveApplyAssistantMessage 的块序一致）。
            if seqSteps.isEmpty, !usesProcessSteps {
                var blockIndex = 0
                for block in item.blocks {
                    if case .text(let text) = block, hasText, !text.isEmpty {
                        timeline.entries.append(.reply(OfficialReplyRecord(
                            id: "\(messageID)-\(blockIndex)", messageID: messageID, text: text, isFinal: false)))
                    } else if case .toolCall(let call) = block {
                        let step = ConversationActivityStep(
                            kind: "tool", name: call.name,
                            summary: OfficialToolDetail.summary(toolName: call.name, rawArgs: call.argsRaw)
                                ?? call.phase?.displayText,
                            state: call.state ?? (timeline.isOpen ? "running" : "ok"),
                            callID: call.callId.isEmpty ? nil : call.callId,
                            turn: targetTurn, seq: item.seq,
                            detailAvailable: call.argsRaw != nil || call.output != nil,
                            canLoadDetail: !call.callId.isEmpty,
                            argsRaw: call.argsRaw, output: call.output,
                            errorText: call.state == "error" ? call.output : nil)
                        var applied = step
                        applyDetailOverlay(&applied, key: activityDetailKey(for: applied))
                        timeline.entries.append(.tool(OfficialToolRecord(step: applied, startedAt: nil,
                                                                         order: timeline.entries.count)))
                    }
                    blockIndex += 1
                }
            } else {
                if !seqSteps.isEmpty, hasText { mixedSeqs.insert(item.seq) }
                let steps: [RemoteTurnStep] = seqSteps.map { $0.step }
                // 思考步骤在文本前（官方 reasoning 块位于文本前）。
                var consumed = [Bool](repeating: false, count: steps.count)
                var reserved = [Bool](repeating: false, count: steps.count)
                for (index, raw) in steps.enumerated() where raw.kind == "think" {
                    consumed[index] = true
                    appendStepIfUnused(raw)
                }
                // 先按 blocks 顺序给 tool-call 块配对：ask_user_question 不在 collectSteps → 跳过不占位；
                // callId 非空只按 callId 匹配（匹配不到不兜底，避免抢走后续真实工具的 step）；
                // 只有缺 callId 的块才顺序取下一个未消费 tool step。
                var blockMatch: [Int: Int] = [:]
                for (blockIndex, block) in item.blocks.enumerated() {
                    guard case .toolCall(let call) = block, call.name != "ask_user_question" else { continue }
                    var match: Int?
                    if !call.callId.isEmpty {
                        for index in steps.indices where !consumed[index] && !reserved[index] {
                            if steps[index].kind != "think", steps[index].callId == call.callId {
                                match = index
                                break
                            }
                        }
                    } else {
                        for index in steps.indices where !consumed[index] && !reserved[index] {
                            if steps[index].kind != "think" {
                                match = index
                                break
                            }
                        }
                    }
                    if let match {
                        reserved[match] = true
                        blockMatch[blockIndex] = match
                    }
                }
                // 未匹配任何 block 的步骤（thin 剥块 / 老宿主缺块）：在第一条 text reply 之前补出（回到 build 126 行为）；
                // 真正在 blocks 中匹配到 tool-call 块的步骤按块序（text 之后才在回复之后）。
                var unmatchedEmitted = false
                var blockIndex = 0
                for block in item.blocks {
                    if case .text(let text) = block, hasText, !text.isEmpty {
                        if !unmatchedEmitted {
                            unmatchedEmitted = true
                            for (index, raw) in steps.enumerated() where !consumed[index] && !reserved[index] {
                                consumed[index] = true
                                appendStepIfUnused(raw)
                            }
                        }
                        timeline.entries.append(.reply(OfficialReplyRecord(
                            id: "\(messageID)-\(blockIndex)", messageID: messageID, text: text, isFinal: false)))
                    } else if case .toolCall = block, let match = blockMatch[blockIndex], !consumed[match] {
                        consumed[match] = true
                        appendStepIfUnused(steps[match])
                    }
                    blockIndex += 1
                }
                if !unmatchedEmitted {
                    for (index, raw) in steps.enumerated() where !consumed[index] && !reserved[index] {
                        consumed[index] = true
                        appendStepIfUnused(raw)
                    }
                }
                // 防御：已配对但块循环未消费的步骤（理论上不会发生）不丢。
                for (index, raw) in steps.enumerated() where !consumed[index] {
                    consumed[index] = true
                    appendStepIfUnused(raw)
                }
            }

            if hasText {
                let hasToolCallBlock = item.blocks.contains {
                    if case .toolCall = $0 { return true }
                    return false
                }
                replyMeta.append((messageID: messageID, hasToolCall: hasToolCallBlock, seq: item.seq))
            }
        }

        // 循环结束后剩余步骤（seq 大于最后一个 item）：按 seq 升序在尾部补出，不丢过程。
        flushProcessSteps(before: nil)

        if let final = replyMeta.last(where: { !$0.hasToolCall }) {
            for index in timeline.entries.indices {
                guard case .reply(var reply) = timeline.entries[index],
                      reply.messageID == final.messageID else { continue }
                reply = OfficialReplyRecord(id: reply.id, messageID: reply.messageID,
                                            text: reply.text, isFinal: true)
                timeline.entries[index] = .reply(reply)
            }
        }

        // 终态收口：运行步骤按 stopped；重试历史不猜最后一步失败，只对终态 scheduled 标 cancelled。
        if !timeline.isOpen, timeline.terminalKind != nil {
            for index in timeline.entries.indices {
                switch timeline.entries[index] {
                case .tool(var record):
                    let phase = OfficialToolPresentation.phase(record.step.state)
                    if phase == .running || phase == .preparing {
                        record.step.state = "stopped"
                        timeline.entries[index] = .tool(record)
                    }
                case .retry(var chain):
                    if chain.phase == .scheduled { chain.phase = .cancelled }
                    timeline.entries[index] = .retry(chain)
                default:
                    break
                }
            }
            if let kind = timeline.terminalKind {
                if kind == "error", !structuredTurnError {
                    let terminalItem = lifecycleStates.last(where: { terminalStates.contains($0.state) })?.item
                    let code = terminalItem?.errorCode
                    let rawDetail = terminalItem?.errorText ?? terminalItem?.detailMessage
                    let detail = OfficialRetryPresentation.localizedFailure(code: code, message: rawDetail)
                        ?? rawDetail
                    let stoppedTitle = code == "ACCOUNT_SIGNED_OUT" || code == "INTERRUPTED"
                    timeline.entries.append(.notice(OfficialTurnNotice(
                        id: "history-error-\(targetTurn)", kind: .error,
                        title: stoppedTitle ? OfficialCopy.taskStopped : OfficialCopy.turnError,
                        detail: detail ?? "本轮执行出错（error）。", code: code)))
                } else if kind == "max-tokens", !structuredMaxTokens {
                    timeline.entries.append(.notice(OfficialTurnNotice(
                        id: "history-max-\(targetTurn)", kind: .maxTokens,
                        title: OfficialCopy.maxTokens, detail: OfficialCopy.maxTokensHint, code: nil)))
                } else if (kind == "aborted" || kind == "interrupted"), !structuredAborted {
                    timeline.entries.append(.notice(OfficialTurnNotice(
                        id: "history-stop-\(targetTurn)", kind: .stopped,
                        title: OfficialCopy.stoppedLabel, detail: nil, code: nil)))
                }
            }
        }
        if !mixedSeqs.isEmpty {
            timeline.degradationNotes.append("远程历史同 seq 同时含过程与正文：按 blocks 内容块顺序稳定交织")
        }
        var existingStepIDs = Set<String>()
        for entry in timeline.entries {
            switch entry {
            case .reasoning(let step): _ = existingStepIDs.insert(step.id)
            case .tool(let record): _ = existingStepIDs.insert(record.step.id)
            default: break
            }
        }
        var olderEntries: [OfficialTurnEntry] = []
        for raw in olderStepsByTurn[targetTurn] ?? [] where !existingStepIDs.contains(raw.id) {
            var step = raw
            applyDetailOverlay(&step, key: activityDetailKey(for: step))
            if step.isThink {
                olderEntries.append(.reasoning(step))
            } else {
                olderEntries.append(.tool(OfficialToolRecord(step: step, startedAt: nil,
                                                             order: -1_000_000 + olderEntries.count)))
            }
        }
        timeline.entries.insert(contentsOf: olderEntries.map { entry -> OfficialTurnEntry in
            if case .tool(var record) = entry {
                record.order = 0
                return .tool(record)
            }
            return entry
        }, at: 0)
        var flow = OfficialTurnFlow(timeline: timeline)
        let truncated = targetItems.contains { $0.turnProcess?.stepsTruncated == true }
        flow.olderStepsHasMore = olderStepsHasMoreByTurn[targetTurn] ?? truncated
        flow.olderStepsLoading = olderStepsLoadingTurns.contains(targetTurn)
        flow.olderStepsError = olderStepsErrorsByTurn[targetTurn]
        officialHistoryFlowCache[targetTurn] = OfficialHistoryFlowCacheEntry(flow: flow,
                                                                             historyRevision: historyRevision,
                                                                             activityRevision: activityRevision,
                                                                             liveEvidence: liveEvidence)
        return flow
    }

    func officialTurnFlow(forTurn turn: Int) -> OfficialTurnFlow? {
        let live = officialLiveTurnFlow
        if isSending, let live, live.timeline.turn == turn || live.timeline.turn == nil {
            // build 133：冷启动/中途 attach 的运行中轮次 = 历史 flow 作底 + live 条目/最新状态叠加。
            // 历史 flow 带完整 turnProcess（含 attach 前已完成步骤）、已完结回复与块序；只对当前轮合并。
            if let historyFlow = buildOfficialRemoteHistoryFlow(turn: turn) {
                let historyMissingLifecycle = historyFlow.timeline.degradationNotes.contains {
                    $0.hasPrefix("远程历史缺少 turnLifecycle")
                }
                if historyFlow.timeline.terminalKind == nil || historyMissingLifecycle {
                    return officialMergedLiveHistoryFlow(history: historyFlow, live: live)
                }
            }
            return live
        }
        if let historyFlow = buildOfficialRemoteHistoryFlow(turn: turn) {
            let historyMissingLifecycle = historyFlow.timeline.degradationNotes.contains {
                $0.hasPrefix("远程历史缺少 turnLifecycle")
            }
            if let live, live.timeline.turn == turn,
               live.timeline.terminalKind != nil,
               historyFlow.timeline.terminalKind == nil || historyFlow.timeline.isOpen || historyMissingLifecycle {
                // 刚收口、历史尚未刷新：live 带终态，历史带前半段；合并后直到历史刷新都不丢前半段。
                return officialMergedLiveHistoryFlow(history: historyFlow, live: live)
            }
            if historyFlow.timeline.terminalKind != nil || historyFlow.timeline.isOpen {
                return historyFlow
            }
        }
        if let live, live.timeline.turn == turn { return live }
        return buildOfficialRemoteHistoryFlow(turn: turn)
    }

    var officialLiveTurnFlow: OfficialTurnFlow? {
        if let timeline = officialLiveTimeline {
            return OfficialTurnFlow(timeline: officialLiveOverlaidTimeline(timeline))
        }
        guard isSending, let raw = rawLiveActivityGroup else { return nil }
        var timeline = OfficialTurnTimeline(turn: raw.turn, startedAt: turnStartedAt,
                                            endedAt: turnEndedAt, terminalKind: nil,
                                            isOpen: true, entries: [], hasInterleavedInput: false,
                                            degradationNotes: ["实时过程来自 live-steps 摘要（尚无 chunk 顺序）"])
        for (index, step) in raw.steps.enumerated() {
            var copy = step
            copy.live = OfficialToolPresentation.phase(copy.state) == .running
            if copy.isThink { timeline.entries.append(.reasoning(copy)) }
            else { timeline.entries.append(.tool(OfficialToolRecord(step: copy,
                                                                     startedAt: nil, order: index))) }
        }
        return OfficialTurnFlow(timeline: officialLiveOverlaidTimeline(timeline))
    }

    /// 实时流程叠加详情缓存/loading/error；实时文本更全时优先实时，liveness/state 始终以 live timeline 为准。
    private func officialLiveOverlaidTimeline(_ timeline: OfficialTurnTimeline) -> OfficialTurnTimeline {
        var overlaid = timeline
        overlaid.entries = timeline.entries.map { entry in
            switch entry {
            case .reasoning(var step):
                let liveText = step.reasoningText
                let liveFlag = step.live
                let liveState = step.state
                applyDetailOverlay(&step, key: activityDetailKey(for: step))
                if let liveText, !liveText.isEmpty, liveText.count > (step.reasoningText?.count ?? 0) {
                    step.reasoningText = liveText
                }
                step.live = liveFlag
                step.state = liveState
                return .reasoning(step)
            case .tool(var record):
                let liveFlag = record.step.live
                let liveState = record.step.state
                applyDetailOverlay(&record.step, key: activityDetailKey(for: record.step))
                record.step.live = liveFlag
                record.step.state = liveState
                return .tool(record)
            default:
                return entry
            }
        }
        return overlaid
    }

    internal func officialLiveReset(turn: Int?, startedAt: Date?) {
        resetReasoningDisplayRefresh()
        officialLiveTimeline = OfficialTurnTimeline(turn: turn, startedAt: startedAt, endedAt: nil,
                                                    terminalKind: nil, isOpen: true, entries: [],
                                                    hasInterleavedInput: false, degradationNotes: [])
        officialLivePendingStartIndex = nil
        officialLiveToolArgsByCallID.removeAll()
        officialLiveLastStepNumber = nil
        officialLiveActiveReasoningID = nil
        officialLiveStreamingReasoningIDs.removeAll()
    }

    @discardableResult
    private func officialLiveEnsure(turn: Int?, at time: Date?) -> Bool {
        if officialLiveTimeline == nil {
            officialLiveReset(turn: turn ?? streamingDraftTurn ?? rawLiveActivityGroup?.turn,
                              startedAt: turnStartedAt ?? time)
        }
        let resolved = turn ?? streamingDraftTurn ?? rawLiveActivityGroup?.turn
        if let resolved, officialLiveTimeline?.turn == nil { officialLiveTimeline?.turn = resolved }
        if let resolved, let ended = lastEndedLiveTurn, isFinishedLiveTurn(resolved), resolved <= ended {
            // 已终态轮迟到帧只允许更新已存在项，不重新打开时间线。
            return officialLiveTimeline?.turn == resolved
        }
        return officialLiveTimeline?.isOpen == true
    }

    private func officialLiveMarkPendingIfNeeded() {
        if officialLivePendingStartIndex == nil {
            officialLivePendingStartIndex = officialLiveTimeline?.entries.count ?? 0
        }
    }

    internal func officialLiveApplyReasoningDelta(_ chunk: JSONObject, turn: Int?, at time: Date?) {
        let index = ConversationActivitySupport.intValue(chunk["index"])
            ?? ConversationActivitySupport.intValue(chunk["blockIndex"]) ?? 0
        guard let delta = chunk["text"] as? String, !delta.isEmpty,
              officialLiveEnsure(turn: turn, at: time) else { return }
        officialLiveMarkPendingIfNeeded()
        let resolvedTurn = officialLiveTimeline?.turn
        let id = ConversationActivityStep.stableID(kind: "think", callId: nil,
                                                    turn: resolvedTurn, seq: nil, index: index)
        // build 133：优先续写当前活跃思考（可能来自 live-steps 先行条目，index 是轮内 ordinal）；
        // 不按块 index 直接找，避免新一轮思考共享 index 0 撞进已完成思考。
        let activeIndex: Int? = officialLiveActiveReasoningID.flatMap { active -> Int? in
            officialLiveTimeline?.entries.firstIndex { entry in
                guard case .reasoning(let step) = entry, step.id == active else { return false }
                return step.live || ConversationActivitySupport.normalizedState(step.state) == "running"
            }
        }
        if var entries = officialLiveTimeline?.entries,
           let entryIndex = activeIndex, case .reasoning(var step) = entries[entryIndex] {
            let text = (step.reasoningText ?? "") + delta
            step.reasoningText = text
            step.summary = ConversationActivitySupport.reasoningSummary(text)
            step.state = "running"
            step.live = true
            entries[entryIndex] = .reasoning(step)
            officialLiveTimeline?.entries = entries
            officialLiveActiveReasoningID = step.id
            officialLiveStreamingReasoningIDs.insert(step.id)
        } else {
            var newID = id
            if officialLiveTimeline?.entries.contains(where: {
                if case .reasoning(let step) = $0 { return step.id == newID }
                return false
            }) == true {
                newID = "\(id):\(officialLiveTimeline?.entries.count ?? 0)"
            }
            let step = ConversationActivityStep(id: newID,
                                                kind: "think",
                                                summary: ConversationActivitySupport.reasoningSummary(delta),
                                                state: "running",
                                                turn: resolvedTurn,
                                                index: index,
                                                detailAvailable: true,
                                                canLoadDetail: true,
                                                reasoningText: delta,
                                                live: true)
            officialLiveTimeline?.entries.append(.reasoning(step))
            officialLiveActiveReasoningID = step.id
            officialLiveStreamingReasoningIDs.insert(step.id)
        }
        notifyReasoningDisplayChanged()
    }

    internal func officialLiveApplyToolDelta(_ chunk: JSONObject, turn: Int?, at time: Date?) {
        guard officialLiveEnsure(turn: turn, at: time) else { return }
        officialLiveFinishStreamingReasoning()
        let chunkIndex = intValue(chunk["index"])
        let callID = stringValue(chunk["id"])
            ?? chunkIndex.flatMap { liveChunkToolCallIDByIndex[$0] }
            ?? liveChunkActiveToolCallID
        guard let callID, !callID.isEmpty else { return }
        officialLiveMarkPendingIfNeeded()
        let name = stringValue(chunk["name"]) ?? officialLiveTimeline?.entries.compactMap { entry -> String? in
            if case .tool(let record) = entry, record.step.callID == callID { return record.step.name }
            return nil
        }.first
        let argDelta = stringValue(chunk["arguments"]) ?? stringValue(chunk["argumentsDelta"])
            ?? stringValue(chunk["argumentsText"])
        if let argDelta { officialLiveToolArgsByCallID[callID, default: ""] += argDelta }
        let args = officialLiveToolArgsByCallID[callID]
        let resolvedTurn = officialLiveTimeline?.turn
        let state = "running"
        let id = ConversationActivityStep.stableID(kind: "tool", callId: callID, turn: resolvedTurn,
                                                    seq: nil, index: nil)
        if var entries = officialLiveTimeline?.entries,
           let entryIndex = entries.firstIndex(where: {
               if case .tool(let record) = $0 { return record.step.id == id }
               return false
           }), case .tool(var record) = entries[entryIndex] {
            if let name, !name.isEmpty { record.step.name = name }
            record.step.argsRaw = args
            record.step.summary = OfficialToolDetail.summary(toolName: record.step.name, rawArgs: args)
                ?? record.step.summary
            record.step.detailAvailable = args != nil || record.step.output != nil
            entries[entryIndex] = .tool(record)
            officialLiveTimeline?.entries = entries
        } else {
            let step = ConversationActivityStep(id: id, kind: "tool", name: name,
                                                summary: OfficialToolDetail.summary(toolName: name, rawArgs: args),
                                                state: state, callID: callID,
                                                turn: resolvedTurn,
                                                detailAvailable: args != nil,
                                                canLoadDetail: true,
                                                argsRaw: args, live: true)
            let order = officialLiveTimeline?.entries.count ?? 0
            let record = OfficialToolRecord(step: step, startedAt: time, order: order)
            let entry = OfficialTurnEntry.tool(record)
            officialLiveTimeline?.entries.append(entry)
        }
    }

    internal func officialLiveApplyTextDelta(_ text: String, turn: Int?, messageID: UUID?, at time: Date?) {
        guard !text.isEmpty, officialLiveEnsure(turn: turn, at: time) else { return }
        officialLiveMarkPendingIfNeeded()
        let id = (messageID ?? streamingDraftMessageID ?? UUID()).uuidString
        // 正文开始输出时，此前仍在流式的推理已结束（官方 ReasoningRow 的 running 只属于当前块）。
        // P2-7：经可选链直接原地修改存储属性的 entries，避免 `if var entries` 局部别名导致
        // 每 delta 两次 CoW 全拷贝；值语义与发布口径不变（officialLiveTimeline 无 didSet，
        // 发布仍由 activityRevision/liveReasoningRevision 驱动）。
        if let indices = officialLiveTimeline?.entries.indices {
            for index in indices {
                if let entry = officialLiveTimeline?.entries[index],
                   case .reasoning(var step) = entry,
                   step.live || OfficialToolPresentation.phase(step.state) == .running {
                    step.live = false
                    step.state = "ok"
                    officialLiveTimeline?.entries[index] = .reasoning(step)
                }
            }
        }
        let replyIndex = officialLiveTimeline?.entries.firstIndex(where: {
            if case .reply(let reply) = $0 { return reply.messageID == id }
            return false
        })
        if let replyIndex,
           let entry = officialLiveTimeline?.entries[replyIndex],
           case .reply(var reply) = entry {
            reply = OfficialReplyRecord(id: reply.id, messageID: id,
                                        text: reply.text + text, isFinal: false)
            officialLiveTimeline?.entries[replyIndex] = .reply(reply)
        } else {
            officialLiveTimeline?.entries.append(.reply(OfficialReplyRecord(
                id: id, messageID: id, text: text, isFinal: false)))
        }
    }

    internal func officialLiveApplyAssistantMessage(_ data: JSONObject,
                                                    messageObject: JSONObject,
                                                    turn: Int?,
                                                    at time: Date?,
                                                    replyMessageID: UUID?) {
        guard officialLiveEnsure(turn: turn, at: time) else { return }
        var entries = officialLiveTimeline?.entries ?? []
        let pendingStart = officialLivePendingStartIndex
        let blocks = messageObject["content"] as? [JSONObject] ?? data["content"] as? [JSONObject] ?? []
        // 远端插件 wire-cut 会把 assistant/message 里的 reasoning 块整块裁掉、stream.js 也丢 reasoning-delta：
        // 流式思考只存在于 live-steps / delta 条目。只有本条 message 真带 reasoning 块时才删旧并按块序重建；
        // 否则保留并在原地收口为 ok（不能先删，否则 attach 后刚完成的「分析」步骤会消失，直到历史刷新）。
        let hasReasoningBlocks = blocks.contains { block in
            let type = block["type"] as? String ?? ""
            guard type == "reasoning" || type == "thinking" else { return false }
            let reasoning = block["text"] as? String ?? ""
            return !reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        var preservedTailReasoning: [OfficialTurnEntry] = []
        if let pendingStart, pendingStart <= entries.count {
            // 流式草稿/增量被本条完整 assistant/message 原子替换；保留此前已落定步骤与（无 reasoning 块时的）思考条目。
            if !hasReasoningBlocks {
                for entry in entries[pendingStart..<entries.count] {
                    if case .reasoning(var step) = entry {
                        if ConversationActivitySupport.normalizedState(step.state) == "running" { step.state = "ok" }
                        step.live = false
                        preservedTailReasoning.append(.reasoning(step))
                    }
                }
            }
            entries.removeSubrange(pendingStart..<entries.count)
        }
        officialLivePendingStartIndex = nil
        if hasReasoningBlocks {
            if !officialLiveStreamingReasoningIDs.isEmpty {
                // build 133：本轮流式思考（delta / live-steps 先行条目）由本条完整消息的 reasoning 块按块序重建。
                let streamingIDs = officialLiveStreamingReasoningIDs
                entries.removeAll { entry in
                    if case .reasoning(let step) = entry { return streamingIDs.contains(step.id) }
                    return false
                }
            }
        } else {
            if !officialLiveStreamingReasoningIDs.isEmpty {
                let streamingIDs = officialLiveStreamingReasoningIDs
                for index in entries.indices {
                    guard case .reasoning(var step) = entries[index], streamingIDs.contains(step.id) else { continue }
                    if ConversationActivitySupport.normalizedState(step.state) == "running" { step.state = "ok" }
                    step.live = false
                    entries[index] = .reasoning(step)
                }
            }
            entries.append(contentsOf: preservedTailReasoning)
        }
        officialLiveStreamingReasoningIDs.removeAll()
        officialLiveActiveReasoningID = nil
        let resolvedTurn = officialLiveTimeline?.turn
        let text = blocks.filter { ($0["type"] as? String) == "text" }
            .compactMap { $0["text"] as? String }.joined()
        var replyInserted = false
        for (index, block) in blocks.enumerated() {
            let blockType = block["type"] as? String ?? ""
            if blockType == "reasoning" || blockType == "thinking" {
                let reasoning = block["text"] as? String ?? ""
                guard !reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let step = ConversationActivityStep(kind: "think",
                                                    summary: ConversationActivitySupport.reasoningSummary(reasoning),
                    state: "ok",
                    turn: resolvedTurn, index: index,
                    detailAvailable: true,
                    canLoadDetail: true,
                    reasoningText: reasoning, live: false)
                entries.append(.reasoning(step))
            } else if blockType == "tool-call" {
                let callID = (block["id"] as? String) ?? (block["callId"] as? String) ?? ""
                let name = block["name"] as? String
                let args = officialRemoteRawArgs(block["arguments"])
                let state = (block["state"] as? String) ?? "running"
                let step = ConversationActivityStep(kind: "tool", name: name,
                                                    summary: OfficialToolDetail.summary(toolName: name, rawArgs: args),
                                                    state: state,
                                                    callID: callID.isEmpty ? nil : callID,
                                                    turn: resolvedTurn, detailAvailable: args != nil,
                                                    canLoadDetail: !callID.isEmpty,
                                                    argsRaw: args, live: true)
                if !callID.isEmpty, let existing = entries.firstIndex(where: {
                    if case .tool(let record) = $0 { return record.step.callID == callID }
                    return false
                }), case .tool(var record) = entries[existing] {
                    record.step = step
                    entries[existing] = .tool(record)
                } else {
                    entries.append(.tool(OfficialToolRecord(step: step, startedAt: time, order: entries.count)))
                }
            } else if blockType == "text", !text.isEmpty, !replyInserted {
                replyInserted = true
                let id = (replyMessageID ?? streamingDraftMessageID ?? UUID()).uuidString
                entries.append(.reply(OfficialReplyRecord(id: id, messageID: id, text: text, isFinal: false)))
            }
        }
        officialLiveTimeline?.entries = entries
        notifyReasoningDisplayChanged()
    }

    internal func officialLiveApplyToolCall(_ data: JSONObject, at time: Date?) {
        let eventTurn = intValue(data["turn"])
        if let eventTurn, isFinishedTurnNumber(eventTurn) { return }
        guard officialLiveEnsure(turn: eventTurn, at: time) else { return }
        officialLiveFinishStreamingReasoning()
        guard let callID = stringValue(data["callId"]) ?? stringValue(data["id"]), !callID.isEmpty else { return }
        let name = stringValue(data["name"])
        let args = officialRemoteRawArgs(data["arguments"])
        let state = stringValue(data["state"]) ?? "running"
        var entries = officialLiveTimeline?.entries ?? []
        let id = ConversationActivityStep.stableID(kind: "tool", callId: callID,
                                                    turn: officialLiveTimeline?.turn, seq: nil, index: nil)
        if let existing = entries.firstIndex(where: {
            if case .tool(let record) = $0 { return record.step.id == id }
            return false
        }), case .tool(var record) = entries[existing] {
            if let name { record.step.name = name }
            if let args { record.step.argsRaw = args }
            record.step.state = state
            record.step.summary = OfficialToolDetail.summary(toolName: record.step.name, rawArgs: record.step.argsRaw)
            entries[existing] = .tool(record)
        } else {
            let step = ConversationActivityStep(id: id, kind: "tool", name: name,
                                                summary: OfficialToolDetail.summary(toolName: name, rawArgs: args),
                                                state: state, callID: callID,
                                                turn: officialLiveTimeline?.turn,
                                                detailAvailable: args != nil,
                                                canLoadDetail: true, argsRaw: args, live: true)
            entries.append(.tool(OfficialToolRecord(step: step, startedAt: time, order: entries.count)))
        }
        officialLiveTimeline?.entries = entries
    }

    private func officialLiveFinishStreamingReasoning() {
        guard var entries = officialLiveTimeline?.entries else { return }
        var changed = false
        for index in entries.indices {
            guard case .reasoning(var step) = entries[index], step.live else { continue }
            step.live = false
            step.state = "ok"
            entries[index] = .reasoning(step)
            changed = true
        }
        if changed {
            officialLiveTimeline?.entries = entries
            notifyReasoningDisplayChanged()
        }
    }

    internal func officialLiveApplyToolResult(_ data: JSONObject) {
        let message = data["message"] as? JSONObject ?? [:]
        let source = message["source"] as? JSONObject ?? data["source"] as? JSONObject
        guard let callID = stringValue(data["callId"]) ?? stringValue(data["toolCallId"])
            ?? stringValue(message["toolCallId"]) ?? stringValue(source?["callId"]), !callID.isEmpty,
              var timeline = officialLiveTimeline,
              let eventTurn = intValue(data["turn"]) ?? timeline.turn,
              timeline.turn == nil || timeline.turn == eventTurn else { return }
        if timeline.turn == nil { timeline.turn = eventTurn; officialLiveTimeline?.turn = eventTurn }
        let messageIsError = (message["isError"] as? Bool) == true
            || (data["error"] != nil && !(data["error"] is NSNull))
        let errorCode = (data["error"] as? JSONObject)?["code"] as? String
        let state = (errorCode == "stopped" || errorCode == "aborted" || errorCode == "cancelled") ? "stopped"
            : (messageIsError ? "error" : "ok")
        let output = officialToolResultText(message["content"]) ?? stringValue(data["output"])
        let errorText = ConversationActivitySupport.errorText(data["error"])
            ?? ConversationActivitySupport.errorText(message["error"])
        var entries = timeline.entries
        let id = ConversationActivityStep.stableID(kind: "tool", callId: callID,
                                                    turn: timeline.turn, seq: nil, index: nil)
        if let existing = entries.firstIndex(where: {
            if case .tool(let record) = $0 { return record.step.id == id || record.step.callID == callID }
            return false
        }), case .tool(var record) = entries[existing] {
            record.step.state = state
            if let output { record.step.output = output }
            if let errorText { record.step.errorText = errorText }
            record.step.live = timeline.isOpen
            record.step.detailAvailable = record.step.argsRaw != nil || output != nil || errorText != nil
            entries[existing] = .tool(record)
        } else if timeline.isOpen || timeline.terminalKind != nil {
            let step = ConversationActivityStep(id: id, kind: "tool", state: state,
                                                callID: callID, turn: timeline.turn,
                                                detailAvailable: output != nil || errorText != nil,
                                                canLoadDetail: true, output: output,
                                                errorText: errorText, live: timeline.isOpen)
            entries.append(.tool(OfficialToolRecord(step: step, startedAt: nil, order: entries.count)))
        }
        officialLiveTimeline?.entries = entries
    }

    internal func officialLiveApplyRetry(_ data: JSONObject, started: Bool, at time: Date?) {
        let eventTurn = intValue(data["turn"]) ?? officialLiveTimeline?.turn ?? streamingDraftTurn
        if let eventTurn, isFinishedTurnNumber(eventTurn) { return }
        guard officialLiveEnsure(turn: eventTurn, at: time) else { return }
        guard let retryId = stringValue(data["retryId"]), !retryId.isEmpty else { return }
        let failure = data["failure"] as? JSONObject
        var entries = officialLiveTimeline?.entries ?? []
        if let index = entries.firstIndex(where: {
            if case .retry(let chain) = $0 { return chain.retryId == retryId }
            return false
        }), case .retry(var chain) = entries[index] {
            if let retry = intValue(data["retry"]) { chain.retry = retry }
            if let turn = intValue(data["turn"]) { chain.turn = turn }
            if let step = intValue(data["step"]) { chain.step = step }
            if let max = intValue(data["maxRetries"]) { chain.maxRetries = max }
            if let mode = stringValue(data["mode"]) { chain.mode = mode }
            if let delay = numberValue(data["delayMs"]) { chain.delayMs = delay }
            if started {
                chain.phase = .started
                chain.inFlight = true
                chain.failureCode = nil
                chain.failureMessage = nil
            } else {
                chain.phase = .scheduled
                chain.inFlight = false
                chain.scheduledAt = time
                chain.failureCode = stringValue(failure?["code"])
                chain.failureMessage = stringValue(failure?["message"])
            }
            chain.updatedAt = time
            entries[index] = .retry(chain)
        } else {
            var chain = OfficialRetryChain(
                retryId: retryId, turn: eventTurn, step: intValue(data["step"]),
                retry: intValue(data["retry"]) ?? 1,
                maxRetries: intValue(data["maxRetries"]), mode: stringValue(data["mode"]),
                delayMs: numberValue(data["delayMs"]),
                phase: started ? .started : .scheduled,
                failureCode: started ? nil : stringValue(failure?["code"]),
                failureMessage: started ? nil : stringValue(failure?["message"]),
                scheduledAt: started ? nil : time, updatedAt: time)
            chain.inFlight = started
            entries.append(.retry(chain))
        }
        officialLiveTimeline?.entries = entries
    }

    internal func officialLiveClose(turn: Int?, kind: String, reason: JSONObject?, at time: Date?) {
        if let endedTurn = turn, let current = officialLiveTimeline?.turn,
           current != endedTurn, officialLiveTimeline?.isOpen == true {
            return
        }
        if officialLiveTimeline == nil {
            officialLiveReset(turn: turn ?? streamingDraftTurn ?? rawLiveActivityGroup?.turn,
                              startedAt: turnStartedAt)
        }
        officialLiveTimeline?.turn = turn ?? officialLiveTimeline?.turn
        officialLiveTimeline?.endedAt = time ?? Date()
        officialLiveTimeline?.terminalKind = kind
        officialLiveTimeline?.isOpen = false
        var entries = officialLiveTimeline?.entries ?? []
        for index in entries.indices {
            switch entries[index] {
            case .tool(var record):
                let phase = OfficialToolPresentation.phase(record.step.state)
                if phase == .running || phase == .preparing {
                    record.step.state = "stopped"
                    record.step.live = false
                    entries[index] = .tool(record)
                } else {
                    record.step.live = false
                    entries[index] = .tool(record)
                }
            case .reasoning(var step):
                if OfficialToolPresentation.phase(step.state) == .running { step.state = "ok" }
                step.live = false
                entries[index] = .reasoning(step)
            case .retry(var chain):
                chain.inFlight = false
                if chain.phase == .scheduled { chain.phase = .cancelled }
                if chain.phase == .started {
                    if let step = chain.step, let last = officialLiveLastStepNumber {
                        chain.confirmedFailed = kind == "error" && step == last
                    } else {
                        chain.confirmedFailed = nil
                    }
                }
                entries[index] = .retry(chain)
            default:
                break
            }
        }
        let error = reason?["error"] as? JSONObject
        if kind == "error" {
            let code = stringValue(error?["code"])
            let message = stringValue(error?["message"])
            let localized = OfficialRetryPresentation.localizedFailure(code: code, message: message)
            let title = (code == "ACCOUNT_SIGNED_OUT" || code == "INTERRUPTED") ? OfficialCopy.taskStopped : OfficialCopy.turnError
            entries.append(.notice(OfficialTurnNotice(id: "live-error-\(turn.map(String.init) ?? "current")",
                                                      kind: .error, title: title,
                                                      detail: localized ?? "本轮执行出错（error）。", code: code)))
        } else if kind == "max-tokens" {
            entries.append(.notice(OfficialTurnNotice(id: "live-max-\(turn.map(String.init) ?? "current")",
                                                      kind: .maxTokens, title: OfficialCopy.maxTokens,
                                                      detail: OfficialCopy.maxTokensHint, code: nil)))
        } else if kind == "aborted" || kind == "interrupted" {
            entries.append(.notice(OfficialTurnNotice(id: "live-stop-\(turn.map(String.init) ?? "current")",
                                                      kind: .stopped, title: OfficialCopy.stoppedLabel,
                                                      detail: nil, code: nil)))
        }
        officialLiveTimeline?.entries = entries
        officialLivePendingStartIndex = nil
        officialLiveActiveReasoningID = nil
        officialLiveStreamingReasoningIDs.removeAll()
    }

    internal func officialLiveCloseStep(_ step: Int) {
        guard var entries = officialLiveTimeline?.entries else { return }
        for index in entries.indices {
            guard case .retry(var chain) = entries[index] else { continue }
            if chain.step == step {
                if chain.phase == .scheduled {
                    chain.phase = .cancelled
                    chain.inFlight = false
                    entries[index] = .retry(chain)
                } else if chain.phase == .started, chain.inFlight {
                    chain.inFlight = false
                    entries[index] = .retry(chain)
                }
            }
        }
        officialLiveTimeline?.entries = entries
    }

    internal func officialLiveMergeMissingSteps(_ group: ConversationActivityGroup) {
        if officialLiveTimeline == nil {
            // 只建一个空壳，保留紧随其后的 opening 与非步骤顺序；需要进入 pending 以免后续 full/false 误触发 isSending。
            guard isSending else { return }
            guard officialLiveEnsure(turn: group.turn, at: turnStartedAt) else { return }
        }
        var entries = officialLiveTimeline?.entries ?? []
        var matchedThinkIDs = Set<String>()
        for step in group.steps {
            if step.isThink {
                let state = ConversationActivitySupport.normalizedState(step.state)
                let summary = step.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                var matchIndex: Int?
                // 1) 同 id：live-steps 同一条目状态更新。
                matchIndex = entries.firstIndex { entry in
                    if case .reasoning(let existing) = entry { return existing.id == step.id }
                    return false
                }
                // 2) 同 seq+index：两边都有真实 seq 时；不能只按 index（历史块 index 0 会与 live ordinal 相撞）。
                if matchIndex == nil, let seq = step.seq, let stepIndex = step.index {
                    matchIndex = entries.firstIndex { entry in
                        guard case .reasoning(let existing) = entry,
                              !matchedThinkIDs.contains(existing.id) else { return false }
                        return existing.seq == seq && existing.index == stepIndex
                    }
                }
                // 3) 运行中思考 / 空摘要 settle：先归并到当前流式 active（delta 已建或 live-steps 先行条目）。
                if matchIndex == nil, state == "running" || summary.isEmpty,
                   let active = officialLiveActiveReasoningID,
                   let index = entries.firstIndex(where: {
                       if case .reasoning(let existing) = $0 { return existing.id == active }
                       return false
                   }),
                   case .reasoning(let existing) = entries[index],
                   state != "running" || existing.live
                    || ConversationActivitySupport.normalizedState(existing.state) == "running"
                    || officialLiveStreamingReasoningIDs.contains(existing.id) {
                    matchIndex = index
                }
                // 4) 无 seq 的 live-steps 思考（index 是轮内 ordinal）：按最终摘要一对一配对；
                //    running 步只与同类 running/live 条目配对，绝不并入已完成的同摘要旧思考。
                if matchIndex == nil, !summary.isEmpty {
                    matchIndex = entries.firstIndex { entry in
                        guard case .reasoning(let existing) = entry,
                              !matchedThinkIDs.contains(existing.id) else { return false }
                        guard existing.summary?.trimmingCharacters(in: .whitespacesAndNewlines) == summary else {
                            return false
                        }
                        if state == "running" {
                            return existing.live || ConversationActivitySupport.normalizedState(existing.state) == "running"
                        }
                        return true
                    }
                }
                // 5) 迟到 settle：delta 思考已被文本起始收成 ok（live=false），其最终摘要可能不同于流式摘要；
                //    仅当 active 条目属于本轮流式思考且已收成非 running 时，才认领这个 settle，避免误吞旧思考。
                if matchIndex == nil, !summary.isEmpty,
                   let active = officialLiveActiveReasoningID,
                   let index = entries.firstIndex(where: {
                       if case .reasoning(let existing) = $0 { return existing.id == active }
                       return false
                   }),
                   case .reasoning(let existing) = entries[index],
                   officialLiveStreamingReasoningIDs.contains(existing.id),
                   !existing.live,
                   ConversationActivitySupport.normalizedState(existing.state) != "running" {
                    matchIndex = index
                }
                if let matchIndex, case .reasoning(let existing) = entries[matchIndex] {
                    var merged = officialMergedActivityStep(history: existing, live: step)
                    if merged.index == nil { merged.index = step.index }
                    if merged.seq == nil { merged.seq = step.seq }
                    if merged.resultSeq == nil { merged.resultSeq = step.resultSeq }
                    let mergedState = ConversationActivitySupport.normalizedState(merged.state)
                    if state == "running" || officialLiveStreamingReasoningIDs.contains(existing.id) {
                        officialLiveStreamingReasoningIDs.insert(existing.id)
                    }
                    if mergedState == "running" {
                        officialLiveActiveReasoningID = existing.id
                    } else if officialLiveActiveReasoningID == existing.id {
                        officialLiveActiveReasoningID = nil
                    }
                    entries[matchIndex] = .reasoning(merged)
                    matchedThinkIDs.insert(existing.id)
                } else if !summary.isEmpty || state == "running" {
                    var appended = step
                    appended.live = state == "running"
                    entries.append(.reasoning(appended))
                    matchedThinkIDs.insert(appended.id)
                    if state == "running" {
                        officialLiveStreamingReasoningIDs.insert(appended.id)
                    }
                    if state == "running" { officialLiveActiveReasoningID = appended.id }
                }
            } else if let callID = step.callID, !callID.isEmpty {
                if let index = entries.firstIndex(where: {
                    if case .tool(let existing) = $0 { return existing.step.callID == callID }
                    return false
                }), case .tool(var record) = entries[index] {
                    record.step = officialMergedActivityStep(history: record.step, live: step)
                    entries[index] = .tool(record)
                } else {
                    var appended = step
                    appended.live = ConversationActivitySupport.normalizedState(appended.state) == "running"
                    entries.append(.tool(OfficialToolRecord(step: appended, startedAt: nil, order: entries.count)))
                }
            }
        }
        officialLiveTimeline?.entries = entries
    }


}
