import Foundation

/// build 133 修复：冷启动/中途 attach 到运行中轮次时，`officialTurnFlow(forTurn:)` 以历史 flow 作底
/// （完整 `turnProcess` 步骤、已完结回复、块序/页脚），再叠加 attach 后的 live 条目与最新状态。
/// - reply 按 `messageID`、tool 按 `callID`/id/seq+index、think 按 id / seq+index / 摘要（live-steps 思考无
///   seq 且 index 为轮内 ordinal，不能与历史块 index 直接比）、retry 按 `retryId`、notice/context 按 id 去重；
/// - 历史已有且已完成的步骤不因 live 摘要的 running 被降回 running（live 仅在历史 running/未知时推进状态，
///   或给出非 running 的最新终态）；live 的详情/正文/参数取更新的更长值；
/// - 仅 live 才有的条目：若其后有匹配到的 live 锚点，插到该历史锚点之前；否则追加在历史末尾（保持 live 顺序）；
///   build 135：锚点历史下标非单调（历史/live 顺序不一致）时保守追加末尾，不把新条目插到前一个锚点之前；
/// - build 135：合并结果已闭合（live 已终态、历史仍 open）时收口历史里残留的 running/未知步骤，
///   并按合并后最后一条 reply 归一 isFinal（历史旗标可能还停在 attach 前的旧回复上）；
/// - 历史 reply 的块序与多块 reply 保留；被 live 匹配到的重复 reply/tool/think 不再追加。
@MainActor
extension RemoteConversationStore {

    /// 历史作底 + live 叠加（调用方仅在 live 属于目标轮/当前轮时调用；`live` 的 isOpen/terminal 为当前权威）。
    func officialMergedLiveHistoryFlow(history: OfficialTurnFlow, live: OfficialTurnFlow) -> OfficialTurnFlow {
        var timeline = history.timeline
        timeline.isOpen = live.timeline.isOpen
        timeline.terminalKind = live.timeline.terminalKind ?? (live.timeline.isOpen ? nil : history.timeline.terminalKind)
        timeline.endedAt = live.timeline.endedAt ?? history.timeline.endedAt
        timeline.startedAt = history.timeline.startedAt ?? live.timeline.startedAt
        timeline.hasInterleavedInput = history.timeline.hasInterleavedInput || live.timeline.hasInterleavedInput
        var notes = history.timeline.degradationNotes
        for note in live.timeline.degradationNotes where !notes.contains(note) { notes.append(note) }
        timeline.degradationNotes = notes
        var entries = officialMergeLiveHistoryEntries(history: history.timeline.entries,
                                                      live: live.timeline.entries)
        // build 135：合并结果已闭合（live 已终态、历史仍 open 的窗口）时，把历史里未被 live 覆盖的
        // running/未知步骤收口为终态；再按合并后的最后一条 reply 归一 isFinal（历史旗标可能停在旧回复）。
        if !timeline.isOpen { entries = officialCloseMergedTerminalEntries(entries) }
        entries = officialNormalizeMergedFinalReplies(entries, historyEntries: history.timeline.entries)
        timeline.entries = entries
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
        var previousAnchor: Int?
        for (liveIndex, liveEntry) in live.enumerated() {
            if let matched = matches[liveIndex] {
                previousAnchor = matched
                continue
            }
            // 只 live 才有的条目：插到其后第一个 live 锚点的历史位置之前；无后续锚点则追加在历史末尾。
            // build 135：锚点历史下标须单调递增；下一锚点早于上一锚点（历史/live 顺序不一致）时保守追加末尾，
            // 否则会把新条目插到前一个锚点之前（例如 live [A(hist2), X, B(hist1)] 的 X 错跑到 B 前）。
            var slot = history.count
            var inverted = false
            if liveIndex + 1 < live.count {
                for next in (liveIndex + 1)..<live.count {
                    if let matched = matches[next] {
                        if let previousAnchor, matched < previousAnchor { inverted = true }
                        slot = matched
                        break
                    }
                }
            }
            if inverted { slot = history.count }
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
            let liveRunning = ConversationActivitySupport.normalizedState(liveStep.state) == "running"
            if let index = history.firstIndex(where: { entry in
                guard case .reasoning(let step) = entry, step.id == liveStep.id else { return false }
                // build 135：live running 只认同为 running/live 的历史思考。历史 think 缺 seq 时 id 命名空间
                // `think:<turn>:<index>` 会与 live 流式 think 撞，不能把当前流式思考吞并进已完成的旧思考。
                if liveRunning {
                    return step.live || ConversationActivitySupport.normalizedState(step.state) == "running"
                }
                return true
            }) { return index }
            if let seq = liveStep.seq, let stepIndex = liveStep.index {
                for (index, entry) in history.enumerated() where !usedThinkHistory.contains(index) {
                    if case .reasoning(let step) = entry, step.seq == seq, step.index == stepIndex { return index }
                }
            }
            let summary = liveStep.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // running 的 live 思考是当前流式块：历史里的同摘要思考都来自已落定消息，不能把当前块吞并进旧思考。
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

    /// build 135：合并终态收口。live 已终态、历史仍 open 时，历史里 running 且未被 live 匹配覆盖的步骤不能残留
    /// running：对齐 officialLiveClose / 历史收口口径 —— 工具 running/preparing（含未知）→ stopped，
    /// 思考 running（含未知）→ ok，retry scheduled → cancelled 并清 inFlight；live 旗标一律清掉
    /// （live 自身条目已由 officialLiveClose 收口，重复执行幂等）。
    private func officialCloseMergedTerminalEntries(_ entries: [OfficialTurnEntry]) -> [OfficialTurnEntry] {
        entries.map { entry -> OfficialTurnEntry in
            switch entry {
            case .tool(var record):
                let phase = OfficialToolPresentation.phase(record.step.state)
                if phase == .running || phase == .preparing || phase == .unknown { record.step.state = "stopped" }
                record.step.live = false
                return .tool(record)
            case .reasoning(var step):
                let state = ConversationActivitySupport.normalizedState(step.state)
                if state == nil || state == "running" { step.state = "ok" }
                step.live = false
                return .reasoning(step)
            case .retry(var chain):
                chain.inFlight = false
                if chain.phase == .scheduled { chain.phase = .cancelled }
                return .retry(chain)
            default:
                return entry
            }
        }
    }

    /// build 135：合并结果 isFinal 归一化。历史 flow 只给「最后一条无 tool-call 回复」标 isFinal（同 messageID 多块全标），
    /// live reply 恒 false；合并窗口里历史旗标可能还停在 attach 前的旧回复上（footer 优先规则之外 finalReplyMessageID 会指错）。
    /// 与历史构建口径一致：最后一条 reply 来自历史（messageID 在历史 reply 里）时保留历史旗标（带 tool-call 的中间回复
    /// 不强行提升）；只来自 live 时把该 messageID 的全部 reply 块标 final、其余清掉。
    private func officialNormalizeMergedFinalReplies(_ entries: [OfficialTurnEntry],
                                                     historyEntries: [OfficialTurnEntry]) -> [OfficialTurnEntry] {
        let historyReplyIDs = Set(historyEntries.compactMap { entry -> String? in
            if case .reply(let reply) = entry { return reply.messageID }
            return nil
        })
        var lastReplyID: String?
        for entry in entries.reversed() {
            if case .reply(let reply) = entry { lastReplyID = reply.messageID; break }
        }
        guard let lastReplyID, !historyReplyIDs.contains(lastReplyID) else { return entries }
        return entries.map { entry -> OfficialTurnEntry in
            guard case .reply(let reply) = entry else { return entry }
            let isFinal = reply.messageID == lastReplyID
            guard reply.isFinal != isFinal else { return entry }
            return .reply(OfficialReplyRecord(id: reply.id, messageID: reply.messageID,
                                              text: reply.text, isFinal: isFinal))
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
