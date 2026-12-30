import Foundation
import Combine
import SwiftUI
import UIKit

@MainActor
extension ConversationStore {

    internal func applyStream(_ frame: JSONObject) {
        let type = frame["type"] as? String ?? ""
        if type == "start" {
            // 新一条助手流开始：先把上一条的缓冲落定，再清 live id，避免把旧缓冲写进新气泡。
            flushLocalStreamBuffers()
            liveAssistantId = nil
            return
        }
        guard type == "chunk" else { return }
        let chunk = frame["chunk"] as? JSONObject ?? [:]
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
        let turn = ConversationActivitySupport.intValue(frame["turn"]) ?? activeProcessTurn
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
        if let target, let index = messages.firstIndex(where: { $0.id == target }) {
            messages[index].text += text
            if messages[index].turn == nil { messages[index].turn = turn }
            recordOfficialLiveReplyOrder(target)
            return
        }
        if let live = liveAssistantId, let index = messages.firstIndex(where: { $0.id == live }) {
            messages[index].text += text
            if messages[index].turn == nil { messages[index].turn = turn }
            recordOfficialLiveReplyOrder(live)
            return
        }
        // 仅当缓冲开始时就没有 live 气泡（首字未落定）才新建；target 丢失说明已被权威落定/清理取代。
        guard target == nil, liveAssistantId == nil else { return }
        let message = ChatMessage(role: .assistant, text: text, turn: turn)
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

    internal func applyEvent(_ event: JSONObject, fromSnapshot: Bool) {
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
                resetActivity(at: eventDate(event))
            } else {
                // 排队/插话被接受后，官方开始下一轮时恢复“生成中”并把最早一条待落位消息放进对话。
                isSending = true
                liveAssistantId = nil
                let materialized = sessionId.map {
                    materializePendingBusySend(for: $0, turn: (data["turn"] as? NSNumber)?.intValue)
                } ?? false
                if turnStartedAt == nil || materialized { resetActivity() }
            }
        case "user/message":
            guard let source = data["source"] as? JSONObject, source["kind"] as? String == "user" else { break }
            if fromSnapshot {
                let seq = Self.eventSeq(event)
                let stableID = seq.map { stableHistoryMessageID(for: $0) } ?? UUID()
                let turn = (data["turn"] as? NSNumber)?.intValue
                if let message = parseUserMessageEvent(data, messageID: stableID, sourceSeq: seq, turn: turn) {
                    messages.append(message)
                    if let seq { historyMessageIDs[seq] = message.id }
                }
            } else if let sid = sessionId, pendingBusySends.contains(where: { $0.sessionID == sid }) {
                // 繁忙发送已接受：用本地内容落位（保留本地图片数据），不依赖事件里的附件读取。
                _ = materializePendingBusySend(for: sid,
                                               sourceSeq: Self.eventSeq(event),
                                               turn: (data["turn"] as? NSNumber)?.intValue)
            } else if let seq = Self.eventSeq(event) {
                // 普通发送的本地乐观气泡已在 messages 中：把官方回显的 seq 绑定到它，重建时复用该 UUID。
                let echoedText = textBlocks(data["content"])
                if let index = messages.lastIndex(where: { $0.role == .user && $0.sourceSeq == nil && $0.text == echoedText }) {
                    messages[index].sourceSeq = seq
                    messages[index].turn = (data["turn"] as? NSNumber)?.intValue ?? activeProcessTurn
                    historyMessageIDs[seq] = messages[index].id
                }
            }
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
                if let live = liveAssistantId, let index = messages.firstIndex(where: { $0.id == live }) {
                    messages[index].text = text
                    if messages[index].turn == nil { messages[index].turn = assistantTurn ?? activeProcessTurn }
                    if let seq = Self.eventSeq(event) {
                        messages[index].sourceSeq = seq
                        historyMessageIDs[seq] = live
                    }
                    assistantMessageID = live
                } else {
                    let seq = Self.eventSeq(event)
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
                liveAssistantId = nil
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
            isSending = false
            pendingApproval = nil
            turnEndedAt = fromSnapshot ? eventDate(event) : Date()
            let reason = data["reason"] as? JSONObject
            let kind = reason?["kind"] as? String ?? "unknown"
            lastTurnFailed = kind != "completed"
            if kind != "completed", !fromSnapshot {
                let error = reason?["error"] as? JSONObject
                errorText = error?["message"] as? String ?? "本轮未正常完成（\(kind)）"
            }
            if let turnNumber = data["turn"] as? NSNumber {
                let turn = turnNumber.intValue
                if let messageID = lastAssistantByTurn[turn],
                   let index = messages.firstIndex(where: { $0.id == messageID }) {
                    let total = turnUsage[turn]?.total ?? 0
                    messages[index].footer = TurnUsageFooter(totalTokens: total, time: eventDate(event))
                    messages[index].isTurnTail = true
                    messages[index].changedFiles = finalizedChangedFiles(for: turn)
                }
            } else if let index = messages.lastIndex(where: { $0.role == .assistant && !$0.text.isEmpty }) {
                // 旧快照缺失 turn 号时仍按 turn/end 收口最后一条助手回复，避免复制/时间入口消失。
                messages[index].isTurnTail = true
                if messages[index].footer == nil {
                    messages[index].footer = TurnUsageFooter(totalTokens: 0, time: eventDate(event))
                }
            }
            if !fromSnapshot { scheduleStatsRefresh() }
            if !fromSnapshot, let sid = sessionId, pendingBusySends.contains(where: { $0.sessionID == sid }) {
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(1.0))
                    await self?.reconcilePendingBusySends(sessionID: sid)
                }
            }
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

    /// 一轮结束后若仍有已接受的繁忙发送待落位，稍后读官方 `session/state`：
    /// 若既非 running 且 queue 为空（事件缺失但回执已接受），把待落位条目落位到对话流；否则继续等待 live turn/start。
    private func reconcilePendingBusySends(sessionID: String) async {
        guard let client, pendingBusySends.contains(where: { $0.sessionID == sessionID }) else { return }
        do {
            let value = try await client.call("session/state", args: ["request": ["sessionId": sessionID]]) as? JSONObject
            let running = (value?["running"] as? Bool) ?? false
            let queue = value?["queue"] as? [JSONObject] ?? []
            if !running, queue.isEmpty {
                while materializePendingBusySend(for: sessionID) {}
            }
        } catch {
            // 保留待落位条目，等待官方事件或下一次结束再核对。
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
