import Foundation
import Combine
import SwiftUI
import UIKit

@MainActor
extension ConversationStore {

    // MARK: - 官方过程时间线（本机 raw 事件严格按原 content 顺序）

    private func officialEventDate(_ event: JSONObject) -> Date? {
        guard let number = event["time"] as? NSNumber, number.doubleValue.isFinite else { return nil }
        let value = number.doubleValue
        return Date(timeIntervalSince1970: value > 100_000_000_000 ? value / 1000 : value)
    }

    private func officialRawArguments(_ raw: Any?) -> String? {
        if let text = raw as? String { return text.isEmpty ? nil : text }
        guard let raw, JSONSerialization.isValidJSONObject(raw),
              let data = try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys]),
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

    private func buildOfficialFlowFromHistory(turn targetTurn: Int) -> OfficialTurnFlow? {
        // P0-4：只扫本 turn 的事件桶（写入处按有效 turn 增量维护）。稳定排序与过滤可交换：
        // 桶内按 seq 稳定排序 == 全量稳定排序后过滤本 turn，逐事件语义与原实现一致；
        // 桶内 currentTurn 只会是 targetTurn（无 turn 事件必跟随本桶内的 turn/start），与原全量扫描等价。
        let events = (historyEventsByTurn[targetTurn] ?? []).sorted {
            (Self.eventSeq($0) ?? Int.max) < (Self.eventSeq($1) ?? Int.max)
        }
        var timeline = OfficialTurnTimeline(turn: targetTurn, startedAt: nil, endedAt: nil,
                                            terminalKind: nil, isOpen: false, entries: [],
                                            hasInterleavedInput: false, degradationNotes: [])
        var discovered = false
        var currentTurn: Int?
        var toolIndexByCallID: [String: Int] = [:]
        var retryIndexByID: [String: Int] = [:]
        var replyMeta: [(messageID: String, hasToolCall: Bool, index: Int)] = []
        var lastStep: Int?
        var terminalKind: String?
        var terminalErrorCode: String?
        var terminalErrorMessage: String?

        func appendTool(_ step: ConversationActivityStep, startedAt: Date?) {
            let callKey = step.callID?.isEmpty == false ? step.callID! : step.id
            if let existing = toolIndexByCallID[callKey],
               case .tool(var record) = timeline.entries[existing] {
                record.step.name = step.name ?? record.step.name
                record.step.argsRaw = step.argsRaw ?? record.step.argsRaw
                record.step.output = step.output ?? record.step.output
                record.step.errorText = step.errorText ?? record.step.errorText
                record.step.state = step.state ?? record.step.state
                record.step.resultSeq = step.resultSeq ?? record.step.resultSeq
                record.step.diffs = step.diffs.isEmpty ? record.step.diffs : step.diffs
                record.step.summary = OfficialToolDetail.summary(toolName: record.step.name, rawArgs: record.step.argsRaw)
                    ?? record.step.summary
                record.step.detailAvailable = record.step.argsRaw != nil || record.step.output != nil
                record.startedAt = record.startedAt ?? startedAt
                timeline.entries[existing] = .tool(record)
            } else {
                toolIndexByCallID[callKey] = timeline.entries.count
                timeline.entries.append(.tool(OfficialToolRecord(step: step, startedAt: startedAt,
                                                                 order: timeline.entries.count)))
            }
        }

        for event in events {
            let type = event["type"] as? String ?? ""
            let data = event["data"] as? JSONObject ?? [:]
            let seq = Self.eventSeq(event)
            let eventTurn = (data["turn"] as? NSNumber)?.intValue
            if type == "turn/start", let eventTurn { currentTurn = eventTurn }

            switch type {
            case "turn/start":
                guard eventTurn == targetTurn else { continue }
                discovered = true
                timeline.turn = targetTurn
                timeline.startedAt = timeline.startedAt ?? officialEventDate(event)
                timeline.isOpen = true
            case "turn/end":
                guard (eventTurn ?? currentTurn) == targetTurn else { continue }
                discovered = true
                timeline.turn = targetTurn
                timeline.endedAt = officialEventDate(event)
                let reason = data["reason"] as? JSONObject
                let kind = reason?["kind"] as? String ?? "completed"
                terminalKind = kind
                timeline.terminalKind = kind
                timeline.isOpen = false
                let error = reason?["error"] as? JSONObject
                terminalErrorCode = error?["code"] as? String
                terminalErrorMessage = error?["message"] as? String
            case "step/start", "step/end":
                guard (eventTurn ?? currentTurn) == targetTurn else { continue }
                if let step = (data["step"] as? NSNumber)?.intValue { lastStep = max(lastStep ?? step, step) }
                if type == "step/end", let step = (data["step"] as? NSNumber)?.intValue {
                    for index in timeline.entries.indices {
                        guard case .retry(var chain) = timeline.entries[index],
                              chain.phase == .scheduled, chain.step == step else { continue }
                        chain.phase = .cancelled
                        chain.updatedAt = officialEventDate(event)
                        timeline.entries[index] = .retry(chain)
                    }
                }
            case "llm/retry", "llm/retry-started":
                guard (eventTurn ?? currentTurn) == targetTurn else { continue }
                let retryData = (data["retry"] as? JSONObject) ?? data
                guard let retryId = (data["retryId"] as? String) ?? (retryData["retryId"] as? String),
                      !retryId.isEmpty else { continue }
                let retryNumber = (data["retry"] as? NSNumber)?.intValue ?? (retryData["retry"] as? NSNumber)?.intValue ?? 1
                let failure = data["failure"] as? JSONObject
                if let index = retryIndexByID[retryId], case .retry(var chain) = timeline.entries[index] {
                    chain.retry = retryNumber
                    chain.turn = (data["turn"] as? NSNumber)?.intValue ?? chain.turn
                    chain.step = (data["step"] as? NSNumber)?.intValue ?? chain.step
                    if let max = (data["maxRetries"] as? NSNumber)?.intValue { chain.maxRetries = max }
                    if let mode = data["mode"] as? String { chain.mode = mode }
                    if let delay = (data["delayMs"] as? NSNumber)?.doubleValue { chain.delayMs = delay }
                    if type == "llm/retry-started" {
                        chain.phase = .started
                        chain.failureCode = nil
                        chain.failureMessage = nil
                    } else {
                        chain.phase = .scheduled
                        chain.scheduledAt = officialEventDate(event)
                        chain.failureCode = failure?["code"] as? String
                        chain.failureMessage = failure?["message"] as? String
                    }
                    chain.updatedAt = officialEventDate(event)
                    timeline.entries[index] = .retry(chain)
                } else {
                    let chain = OfficialRetryChain(
                        retryId: retryId,
                        turn: (data["turn"] as? NSNumber)?.intValue ?? targetTurn,
                        step: (data["step"] as? NSNumber)?.intValue,
                        retry: retryNumber,
                        maxRetries: (data["maxRetries"] as? NSNumber)?.intValue,
                        mode: data["mode"] as? String,
                        delayMs: (data["delayMs"] as? NSNumber)?.doubleValue,
                        phase: type == "llm/retry-started" ? .started : .scheduled,
                        failureCode: type == "llm/retry" ? failure?["code"] as? String : nil,
                        failureMessage: type == "llm/retry" ? failure?["message"] as? String : nil,
                        scheduledAt: type == "llm/retry" ? officialEventDate(event) : nil,
                        updatedAt: officialEventDate(event)
                    )
                    retryIndexByID[retryId] = timeline.entries.count
                    timeline.entries.append(.retry(chain))
                }
            case "user/message":
                guard (eventTurn ?? currentTurn) == targetTurn else { continue }
                let source = data["source"] as? JSONObject
                let kind = source?["kind"] as? String
                if !timeline.entries.isEmpty, kind == "user" { timeline.hasInterleavedInput = true }
            default:
                guard (eventTurn ?? currentTurn) == targetTurn else { continue }
            }

            let eventTurnForContent = eventTurn ?? currentTurn
            guard eventTurnForContent == targetTurn else { continue }
            if type == "assistant/message" {
                discovered = true
                let message = data["message"] as? JSONObject ?? [:]
                let blocks = message["content"] as? [JSONObject] ?? []
                let messageUUID: String = {
                    if let seq, let existing = historyMessageIDs[seq] { return existing.uuidString }
                    if let seq { return stableHistoryMessageID(for: seq).uuidString }
                    return UUID().uuidString
                }()
                let hasToolCall = blocks.contains { ($0["type"] as? String) == "tool-call" }
                var insertedReply = false
                for (blockIndex, block) in blocks.enumerated() {
                    let blockType = block["type"] as? String ?? ""
                    if blockType == "reasoning" || blockType == "thinking" {
                        let text = (block["text"] as? String) ?? ""
                        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                        let step = ConversationActivityStep(kind: "think",
                                                            summary: ConversationActivitySupport.reasoningSummary(text),
                                                            state: "ok", turn: targetTurn,
                                                            index: blockIndex, seq: seq,
                                                            detailAvailable: true,
                                                            reasoningText: text)
                        timeline.entries.append(.reasoning(step))
                    } else if blockType == "tool-call" {
                        let callID = (block["id"] as? String) ?? (block["callId"] as? String) ?? ""
                        let name = block["name"] as? String
                        let argsRaw = officialRawArguments(block["arguments"])
                        let resultState = (block["state"] as? String)
                        let output = (block["output"] as? String)
                        let step = ConversationActivityStep(kind: "tool",
                                                            name: name,
                                                            summary: OfficialToolDetail.summary(toolName: name, rawArgs: argsRaw),
                                                            state: resultState ?? "running",
                                                            callID: callID.isEmpty ? nil : callID,
                                                            turn: targetTurn,
                                                            seq: seq,
                                                            resultSeq: nil,
                                                            detailAvailable: argsRaw != nil || output != nil,
                                                            argsRaw: argsRaw, output: output)
                        appendTool(step, startedAt: officialEventDate(event))
                    } else if blockType == "text" {
                        let text = (block["text"] as? String) ?? ""
                        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !insertedReply else { continue }
                        insertedReply = true
                        let reply = OfficialReplyRecord(id: messageUUID, messageID: messageUUID,
                                                        text: text, isFinal: false)
                        replyMeta.append((messageID: messageUUID, hasToolCall: hasToolCall,
                                          index: timeline.entries.count))
                        timeline.entries.append(.reply(reply))
                    }
                }
            } else if type == "tool/call" {
                discovered = true
                let callID = (data["callId"] as? String) ?? (data["id"] as? String) ?? ""
                let name = data["name"] as? String
                let argsRaw = officialRawArguments(data["arguments"])
                let step = ConversationActivityStep(kind: "tool",
                                                    name: name,
                                                    summary: OfficialToolDetail.summary(toolName: name, rawArgs: argsRaw),
                                                    state: "running",
                                                    callID: callID.isEmpty ? nil : callID,
                                                    turn: targetTurn, seq: seq,
                                                    detailAvailable: argsRaw != nil,
                                                    argsRaw: argsRaw)
                appendTool(step, startedAt: officialEventDate(event))
            } else if type == "tool/result" {
                discovered = true
                let message = data["message"] as? JSONObject ?? [:]
                let source = message["source"] as? JSONObject
                let callID = (data["callId"] as? String) ?? (message["toolCallId"] as? String)
                    ?? (source?["callId"] as? String) ?? ""
                guard !callID.isEmpty else { continue }
                let isError = ((message["isError"] as? Bool) == true)
                    || (data["error"] != nil && !(data["error"] is NSNull))
                let errorText = ConversationActivitySupport.errorText(data["error"])
                    ?? ConversationActivitySupport.errorText(message["error"])
                let output = officialToolResultText(message["content"])
                    ?? (data["output"] as? String)
                let step = ConversationActivityStep(kind: "tool", name: nil,
                                                    state: isError ? "error" : "ok",
                                                    callID: callID, turn: targetTurn,
                                                    seq: seq, resultSeq: seq,
                                                    detailAvailable: output != nil || errorText != nil,
                                                    output: output, errorText: errorText)
                appendTool(step, startedAt: nil)
            }
        }

        // 最终答案：最后一个含可见正文且没有工具调用块的 assistant 回复。
        if let finalID = replyMeta.last(where: { !$0.hasToolCall })?.messageID {
            for index in timeline.entries.indices {
                guard case .reply(var reply) = timeline.entries[index], reply.messageID == finalID else { continue }
                reply = OfficialReplyRecord(id: reply.id, messageID: reply.messageID,
                                            text: reply.text, isFinal: true)
                timeline.entries[index] = .reply(reply)
            }
        }

        if terminalKind == nil, discovered {
            // 历史窗口缺少 turn/end：按已完成展示且绝不拿工具/正文时间冒充起止时间；当前实时轮走 live flow。
            terminalKind = "completed"
            timeline.terminalKind = "completed"
            timeline.isOpen = false
            timeline.degradationNotes.append("本机历史窗口缺少完整 turn 边界：按已完成展示，不显示耗时")
        }

        // 关闭轮：未返回结果的运行工具→stopped；重试按 turn/step 归属收口/判失败。
        if terminalKind != nil {
            for index in timeline.entries.indices {
                switch timeline.entries[index] {
                case .tool(var record):
                    if OfficialToolPresentation.phase(record.step.state) == .running
                        || OfficialToolPresentation.phase(record.step.state) == .preparing {
                        record.step.state = "stopped"
                        record.step.detailAvailable = record.step.argsRaw != nil || record.step.output != nil
                        timeline.entries[index] = .tool(record)
                    }
                case .retry(var chain):
                    if chain.phase == .scheduled { chain.phase = .cancelled }
                    if chain.phase == .started {
                        if let step = chain.step, let lastStep {
                            chain.confirmedFailed = terminalKind == "error" && step == lastStep
                        } else {
                            chain.confirmedFailed = nil
                        }
                    }
                    timeline.entries[index] = .retry(chain)
                default:
                    break
                }
            }
            if let kind = terminalKind {
                if kind == "error" {
                    let localized = OfficialRetryPresentation.localizedFailure(code: terminalErrorCode,
                                                                                message: terminalErrorMessage)
                    let title = (terminalErrorCode == "ACCOUNT_SIGNED_OUT" || terminalErrorCode == "INTERRUPTED")
                        ? OfficialCopy.taskStopped : OfficialCopy.turnError
                    timeline.entries.append(.notice(OfficialTurnNotice(
                        id: "notice-error-\(targetTurn)", kind: .error, title: title,
                        detail: localized ?? "本轮执行出错（error）。", code: terminalErrorCode)))
                } else if kind == "max-tokens" {
                    timeline.entries.append(.notice(OfficialTurnNotice(
                        id: "notice-max-\(targetTurn)", kind: .maxTokens,
                        title: OfficialCopy.maxTokens, detail: OfficialCopy.maxTokensHint, code: nil)))
                } else if kind == "aborted" || kind == "interrupted" {
                    timeline.entries.append(.notice(OfficialTurnNotice(
                        id: "notice-stop-\(targetTurn)", kind: .stopped,
                        title: OfficialCopy.stoppedLabel, detail: nil, code: nil)))
                }
            }
        }
        guard discovered else { return nil }
        return OfficialTurnFlow(timeline: timeline)
    }

    func officialTurnFlow(forTurn turn: Int) -> OfficialTurnFlow? {
        if isSending && (activeProcessTurn == nil || activeProcessTurn == turn),
           let live = officialLiveTurnFlow {
            return live
        }
        // P0-4：按 turn 的事件证据版本失效；其他 turn 的工具/推理事件不再清空本 turn 缓存。
        // 会话切换/快照/prepend/回滚经 resetHistoryState/rebuildHistoryEventIndexes 整表失效。
        // nil 结果也缓存（该 turn 无过程证据），避免每次求值重复全量扫描。
        let revision = historyFlowTurnRevision[turn, default: 0]
        if let cached = officialFlowCache[turn], cached.revision == revision {
            return cached.flow
        }
        let flow = buildOfficialFlowFromHistory(turn: turn)
        officialFlowCache[turn] = OfficialFlowCacheEntry(flow: flow, revision: revision)
        return flow
    }

    private func nextOfficialLiveOrder() -> Int {
        officialLiveOrderCounter += 1
        return officialLiveOrderCounter
    }

    private func recordOfficialLiveStepOrder(_ id: String) {
        if officialLiveOrderByStepID[id] == nil {
            officialLiveOrderByStepID[id] = nextOfficialLiveOrder()
        }
    }

    internal func recordOfficialLiveReplyOrder(_ id: UUID) {
        let key = id.uuidString
        if officialLiveOrderByReplyID[key] == nil {
            officialLiveOrderByReplyID[key] = nextOfficialLiveOrder()
        }
    }

    internal func recordOfficialLiveReasoningOrder(blockIndex: Int) {
        guard let turn = activeProcessTurn ?? processGroupsByTurn.keys.max(),
              let group = processGroupsByTurn[turn] else { return }
        if let step = group.steps.last(where: { $0.isThink && $0.index == blockIndex }) {
            recordOfficialLiveStepOrder(step.id)
        }
    }

    internal func recordOfficialLiveToolOrder(chunk: JSONObject) {
        let chunkIndex = ConversationActivitySupport.intValue(chunk["index"])
        let explicit = ConversationActivitySupport.stringValue(chunk["id"])
        let mapped = chunkIndex.flatMap { liveChunkToolCallIDByIndex[$0] }
        let callID = explicit ?? mapped ?? liveChunkActiveToolCallID
        guard let turn = activeProcessTurn ?? processGroupsByTurn.keys.max(),
              let group = processGroupsByTurn[turn] else { return }
        if let callID, !callID.isEmpty,
           let step = group.steps.last(where: { !$0.isThink && $0.callID == callID }) {
            recordOfficialLiveStepOrder(step.id)
        } else if let step = group.steps.last(where: { !$0.isThink }) {
            recordOfficialLiveStepOrder(step.id)
        }
    }

    private func officialLiveRetryChains(turn: Int) -> [(seq: Int, chain: OfficialRetryChain)] {
        // P0-3a：只扫 retry/step 小表（通常 0~几条）。先过滤后稳定排序 == 原全量稳定排序后过滤，
        // 同 seq/无 seq 事件的相对顺序不变；turn 过滤口径（显式 data.turn，nil 视为通用）与原实现一致。
        let events = historyRetryStepEvents
            .filter { event in
                let data = event["data"] as? JSONObject ?? [:]
                let eventTurn = (data["turn"] as? NSNumber)?.intValue
                return eventTurn == nil || eventTurn == turn
            }
            .sorted {
                (Self.eventSeq($0) ?? Int.max) < (Self.eventSeq($1) ?? Int.max)
            }
        var byID: [String: (seq: Int, chain: OfficialRetryChain)] = [:]
        var order: [String] = []
        for event in events {
            let type = event["type"] as? String ?? ""
            guard type == "llm/retry" || type == "llm/retry-started" || type == "step/start" || type == "step/end" else { continue }
            let data = event["data"] as? JSONObject ?? [:]
            let eventTurn = (data["turn"] as? NSNumber)?.intValue
            guard eventTurn == nil || eventTurn == turn else { continue }
            let seq = Self.eventSeq(event) ?? 0
            let date = officialEventDate(event)
            if type == "step/start" || type == "step/end" {
                guard let step = (data["step"] as? NSNumber)?.intValue else { continue }
                for id in order {
                    guard var item = byID[id], item.chain.step == step else { continue }
                    item.chain.inFlight = type == "step/end" ? false : item.chain.inFlight
                    if type == "step/end", item.chain.phase == .scheduled {
                        item.chain.phase = .cancelled
                        item.chain.inFlight = false
                    }
                    byID[id] = item
                }
                continue
            }
            guard let retryId = data["retryId"] as? String, !retryId.isEmpty else { continue }
            let retryNumber = (data["retry"] as? NSNumber)?.intValue ?? 1
            let started = type == "llm/retry-started"
            let failure = data["failure"] as? JSONObject
            if var existing = byID[retryId] {
                var chain = existing.chain
                chain.retry = retryNumber
                chain.turn = eventTurn ?? chain.turn
                chain.step = (data["step"] as? NSNumber)?.intValue ?? chain.step
                if let max = (data["maxRetries"] as? NSNumber)?.intValue { chain.maxRetries = max }
                if let mode = data["mode"] as? String { chain.mode = mode }
                if let delay = (data["delayMs"] as? NSNumber)?.doubleValue { chain.delayMs = delay }
                chain.phase = started ? .started : .scheduled
                chain.inFlight = started
                chain.failureCode = started ? nil : failure?["code"] as? String
                chain.failureMessage = started ? nil : failure?["message"] as? String
                chain.scheduledAt = started ? chain.scheduledAt : date
                chain.updatedAt = date
                existing.chain = chain
                byID[retryId] = existing
            } else {
                let chain = OfficialRetryChain(
                    retryId: retryId, turn: eventTurn ?? turn,
                    step: (data["step"] as? NSNumber)?.intValue, retry: retryNumber,
                    maxRetries: (data["maxRetries"] as? NSNumber)?.intValue,
                    mode: data["mode"] as? String,
                    delayMs: (data["delayMs"] as? NSNumber)?.doubleValue,
                    phase: started ? .started : .scheduled,
                    failureCode: started ? nil : failure?["code"] as? String,
                    failureMessage: started ? nil : failure?["message"] as? String,
                    scheduledAt: started ? nil : date, updatedAt: date,
                    confirmedFailed: nil, inFlight: started)
                byID[retryId] = (seq, chain)
                order.append(retryId)
            }
        }
        return order.compactMap { byID[$0] }.map { (seq: $0.seq, chain: $0.chain) }
    }

    /// 本机实时展示：现有 live reducer 保留内容/终态；尚未取得 seq 的步骤/正文按到达顺序排序。
    var officialLiveTurnFlow: OfficialTurnFlow? {
        // P0-3c：同版本内只计算一次（officialTurnFlow 的 live 分支与 snapshot.liveFlow 共享同一实例）。
        // 全部输入（messages/groups/顺序表/retry 小表/发送与轮次状态/live id/activeProcessTurn）
        // 变更都经 didSet 递增 liveFlowRevision，不会读到陈旧数据。
        let revision = liveFlowRevision
        if let memo = officialLiveFlowMemo, memo.revision == revision {
            return memo.flow
        }
        let flow = computeOfficialLiveTurnFlow()
        officialLiveFlowMemo = (revision: revision, flow: flow)
        return flow
    }

    private func computeOfficialLiveTurnFlow() -> OfficialTurnFlow? {
        guard isSending || turnStartedAt != nil else { return nil }
        let turn = activeProcessTurn ?? processGroupsByTurn.keys.max()
        var timeline = OfficialTurnTimeline(turn: turn, startedAt: turnStartedAt, endedAt: turnEndedAt,
                                            terminalKind: isSending ? nil : (lastTurnFailed ? "error" : "completed"),
                                            isOpen: isSending, entries: [],
                                            hasInterleavedInput: false, degradationNotes: [])
        var staged: [(rank: Int, tie: Int, entry: OfficialTurnEntry)] = []
        if let group = liveActivityGroup {
            for (index, step) in group.steps.enumerated() {
                var copy = step
                copy.live = isSending && OfficialToolPresentation.phase(copy.state) == .running
                let rank: Int
                if let seq = copy.seq {
                    rank = seq * 1000 + index
                } else if let liveOrder = officialLiveOrderByStepID[copy.id] {
                    rank = 1_000_000_000 + liveOrder * 10
                } else {
                    rank = 1_000_000_000 + 900_000 + index * 10
                }
                if copy.isThink {
                    staged.append((rank, index, .reasoning(copy)))
                } else {
                    staged.append((rank, index, .tool(OfficialToolRecord(step: copy,
                                                                         startedAt: nil, order: index))))
                }
            }
        }
        let assistantMessages = messages.filter { message in
            message.role == .assistant && !message.text.isEmpty
                && (turn == nil || message.turn == nil || message.turn == turn || message.id == liveAssistantId)
        }
        for message in assistantMessages {
            let id = message.id.uuidString
            let rank: Int
            if let seq = message.sourceSeq {
                rank = seq * 1000 + 500
            } else if let liveOrder = officialLiveOrderByReplyID[id] {
                rank = 1_000_000_000 + liveOrder * 10 + 5
            } else {
                rank = 2_000_000_000 + staged.count
            }
            staged.append((rank, 10_000 + staged.count,
                           .reply(OfficialReplyRecord(id: id, messageID: id,
                                                      text: message.text, isFinal: true))))
        }
        for item in officialLiveRetryChains(turn: turn ?? activeProcessTurn ?? -1) {
            staged.append((item.seq * 1000 + 700, 20_000 + staged.count, .retry(item.chain)))
        }
        staged.sort { lhs, rhs in
            lhs.rank == rhs.rank ? lhs.tie < rhs.tie : lhs.rank < rhs.rank
        }
        timeline.entries = staged.map { $0.entry }
        if !isSending, timeline.endedAt == nil { timeline.endedAt = turnEndedAt }
        return OfficialTurnFlow(timeline: timeline)
    }


}
