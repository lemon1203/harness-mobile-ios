import Foundation
import SwiftUI

@MainActor
extension RemoteConversationStore {

    // MARK: - 统一过程块：历史 enrich、步骤补页、详情懒加载、实时 live-steps

    internal func activityDetailKey(for step: ConversationActivityStep) -> String {
        "\(sessionID)|\(step.id)"
    }

    internal func applyDetailOverlay(_ step: inout ConversationActivityStep, key: String) {
        if let overlay = stepDetailCache[key] {
            step.detailAvailable = true
            if let state = overlay.state { step.state = state }
            if let name = overlay.name, !name.isEmpty { step.name = name }
            if let text = overlay.text { step.reasoningText = text }
            if let argsRaw = overlay.argsRaw { step.argsRaw = argsRaw }
            if let output = overlay.output { step.output = output }
            if let errorText = overlay.errorText { step.errorText = errorText }
            if !overlay.diffs.isEmpty { step.diffs = overlay.diffs }
            if overlay.truncated { step.truncated = true }
            step.live = overlay.live
        }
        step.detailLoading = stepDetailLoadingKeys.contains(key)
        step.detailError = stepDetailErrors[key]
    }

    /// 把远程历史行/实时组的步骤叠加：已加载的更早步骤（去重 prepend）、总数/truncated、详情缓存/loading/error。
    internal func decoratedActivityGroup(_ base: ConversationActivityGroup,
                                        fallbackTurn: Int?,
                                        isLive: Bool = false) -> ConversationActivityGroup {
        var group = base
        let turn = group.turn ?? fallbackTurn
        group.turn = turn
        if !isLive, let turn {
            let older = olderStepsByTurn[turn] ?? []
            if !older.isEmpty || !group.steps.isEmpty {
                var byID: [String: ConversationActivityStep] = [:]
                var order: [String] = []
                for step in older + group.steps {
                    if byID[step.id] == nil { order.append(step.id) }
                    // 同 id 以内联（group.steps 在后）为准，保留内联摘要与身份。
                    byID[step.id] = step
                }
                group.steps = order.compactMap { byID[$0] }
            }
            if let total = olderStepsTotalCountByTurn[turn] {
                group.stepCount = max(group.stepCount, total)
            }
            if let hasMore = olderStepsHasMoreByTurn[turn] {
                group.stepsTruncated = hasMore
            }
            group.stepsLoadingMore = olderStepsLoadingTurns.contains(turn)
            group.stepsLoadError = olderStepsErrorsByTurn[turn]
        }
        group.stepCount = max(group.stepCount, group.steps.count)
        for index in group.steps.indices {
            let key = activityDetailKey(for: group.steps[index])
            applyDetailOverlay(&group.steps[index], key: key)
        }
        return group
    }

    /// 构造 `/session/turn-steps` 的不透明 cursor：JSON.stringify([kind, callId ?? "", seq ?? "", index ?? ""])。
    private func stepCursorIdentity(for step: ConversationActivityStep) -> String? {
        let kind = step.isThink ? "think" : "tool"
        let seqValue: Any = step.seq.map { $0 as Any } ?? ""
        let indexValue: Any = step.index.map { $0 as Any } ?? ""
        let tuple: [Any] = [kind, step.callID ?? "", seqValue, indexValue]
        guard JSONSerialization.isValidJSONObject(tuple),
              let data = try? JSONSerialization.data(withJSONObject: tuple, options: []),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    /// 共享过程块“加载更早步骤”按钮的真实实现：按当前最老一步身份取上一页（默认24），prepend 并去重。
    func loadMoreActivitySteps(for group: ConversationActivityGroup) async {
        guard let turn = group.turn else { return }
        if turn < 1 {
            olderStepsErrorsByTurn[turn] = "当前轮（turn \(turn)）暂不支持分页加载更早步骤，仅显示内联步骤。"
            bumpActivityRevision()
            return
        }
        guard group.stepsTruncated else { return }
        guard !olderStepsLoadingTurns.contains(turn) else { return }
        guard let oldest = group.steps.first, let cursor = stepCursorIdentity(for: oldest) else {
            olderStepsErrorsByTurn[turn] = "最老步骤缺少分页位置，暂时只能显示内联步骤。"
            bumpActivityRevision()
            return
        }
        let sid = sessionID
        let epoch = activityRequestEpoch
        olderStepsLoadingTurns.insert(turn)
        olderStepsErrorsByTurn.removeValue(forKey: turn)
        bumpActivityRevision()
        defer {
            if activityRequestEpoch == epoch, olderStepsLoadingTurns.remove(turn) != nil {
                bumpActivityRevision()
            }
        }
        do {
            let client = try makeClient()
            let reply = try await client.sessionTurnSteps(sessionId: sid, turn: turn, cursor: cursor, limit: 24)
            try Task.checkCancellation()
            guard activityRequestEpoch == epoch, sessionID == sid else { return }
            guard (reply["ok"] as? Bool) != false else {
                throw TurnOutlineResponseError(message: "电脑端未返回更早步骤，请稍后重试。")
            }
            let rawSteps = reply["steps"] as? [JSONObject] ?? []
            let parsed = rawSteps.compactMap { RemoteTurnStep.parse($0) }
            let mapped = parsed.map { RemoteHistoryUIMapper.activityStep(from: $0, turn: turn, toolCall: nil) }
            let hasMore = ConversationActivitySupport.boolValue(reply["hasMore"]) ?? false
            if hasMore {
                guard !rawSteps.isEmpty else {
                    throw TurnOutlineResponseError(message: "这一页没有返回更早步骤，请稍后重试。")
                }
                guard let nextCursor = ConversationActivitySupport.stringValue(reply["nextCursor"]),
                      !nextCursor.isEmpty, nextCursor != cursor else {
                    throw TurnOutlineResponseError(message: "更早步骤的分页位置没有向前推进，请稍后重试。")
                }
            }
            let existing = olderStepsByTurn[turn] ?? []
            var seenIDs = Set(existing.map(\.id))
            var page: [ConversationActivityStep] = []
            for step in mapped {
                if seenIDs.insert(step.id).inserted {
                    page.append(step)
                }
            }
            olderStepsByTurn[turn] = page + existing
            olderStepsHasMoreByTurn[turn] = hasMore
            if let count = ConversationActivitySupport.intValue(reply["count"]) {
                olderStepsTotalCountByTurn[turn] = max(count, olderStepsByTurn[turn]?.count ?? 0)
            }
            olderStepsErrorsByTurn.removeValue(forKey: turn)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, activityRequestEpoch == epoch, sessionID == sid else { return }
            olderStepsErrorsByTurn[turn] = activityErrorMessage(error, fallback: "加载更早步骤失败")
        }
    }

    /// 共享过程块步骤详情懒加载：唯一 `/session/step`；缓存 key=sessionId+步骤身份，切会话/离开页面丢弃在途结果。
    func loadActivityStepDetail(_ step: ConversationActivityStep, turn: Int?) async {
        let key = activityDetailKey(for: step)
        if stepDetailCache[key] != nil || stepDetailLoadingKeys.contains(key) { return }
        let kind = step.isThink ? "think" : "tool"
        if kind == "think", step.index == nil {
            stepDetailErrors[key] = "这一步缺少 index，无法加载思考详情。"
            bumpActivityRevision()
            return
        }
        if kind == "tool", (step.callID ?? "").isEmpty {
            stepDetailErrors[key] = "这一步缺少 callId，无法加载工具详情。"
            bumpActivityRevision()
            return
        }
        let sid = sessionID
        let epoch = activityRequestEpoch
        // live 副本没有 seq/resultSeq；若历史快照已落定同一步，优先借其位置回退历史详情（直播桶清理后仍可读）。
        let persisted = persistedStepIdentity(for: step, turn: turn ?? step.turn)
        let requestSeq = step.seq ?? persisted.seq
        let requestResultSeq = step.resultSeq ?? persisted.resultSeq
        stepDetailLoadingKeys.insert(key)
        stepDetailErrors.removeValue(forKey: key)
        bumpActivityRevision()
        defer {
            if activityRequestEpoch == epoch, stepDetailLoadingKeys.remove(key) != nil {
                bumpActivityRevision()
            }
        }
        do {
            let client = try makeClient()
            let reply = try await client.sessionStep(sessionId: sid,
                                                     kind: kind,
                                                     callId: kind == "tool" ? step.callID : nil,
                                                     index: kind == "think" ? step.index : nil,
                                                     seq: requestSeq,
                                                     resultSeq: requestResultSeq)
            try Task.checkCancellation()
            guard activityRequestEpoch == epoch, sessionID == sid else { return }
            guard (reply["ok"] as? Bool) != false, let raw = reply["step"] as? JSONObject else {
                throw TurnOutlineResponseError(message: "步骤详情响应缺少 step。")
            }
            let overlay = parseStepDetail(raw, keyPrefix: key)
            if kind == "think",
               (overlay.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                stepDetailErrors[key] = "这一步暂无可显示的思考正文。"
            } else {
                stepDetailCache[key] = overlay
                stepDetailErrors.removeValue(forKey: key)
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, activityRequestEpoch == epoch, sessionID == sid else { return }
            stepDetailErrors[key] = activityErrorMessage(error, fallback: "加载步骤详情失败")
        }
    }

    private func parseStepDetail(_ raw: JSONObject, keyPrefix: String) -> ActivityStepDetailOverlay {
        let errorText = ConversationActivitySupport.stringValue(raw["errorText"])
            ?? ConversationActivitySupport.errorText(raw["error"])
        return ActivityStepDetailOverlay(
            state: ConversationActivitySupport.stringValue(raw["state"]),
            name: ConversationActivitySupport.stringValue(raw["name"]),
            text: raw["text"] as? String,
            argsRaw: ConversationActivitySupport.stringValue(raw["argsRaw"]),
            output: ConversationActivitySupport.stringValue(raw["output"]),
            errorText: errorText,
            diffs: ConversationFileDiff.parseList(raw["diffs"], idPrefix: "\(keyPrefix)-"),
            truncated: ConversationActivitySupport.boolValue(raw["truncated"]) ?? false,
            live: ConversationActivitySupport.boolValue(raw["live"]) ?? false
        )
    }

    private func persistedStepIdentity(for step: ConversationActivityStep,
                                       turn: Int?) -> (seq: Int?, resultSeq: Int?) {
        guard let turn else { return (nil, nil) }
        for item in historyItemsByFlowTurn[turn] ?? [] where item.turn == turn {
            guard let process = item.turnProcess else { continue }
            for raw in process.steps {
                if step.isThink {
                    if raw.kind == "think", raw.index == step.index {
                        return (raw.seq, raw.resultSeq)
                    }
                } else if let callID = step.callID, !callID.isEmpty, raw.callId == callID {
                    return (raw.seq, raw.resultSeq)
                }
            }
        }
        return (nil, nil)
    }

    private func activityErrorMessage(_ error: Error, fallback: String) -> String {
        if let messageError = error as? TurnOutlineResponseError {
            return messageError.localizedDescription
        }
        guard let hub = error as? AIHubDirectError else {
            return "\(fallback)：\(error.localizedDescription)"
        }
        switch hub {
        case .invalidBaseURL, .invalidCredentials, .invalidTicket, .unauthorized(_), .rateLimited(_),
             .permissionDenied, .outsideAllowed, .sessionActive:
            return hub.localizedDescription
        case .invalidRequest(let message):
            return message.isEmpty ? "\(fallback)：请求参数无效。" : message
        case .network(let message):
            return "\(fallback)：无法连接电脑端（\(message)）"
        case .http(let status, let code, let message, _):
            if status == 404 || code == "turn-not-found" || code == "step-not-found" || code == "session-not-found" {
                return "这一步或更早步骤已不在电脑上，可能已被清理。"
            }
            if status == 403 || code == "subagent-unauthorized" {
                return "没有权限读取远程过程详情，请检查电脑端权限或重新配对。"
            }
            if status == 401 {
                return "设备凭据已失效，请返回远程列表重新配对。"
            }
            if status >= 500 {
                return "电脑端过程服务暂时不可用（HTTP \(status)），请稍后重试。"
            }
            if let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return message
            }
            return hub.localizedDescription
        case .invalidResponse, .decryptionFailed, .unsupportedCompression:
            return "\(fallback)：响应无法解析，请重试或检查电脑端插件版本。"
        }
    }


    // MARK: - 远程实时过程（session/live-steps → 当前轮过程组）

    private func resolvedLiveTurn(_ incoming: Int?) -> Int? {
        incoming ?? rawLiveActivityGroup?.turn ?? streamingDraftTurn
    }

    /// turn/end 已收口的轮（含更早轮）视为 finished；只有明确更大的新 turn 才重新进入 live。
    internal func isFinishedLiveTurn(_ incoming: Int?) -> Bool {
        guard let turn = resolvedLiveTurn(incoming) else {
            return !terminalLiveTurns.isEmpty || lastEndedLiveTurn != nil
        }
        return isFinishedTurnNumber(turn)
    }

    private func lateTerminalState(group: ConversationActivityGroup, incoming: String?) -> String {
        if let normalized = ConversationActivitySupport.normalizedState(incoming),
           normalized == "error" || normalized == "stopped" || normalized == "max-tokens" {
            return normalized
        }
        return ConversationActivitySupport.normalizedState(group.lifecycleState) == "ok" ? "ok" : "stopped"
    }

    /// 已收口 turn 的迟到 full/增量帧：只补全步骤字段/追加缺失步骤，绝不改发送态、组 lifecycle/stayOpen 或把步骤写回 running。
    private func mergeLateLiveSteps(_ rawSteps: [JSONObject], into group: inout ConversationActivityGroup) {
        for entry in rawSteps {
            guard var incoming = makeLiveActivityStep(entry: entry, turn: group.turn) else { continue }
            if let existingIndex = group.steps.firstIndex(where: { $0.id == incoming.id }) {
                var step = group.steps[existingIndex]
                if (step.name ?? "").isEmpty { step.name = incoming.name }
                if (step.summary ?? "").isEmpty { step.summary = incoming.summary }
                if step.callID == nil { step.callID = incoming.callID }
                if step.index == nil { step.index = incoming.index }
                if step.seq == nil { step.seq = incoming.seq }
                if step.resultSeq == nil { step.resultSeq = incoming.resultSeq }
                if !step.canLoadDetail { step.canLoadDetail = incoming.canLoadDetail }
                let currentState = ConversationActivitySupport.normalizedState(step.state)
                if currentState == nil || currentState == "running" {
                    step.state = lateTerminalState(group: group, incoming: incoming.state)
                }
                group.steps[existingIndex] = step
            } else {
                incoming.state = lateTerminalState(group: group, incoming: incoming.state)
                group.steps.append(incoming)
            }
        }
        group.stepCount = max(group.stepCount, group.steps.count)
    }

    internal func beginLiveActivityTurn(turn: Int?) {
        if let turn, isFinishedTurnNumber(turn) { return }
        liveChunkToolCallIDByIndex.removeAll()
        liveChunkActiveToolCallID = nil
        if var existing = rawLiveActivityGroup, turn != nil, existing.turn == turn {
            existing.lifecycleState = "running"
            existing.stayOpen = true
            rawLiveActivityGroup = existing
            bumpActivityRevision()
            return
        }
        // 新 turn 先清掉旧 live 组；没有实际步骤帧时不显示空的“0 步”块（纯文本轮无 live-steps）。
        rawLiveActivityGroup = nil
        bumpActivityRevision()
    }

    internal func finishLiveActivityTurn(kind: String) {
        liveChunkToolCallIDByIndex.removeAll()
        liveChunkActiveToolCallID = nil
        guard var group = rawLiveActivityGroup else { return }
        if group.steps.isEmpty {
            rawLiveActivityGroup = nil
            bumpActivityRevision()
            return
        }
        let canonicalKind = canonicalTerminalKind(kind) ?? (kind == "completed" ? "completed" : "error")
        let completed = canonicalKind == "completed"
        for index in group.steps.indices {
            if ConversationActivitySupport.normalizedState(group.steps[index].state) == "running" {
                group.steps[index].state = completed ? "ok" : "stopped"
            }
        }
        group.lifecycleState = completed ? "completed" : mappedTerminalLifecycleState(canonicalKind)
        group.stayOpen = !completed
        group.stepsTruncated = false
        group.stepsLoadingMore = false
        group.stepsLoadError = nil
        rawLiveActivityGroup = group
        bumpActivityRevision()
    }

    /// live 轮结束后稍等落盘再拉一次权威历史，让过程组随后续历史行持久展示；
    /// 当前 live 组仍保留，期间由同一 ActivityBlock 显示，不切换、不抖动。
    internal func schedulePostTurnHistoryRefresh(delayMilliseconds: Int = 350) {
        diagnosticFlag("refreshScheduled(\(delayMilliseconds)ms)")
        postTurnRefreshTask?.cancel()
        postTurnRefreshTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(delayMilliseconds))
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            await self.refreshRemote()
        }
    }

    internal func clearLiveActivityForNewSendIfNeeded() {
        guard let group = rawLiveActivityGroup, !isSending else { return }
        _ = group
        rawLiveActivityGroup = nil
        liveChunkToolCallIDByIndex.removeAll()
        liveChunkActiveToolCallID = nil
        bumpActivityRevision()
    }

    internal func applyLiveStepsFrame(full: Bool, turn: Int?, rawSteps: [JSONObject]) {
        let effectiveTurn = resolvedLiveTurn(turn)
        if isFinishedLiveTurn(turn) {
            guard var existing = rawLiveActivityGroup,
                  let effectiveTurn,
                  existing.turn == effectiveTurn else { return }
            mergeLateLiveSteps(rawSteps, into: &existing)
            rawLiveActivityGroup = existing
            bumpActivityRevision()
            return
        }
        if !isSending {
            // 重连时服务端先补一份 opening live-steps（不一定再发 turn/start）：仅当 turn 未被收口且确属新轮时进入“生成中”。
            isSending = true
            lastTurnFailed = false
            if turnStartedAt == nil { turnStartedAt = Date() }
            turnEndedAt = nil
        }
        var group: ConversationActivityGroup
        if full {
            group = ConversationActivityGroup(lifecycleState: "running",
                                              stayOpen: true,
                                              turn: effectiveTurn)
        } else if let current = rawLiveActivityGroup,
                  effectiveTurn == nil || current.turn == nil || current.turn == effectiveTurn {
            group = current
            if group.turn == nil { group.turn = effectiveTurn }
        } else {
            group = ConversationActivityGroup(lifecycleState: "running",
                                              stayOpen: true,
                                              turn: effectiveTurn)
        }
        for entry in rawSteps {
            guard let step = makeLiveActivityStep(entry: entry, turn: group.turn) else { continue }
            if let existingIndex = group.steps.firstIndex(where: { $0.id == step.id }) {
                let old = group.steps[existingIndex]
                var merged = step
                if merged.name == nil { merged.name = old.name }
                if merged.summary == nil { merged.summary = old.summary }
                if merged.callID == nil { merged.callID = old.callID }
                if merged.index == nil { merged.index = old.index }
                if merged.state == nil { merged.state = old.state }
                if merged.seq == nil { merged.seq = old.seq }
                if merged.resultSeq == nil { merged.resultSeq = old.resultSeq }
                group.steps[existingIndex] = merged
            } else {
                group.steps.append(step)
            }
        }
        group.stepCount = group.steps.count
        group.stepsTruncated = false
        group.stepsLoadingMore = false
        group.stepsLoadError = nil
        group.lifecycleState = "running"
        group.stayOpen = true
        rawLiveActivityGroup = group
        officialLiveMergeMissingSteps(group)
        bumpActivityRevision()
    }

    private func makeLiveActivityStep(entry: JSONObject, turn: Int?) -> ConversationActivityStep? {
        guard let raw = entry["step"] as? JSONObject else { return nil }
        let key = entry["key"] as? String
        let rawKind = stringValue(raw["kind"]) ?? "tool"
        let kind = rawKind == "think" ? "think" : (rawKind.isEmpty ? "tool" : rawKind)
        var callID = stringValue(raw["callId"])
        if kind == "tool", callID == nil, let key, key.hasPrefix("tool:") {
            let value = String(key.dropFirst(5))
            if !value.isEmpty { callID = value }
        }
        var index = intValue(raw["index"])
        if kind == "think", index == nil, let key, key.hasPrefix("think:") {
            index = Int(key.dropFirst(6))
        }
        let name = stringValue(raw["name"])
        let summary = stringValue(raw["summary"])
        let state = ConversationActivitySupport.normalizedState(stringValue(raw["state"]))
        let seq = intValue(raw["seq"])
        let resultSeq = intValue(raw["resultSeq"])
        let id = ConversationActivityStep.stableID(kind: kind,
                                                    callId: callID,
                                                    turn: turn,
                                                    seq: seq,
                                                    index: index)
        let canLoad: Bool
        if kind == "think" {
            canLoad = index != nil
        } else {
            canLoad = !(callID ?? "").isEmpty
        }
        return ConversationActivityStep(id: id,
                                        kind: kind,
                                        name: name,
                                        summary: summary,
                                        state: state,
                                        callID: callID,
                                        turn: turn,
                                        index: index,
                                        seq: seq,
                                        resultSeq: resultSeq,
                                        canLoadDetail: canLoad)
    }

    internal func applyLiveToolCallDelta(_ chunk: JSONObject, turn: Int?) {
        let chunkIndex = intValue(chunk["index"])
        if let id = stringValue(chunk["id"]) {
            liveChunkActiveToolCallID = id
            if let chunkIndex { liveChunkToolCallIDByIndex[chunkIndex] = id }
        }
        let callID: String?
        if let id = stringValue(chunk["id"]) {
            callID = id
        } else if let chunkIndex, let mapped = liveChunkToolCallIDByIndex[chunkIndex] {
            callID = mapped
        } else {
            callID = liveChunkActiveToolCallID
        }
        guard let callID, !callID.isEmpty else { return }
        let name = stringValue(chunk["name"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = "tool:\(callID)"
        let effectiveTurn = turn ?? rawLiveActivityGroup?.turn ?? streamingDraftTurn
        if isFinishedLiveTurn(turn) {
            // 已收口 turn 的迟到工具身份帧：只补名字/摘要/新步骤，保持完成态，不置 isSending、不写 running。
            guard var group = rawLiveActivityGroup,
                  let effectiveTurn,
                  group.turn == effectiveTurn else { return }
            if let index = group.steps.firstIndex(where: { $0.id == id }) {
                var step = group.steps[index]
                if let name, !name.isEmpty {
                    step.name = name
                    if (step.summary ?? "").isEmpty {
                        let computed = ConversationActivitySupport.toolStepSummary(name: name, rawArgs: nil)
                        if !computed.isEmpty { step.summary = computed }
                    }
                }
                step.canLoadDetail = true
                let currentState = ConversationActivitySupport.normalizedState(step.state)
                if currentState == nil || currentState == "running" {
                    step.state = lateTerminalState(group: group, incoming: step.state)
                }
                group.steps[index] = step
            } else {
                let summary = name.map { ConversationActivitySupport.toolStepSummary(name: $0, rawArgs: nil) }
                group.steps.append(ConversationActivityStep(id: id,
                                                            kind: "tool",
                                                            name: name?.isEmpty == true ? nil : name,
                                                            summary: summary?.isEmpty == true ? nil : summary,
                                                            state: lateTerminalState(group: group, incoming: "running"),
                                                            callID: callID,
                                                            turn: group.turn,
                                                            canLoadDetail: true))
            }
            group.stepCount = max(group.stepCount, group.steps.count)
            rawLiveActivityGroup = group
            bumpActivityRevision()
            return
        }
        if !isSending {
            isSending = true
            lastTurnFailed = false
            if turnStartedAt == nil { turnStartedAt = Date() }
            turnEndedAt = nil
        }
        var group: ConversationActivityGroup
        if let current = rawLiveActivityGroup,
           effectiveTurn == nil || current.turn == nil || current.turn == effectiveTurn {
            group = current
        } else {
            group = ConversationActivityGroup(lifecycleState: "running",
                                              stayOpen: true,
                                              turn: effectiveTurn)
        }
        if group.turn == nil { group.turn = effectiveTurn }
        if let index = group.steps.firstIndex(where: { $0.id == id }) {
            if let name, !name.isEmpty {
                group.steps[index].name = name
                if group.steps[index].summary == nil {
                    let computed = ConversationActivitySupport.toolStepSummary(name: name, rawArgs: nil)
                    group.steps[index].summary = computed.isEmpty ? nil : computed
                }
                group.steps[index].canLoadDetail = true
            }
            let currentState = ConversationActivitySupport.normalizedState(group.steps[index].state)
            if currentState != "ok", !ConversationActivitySupport.isFailureState(currentState) {
                group.steps[index].state = "running"
            }
        } else {
            let summary = name.map { ConversationActivitySupport.toolStepSummary(name: $0, rawArgs: nil) }
            group.steps.append(ConversationActivityStep(id: id,
                                                        kind: "tool",
                                                        name: name?.isEmpty == true ? nil : name,
                                                        summary: summary?.isEmpty == true ? nil : summary,
                                                        state: "running",
                                                        callID: callID,
                                                        turn: group.turn,
                                                        canLoadDetail: true))
        }
        group.stepCount = group.steps.count
        group.lifecycleState = "running"
        group.stayOpen = true
        rawLiveActivityGroup = group
        bumpActivityRevision()
    }

    internal func applyLiveToolResult(_ data: JSONObject) {
        officialLiveApplyToolResult(data)
        guard var group = rawLiveActivityGroup
                ?? (isSending ? ConversationActivityGroup(lifecycleState: "running",
                                                          stayOpen: true,
                                                          turn: streamingDraftTurn) : nil) else { return }
        let message = data["message"] as? JSONObject ?? [:]
        let source = message["source"] as? JSONObject ?? data["source"] as? JSONObject
        guard let callID = stringValue(data["callId"])
                ?? stringValue(data["toolCallId"])
                ?? stringValue(message["toolCallId"])
                ?? stringValue(source?["callId"]), !callID.isEmpty else { return }
        var state = "ok"
        if let rawError = data["error"], !(rawError is NSNull) {
            let code = (rawError as? JSONObject)?["code"] as? String
            state = (code == "stopped" || code == "aborted" || code == "cancelled") ? "stopped" : "error"
        } else if (message["isError"] as? Bool) == true {
            state = "error"
        }
        let id = "tool:\(callID)"
        let eventTurn = intValue(data["turn"])
        if let eventTurn, isFinishedTurnNumber(eventTurn) {
            // 已收口轮迟到的结果：只更新同轮已存在步骤的状态，不追加到新轮、不复活 running/isSending。
            guard var existing = rawLiveActivityGroup, existing.turn == eventTurn else { return }
            if let index = existing.steps.firstIndex(where: { $0.id == id }) {
                existing.steps[index].state = state
                rawLiveActivityGroup = existing
                bumpActivityRevision()
            }
            return
        }
        if let index = group.steps.firstIndex(where: { $0.id == id }) {
            group.steps[index].state = state
        } else if isSending || ConversationActivitySupport.normalizedState(group.lifecycleState) == "running" {
            group.steps.append(ConversationActivityStep(id: id,
                                                        kind: "tool",
                                                        state: state,
                                                        callID: callID,
                                                        turn: group.turn,
                                                        canLoadDetail: true))
            group.stepCount = group.steps.count
        } else {
            return
        }
        rawLiveActivityGroup = group
        bumpActivityRevision()
    }

    // MARK: - 事件字段解析与 overlay 合并辅助

    internal func numberValue(_ value: Any?) -> Double? {
        if let number = value as? NSNumber {
            let double = number.doubleValue
            return double.isFinite ? double : nil
        }
        if let text = value as? String { return Double(text) }
        return nil
    }

    internal func intValue(_ value: Any?) -> Int? {
        guard let number = numberValue(value), number.isFinite else { return nil }
        let rounded = number.rounded()
        guard abs(number - rounded) < 0.0001, rounded >= Double(Int.min), rounded < 9_223_372_036_854_775_808.0 else { return nil }
        return Int(rounded)
    }

    internal func stringValue(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        return text
    }

    /// 从插件 `question/requested` 的 `questions` 数组解析提问卡；容错：`id`/`question` 必填，缺项整题丢弃。
    /// 只保留插件转发的作答/展示字段；`intent.display` 按 zh-Hans 优先取题面/说明。
    internal func parseQuestionItems(_ raw: Any?) -> [UserQuestionItem] {
        guard let entries = raw as? [Any] else { return [] }
        var items: [UserQuestionItem] = []
        for entry in entries {
            guard let object = entry as? JSONObject,
                  let id = stringValue(object["id"]), !id.isEmpty,
                  let question = stringValue(object["question"]), !question.isEmpty else { continue }

            let rawOptions = object["options"] as? [Any] ?? []
            var options: [UserQuestionOption] = []
            for rawOption in rawOptions {
                guard let option = rawOption as? JSONObject,
                      let label = stringValue(option["label"]), !label.isEmpty else { continue }
                options.append(UserQuestionOption(label: label, description: stringValue(option["description"])))
            }

            var links: [String] = []
            if let rawLinks = object["links"] as? [Any] {
                for rawLink in rawLinks {
                    let text: String?
                    if let link = rawLink as? String {
                        text = stringValue(link)
                    } else if let link = rawLink as? JSONObject {
                        text = stringValue(link["displayText"])
                            ?? stringValue(link["text"])
                            ?? stringValue(link["label"])
                            ?? stringValue(link["url"])
                            ?? stringValue(link["href"])
                    } else {
                        text = nil
                    }
                    if let text, !text.isEmpty { links.append(text) }
                }
            }

            var intentKind: String?
            var approveLabel: String?
            var rejectLabel: String?
            var displayQuestion: String?
            var displayDetail: String?
            if let intent = object["intent"] as? JSONObject {
                intentKind = stringValue(intent["kind"])
                approveLabel = stringValue(intent["approve"])
                rejectLabel = stringValue(intent["reject"])
                if let display = intent["display"] as? JSONObject {
                    displayQuestion = pickDisplayText(display["question"])
                    displayDetail = pickDisplayText(display["detail"])
                }
            }

            items.append(UserQuestionItem(
                id: id,
                question: question,
                header: stringValue(object["header"]),
                detail: stringValue(object["detail"]),
                detailFormat: stringValue(object["detailFormat"]),
                links: links,
                options: options,
                multiSelect: ConversationActivitySupport.boolValue(object["multiSelect"]) ?? false,
                intentKind: intentKind,
                approveLabel: approveLabel,
                rejectLabel: rejectLabel,
                displayQuestion: displayQuestion,
                displayDetail: displayDetail
            ))
        }
        return items
    }

    /// 多语言文案表取值：zh-Hans 优先，其次 zh / en，再退到第一个非空字符串值。
    private func pickDisplayText(_ raw: Any?) -> String? {
        guard let table = raw as? JSONObject else { return stringValue(raw) }
        for key in ["zh-Hans", "zh-Hans-CN", "zh", "en"] {
            if let text = stringValue(table[key]), !text.isEmpty { return text }
        }
        for value in table.values {
            if let text = stringValue(value), !text.isEmpty { return text }
        }
        return nil
    }

    internal func textFromBlocks(_ value: Any?) -> String {
        if let text = value as? String { return text }
        guard let blocks = value as? [Any] else { return "" }
        var parts: [String] = []
        for case let block as JSONObject in blocks {
            guard (block["type"] as? String) == "text",
                  let text = block["text"] as? String, !text.isEmpty else { continue }
            parts.append(text)
        }
        return parts.joined(separator: "\n")
    }

    internal func userVisibleText(_ value: Any?) -> String {
        let text = textFromBlocks(value)
        guard text.contains("\u{2063}") else { return text }
        return text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !String($0).hasPrefix("\u{2063}") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .newlines)
    }

    internal func usageTotal(_ value: Any?) -> Int {
        guard let usage = value as? JSONObject else { return 0 }
        let input = intValue(usage["inputTokens"]) ?? intValue(usage["uncachedInputTokens"]) ?? 0
        let output = intValue(usage["outputTokens"]) ?? 0
        let cacheRead = intValue(usage["cacheReadTokens"]) ?? 0
        let cacheWrite = intValue(usage["cacheWriteTokens"]) ?? 0
        return input + output + cacheRead + cacheWrite
    }

    internal func normalizedClientMessageID(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if value.hasPrefix("mobile:") { value.removeFirst("mobile:".count) }
        return value.isEmpty ? nil : value
    }

    internal func clientMessageIdentity(message: JSONObject, source: JSONObject?) -> String? {
        if let id = normalizedClientMessageID(stringValue(message["clientMessageId"])) { return id }
        if let id = normalizedClientMessageID(stringValue(source?["clientMessageId"])) { return id }
        if let rpc = stringValue(source?["rpcId"]), rpc.hasPrefix("mobile:") {
            return normalizedClientMessageID(rpc)
        }
        if let rpc = stringValue(message["rpcId"]), rpc.hasPrefix("mobile:") {
            return normalizedClientMessageID(rpc)
        }
        return nil
    }

    internal func finalMessageID(seq: Int?, rawID: String?, preferDraft: Bool) -> UUID {
        if let seq, let existing = seqMessageIDs[seq] { return existing }
        var chosen: UUID?
        if preferDraft, seq == nil, let rawID, !rawID.isEmpty {
            // 无 seq 的 assistant/message 不能用事件 seq 被历史接管；直接用 rawID 稳定身份供历史去重。
            chosen = stableMessageID(for: rawID)
        } else if preferDraft, let draft = streamingDraftMessageID {
            chosen = draft
        } else if let rawID, !rawID.isEmpty {
            chosen = stableMessageID(for: rawID)
        } else if let seq {
            chosen = stableMessageID(for: "remote-live-seq:\(seq)")
        }
        let id = chosen ?? UUID()
        if let seq { seqMessageIDs[seq] = id }
        return id
    }

    internal func upsertLiveMessage(_ message: ChatMessage, seq: Int?) {
        if let seq {
            if let index = liveMessages.firstIndex(where: { $0.sourceSeq == seq }) {
                liveMessages[index] = message
            } else {
                liveMessages.append(message)
                liveMessages.sort { lhs, rhs in
                    switch (lhs.sourceSeq, rhs.sourceSeq) {
                    case let (left?, right?): return left < right
                    case (_?, nil): return true
                    case (nil, _?): return false
                    default: return false
                    }
                }
            }
        } else if let index = liveMessages.firstIndex(where: { $0.id == message.id }) {
            liveMessages[index] = message
        } else {
            liveMessages.append(message)
        }
    }

    /// 远程实时轮：只有 turn/end 收口后的最后一条助手消息是尾行；中间进度回复保持 false。
    internal func markLiveTurnTail(turn: Int?, at time: Date) {
        let candidates = liveMessages.indices.filter { index in
            liveMessages[index].role == .assistant
                && (turn == nil || liveMessages[index].turn == turn)
        }
        guard let index = candidates.last else { return }
        liveMessages[index].isTurnTail = true
        if liveMessages[index].footer == nil {
            liveMessages[index].footer = TurnUsageFooter(totalTokens: 0, time: time)
        }
    }

    internal func reconcileOptimisticWithHistory() {
        guard !optimisticSends.isEmpty else { return }
        var confirmed = Set<String>()
        for item in history.items where item.role == "user" {
            if let cid = normalizedClientMessageID(item.clientMessageId) {
                confirmed.insert(cid)
            }
        }
        guard !confirmed.isEmpty else { return }
        let before = optimisticSends.count
        optimisticSends.removeAll { confirmed.contains($0.clientMessageId) }
        guard optimisticSends.count != before else { return }
        if let active = activeSendClientMessageID,
           confirmed.contains(active),
           !optimisticSends.contains(where: { $0.clientMessageId == active }) {
            settleActiveSend(clientMessageId: active, accepted: true)
        }
        if let retry = pendingRetry, confirmed.contains(retry.clientMessageId) {
            pendingRetry = nil
        }
    }


}
