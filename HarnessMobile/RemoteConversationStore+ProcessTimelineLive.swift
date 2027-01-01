import Foundation
import SwiftUI

@MainActor
extension RemoteConversationStore {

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

}
