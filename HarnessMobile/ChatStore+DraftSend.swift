import Foundation
import Combine
import SwiftUI
import UIKit

@MainActor
extension ConversationStore {

    // MARK: - 会话草稿（按 sessionId 隔离；未创建 id 时用 pendingDraftKey）

    var currentDraftKey: String { sessionId ?? Self.pendingDraftKey }

    func draftText(for key: String) -> String { drafts[key]?.text ?? "" }

    func draftImages(for key: String) -> [PendingImageAttachment] { drafts[key]?.images ?? [] }

    func draftFiles(for key: String) -> [PendingFileAttachment] { drafts[key]?.files ?? [] }

    func setDraftText(_ text: String, for key: String? = nil) {
        let target = key ?? currentDraftKey
        var draft = drafts[target] ?? ChatDraft()
        if draft.text != text {
            recordDraftTextChange(for: target, from: draft.text, to: text)
        }
        draft.text = text
        if draft.isEmpty { drafts.removeValue(forKey: target) } else { drafts[target] = draft }
    }

    private func recordDraftTextChange(for key: String, from old: String, to new: String, tailAppend: Bool? = nil) {
        draftTextRevisions[key, default: 0] &+= 1
        let revision = draftTextRevisions[key, default: 0]
        let isAppend = tailAppend ?? (new.count > old.count && new.hasPrefix(old))
        var steps = draftTextSteps[key] ?? []
        steps.append(DraftTextStep(revision: revision, previous: old, next: new, isTailAppend: isAppend))
        if steps.count > 128 { steps.removeFirst(steps.count - 128) }
        draftTextSteps[key] = steps
    }

    func appendDraftImages(_ images: [PendingImageAttachment], for key: String? = nil) {
        guard !images.isEmpty else { return }
        let target = key ?? currentDraftKey
        var draft = drafts[target] ?? ChatDraft()
        draft.images.append(contentsOf: images)
        drafts[target] = draft
    }

    func removeDraftImage(id: UUID, for key: String? = nil) {
        let target = key ?? currentDraftKey
        guard var draft = drafts[target] else { return }
        draft.images.removeAll { $0.id == id }
        if draft.isEmpty { drafts.removeValue(forKey: target) } else { drafts[target] = draft }
    }

    func appendDraftFiles(_ files: [PendingFileAttachment], for key: String? = nil) {
        guard !files.isEmpty else { return }
        let target = key ?? currentDraftKey
        var draft = drafts[target] ?? ChatDraft()
        draft.files.append(contentsOf: files)
        drafts[target] = draft
    }

    func removeDraftFile(id: UUID, for key: String? = nil) {
        let target = key ?? currentDraftKey
        guard var draft = drafts[target] else { return }
        draft.files.removeAll { $0.id == id }
        if draft.isEmpty { drafts.removeValue(forKey: target) } else { drafts[target] = draft }
    }

    func clearDraft(for key: String? = nil) {
        let target = key ?? currentDraftKey
        let old = drafts[target]?.text ?? ""
        recordDraftTextChange(for: target, from: old, to: "", tailAppend: false)
        drafts.removeValue(forKey: target)
        if draftFocusKey == target { draftFocusKey = nil }
    }

    /// 关闭本机实时错误横幅；不影响历史失败轮的 lastTurnFailed / 消息 footer。
    func dismissError() { errorText = nil }

    /// 记录离开聊天页时输入框是否仍有焦点（按草稿 key），回到同一会话时用于尽量恢复光标。
    func noteDraftFocus(for key: String) {
        draftFocusKey = key
    }

    func consumeDraftFocus(for key: String) -> Bool {
        guard draftFocusKey == key else { return false }
        draftFocusKey = nil
        return true
    }

    /// 仅撤销本请求插入的文字；busy 快照从未清稿时不走此函数。图片和文件独立按附件 UUID 认领。
    private func restoreFailedDraft(_ entry: inout LocalPrompt) {
        guard !entry.draftRolledBack else { return }
        entry.draftRolledBack = true
        let draftID = entry.scope.sessionID
        let snapshot = entry.draft
        var draft = drafts[draftID] ?? ChatDraft()
        if !snapshot.text.isEmpty {
            let oldText = draft.text
            let separator = draft.text.isEmpty || snapshot.text.hasSuffix("\n") ? "" : "\n"
            entry.textBeforeRollback = draft.text
            draft.text = snapshot.text + separator + draft.text
            recordDraftTextChange(for: draftID, from: oldText, to: draft.text, tailAppend: false)
            entry.draftTextRevision = draftTextRevisions[draftID, default: 0]
        }
        for image in snapshot.images where !draft.images.contains(where: { $0.id == image.id }) {
            draft.images.append(image)
        }
        for file in snapshot.files where !draft.files.contains(where: { $0.id == file.id }) {
            draft.files.append(file)
        }
        if !draft.isEmpty { drafts[draftID] = draft }
    }

    /// 从 entry 记录 revision 起每一步都是尾部追加（非清空重打/整段替换/回滚写入）且首尾精确衔接。
    private func hasPureAppendChain(for key: String, from start: Int, to end: Int, base: String, finalText: String) -> Bool {
        guard end > start else { return false }
        let steps = (draftTextSteps[key] ?? []).filter { $0.revision > start && $0.revision <= end }
        guard steps.count == end - start, steps.map(\.revision) == Array((start + 1)...end) else { return false }
        var expected = base
        for step in steps {
            guard step.isTailAppend, step.previous == expected,
                  step.next.count > step.previous.count, step.next.hasPrefix(step.previous) else { return false }
            expected = step.next
        }
        return expected == finalText
    }

    private func consumeAcceptedDraft(_ entry: inout LocalPrompt) {
        defer {
            entry.draft = ChatDraft()
            entry.textBeforeRollback = nil
        }
        let draftID = entry.scope.sessionID
        guard !entry.draft.isEmpty, var current = drafts[draftID],
              entry.busyMode != nil || entry.receipt == .failed else { return }
        let oldText = current.text
        let currentRevision = draftTextRevisions[draftID, default: 0]
        if currentRevision == entry.draftTextRevision {
            if let previous = entry.textBeforeRollback {
                current.text = previous
            } else if entry.busyMode != nil, current.text == entry.draft.text {
                current.text = ""
            }
        } else if entry.busyMode != nil, entry.textBeforeRollback == nil,
                  hasPureAppendChain(for: draftID, from: entry.draftTextRevision, to: currentRevision,
                                     base: entry.draft.text, finalText: current.text),
                  current.text.hasPrefix(entry.draft.text) {
            // 已证实为连续尾部追加：只剥离已发送前缀 T，完整保留追加的 U。
            current.text = String(current.text.dropFirst(entry.draft.text.count))
        }
        if current.text != oldText {
            recordDraftTextChange(for: draftID, from: oldText, to: current.text, tailAppend: false)
        }
        let imageIDs = Set(entry.draft.images.map(\.id))
        let fileIDs = Set(entry.draft.files.map(\.id))
        current.images.removeAll { imageIDs.contains($0.id) }
        current.files.removeAll { fileIDs.contains($0.id) }
        if current.isEmpty { drafts.removeValue(forKey: draftID) } else { drafts[draftID] = current }
    }

    func cancelCurrentTurn() {
        guard isSending, let client, let sessionId else { return }
        let navigation = localNavigationGeneration
        let requestID = ordinaryRequestID
        let turn = localRun.turn
        Task { [weak self] in
            guard let self, self.sessionId == sessionId, self.localNavigationGeneration == navigation,
                  self.ordinaryRequestID == requestID, self.localRun.turn == turn else { return }
            do {
                let args: JSONObject = ["request": ["sessionId": sessionId]]
                _ = try await client.call("session/cancel", args: args)
            } catch {
                guard self.sessionId == sessionId, self.localNavigationGeneration == navigation,
                      self.ordinaryRequestID == requestID, self.localRun.turn == turn else { return }
                self.errorText = error.localizedDescription
            }
        }
    }

    func selectModel(_ choice: ModelChoice, effort: String?) async {
        guard isReady else { return }
        do {
            try await applyModel(choice, effort: effort)
        } catch { errorText = error.localizedDescription }
    }

    internal func applyModel(_ choice: ModelChoice, effort: String?) async throws {
        guard let client, let sessionId else { throw WebEngineError(message: "会话尚未就绪") }
        let navigation = localNavigationGeneration
        var request: JSONObject = ["sessionId": sessionId, "provider": choice.provider, "model": choice.model]
        if let effort, !effort.isEmpty { request["reasoningEffort"] = effort }
        let args: JSONObject = ["request": request]
        let result: JSONObject?
        do {
            result = try await client.call("session/selectModel", args: args) as? JSONObject
        } catch {
            guard self.sessionId == sessionId, localNavigationGeneration == navigation else { return }
            throw error
        }
        guard self.sessionId == sessionId, localNavigationGeneration == navigation else { return }
        let selected = result?["selected"] as? JSONObject
        if (selected?["provider"] as? String) != nil {
            selectedModel = choice
            selectedEffort = selected?["reasoningEffort"] as? String ?? effort
        }
    }

    private func promptContent(text: String, images: [Data]) -> [[String: Any]] {
        var content: [[String: Any]] = []
        if !text.isEmpty { content.append(["type": "text", "text": text]) }
        for (index, data) in images.enumerated() {
            content.append([
                "type": "image",
                "mediaType": "image/jpeg",
                "data": data.base64EncodedString(),
                "name": "photo-\(index + 1).jpg",
            ])
        }
        return content
    }

    /// 普通发送和忙发在排入异步任务前登记同一套身份。重连不改变 HTTP 请求的归属。
    func send(_ rawText: String, images: [Data] = [], busyMode: BusyEnterMode? = nil) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!text.isEmpty || !images.isEmpty), isReady, selectedModel != nil, let client,
              let sid = sessionId, !busySendInFlight else { return }
        let mode: BusyEnterMode? = isSending ? (busyMode ?? busyEnterMode) : nil
        let scope = PromptScope(sessionID: sid, navigationGeneration: localNavigationGeneration)
        var snapshot = drafts[sid] ?? ChatDraft()
        if snapshot.isEmpty {
            snapshot.text = rawText
            snapshot.images = images.enumerated().map {
                PendingImageAttachment(data: $0.element, mediaType: "image/jpeg", name: "photo-\($0.offset + 1).jpg")
            }
        }
        let localImages = images.enumerated().map { index, data in
            let name = snapshot.images.indices.contains(index) ? snapshot.images[index].name : "photo-\(index + 1).jpg"
            return ChatImageAttachment.local(data: data, name: name)
        }
        let message = ChatMessage(role: .user, text: text, imageAttachments: localImages)
        let entry = LocalPrompt(scope: scope, localMessageID: message.id, busyMode: mode, startedAt: Date(),
                                afterSeq: localCursor, afterTurn: localRun.latestTurn,
                                hadBaseline: historyCursor != nil, message: message,
                                draft: snapshot, draftTextRevision: draftTextRevisions[sid, default: 0])
        promptLedger[scope.requestID] = entry
        if promptErrorID != nil {
            errorText = nil
            promptErrorID = nil
        }
        if mode != nil {
            busyRequest = scope
            busySendInFlight = true
        } else {
            idleStateSamples = 0
            lastIdleStateCursor = nil
            ordinaryRequestID = scope.requestID
            clearDraft(for: sid)
            messages.append(message)
            prepareProcessForNewSend()
            resetActivity(at: entry.startedAt)
            liveAssistantId = nil
            errorText = nil
            refreshLocalSending()
            // 即使 HTTP 回执与 echo/inbox 全丢，也能进入有界 state 核对。
            checkLocalState(after: 2)
        }
        let request: JSONObject = [
            "requestId": scope.requestID,
            "sessionId": sid,
            "mode": (mode ?? .queue).rawValue,
            "content": promptContent(text: text, images: images),
            "clientTimeZone": TimeZone.current.identifier,
        ]
        Task { [weak self] in
            guard let self, self.ownsPrompt(scope) else { return }
            do {
                // admission 只做入队，超时须远小于整轮上限；超时不能证明未接收，由证据/state 决定回滚。
                let value = try await client.call("session/prompt", args: ["request": request], timeout: 15) as? JSONObject
                guard value?["accepted"] as? Bool == true else {
                    throw WebEngineError(message: "官方未确认接受本次发送")
                }
                self.finishPrompt(scope, error: nil)
            } catch {
                self.finishPrompt(scope, error: error)
            }
        }
    }

    private func ownsPrompt(_ scope: PromptScope) -> Bool {
        guard sessionId == scope.sessionID, localNavigationGeneration == scope.navigationGeneration,
              let entry = promptLedger[scope.requestID], entry.scope == scope, entry.receipt == .waiting,
              !entry.ended else {
            return false
        }
        return entry.busyMode == nil || busyRequest == scope
    }

    /// waiting 无证据普通发送的统一回滚：清乐观气泡、恢复草稿、结束请求。幂等，迟到 HTTP/重试不会二次回滚。
    @discardableResult
    internal func rollbackUnprovenOrdinaryPrompt(_ id: String, error: Error? = nil, reason: String? = nil) -> Bool {
        guard var entry = promptLedger[id], entry.busyMode == nil, !entry.ended, !entry.hasEvidence else { return false }
        entry.ended = true
        entry.receipt = .failed
        if ordinaryRequestID == id { ordinaryRequestID = nil }
        messages.removeAll { $0.id == entry.localMessageID && $0.sourceSeq == nil }
        restoreFailedDraft(&entry)
        promptLedger[id] = entry
        if !localRun.running && localApprovals.isEmpty && streamAttempt == nil {
            turnEndedAt = Date()
            lastTurnFailed = true
            if let text = reason ?? error?.localizedDescription, !text.isEmpty {
                errorText = text
                promptErrorID = id
            }
        }
        refreshLocalSending()
        return true
    }

    private func finishPrompt(_ scope: PromptScope, error: Error?) {
        guard ownsPrompt(scope), var entry = promptLedger[scope.requestID] else { return }
        let id = scope.requestID
        if busyRequest == scope {
            busyRequest = nil
            busySendInFlight = false
        }
        if let error {
            if !entry.hasEvidence {
                if entry.busyMode != nil {
                    // 忙发从未清稿，失败时草稿中的 T 与用户追加的 U 都原样保留。
                    entry.receipt = .failed
                    errorText = "发送失败：\(error.localizedDescription)"
                    promptErrorID = id
                    promptLedger[id] = entry
                } else {
                    rollbackUnprovenOrdinaryPrompt(id, error: error)
                }
            } else {
                // 已有 inbox/回显等接收证据时，迟到 HTTP 失败只记传输结果，绝不撤销已回显内容。
                entry.receipt = .failed
                promptLedger[id] = entry
            }
        } else {
            entry.receipt = .accepted
            if !entry.ended { acceptLocalPrompt(&entry) }
            promptLedger[id] = entry
        }
        refreshLocalSending()
        if !entry.ended && (entry.receipt == .accepted || entry.hasEvidence) {
            checkLocalState(after: 1)
        }
    }

    /// HTTP、inbox、回显三种证据可任意交错。只按 requestID 入队或出队。
    internal func acceptLocalPrompt(_ entry: inout LocalPrompt) {
        let id = entry.scope.requestID
        consumeAcceptedDraft(&entry)
        if promptErrorID == id {
            promptErrorID = nil
            errorText = nil
            if !entry.ended, ordinaryRequestID == nil, entry.busyMode == nil {
                lastTurnFailed = false
                turnEndedAt = nil
            }
        }
        guard let mode = entry.busyMode else { return }
        // 忙发早期回显若尚无 turn 归属，保留 pending 标记直到 turn 证实/结束，避免误开普通绑定窗口。
        if entry.ended || (entry.echoed && entry.turn != nil) {
            pendingBusySends.removeAll { $0.id == id }
        } else if !pendingBusySends.contains(where: { $0.id == id }) {
            pendingBusySends.append(PendingBusySend(id: id, sessionID: entry.scope.sessionID,
                                                   text: entry.message.text, images: entry.message.images,
                                                   mode: mode, createdAt: entry.startedAt))
        }
    }

    internal func observePromptEcho(_ id: String, seq: Int?, turn: Int?) {
        guard var entry = promptLedger[id] else { return }
        let resolvedTurn = turn ?? entry.turn
        guard !entry.echoed || (entry.turn == nil && resolvedTurn != nil) else { return }
        entry.echoed = true
        if let seq { entry.message.sourceSeq = seq }
        if let ownedTurn = resolvedTurn {
            entry.turn = ownedTurn
            entry.message.turn = ownedTurn
            if ownedTurn == localRun.turn { entry.streamAttemptID = localRun.attemptID }
            if ownedTurn <= max(localRun.closedThrough, localRun.inactiveThrough) { entry.ended = true }
        } else if let seq, seq <= localRun.closedSeq {
            entry.ended = true
        }
        acceptLocalPrompt(&entry)
        promptLedger[id] = entry
        if entry.ended, ordinaryRequestID == id { ordinaryRequestID = nil }
        if !entry.ended, entry.busyMode == nil, ordinaryRequestID == nil {
            ordinaryRequestID = id
        }
        refreshLocalSending()
    }

    /// 保留未被当前窗口覆盖的乐观消息，直到回显能以相同 UUID 接管它。
    internal func restoreLocalUserMessages() {
        let candidates = promptLedger.values.filter {
            (!$0.echoed || !$0.ended) && ($0.busyMode == nil || $0.echoed || $0.ended)
                && ($0.receipt != .failed || $0.hasEvidence)
        }
        guard !candidates.isEmpty else { return }
        let visible = Set(messages.map(\.id))
        for entry in candidates.sorted(by: { $0.startedAt < $1.startedAt }) {
            guard !visible.contains(entry.localMessageID) else { continue }
            insertLocalUserMessage(entry.message, afterSeq: entry.hadBaseline && entry.busyMode == nil ? entry.afterSeq : nil)
        }
    }

    internal func insertLocalUserMessage(_ message: ChatMessage, afterSeq: Int? = nil) {
        let position = messages.firstIndex { other in
            if let seq = message.sourceSeq, let otherSeq = other.sourceSeq { return otherSeq > seq }
            if let turn = message.turn, let otherTurn = other.turn {
                return otherTurn > turn || (otherTurn == turn && other.role == .assistant)
            }
            if let afterSeq, let otherSeq = other.sourceSeq { return otherSeq > afterSeq }
            return other.id == liveAssistantId
        }
        messages.insert(message, at: position ?? messages.endIndex)
    }


}
