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
        draft.text = text
        if draft.isEmpty { drafts.removeValue(forKey: target) } else { drafts[target] = draft }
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

    /// 发送失败：把快照还原到原会话草稿 key；若用户已重新输入，则保留新内容并把失败原文放回前面，不覆盖新输入。
    private func restoreFailedDraft(_ snapshot: ChatDraft, for key: String) {
        guard !snapshot.isEmpty else { return }
        var current = drafts[key] ?? ChatDraft()
        if !snapshot.text.isEmpty {
            if current.text.isEmpty {
                current.text = snapshot.text
            } else if !current.text.hasPrefix(snapshot.text) {
                current.text = snapshot.text + (snapshot.text.hasSuffix("\n") ? "" : "\n") + current.text
            }
        }
        for image in snapshot.images where !current.images.contains(where: { $0.id == image.id }) {
            current.images.append(image)
        }
        for file in snapshot.files where !current.files.contains(where: { $0.id == file.id }) {
            current.files.append(file)
        }
        if !current.isEmpty { drafts[key] = current }
    }

    func cancelCurrentTurn() {
        guard isSending, let client, let sessionId else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let args: JSONObject = ["request": ["sessionId": sessionId]]
                _ = try await client.call("session/cancel", args: args)
            } catch { self.errorText = error.localizedDescription }
        }
    }

    func selectModel(_ choice: ModelChoice, effort: String?) async {
        guard isReady, !isSending else { return }
        do {
            try await applyModel(choice, effort: effort)
        } catch { errorText = error.localizedDescription }
    }

    internal func applyModel(_ choice: ModelChoice, effort: String?) async throws {
        guard let client, let sessionId else { throw WebEngineError(message: "会话尚未就绪") }
        var request: JSONObject = ["sessionId": sessionId, "provider": choice.provider, "model": choice.model]
        if let effort, !effort.isEmpty { request["reasoningEffort"] = effort }
        let args: JSONObject = ["request": request]
        let result = try await client.call("session/selectModel", args: args) as? JSONObject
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

    /// 空闲发送：发送后先清空草稿并保留快照（失败恢复）。生成中走 sendWhileBusy。
    func send(_ rawText: String, images: [Data] = [], busyMode: BusyEnterMode? = nil) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        // 无模型时不发送、不写入假用户消息（UI 发送按钮也会 disabled；这里再做数据层保护）。
        guard (!text.isEmpty || !images.isEmpty), isReady, selectedModel != nil, let client, let sid = sessionId else { return }
        if isSending {
            sendWhileBusy(text: text, images: images, mode: busyMode ?? busyEnterMode, client: client, sid: sid)
            return
        }
        let draftKey = currentDraftKey
        let draftSnapshot = drafts[draftKey] ?? ChatDraft()
        if !draftSnapshot.isEmpty { clearDraft(for: draftKey) }
        messages.append(ChatMessage(role: .user, text: text, images: images))
        prepareProcessForNewSend()
        resetActivity()
        isSending = true; errorText = nil; pendingApproval = nil; liveAssistantId = nil
        let requestId = UUID().uuidString.lowercased()
        let content = promptContent(text: text, images: images)
        Task { [weak self] in
            guard let self else { return }
            do {
                let request: JSONObject = [
                    "requestId": requestId,
                    "sessionId": sid,
                    "mode": BusyEnterMode.queue.rawValue,
                    "content": content,
                    "clientTimeZone": TimeZone.current.identifier,
                ]
                let value = try await client.call("session/prompt", args: ["request": request]) as? JSONObject
                guard (value?["accepted"] as? Bool) == true else {
                    throw WebEngineError(message: "官方未确认接受本次发送")
                }
            } catch {
                self.isSending = false
                self.turnEndedAt = Date()
                self.lastTurnFailed = true
                self.errorText = error.localizedDescription
                self.restoreFailedDraft(draftSnapshot, for: draftKey)
            }
        }
    }

    /// 生成中发送：在官方回执 accepted=true 前保留草稿；不改变当前 isSending / 当前回复流 / 活动状态。
    /// 接受后进入待落位队列，等下一轮 turn/start 或 live user/message 才作为用户消息落位。
    private func sendWhileBusy(text: String, images: [Data], mode: BusyEnterMode, client: ChatTransport, sid: String) {
        guard !busySendInFlight else { return }
        busySendInFlight = true
        let draftKey = currentDraftKey
        let draftSnapshot = drafts[draftKey] ?? ChatDraft()
        let localImages: [ChatImageAttachment] = images.enumerated().map { index, data in
            let name = draftSnapshot.images.indices.contains(index) ? draftSnapshot.images[index].name : "photo-\(index + 1).jpg"
            return ChatImageAttachment.local(data: data, name: name)
        }
        let requestId = UUID().uuidString.lowercased()
        let content = promptContent(text: text, images: images)
        Task { [weak self] in
            guard let self else { return }
            defer { self.busySendInFlight = false }
            do {
                let request: JSONObject = [
                    "requestId": requestId,
                    "sessionId": sid,
                    "mode": mode.rawValue,
                    "content": content,
                    "clientTimeZone": TimeZone.current.identifier,
                ]
                let value = try await client.call("session/prompt", args: ["request": request]) as? JSONObject
                guard (value?["accepted"] as? Bool) == true else {
                    throw WebEngineError(message: "官方未确认接受本次发送")
                }
                self.consumeAcceptedDraft(draftSnapshot, for: draftKey)
                self.pendingBusySends.append(PendingBusySend(id: requestId,
                                                             sessionID: sid,
                                                             text: text,
                                                             images: localImages,
                                                             mode: mode,
                                                             createdAt: Date()))
                self.errorText = nil
            } catch {
                self.errorText = "发送失败：\(error.localizedDescription)"
                self.restoreFailedDraft(draftSnapshot, for: draftKey)
            }
        }
    }

    /// 接受回执后仅移除被确认发送的部分；保留等待回执期间用户新输入的文字/图片。
    private func consumeAcceptedDraft(_ snapshot: ChatDraft, for key: String) {
        guard var current = drafts[key] else { return }
        if current.text == snapshot.text {
            current.text = ""
        } else if !snapshot.text.isEmpty, current.text.hasPrefix(snapshot.text) {
            current.text = String(current.text.dropFirst(snapshot.text.count))
        }
        let sentImageIDs = Set(snapshot.images.map(\.id))
        current.images.removeAll { sentImageIDs.contains($0.id) }
        let sentFileIDs = Set(snapshot.files.map(\.id))
        current.files.removeAll { sentFileIDs.contains($0.id) }
        if current.isEmpty { drafts.removeValue(forKey: key) } else { drafts[key] = current }
    }

    /// 下一轮开始时把最早一条已接受的繁忙发送落位为用户消息（带本地图片数据）。
    @discardableResult
    internal func materializePendingBusySend(for sid: String, sourceSeq: Int? = nil, turn: Int? = nil) -> Bool {
        guard let index = pendingBusySends.firstIndex(where: { $0.sessionID == sid }) else { return false }
        let item = pendingBusySends.remove(at: index)
        let message = ChatMessage(role: .user,
                                  text: item.text,
                                  imageAttachments: item.images,
                                  sourceSeq: sourceSeq,
                                  turn: turn ?? activeProcessTurn)
        messages.append(message)
        if let sourceSeq { historyMessageIDs[sourceSeq] = message.id }
        return true
    }


}
