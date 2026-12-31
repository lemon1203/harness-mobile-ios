import Foundation

/// build 133 修复：冷启动/中途 attach 到运行中轮次时，`officialTurnFlow(forTurn:)` 以历史 flow 作底
/// （完整 `turnProcess` 步骤、已完结回复、块序/页脚），再叠加 attach 后的 live 条目与最新状态。
/// - reply 按 `messageID`、tool 按 `callID`/id/seq+index、think 按 id / seq+index / 摘要（live-steps 思考无
///   seq 且 index 为轮内 ordinal，不能与历史块 index 直接比）、retry 按 `retryId`、notice/context 按 id 去重；
/// - 历史已有且已完成的步骤不因 live 摘要的 running 被降回 running（live 仅在历史 running/未知时推进状态，
///   或给出非 running 的最新终态）；live 的详情/正文/参数取更新的更长值；
/// - 仅 live 才有的条目：若其后有匹配到的 live 锚点，插到该历史锚点之前；否则追加在历史末尾（保持 live 顺序）；
/// - 历史 reply 的块序与多块 reply 保留；被 live 匹配到的重复 reply/tool/think 不再追加。
@MainActor
extension RemoteConversationStore {

    /// 历史作底 + live 叠加（调用方仅在 live 属于目标轮/当前轮时调用；`live` 的 isOpen/terminal 为当前权威）。
    func officialMergedLiveHistoryFlow(history: OfficialTurnFlow, live: OfficialTurnFlow) -> OfficialTurnFlow {
        var timeline = history.timeline
        timeline.entries = officialMergeLiveHistoryEntries(history: history.timeline.entries,
                                                            live: live.timeline.entries)
        timeline.isOpen = live.timeline.isOpen
        timeline.terminalKind = live.timeline.terminalKind ?? (live.timeline.isOpen ? nil : history.timeline.terminalKind)
        timeline.endedAt = live.timeline.endedAt ?? history.timeline.endedAt
        timeline.startedAt = history.timeline.startedAt ?? live.timeline.startedAt
        timeline.hasInterleavedInput = history.timeline.hasInterleavedInput || live.timeline.hasInterleavedInput
        var notes = history.timeline.degradationNotes
        for note in live.timeline.degradationNotes where !notes.contains(note) { notes.append(note) }
        timeline.degradationNotes = notes
        var flow = OfficialTurnFlow(timeline: timeline)
        flow.olderStepsHasMore = history.olderStepsHasMore
        flow.olderStepsLoading = history.olderStepsLoading
        flow.olderStepsError = history.olderStepsError
        return flow
    }

    private func officialMergeLiveHistoryEntries(history: [OfficialTurnEntry],
                                                 live: [OfficialTurnEntry]) -> [OfficialTurnEntry] {
        guard !history.isEmpty else { return live }
        guard !live.isEmpty else { return history }
        var merged = history
        var matches: [Int: Int] = [:]
        var usedThinkHistory = Set<Int>()
        for (liveIndex, liveEntry) in live.enumerated() {
            guard let historyIndex = officialLiveEntryMatchIndex(liveEntry, in: history,
                                                                 usedThinkHistory: &usedThinkHistory) else { continue }
            matches[liveIndex] = historyIndex
            if case .reasoning = liveEntry { usedThinkHistory.insert(historyIndex) }
            merged[historyIndex] = officialMergeMatchedEntry(history: merged[historyIndex], live: liveEntry)
        }
        var insertions: [Int: [OfficialTurnEntry]] = [:]
        for (liveIndex, liveEntry) in live.enumerated() where matches[liveIndex] == nil {
            // 只 live 才有的条目：插到其后第一个 live 锚点的历史位置之前；无后续锚点则追加在历史末尾。
            var slot = history.count
            if liveIndex + 1 < live.count {
                for next in (liveIndex + 1)..<live.count {
                    if let matched = matches[next] { slot = matched; break }
                }
            }
            insertions[slot, default: []].append(liveEntry)
        }
        guard !insertions.isEmpty else { return merged }
        var result: [OfficialTurnEntry] = []
        result.reserveCapacity(history.count + live.count)
        for index in 0..<history.count {
            if let pending = insertions[index] { result.append(contentsOf: pending) }
            result.append(merged[index])
        }
        if let trailing = insertions[history.count] { result.append(contentsOf: trailing) }
        return result
    }

    private func officialLiveEntryMatchIndex(_ live: OfficialTurnEntry,
                                             in history: [OfficialTurnEntry],
                                             usedThinkHistory: inout Set<Int>) -> Int? {
        switch live {
        case .reply(let liveReply):
            return history.firstIndex { entry in
                if case .reply(let reply) = entry { return reply.messageID == liveReply.messageID }
                return false
            }
        case .tool(let liveRecord):
            let callID = liveRecord.step.callID ?? ""
            if !callID.isEmpty,
               let index = history.firstIndex(where: { entry in
                   if case .tool(let record) = entry { return record.step.callID == callID }
                   return false
               }) { return index }
            if let index = history.firstIndex(where: { entry in
                if case .tool(let record) = entry { return record.step.id == liveRecord.step.id }
                return false
            }) { return index }
            if let seq = liveRecord.step.seq, let stepIndex = liveRecord.step.index {
                return history.firstIndex { entry in
                    if case .tool(let record) = entry {
                        return record.step.seq == seq && record.step.index == stepIndex
                    }
                    return false
                }
            }
            return nil
        case .reasoning(let liveStep):
            if let index = history.firstIndex(where: { entry in
                if case .reasoning(let step) = entry { return step.id == liveStep.id }
                return false
            }) { return index }
            if let seq = liveStep.seq, let stepIndex = liveStep.index {
                for (index, entry) in history.enumerated() where !usedThinkHistory.contains(index) {
                    if case .reasoning(let step) = entry, step.seq == seq, step.index == stepIndex { return index }
                }
            }
            let summary = liveStep.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // running 的 live 思考是当前流式块：历史里的同摘要思考都来自已落定消息，不能把当前块吞并进旧思考。
            let liveRunning = ConversationActivitySupport.normalizedState(liveStep.state) == "running"
            if !summary.isEmpty, !liveRunning {
                for (index, entry) in history.enumerated() where !usedThinkHistory.contains(index) {
                    if case .reasoning(let step) = entry,
                       step.summary?.trimmingCharacters(in: .whitespacesAndNewlines) == summary { return index }
                }
            }
            return nil
        case .retry(let liveChain):
            return history.firstIndex { entry in
                if case .retry(let chain) = entry { return chain.retryId == liveChain.retryId }
                return false
            }
        case .notice(let liveNotice):
            if let index = history.firstIndex(where: { entry in
                if case .notice(let notice) = entry { return notice.id == liveNotice.id }
                return false
            }) { return index }
            return history.firstIndex { entry in
                if case .notice(let notice) = entry {
                    return notice.kind == liveNotice.kind && notice.code == liveNotice.code
                        && notice.title == liveNotice.title
                }
                return false
            }
        case .context(let liveContext):
            return history.firstIndex { entry in
                if case .context(let context) = entry { return context.id == liveContext.id }
                return false
            }
        }
    }

    private func officialMergeMatchedEntry(history: OfficialTurnEntry, live: OfficialTurnEntry) -> OfficialTurnEntry {
        switch (history, live) {
        case (.tool(var record), .tool(let liveRecord)):
            record.step = officialMergedActivityStep(history: record.step, live: liveRecord.step)
            if record.startedAt == nil { record.startedAt = liveRecord.startedAt }
            return .tool(record)
        case (.reasoning(let step), .reasoning(let liveStep)):
            return .reasoning(officialMergedActivityStep(history: step, live: liveStep))
        case (.retry(let chain), .retry(let liveChain)):
            var merged = chain
            merged.retry = liveChain.retry
            if let value = liveChain.step { merged.step = value }
            if let value = liveChain.maxRetries { merged.maxRetries = value }
            if let value = liveChain.mode { merged.mode = value }
            if let value = liveChain.delayMs { merged.delayMs = value }
            merged.phase = liveChain.phase
            if let value = liveChain.failureCode { merged.failureCode = value }
            if let value = liveChain.failureMessage { merged.failureMessage = value }
            if let value = liveChain.scheduledAt { merged.scheduledAt = value }
            if let value = liveChain.updatedAt { merged.updatedAt = value }
            merged.inFlight = liveChain.inFlight
            if let value = liveChain.confirmedFailed { merged.confirmedFailed = value }
            return .retry(merged)
        default:
            return history
        }
    }

    /// 历史步骤 + live 步骤：live 给最新状态/详情；历史已完成的步骤不被 live 的 running 摘要降回 running。
    func officialMergedActivityStep(history: ConversationActivityStep,
                                    live: ConversationActivityStep) -> ConversationActivityStep {
        var merged = history
        let historyState = ConversationActivitySupport.normalizedState(history.state)
        let liveState = ConversationActivitySupport.normalizedState(live.state)
        let effectiveState: String?
        if let liveState {
            if liveState == "running", let historyState, historyState != "running" {
                effectiveState = history.state
            } else {
                effectiveState = live.state
            }
        } else {
            effectiveState = history.state
        }
        merged.state = effectiveState
        merged.live = ConversationActivitySupport.normalizedState(effectiveState) == "running"
        if let name = live.name, !name.isEmpty, (merged.name ?? "").isEmpty || historyState == "running" {
            merged.name = name
        }
        if let callID = live.callID, !callID.isEmpty { merged.callID = callID }
        if merged.seq == nil { merged.seq = live.seq }
        if merged.resultSeq == nil { merged.resultSeq = live.resultSeq }
        if merged.index == nil { merged.index = live.index }
        if !merged.detailAvailable { merged.detailAvailable = live.detailAvailable }
        if !merged.canLoadDetail { merged.canLoadDetail = live.canLoadDetail }
        if let args = live.argsRaw, !args.isEmpty, args.count >= (merged.argsRaw?.count ?? 0) { merged.argsRaw = args }
        if let output = live.output, !output.isEmpty, output.count >= (merged.output?.count ?? 0) {
            merged.output = output
        }
        if let error = live.errorText, !error.isEmpty, error.count >= (merged.errorText?.count ?? 0) {
            merged.errorText = error
        }
        if let reasoning = live.reasoningText, !reasoning.isEmpty,
           reasoning.count >= (merged.reasoningText?.count ?? 0) { merged.reasoningText = reasoning }
        let preferLiveSummary = historyState == "running" || (merged.summary ?? "").isEmpty
        if preferLiveSummary, let summary = live.summary, !summary.isEmpty { merged.summary = summary }
        if merged.diffs.isEmpty, !live.diffs.isEmpty { merged.diffs = live.diffs }
        if live.truncated { merged.truncated = true }
        applyDetailOverlay(&merged, key: activityDetailKey(for: merged))
        return merged
    }
}
