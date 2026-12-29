import Foundation
import Combine
import SwiftUI
import UIKit

@MainActor
extension ConversationStore {

    func loadMoreActivitySteps(for group: ConversationActivityGroup) async {
        // 本机历史事件窗口已折出完整步骤与详情，无远程补页端点。
    }

    func loadActivityStepDetail(_ step: ConversationActivityStep, turn: Int?) async {
        // 本机详情随事件内联，无需远程懒加载。
    }

    internal func saveProcessGroup(_ group: ConversationActivityGroup, turn: Int) {
        var updated = processGroupsByTurn
        updated[turn] = group
        processGroupsByTurn = updated
    }

    internal func ingestProcessEvent(_ event: JSONObject) {
        let type = event["type"] as? String ?? ""
        let data = event["data"] as? JSONObject ?? [:]
        switch type {
        case "turn/start":
            ingestProcessTurnStart(data)
        case "assistant/message":
            ingestProcessAssistantMessage(data, seq: Self.eventSeq(event))
        case "tool/call":
            ingestProcessToolCall(data, seq: Self.eventSeq(event))
        case "tool/result":
            ingestProcessToolResult(data, seq: Self.eventSeq(event))
        case "turn/end":
            ingestProcessTurnEnd(data)
        default:
            break
        }
    }

    private func ingestProcessTurnStart(_ data: JSONObject) {
        guard let turn = ConversationActivitySupport.intValue(data["turn"]) else { return }
        activeProcessTurn = turn
        officialLiveOrderByStepID.removeAll()
        officialLiveOrderByReplyID.removeAll()
        officialLiveOrderCounter = 0
        liveThinkStepIDsByBlockIndex.removeAll()
        liveThinkRawByID.removeAll()
        liveChunkToolCallIDByIndex.removeAll()
        liveChunkActiveToolCallID = nil
        saveProcessGroup(ConversationActivityGroup(lifecycleState: "running", stayOpen: true, turn: turn),
                         turn: turn)
    }

    private func ingestProcessAssistantMessage(_ data: JSONObject, seq: Int?) {
        let turn = ConversationActivitySupport.intValue(data["turn"]) ?? activeProcessTurn
        guard let turn else { return }
        activeProcessTurn = turn
        let message = data["message"] as? JSONObject ?? [:]
        let rawBlocks = message["content"] as? [Any] ?? []
        var group = processGroupsByTurn[turn]
            ?? ConversationActivityGroup(lifecycleState: isSending ? "running" : nil,
                                         stayOpen: isSending,
                                         turn: turn)
        group.turn = turn
        var handledThinkIndices = Set<Int>()

        for (blockOffset, rawBlock) in rawBlocks.enumerated() {
            guard let block = rawBlock as? JSONObject else { continue }
            let blockType = block["type"] as? String ?? ""
            if blockType == "reasoning" || blockType == "thinking" {
                let blockIndex = ConversationActivitySupport.intValue(block["index"]) ?? blockOffset
                handledThinkIndices.insert(blockIndex)
                let rawText = block["text"] as? String ?? ""
                let cleaned = ConversationActivitySupport.reasoningText(rawText)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let liveID = liveThinkStepIDsByBlockIndex[blockIndex]
                if cleaned.isEmpty {
                    if let liveID, let index = group.steps.firstIndex(where: { $0.id == liveID }) {
                        group.steps.remove(at: index)
                    }
                    if let liveID {
                        liveThinkStepIDsByBlockIndex.removeValue(forKey: blockIndex)
                        liveThinkRawByID.removeValue(forKey: liveID)
                    }
                    continue
                }
                let finalID = ConversationActivityStep.stableID(kind: "think",
                                                                 callId: nil,
                                                                 turn: turn,
                                                                 seq: seq,
                                                                 index: blockIndex)
                let step = ConversationActivityStep(id: finalID,
                                                    kind: "think",
                                                    summary: ConversationActivitySupport.reasoningSummary(cleaned),
                                                    state: "ok",
                                                    turn: turn,
                                                    index: blockIndex,
                                                    seq: seq,
                                                    detailAvailable: true,
                                                    reasoningText: cleaned)
                if let liveID, let index = group.steps.firstIndex(where: { $0.id == liveID }) {
                    group.steps[index] = step
                    liveThinkStepIDsByBlockIndex.removeValue(forKey: blockIndex)
                    liveThinkRawByID.removeValue(forKey: liveID)
                } else if let index = group.steps.firstIndex(where: { $0.id == finalID }) {
                    group.steps[index] = step
                } else {
                    group.steps.append(step)
                }
            } else if blockType == "tool-call" {
                let name = ConversationActivitySupport.stringValue(block["name"])
                if name?.lowercased() == "ask_user_question" { continue }
                let rawCallID = ConversationActivitySupport.stringValue(block["id"])
                    ?? ConversationActivitySupport.stringValue(block["callId"])
                    ?? ""
                let rawArgs = ConversationActivitySupport.rawArgumentsString(block["arguments"]) ?? ""
                upsertLocalToolStep(group: &group,
                                    turn: turn,
                                    seq: seq,
                                    index: blockOffset,
                                    callId: rawCallID,
                                    name: name,
                                    argsRaw: rawArgs,
                                    stateHint: nil)
            }
        }

        // 已流式收到但最终 content 未列出的思考块：用累积正文落定，避免孤儿占位。
        let leftovers = liveThinkStepIDsByBlockIndex.filter { !handledThinkIndices.contains($0.key) }
        for (blockIndex, liveID) in leftovers {
            let raw = liveThinkRawByID[liveID] ?? ""
            let cleaned = ConversationActivitySupport.reasoningText(raw)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.isEmpty {
                if let index = group.steps.firstIndex(where: { $0.id == liveID }) {
                    group.steps.remove(at: index)
                }
            } else {
                let finalID = ConversationActivityStep.stableID(kind: "think",
                                                                 callId: nil,
                                                                 turn: turn,
                                                                 seq: seq,
                                                                 index: blockIndex)
                let step = ConversationActivityStep(id: finalID,
                                                    kind: "think",
                                                    summary: ConversationActivitySupport.reasoningSummary(cleaned),
                                                    state: "ok",
                                                    turn: turn,
                                                    index: blockIndex,
                                                    seq: seq,
                                                    detailAvailable: true,
                                                    reasoningText: cleaned)
                if let index = group.steps.firstIndex(where: { $0.id == liveID }) {
                    group.steps[index] = step
                } else {
                    group.steps.append(step)
                }
            }
            liveThinkStepIDsByBlockIndex.removeValue(forKey: blockIndex)
            liveThinkRawByID.removeValue(forKey: liveID)
        }
        liveChunkToolCallIDByIndex.removeAll()
        liveChunkActiveToolCallID = nil
        group.stepCount = group.steps.count
        if isSending, activeProcessTurn == turn, group.lifecycleState == nil {
            group.lifecycleState = "running"
            group.stayOpen = true
        }
        saveProcessGroup(group, turn: turn)
        applyPresentedFiles(turn: turn)
    }

    private func ingestProcessToolCall(_ data: JSONObject, seq: Int?) {
        let turn = ConversationActivitySupport.intValue(data["turn"]) ?? activeProcessTurn
        guard let turn else { return }
        activeProcessTurn = turn
        let callID = ConversationActivitySupport.stringValue(data["callId"]) ?? ""
        let name = ConversationActivitySupport.stringValue(data["name"])
        if name?.lowercased() == "ask_user_question" { return }
        let rawArgs = ConversationActivitySupport.rawArgumentsString(data["arguments"])
            ?? (data["arguments"] as? String)
            ?? ""
        let stepNumber = ConversationActivitySupport.intValue(data["step"])
        var group = processGroupsByTurn[turn]
            ?? ConversationActivityGroup(lifecycleState: isSending ? "running" : nil,
                                         stayOpen: isSending,
                                         turn: turn)
        upsertLocalToolStep(group: &group,
                            turn: turn,
                            seq: seq,
                            index: stepNumber,
                            callId: callID,
                            name: name,
                            argsRaw: rawArgs,
                            stateHint: nil)
        group.stepCount = group.steps.count
        saveProcessGroup(group, turn: turn)
    }

    private func ingestProcessToolResult(_ data: JSONObject, seq: Int?) {
        let message = data["message"] as? JSONObject ?? [:]
        let source = message["source"] as? JSONObject ?? data["source"] as? JSONObject
        let rawCallID = ConversationActivitySupport.stringValue(data["callId"])
            ?? ConversationActivitySupport.stringValue(data["toolCallId"])
            ?? ConversationActivitySupport.stringValue(message["toolCallId"])
            ?? ConversationActivitySupport.stringValue(source?["callId"])
            ?? ""
        guard !rawCallID.isEmpty else { return }
        let turn = ConversationActivitySupport.intValue(data["turn"]) ?? activeProcessTurn
        guard let turn else { return }
        activeProcessTurn = turn
        let knownName = toolCalls[rawCallID]?.name
        if knownName?.lowercased() == "ask_user_question" { return }
        let rawName = ConversationActivitySupport.stringValue(data["name"]) ?? knownName
        if rawName?.lowercased() == "ask_user_question" { return }

        var group = processGroupsByTurn[turn]
            ?? ConversationActivityGroup(lifecycleState: isSending ? "running" : nil,
                                         stayOpen: isSending,
                                         turn: turn)
        let id = "tool:\(rawCallID)"
        let stepIndex = group.steps.firstIndex(where: { $0.id == id })
            ?? group.steps.firstIndex(where: { $0.kind.lowercased() != "think" && $0.callID == rawCallID })
        let errorRaw = data["error"]
        let errorText = ConversationActivitySupport.errorText(errorRaw)
        let errorCode = (errorRaw as? JSONObject)?["code"] as? String
        let isError = (ConversationActivitySupport.boolValue(message["isError"]) ?? false)
            || (errorRaw != nil && !(errorRaw is NSNull))
        let state: String
        if isError {
            let normalizedCode = (errorCode ?? "").lowercased()
            state = ["stopped", "aborted", "cancelled", "canceled"].contains(normalizedCode) ? "stopped" : "error"
        } else {
            state = "ok"
        }
        let outputRaw = toolResultOutput(message["content"])
        let meta = data["meta"] as? JSONObject
        let diffs = ConversationFileDiff.parseList(meta?["diffs"], idPrefix: "local-\(rawCallID)-")

        if let stepIndex {
            var step = group.steps[stepIndex]
            if let rawName, !rawName.isEmpty {
                step.name = rawName
                let computed = ConversationActivitySupport.toolStepSummary(name: rawName, rawArgs: step.argsRaw)
                if !computed.isEmpty { step.summary = computed }
            }
            step.state = state
            step.resultSeq = seq
            step.detailAvailable = true
            step.canLoadDetail = false
            if let outputRaw { step.output = outputRaw }
            if let errorText { step.errorText = errorText }
            if !diffs.isEmpty { step.diffs = diffs }
            group.steps[stepIndex] = step
        } else {
            let summary = ConversationActivitySupport.toolStepSummary(name: rawName, rawArgs: nil)
            let step = ConversationActivityStep(id: id,
                                                kind: "tool",
                                                name: rawName,
                                                summary: summary.isEmpty ? nil : summary,
                                                state: state,
                                                callID: rawCallID,
                                                turn: turn,
                                                seq: nil,
                                                resultSeq: seq,
                                                detailAvailable: true,
                                                output: outputRaw,
                                                errorText: errorText,
                                                diffs: diffs)
            group.steps.append(step)
        }
        group.stepCount = group.steps.count
        saveProcessGroup(group, turn: turn)
    }

    private func ingestProcessTurnEnd(_ data: JSONObject) {
        let turn = ConversationActivitySupport.intValue(data["turn"]) ?? activeProcessTurn
        guard let turn else { return }
        activeProcessTurn = turn
        guard var group = processGroupsByTurn[turn] else { return }
        let reason = data["reason"] as? JSONObject
        let kind = ConversationActivitySupport.stringValue(reason?["kind"]) ?? "completed"
        let completed = kind == "completed"
        for index in group.steps.indices {
            let state = ConversationActivitySupport.normalizedState(group.steps[index].state)
            if state == "running" || state == nil {
                group.steps[index].state = completed ? "ok" : "stopped"
            }
        }
        group.lifecycleState = completed ? "completed"
            : (ConversationActivitySupport.isFailureState(kind) ? kind : "error")
        group.stayOpen = !completed
        group.stepCount = group.steps.count
        liveThinkStepIDsByBlockIndex.removeAll()
        liveThinkRawByID.removeAll()
        liveChunkToolCallIDByIndex.removeAll()
        liveChunkActiveToolCallID = nil
        saveProcessGroup(group, turn: turn)
        applyPresentedFiles(turn: turn)
    }

    private func upsertLocalToolStep(group: inout ConversationActivityGroup,
                                     turn: Int,
                                     seq: Int?,
                                     index: Int?,
                                     callId: String,
                                     name: String?,
                                     argsRaw: String?,
                                     stateHint: String?) {
        let normalizedCallID = callId.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = ConversationActivityStep.stableID(kind: "tool",
                                                    callId: normalizedCallID.isEmpty ? nil : normalizedCallID,
                                                    turn: turn,
                                                    seq: seq,
                                                    index: index)
        let existingIndex = group.steps.firstIndex(where: { $0.id == id })
            ?? (normalizedCallID.isEmpty ? nil : group.steps.firstIndex(where: { $0.callID == normalizedCallID }))
        if let existingIndex {
            var step = group.steps[existingIndex]
            var summaryNeedsUpdate = false
            if let name, !name.isEmpty, step.name != name {
                step.name = name
                summaryNeedsUpdate = true
            }
            if let argsRaw, !argsRaw.isEmpty, step.argsRaw != argsRaw {
                step.argsRaw = argsRaw
                summaryNeedsUpdate = true
            }
            if step.summary?.isEmpty ?? true { summaryNeedsUpdate = true }
            if summaryNeedsUpdate, let currentName = step.name, !currentName.isEmpty {
                let computed = ConversationActivitySupport.toolStepSummary(name: currentName, rawArgs: step.argsRaw)
                if !computed.isEmpty { step.summary = computed }
            }
            if step.callID == nil, !normalizedCallID.isEmpty { step.callID = normalizedCallID }
            if step.index == nil, let index { step.index = index }
            if step.seq == nil, let seq { step.seq = seq }
            step.detailAvailable = true
            step.canLoadDetail = false
            let currentState = ConversationActivitySupport.normalizedState(step.state)
            if let stateHint {
                if currentState == nil || currentState == "running" { step.state = stateHint }
            } else if step.state == nil {
                step.state = "running"
            }
            group.steps[existingIndex] = step
        } else {
            let computed = ConversationActivitySupport.toolStepSummary(name: name, rawArgs: argsRaw)
            let step = ConversationActivityStep(id: id,
                                                kind: "tool",
                                                name: name?.isEmpty == true ? nil : name,
                                                summary: computed.isEmpty ? nil : computed,
                                                state: stateHint ?? "running",
                                                callID: normalizedCallID.isEmpty ? nil : normalizedCallID,
                                                turn: turn,
                                                index: index,
                                                seq: seq,
                                                detailAvailable: true,
                                                argsRaw: argsRaw?.isEmpty == true ? nil : argsRaw)
            group.steps.append(step)
        }
    }

    private func toolResultOutput(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if let text = value as? String {
            return text.isEmpty ? nil : text
        }
        guard let blocks = value as? [JSONObject] else { return nil }
        var pieces: [String] = []
        for block in blocks {
            if let text = block["text"] as? String, !text.isEmpty {
                pieces.append(text)
            } else if let nested = block["content"] as? [JSONObject] {
                let text = nested.compactMap { $0["text"] as? String }.joined()
                if !text.isEmpty { pieces.append(text) }
            }
        }
        return pieces.isEmpty ? nil : pieces.joined()
    }

    internal func ingestLiveReasoningDelta(_ delta: String, blockIndex: Int) {
        let turn = activeProcessTurn ?? processGroupsByTurn.keys.max() ?? 0
        if activeProcessTurn == nil { activeProcessTurn = turn }
        let id: String
        if let existing = liveThinkStepIDsByBlockIndex[blockIndex] {
            id = existing
        } else {
            id = ConversationActivityStep.stableID(kind: "think",
                                                    callId: nil,
                                                    turn: turn,
                                                    seq: nil,
                                                    index: blockIndex)
            liveThinkStepIDsByBlockIndex[blockIndex] = id
        }
        let raw = (liveThinkRawByID[id] ?? "") + delta
        liveThinkRawByID[id] = raw
        let cleaned = ConversationActivitySupport.reasoningText(raw)
        let summary = ConversationActivitySupport.reasoningSummary(raw)
        var group = processGroupsByTurn[turn]
            ?? ConversationActivityGroup(lifecycleState: "running", stayOpen: true, turn: turn)
        if let index = group.steps.firstIndex(where: { $0.id == id }) {
            group.steps[index].reasoningText = cleaned
            group.steps[index].summary = summary.isEmpty ? nil : summary
            group.steps[index].state = "running"
            group.steps[index].detailAvailable = true
            group.steps[index].index = blockIndex
        } else {
            group.steps.append(ConversationActivityStep(id: id,
                                                        kind: "think",
                                                        summary: summary.isEmpty ? nil : summary,
                                                        state: "running",
                                                        turn: turn,
                                                        index: blockIndex,
                                                        detailAvailable: true,
                                                        reasoningText: cleaned,
                                                        live: true))
        }
        group.stepCount = group.steps.count
        group.lifecycleState = "running"
        group.stayOpen = true
        saveProcessGroup(group, turn: turn)
    }

    internal func ingestLiveToolCallDelta(_ chunk: JSONObject) {
        let chunkIndex = ConversationActivitySupport.intValue(chunk["index"])
        let explicitID = ConversationActivitySupport.stringValue(chunk["id"])
        if let explicitID, !explicitID.isEmpty {
            liveChunkActiveToolCallID = explicitID
            if let chunkIndex { liveChunkToolCallIDByIndex[chunkIndex] = explicitID }
        }
        let mappedID = chunkIndex.flatMap { liveChunkToolCallIDByIndex[$0] }
        let callID: String?
        if let explicitID, !explicitID.isEmpty {
            callID = explicitID
        } else if let mappedID, !mappedID.isEmpty {
            callID = mappedID
        } else if let active = liveChunkActiveToolCallID, !active.isEmpty {
            callID = active
        } else {
            callID = nil
        }
        guard let callID else { return }
        let turn = activeProcessTurn ?? processGroupsByTurn.keys.max() ?? 0
        if activeProcessTurn == nil { activeProcessTurn = turn }
        let name = ConversationActivitySupport.stringValue(chunk["name"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let argsDelta = ConversationActivitySupport.stringValue(chunk["argumentsDelta"])
            ?? ConversationActivitySupport.stringValue(chunk["arguments"])
        var group = processGroupsByTurn[turn]
            ?? ConversationActivityGroup(lifecycleState: "running", stayOpen: true, turn: turn)
        let id = "tool:\(callID)"
        if let index = group.steps.firstIndex(where: { $0.id == id }) {
            var step = group.steps[index]
            var summaryNeedsUpdate = false
            if let name, !name.isEmpty, step.name != name {
                step.name = name
                summaryNeedsUpdate = true
            }
            if let argsDelta, !argsDelta.isEmpty {
                step.argsRaw = (step.argsRaw ?? "") + argsDelta
                summaryNeedsUpdate = true
            }
            if summaryNeedsUpdate, let currentName = step.name, !currentName.isEmpty {
                let computed = ConversationActivitySupport.toolStepSummary(name: currentName, rawArgs: step.argsRaw)
                if !computed.isEmpty { step.summary = computed }
            }
            let currentState = ConversationActivitySupport.normalizedState(step.state)
            if currentState != "ok", !ConversationActivitySupport.isFailureState(currentState) {
                step.state = "running"
            }
            step.detailAvailable = true
            step.canLoadDetail = false
            group.steps[index] = step
        } else {
            let computed = ConversationActivitySupport.toolStepSummary(name: name, rawArgs: argsDelta)
            group.steps.append(ConversationActivityStep(id: id,
                                                        kind: "tool",
                                                        name: name?.isEmpty == true ? nil : name,
                                                        summary: computed.isEmpty ? nil : computed,
                                                        state: "running",
                                                        callID: callID,
                                                        turn: turn,
                                                        detailAvailable: true,
                                                        argsRaw: argsDelta?.isEmpty == true ? nil : argsDelta))
        }
        group.stepCount = group.steps.count
        group.lifecycleState = "running"
        group.stayOpen = true
        saveProcessGroup(group, turn: turn)
    }


}
