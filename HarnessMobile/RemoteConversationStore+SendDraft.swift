import Foundation
import SwiftUI
import UIKit

/// 一次远程忙时发送（queue/steer）的本地快照：只属于本次请求，不共享 activeRestore* / pendingRetry 等普通发送状态。
private struct RemoteBusySendContext {
    let clientMessageId: String
    let text: String
    let mode: BusyEnterMode
    let draftKey: String
    let draftTextSnapshot: String
    let draftImageSnapshot: [PendingImageAttachment]
    let restoreText: String
    let restoreImages: [PendingImageAttachment]
    let files: [PendingFileAttachment]
    let localImages: [ChatImageAttachment]
    /// 发送开始前已知的最大 seq：对账时只认基线之后到达的新用户消息（避免同文旧消息误删待发条）。
    let baselineSeq: Int
}

@MainActor
extension RemoteConversationStore {


    // MARK: - 内存草稿（委托 App 根级存储，按 profile.id + sessionID 隔离）

    var currentDraftKey: String {
        RemoteChatDraftStore.key(profileID: profile.id, sessionID: history.sessionID)
    }

    func draftText(for key: String) -> String { draftStore.text(for: key) }
    func draftImages(for key: String) -> [PendingImageAttachment] { draftStore.images(for: key) }
    func draftFiles(for key: String) -> [PendingFileAttachment] { draftStore.files(for: key) }

    func setDraftText(_ text: String, for key: String?) {
        objectWillChange.send()
        draftStore.setText(text, for: key ?? currentDraftKey)
    }

    func appendDraftImages(_ images: [PendingImageAttachment], for key: String?) {
        guard !images.isEmpty else { return }
        objectWillChange.send()
        draftStore.appendImages(images, for: key ?? currentDraftKey)
    }

    func removeDraftImage(id: UUID, for key: String?) {
        objectWillChange.send()
        draftStore.removeImage(id: id, for: key ?? currentDraftKey)
    }

    func appendDraftFiles(_ files: [PendingFileAttachment], for key: String?) {
        guard !files.isEmpty else { return }
        objectWillChange.send()
        draftStore.appendFiles(files, for: key ?? currentDraftKey)
    }

    func removeDraftFile(id: UUID, for key: String?) {
        let resolvedKey = key ?? currentDraftKey
        objectWillChange.send()
        let removed = draftStore.files(for: resolvedKey).first { $0.id == id }
        draftStore.removeFile(id: id, for: resolvedKey)
        if let url = removed?.localFileURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func clearDraft(for key: String?) {
        let resolvedKey = key ?? currentDraftKey
        objectWillChange.send()
        let files = draftStore.files(for: resolvedKey)
        draftStore.clear(for: resolvedKey)
        cleanupStagedFiles(files)
    }

    /// 发送开始清空草稿时保留已快照的本地暂存副本；上传成功/失败恢复后再决定清理或回填。
    private func clearDraftKeepingStagedFiles(for key: String?) {
        objectWillChange.send()
        draftStore.clear(for: key ?? currentDraftKey)
    }

    func noteDraftFocus(for key: String) {
        draftStore.noteFocus(for: key)
    }

    func consumeDraftFocus(for key: String) -> Bool {
        draftStore.consumeFocus(for: key)
    }

    private func restoreDraftIfEmpty(_ text: String, images: [PendingImageAttachment] = []) {
        let files = activeRestoreFiles
        guard !text.isEmpty || !images.isEmpty || !files.isEmpty else { return }
        objectWillChange.send()
        draftStore.restoreIfEmpty(text: text, images: images, files: files, for: currentDraftKey)
        if !files.isEmpty {
            draftStore.appendFilesIfMissing(files, for: currentDraftKey)
        }
    }

    func dismissError() {
        transientErrorText = nil
        streamNoticeText = nil
        modelErrorText = nil
        dismissedErrorMessage = history.errorMessage
        objectWillChange.send()
    }


    // MARK: - 发送（build 92：文本/图片；乐观 + 幂等 clientMessageId + delivery 核对 + 草稿恢复）

    func send(_ rawText: String, images: [Data], busyMode: BusyEnterMode?) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard capabilities.canSend else {
            setActionError("当前为远程只读模式，无法发送消息。")
            return
        }
        guard images.count <= Self.maxOutboundImages else {
            setActionError("每条消息最多附带 \(Self.maxOutboundImages) 张图片，请先移除部分图片。")
            return
        }
        guard images.allSatisfy({ !$0.isEmpty }) else {
            setActionError("存在无法读取的空图片，请重新添加后再发送。")
            return
        }
        if busyMode != nil, !capabilities.supportsBusySend {
            setActionError("当前远程会话暂不支持排队或插话，请等待本轮回复完成。")
            return
        }
        let draftKey = currentDraftKey
        let draftFileSnapshot = draftStore.files(for: draftKey)
        guard !text.isEmpty || !images.isEmpty || !draftFileSnapshot.isEmpty else { return }
        guard isReady, currentSessionID != nil else {
            setActionError("远程会话尚未准备好，请稍后再试。")
            return
        }
        if isSending || activeSendClientMessageID != nil {
            // 生成中：仅带 busyMode 且能力位允许时走远程忙时发送；否则保持原语义（直接忽略）。
            if let mode = busyMode, capabilities.supportsBusySend {
                sendWhileBusy(text: text, images: images, files: draftFileSnapshot, draftKey: draftKey, mode: mode)
            }
            return
        }
        // 忙时发送请求仍在途（上传/等回执）时，即使当前回复已结束也不得走普通发送：
        // 否则同一份草稿会被普通发送与随后落定的忙时发送重复消费/删除暂存副本。
        guard !busySendInFlight else {
            setActionError("上一条发送仍在处理中，请稍候。")
            return
        }
        guard !isSending, activeSendClientMessageID == nil else { return }

        let clientMessageId: String
        if let retry = pendingRetry,
           retry.text == text,
           retry.images == images,
           retry.files == draftFileSnapshot {
            clientMessageId = retry.clientMessageId
        } else {
            clientMessageId = UUID().uuidString.lowercased()
        }
        pendingRetry = nil

        let draftTextSnapshot = draftStore.text(for: draftKey)
        let draftImageSnapshot = draftStore.images(for: draftKey)
        let hadDraft = !draftTextSnapshot.isEmpty
            || !draftImageSnapshot.isEmpty
            || !draftFileSnapshot.isEmpty
        let restoreText = draftTextSnapshot.isEmpty ? text : draftTextSnapshot
        let restoreImages = draftImageSnapshot.isEmpty
            ? images.enumerated().map { index, data in
                PendingImageAttachment(data: data,
                                       mediaType: "image/jpeg",
                                       name: "photo-\(index + 1).jpg")
            }
            : draftImageSnapshot
        let restoreFiles = draftFileSnapshot
        if hadDraft { clearDraftKeepingStagedFiles(for: draftKey) }

        let localImages = restoreImages.map {
            ChatImageAttachment.local(data: $0.data, name: $0.name, mediaType: $0.mediaType)
        }
        localSentImagesByClientID[clientMessageId] = localImages
        remapHistoryUserItems(clientMessageID: clientMessageId)
        let optimistic = OptimisticSend(clientMessageId: clientMessageId,
                                        text: text,
                                         message: ChatMessage(role: .user,
                                                              text: optimisticDisplayText(text, files: restoreFiles),
                                                              imageAttachments: localImages,
                                                              id: UUID(),
                                                              sourceSeq: nil),
                                        restoreImages: restoreImages)
        optimisticSends.append(optimistic)
        activeSendClientMessageID = clientMessageId
        activeRestoreSnapshot = (clientMessageId, restoreText, restoreImages)
        activeRestoreFiles = restoreFiles
        didHandOffActiveSend = false
        sendTask?.cancel()
        sendTask = Task { @MainActor [weak self] in
            await self?.performSend(text: text,
                                    images: images,
                                    files: restoreFiles,
                                    clientMessageId: clientMessageId,
                                    restoreText: restoreText,
                                    restoreImages: restoreImages)
            guard let self, self.activeSendClientMessageID == clientMessageId else { return }
            self.sendTask = nil
        }
        clearLiveActivityForNewSendIfNeeded()
        isSending = true
        lastTurnFailed = false
        turnStartedAt = nil
        turnEndedAt = nil
        activityItems = []
        resetStreamingDraftText()
        streamingDraftMessageID = UUID()
        streamingDraftTurn = nil
        hasFinalAssistantForCurrentTurn = false
        transientErrorText = nil
        streamNoticeText = nil
        modelErrorText = nil
        dismissedErrorMessage = history.errorMessage
    }

    internal func setActionError(_ message: String) {
        streamNoticeText = nil
        transientErrorText = message
    }

    private func performSend(text: String,
                             images: [Data],
                             files: [PendingFileAttachment],
                             clientMessageId: String,
                             restoreText: String,
                             restoreImages: [PendingImageAttachment]) async {
        do {
            let client = try makeClient()
            let outboundImages = try await prepareOutboundImages(images,
                                                                 client: client,
                                                                 sessionID: sessionID,
                                                                 restoreImages: restoreImages)
            let uploadedFiles = try await prepareOutboundFiles(files,
                                                               client: client,
                                                               sessionID: sessionID)
            guard isPendingSend(clientMessageId) else { return }
            // 图片/文件已上传完成、即将投递 prompt：此后取消走 stopSession，而不是本地撤回。
            didHandOffActiveSend = true
            let sendText = composedRemotePromptText(text, files: uploadedFiles)
            let reply = try await client.sendMessage(sessionId: sessionID,
                                                     text: sendText,
                                                     mode: nil,
                                                     clientMessageId: clientMessageId,
                                                     images: outboundImages)
            if (reply["handledAs"] as? String) == "command" {
                cleanupStagedFiles(files)
                activeRestoreFiles = []
                handleCommandAccepted(clientMessageId: clientMessageId)
                return
            }
            guard (reply["accepted"] as? Bool) == true else { throw AIHubDirectError.invalidResponse }
            cleanupStagedFiles(files)
            activeRestoreFiles = []
            guard isPendingSend(clientMessageId) else { return }
            // 已受理：保留乐观行/保持 isSending，等待 user/message → assistant/chunk → turn/end。
            transientErrorText = nil
            streamNoticeText = nil
        } catch {
            guard isPendingSend(clientMessageId) else { return }
            if !didHandOffActiveSend && (!images.isEmpty || !files.isEmpty) {
                handleImageUploadFailure(error,
                                         clientMessageId: clientMessageId,
                                         restoreText: restoreText,
                                         restoreImages: restoreImages)
                return
            }
            await handleSendFailure(error,
                                    text: text,
                                    clientMessageId: clientMessageId,
                                    restoreText: restoreText,
                                    restoreImages: restoreImages)
        }
    }

    /// 总原始字节 ≤ 1.5MB 全部 inline；否则逐张走 upload/begin→chunk→finish，失败 abort。
    private func prepareOutboundImages(_ images: [Data],
                                       client: AIHubDirectClient,
                                       sessionID sid: String,
                                       restoreImages: [PendingImageAttachment]) async throws -> [AIHubOutboundImage] {
        try await Self.prepareDraftOutboundImages(images, client: client, sessionID: sid, restoreImages: restoreImages,
                                                  inlineLimit: Self.inlineImageByteLimit)
    }

    /// 与既有会话发送共用的图片准备逻辑，供远程新建草稿首次发送复用。
    internal static func prepareDraftOutboundImages(_ images: [Data],
                                                    client: AIHubDirectClient,
                                                    sessionID sid: String,
                                                    restoreImages: [PendingImageAttachment],
                                                    inlineLimit: Int) async throws -> [AIHubOutboundImage] {
        guard !images.isEmpty else { return [] }
        let totalBytes = images.reduce(0) { $0 + $1.count }
        if totalBytes <= inlineLimit {
            return images.map { AIHubOutboundImage(mediaType: "image/jpeg", name: nil, source: .inline($0)) }
        }
        var result: [AIHubOutboundImage] = []
        result.reserveCapacity(images.count)
        for (index, data) in images.enumerated() {
            try Task.checkCancellation()
            let name = index < restoreImages.count ? restoreImages[index].name : "photo-\(index + 1).jpg"
            let uploadID = try await client.uploadImage(sessionId: sid, data: data, mediaType: "image/jpeg", name: name)
            try Task.checkCancellation()
            result.append(AIHubOutboundImage(mediaType: "image/jpeg", name: name, source: .uploaded(uploadId: uploadID)))
        }
        return result
    }

    /// 远程文件附件：读取手机本地暂存副本，逐个上传到电脑端本会话收件箱，失败/取消走 abort。
    private func prepareOutboundFiles(_ files: [PendingFileAttachment],
                                      client: AIHubDirectClient,
                                      sessionID sid: String) async throws -> [AIHubUploadedFile] {
        try await Self.prepareDraftOutboundFiles(files, client: client, sessionID: sid)
    }

    /// 与既有会话发送共用的文件准备逻辑，供远程新建草稿首次发送复用。
    internal static func prepareDraftOutboundFiles(_ files: [PendingFileAttachment],
                                                   client: AIHubDirectClient,
                                                   sessionID sid: String) async throws -> [AIHubUploadedFile] {
        guard !files.isEmpty else { return [] }
        var result: [AIHubUploadedFile] = []
        result.reserveCapacity(files.count)
        for file in files {
            try Task.checkCancellation()
            guard let url = file.localFileURL else {
                throw AIHubDirectError.invalidRequest("附件「\(file.name)」的本地副本不存在，请重新选择。")
            }
            let data = try await Task.detached(priority: .userInitiated) {
                try Data(contentsOf: url, options: .mappedIfSafe)
            }.value
            try Task.checkCancellation()
            guard !data.isEmpty else {
                throw AIHubDirectError.invalidRequest("附件「\(file.name)」为空，无法上传。")
            }
            let uploaded = try await client.uploadInboxFile(sessionId: sid, data: data, name: file.name)
            try Task.checkCancellation()
            result.append(uploaded)
        }
        return result
    }

    /// 插件约定：收件箱落盘文件的绝对路径写成 `@路径`（含空白时 `@"路径"`）随消息正文发给宿主。
    private func composedRemotePromptText(_ base: String, files: [AIHubUploadedFile]) -> String {
        Self.composedDraftPromptText(base, files: files)
    }

    /// 与既有会话发送共用的 `@路径` 正文拼装，供远程新建草稿首次发送复用。
    internal static func composedDraftPromptText(_ base: String, files: [AIHubUploadedFile]) -> String {
        guard !files.isEmpty else { return base }
        let header = "已上传文件（电脑端收件箱，可用文件工具读取）："
        let lines = files.map { file -> String in
            let mention = Self.remoteFileMention(path: file.path)
            return "- \(mention) （\(file.name)，\(Self.draftFileSizeText(file.bytes))）"
        }
        let note = header + "\n" + lines.joined(separator: "\n")
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? note : trimmed + "\n\n" + note
    }

    private static func remoteFileMention(path: String) -> String {
        let needsQuote = path.rangeOfCharacter(from: .whitespacesAndNewlines) != nil
        return needsQuote ? "@\"\(path)\"" : "@\(path)"
    }

    private static func draftFileSizeText(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024.0) }
        return String(format: "%.1f MB", Double(bytes) / (1024.0 * 1024.0))
    }

    private func optimisticDisplayText(_ text: String, files: [PendingFileAttachment]) -> String {
        guard !files.isEmpty else { return text }
        let note = "已附加文件：\n" + files.map { "- \($0.name)" }.joined(separator: "\n")
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? note : trimmed + "\n\n" + note
    }

    internal func cleanupStagedFiles(_ files: [PendingFileAttachment]) {
        Self.cleanupDraftStagedFiles(files)
    }

    /// 与既有会话发送共用的暂存副本清理，供远程新建草稿成功后复用。
    internal static func cleanupDraftStagedFiles(_ files: [PendingFileAttachment]) {
        for file in files {
            guard let url = file.localFileURL else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// 上传发生在 prompt 投递之前：不清能力位，恢复文字+图片+文件草稿并报真实中文原因。
    private func handleImageUploadFailure(_ error: Error,
                                          clientMessageId: String,
                                          restoreText: String,
                                          restoreImages: [PendingImageAttachment]) {
        let isPermission = (error as? AIHubDirectError).map { hub in
            if case .permissionDenied = hub { return true }
            if case .http(let status, _, _, _) = hub { return status == 403 }
            return false
        } ?? false
        let attachmentLabel = activeRestoreFiles.isEmpty ? "图片" : "附件"
        let retained = activeRestoreFiles.isEmpty ? "文字和图片草稿已保留。" : "文字、图片和文件草稿已保留。"
        let message = isPermission
            ? "无法发送\(attachmentLabel)：当前电脑端未授予文件传输（transfer）权限，\(retained)"
            : "\(attachmentLabel)上传失败：\(Self.cleanDetail(errorMessage(of: error)))，草稿已保留。"
        appendDiagnostic("image upload failed \(diagnosticErrorSummary(error))")
        failPendingSend(clientMessageId: clientMessageId,
                        restoreText: restoreText,
                        restoreImages: restoreImages,
                        errorMessage: message,
                        keepRetryID: false)
    }

    /// 去掉错误文案尾部句号，避免与后续中文分句标点叠用。
    private static func cleanDetail(_ raw: String) -> String {
        let detail = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.hasSuffix("。") ? String(detail.dropLast()) : detail
    }

    private func handleCommandAccepted(clientMessageId: String) {
        guard let index = optimisticSends.firstIndex(where: { $0.clientMessageId == clientMessageId }) else { return }
        optimisticSends.remove(at: index)
        if activeSendClientMessageID == clientMessageId { activeSendClientMessageID = nil }
        if pendingRetry?.clientMessageId == clientMessageId { pendingRetry = nil }
        if activeRestoreSnapshot?.clientMessageId == clientMessageId { activeRestoreSnapshot = nil }
        activeRestoreFiles = []
        if sendTask != nil { sendTask = nil }
        didHandOffActiveSend = false
        isSending = false
        resetStreamingDraftText()
        streamingDraftMessageID = nil
        streamingDraftTurn = nil
        hasFinalAssistantForCurrentTurn = false
        setActionError("已作为电脑端命令处理（当前远程输入暂不显示命令输出）。")
    }

    private func handleSendFailure(_ error: Error,
                                   text: String,
                                   clientMessageId: String,
                                   restoreText: String,
                                   restoreImages: [PendingImageAttachment]) async {
        guard let hub = error as? AIHubDirectError else {
            await resolveUncertainSend(error: error,
                                       clientMessageId: clientMessageId,
                                       restoreText: restoreText,
                                       restoreImages: restoreImages)
            return
        }
        switch hub {
        case .http(let status, let code, _, _):
            if status == 403 {
                downgradeToReadOnly()
                failPendingSend(clientMessageId: clientMessageId,
                                restoreText: restoreText,
                                restoreImages: restoreImages,
                                errorMessage: "发送被拒绝：\(hub.localizedDescription)",
                                keepRetryID: false)
            } else if status == 404 || code == "session-not-found" {
                failPendingSend(clientMessageId: clientMessageId,
                                restoreText: restoreText,
                                restoreImages: restoreImages,
                                errorMessage: "会话不存在或已在电脑端删除，无法发送。",
                                keepRetryID: false)
            } else if status >= 500 {
                await resolveUncertainSend(error: hub,
                                           clientMessageId: clientMessageId,
                                           restoreText: restoreText,
                                           restoreImages: restoreImages)
            } else {
                failPendingSend(clientMessageId: clientMessageId,
                                restoreText: restoreText,
                                restoreImages: restoreImages,
                                errorMessage: "发送失败：\(hub.localizedDescription)",
                                keepRetryID: false)
            }
        case .permissionDenied:
            downgradeToReadOnly()
            failPendingSend(clientMessageId: clientMessageId,
                            restoreText: restoreText,
                            restoreImages: restoreImages,
                            errorMessage: "发送被拒绝：\(hub.localizedDescription)",
                            keepRetryID: false)
        case .outsideAllowed, .sessionActive:
            failPendingSend(clientMessageId: clientMessageId,
                            restoreText: restoreText,
                            restoreImages: restoreImages,
                            errorMessage: "发送失败：\(hub.localizedDescription)",
                            keepRetryID: false)
        case .network, .invalidResponse, .invalidTicket:
            await resolveUncertainSend(error: hub,
                                       clientMessageId: clientMessageId,
                                       restoreText: restoreText,
                                       restoreImages: restoreImages)
        case .decryptionFailed, .unsupportedCompression:
            // 服务端已响应但客户端无法解码：结果不明，先确认投递状态再决定恢复草稿/保留等待。
            await resolveUncertainSend(error: hub,
                                       clientMessageId: clientMessageId,
                                       restoreText: restoreText,
                                       restoreImages: restoreImages)
        case .rateLimited:
            failPendingSend(clientMessageId: clientMessageId,
                            restoreText: restoreText,
                            restoreImages: restoreImages,
                            errorMessage: hub.localizedDescription,
                            keepRetryID: true)
        case .unauthorized, .invalidCredentials, .invalidBaseURL, .invalidRequest:
            failPendingSend(clientMessageId: clientMessageId,
                            restoreText: restoreText,
                            restoreImages: restoreImages,
                            errorMessage: "发送失败：\(hub.localizedDescription)",
                            keepRetryID: false)
        }
    }

    private func resolveUncertainSend(error: Error,
                                      clientMessageId: String,
                                      restoreText: String,
                                      restoreImages: [PendingImageAttachment]) async {
        guard isPendingSend(clientMessageId) else { return }
        do {
            let client = try makeClient()
            let reply = try await client.getDelivery(sessionId: sessionID, clientMessageId: clientMessageId)
            guard isPendingSend(clientMessageId) else { return }
            if (reply["delivered"] as? Bool) == true {
                // 已送达：保留乐观行与 isSending，等待流/快照补齐真实消息与后续回复。
                cleanupStagedFiles(activeRestoreFiles)
                activeRestoreFiles = []
                streamNoticeText = nil
                if transientErrorText == Self.reconnectNotice { transientErrorText = nil }
                if streamTask == nil { startStreaming() }
                return
            }
            failPendingSend(clientMessageId: clientMessageId,
                            restoreText: restoreText,
                            restoreImages: restoreImages,
                            errorMessage: "消息未送达电脑端，已恢复草稿；重试将复用同一请求编号。",
                            keepRetryID: true)
        } catch let deliveryError as AIHubDirectError {
            guard isPendingSend(clientMessageId) else { return }
            switch deliveryError {
            case .http(let status, let code, _, _):
                if status == 404 || code == "session-not-found" {
                    failPendingSend(clientMessageId: clientMessageId,
                                    restoreText: restoreText,
                                    restoreImages: restoreImages,
                                    errorMessage: "会话不存在或已在电脑端删除，无法发送。",
                                    keepRetryID: false)
                } else if status == 403 {
                    downgradeToReadOnly()
                    failPendingSend(clientMessageId: clientMessageId,
                                    restoreText: restoreText,
                                    restoreImages: restoreImages,
                                    errorMessage: "无法确认发送结果：\(deliveryError.localizedDescription)",
                                    keepRetryID: true)
                } else {
                    failPendingSend(clientMessageId: clientMessageId,
                                    restoreText: restoreText,
                                    restoreImages: restoreImages,
                                    errorMessage: "发送结果尚未确认（\(errorMessage(of: deliveryError))），已恢复草稿；可直接重试，将复用同一请求编号。",
                                    keepRetryID: true)
                }
            case .permissionDenied:
                downgradeToReadOnly()
                failPendingSend(clientMessageId: clientMessageId,
                                restoreText: restoreText,
                                restoreImages: restoreImages,
                                errorMessage: "无法确认发送结果：\(deliveryError.localizedDescription)",
                                keepRetryID: true)
            case .unauthorized, .invalidCredentials, .invalidBaseURL:
                failPendingSend(clientMessageId: clientMessageId,
                                restoreText: restoreText,
                                restoreImages: restoreImages,
                                errorMessage: "无法确认发送结果：\(deliveryError.localizedDescription)",
                                keepRetryID: true)
            default:
                failPendingSend(clientMessageId: clientMessageId,
                                restoreText: restoreText,
                                restoreImages: restoreImages,
                                errorMessage: "发送结果尚未确认（\(errorMessage(of: deliveryError))），已恢复草稿；可直接重试，将复用同一请求编号。",
                                keepRetryID: true)
            }
        } catch {
            guard isPendingSend(clientMessageId) else { return }
            failPendingSend(clientMessageId: clientMessageId,
                            restoreText: restoreText,
                            restoreImages: restoreImages,
                            errorMessage: "发送结果尚未确认（\(error.localizedDescription)），已恢复草稿；可直接重试，将复用同一请求编号。",
                            keepRetryID: true)
        }
    }

    private func failPendingSend(clientMessageId: String,
                                 restoreText: String,
                                 restoreImages: [PendingImageAttachment],
                                 errorMessage: String,
                                 keepRetryID: Bool) {
        let wasPending = optimisticSends.contains { $0.clientMessageId == clientMessageId }
            || activeSendClientMessageID == clientMessageId
        optimisticSends.removeAll { $0.clientMessageId == clientMessageId }
        if activeSendClientMessageID == clientMessageId { activeSendClientMessageID = nil }
        if keepRetryID {
            pendingRetry = PendingRetry(text: restoreText.trimmingCharacters(in: .whitespacesAndNewlines),
                                        clientMessageId: clientMessageId,
                                        images: restoreImages.map(\.data),
                                        files: activeRestoreFiles)
        } else if pendingRetry?.clientMessageId == clientMessageId {
            pendingRetry = nil
        }
        localSentImagesByClientID.removeValue(forKey: clientMessageId)
        if activeRestoreSnapshot?.clientMessageId == clientMessageId { activeRestoreSnapshot = nil }
        didHandOffActiveSend = false
        if sendTask != nil { sendTask = nil }
        if wasPending {
            isSending = false
            resetStreamingDraftText()
            streamingDraftMessageID = nil
            streamingDraftTurn = nil
            hasFinalAssistantForCurrentTurn = false
            restoreDraftIfEmpty(restoreText, images: restoreImages)
        }
        setActionError(errorMessage)
    }

    // MARK: - 生成中发送（远程 queue / steer：与当前回复的流式状态完全隔离）

    /// 由 RemoteChatView 跟随 `AppSettings.effectiveRemoteBusyEnterMode`（统一=引擎镜像，分开=独立偏好）同步远程默认模式（不改本机引擎设置）。
    internal func setRemoteBusyEnterMode(_ mode: BusyEnterMode) {
        guard busyEnterMode != mode else { return }
        busyEnterMode = mode
    }

    /// steer 打断旧轮基线：只在已知当前 turn 时登记，避免 `Int.max` 基线永久残留；旧轮迟到 turn/end 据此保护新轮。
    internal func recordSteerInterruptBaseline() {
        let currentTurn = [rawLiveActivityGroup?.turn, streamingDraftTurn].compactMap { $0 }.max()
        guard let currentTurn else { return }
        steerInterruptBaselineTurn = max(steerInterruptBaselineTurn ?? 0, currentTurn)
    }

    /// 忙碌时发送：不清当前回复的 isSending / streamingDraft* / activity / activeSend*；
    /// 草稿在官方 accepted=true 前保留，受理后按快照精确移除，失败按快照恢复（不覆盖用户新输入）。
    private func sendWhileBusy(text: String,
                               images: [Data],
                               files: [PendingFileAttachment],
                               draftKey: String,
                               mode: BusyEnterMode) {
        guard capabilities.canSend else {
            setActionError("当前为远程只读模式，无法发送消息。")
            return
        }
        guard !busySendInFlight else { return }
        // 对齐本机输入栏：生成中不执行斜杠命令（远程命令同样不支持）。
        guard !text.hasPrefix("/") else {
            setActionError("生成中暂不能执行斜杠命令，请先停止或等当前回复完成后再发送。")
            return
        }
        busySendInFlight = true
        let draftTextSnapshot = draftStore.text(for: draftKey)
        let draftImageSnapshot = draftStore.images(for: draftKey)
        let restoreText = draftTextSnapshot.isEmpty ? text : draftTextSnapshot
        let restoreImages = draftImageSnapshot.isEmpty
            ? images.enumerated().map { index, data in
                PendingImageAttachment(data: data,
                                       mediaType: "image/jpeg",
                                       name: "photo-\(index + 1).jpg")
            }
            : draftImageSnapshot
        let localImages = restoreImages.map {
            ChatImageAttachment.local(data: $0.data, name: $0.name, mediaType: $0.mediaType)
        }
        let context = RemoteBusySendContext(clientMessageId: UUID().uuidString.lowercased(),
                                            text: text,
                                            mode: mode,
                                            draftKey: draftKey,
                                            draftTextSnapshot: draftTextSnapshot,
                                            draftImageSnapshot: draftImageSnapshot,
                                            restoreText: restoreText,
                                            restoreImages: restoreImages,
                                            files: files,
                                            localImages: localImages,
                                            baselineSeq: max(history.lastSeq, liveMessages.compactMap(\.sourceSeq).max() ?? 0))
        // 强持有 self 直到回执落定：页面 pop 后仍能按 accepted 正确消费/失败恢复草稿。
        Task { @MainActor in
            await self.performBusySend(context, images: images)
            self.busySendInFlight = false
        }
    }

    private func performBusySend(_ context: RemoteBusySendContext, images: [Data]) async {
        do {
            let client = try makeClient()
            let outboundImages = try await prepareOutboundImages(images,
                                                                 client: client,
                                                                 sessionID: sessionID,
                                                                 restoreImages: context.restoreImages)
            let uploadedFiles = try await prepareOutboundFiles(context.files,
                                                               client: client,
                                                               sessionID: sessionID)
            let sendText = composedRemotePromptText(context.text, files: uploadedFiles)
            // 仅忙时发送显式下发 mode；普通发送仍由 performSend 走 mode: nil。
            let reply = try await client.sendMessage(sessionId: sessionID,
                                                     text: sendText,
                                                     mode: context.mode.rawValue,
                                                     clientMessageId: context.clientMessageId,
                                                     images: outboundImages)
            if (reply["handledAs"] as? String) == "command" {
                failBusySend(message: "生成中暂不能执行斜杠命令，请先停止或等当前回复完成后再发送。", context: context)
                return
            }
            guard (reply["accepted"] as? Bool) == true else { throw AIHubDirectError.invalidResponse }
            acceptBusySend(context)
        } catch {
            await handleBusySendFailure(error, context: context)
        }
    }

    /// 官方已受理：精确移除本次发送的草稿部分、缓存本地图片、记录基线；消息若已落位（极快回显/送达核对）则不挂待发条。
    private func acceptBusySend(_ context: RemoteBusySendContext) {
        consumeAcceptedBusyDraft(context)
        cleanupStagedFiles(context.files)
        localSentImagesByClientID[context.clientMessageId] = context.localImages
        busySendBaselineSeq[context.clientMessageId] = context.baselineSeq
        if context.mode == .steer { recordSteerInterruptBaseline() }
        let pending = PendingBusySend(id: context.clientMessageId,
                                      sessionID: sessionID,
                                      text: context.text,
                                      images: context.localImages,
                                      mode: context.mode,
                                      createdAt: Date())
        // 队列帧可能早于本次 HTTP 回执到达并已展示同一条；此时不再追加本地乐观项，避免同句两条。
        let alreadyInQueue = queuedBusyItems.contains { $0.clientMessageID == pending.id }
        if isBusySendAlreadyLanded(pending) || alreadyInQueue {
            busySendBaselineSeq.removeValue(forKey: context.clientMessageId)
        } else {
            pendingBusySends.append(pending)
        }
        if transientErrorText != nil { transientErrorText = nil }
    }

    /// 受理后回执可能晚于 SSE `user/message`：落位检查避免追加一条永远不会被清掉的待发条。
    private func isBusySendAlreadyLanded(_ pending: PendingBusySend) -> Bool {
        let baseline = busySendBaselineSeq[pending.id] ?? 0
        for item in history.items where item.role == "user" {
            if let cid = normalizedClientMessageID(item.clientMessageId), cid == pending.id { return true }
            if item.seq > baseline, Self.busySendTextMatches(pending.text, item.text) { return true }
        }
        for live in liveMessages where live.role == .user {
            if let seq = live.sourceSeq, seq <= baseline { continue }
            if Self.busySendTextMatches(pending.text, live.text) { return true }
        }
        return false
    }

    /// 把已受理的发送内容从草稿移除：只移除快照里的正文前缀与附件；保留等待回执期间用户新输入/新附件。
    private func consumeAcceptedBusyDraft(_ context: RemoteBusySendContext) {
        objectWillChange.send()
        let key = context.draftKey
        var currentText = draftStore.text(for: key)
        if currentText == context.draftTextSnapshot {
            currentText = ""
        } else if !context.draftTextSnapshot.isEmpty, currentText.hasPrefix(context.draftTextSnapshot) {
            currentText = String(currentText.dropFirst(context.draftTextSnapshot.count))
        }
        if currentText != draftStore.text(for: key) {
            draftStore.setText(currentText, for: key)
        }
        let sentImageIDs = Set(context.draftImageSnapshot.map(\.id))
        if !sentImageIDs.isEmpty {
            for image in draftStore.images(for: key) where sentImageIDs.contains(image.id) {
                draftStore.removeImage(id: image.id, for: key)
            }
        }
        let sentFileIDs = Set(context.files.map(\.id))
        if !sentFileIDs.isEmpty {
            for file in draftStore.files(for: key) where sentFileIDs.contains(file.id) {
                draftStore.removeFile(id: file.id, for: key)
            }
        }
    }

    /// 失败/拒绝后回填草稿：只补缺失内容，不覆盖用户等待回执期间新输入的文字与附件（对齐本机 restoreFailedDraft）。
    private func restoreFailedBusyDraft(_ context: RemoteBusySendContext) {
        guard !context.restoreText.isEmpty || !context.restoreImages.isEmpty || !context.files.isEmpty else { return }
        objectWillChange.send()
        let key = context.draftKey
        if !context.restoreText.isEmpty {
            let currentText = draftStore.text(for: key)
            if currentText.isEmpty {
                draftStore.setText(context.restoreText, for: key)
            } else if !currentText.hasPrefix(context.restoreText) {
                let separator = context.restoreText.hasSuffix("\n") ? "" : "\n"
                draftStore.setText(context.restoreText + separator + currentText, for: key)
            }
        }
        let currentImageIDs = Set(draftStore.images(for: key).map(\.id))
        let missingImages = context.restoreImages.filter { !currentImageIDs.contains($0.id) }
        if !missingImages.isEmpty {
            draftStore.appendImages(missingImages, for: key)
        }
        let currentFileIDs = Set(draftStore.files(for: key).map(\.id))
        let missingFiles = context.files.filter { !currentFileIDs.contains($0.id) }
        if !missingFiles.isEmpty {
            draftStore.appendFiles(missingFiles, for: key)
        }
    }

    /// 忙时发送失败：只撤本次快照/缓存并报真实错误；不动当前回复的 isSending / 流式草稿 / 活动 / activeSend*。
    private func failBusySend(message: String, context: RemoteBusySendContext) {
        busySendBaselineSeq.removeValue(forKey: context.clientMessageId)
        localSentImagesByClientID.removeValue(forKey: context.clientMessageId)
        // 暂存文件副本仍被恢复后的草稿引用：此处不清理 localFileURL。
        restoreFailedBusyDraft(context)
        setActionError(message)
    }

    private func handleBusySendFailure(_ error: Error, context: RemoteBusySendContext) async {
        guard let hub = error as? AIHubDirectError else {
            await resolveBusySendUncertainty(error, context: context)
            return
        }
        switch hub {
        case .http(let status, let code, _, _):
            if status == 403 {
                downgradeToReadOnly()
                failBusySend(message: "发送被拒绝：\(hub.localizedDescription)", context: context)
            } else if status == 404 || code == "session-not-found" {
                failBusySend(message: "会话不存在或已在电脑端删除，无法发送。", context: context)
            } else if status >= 500 {
                await resolveBusySendUncertainty(hub, context: context)
            } else {
                failBusySend(message: "发送失败：\(hub.localizedDescription)", context: context)
            }
        case .permissionDenied:
            downgradeToReadOnly()
            failBusySend(message: "发送被拒绝：\(hub.localizedDescription)", context: context)
        case .outsideAllowed, .sessionActive, .rateLimited,
             .unauthorized, .invalidCredentials, .invalidBaseURL, .invalidRequest:
            failBusySend(message: "发送失败：\(hub.localizedDescription)", context: context)
        case .network, .invalidResponse, .invalidTicket, .decryptionFailed, .unsupportedCompression:
            await resolveBusySendUncertainty(hub, context: context)
        }
    }

    /// 结果不明（网络/5xx/响应不可解码）：按同一 clientMessageId 核对投递；已送达按受理处理，否则恢复草稿。
    private func resolveBusySendUncertainty(_ error: Error, context: RemoteBusySendContext) async {
        do {
            let client = try makeClient()
            let reply = try await client.getDelivery(sessionId: sessionID, clientMessageId: context.clientMessageId)
            if (reply["delivered"] as? Bool) == true {
                acceptBusySend(context)
                return
            }
            failBusySend(message: "消息未送达电脑端，已恢复草稿。", context: context)
        } catch {
            failBusySend(message: "发送结果尚未确认（\(errorMessage(of: error))），已恢复草稿；请先核对电脑端对话再重试。", context: context)
        }
    }

    // MARK: - 忙时发送对账（历史/SSE 到达后移除已落位的待发条）

    /// 历史用户项匹配：优先 clientMessageId 精确匹配；文本兜底要求 seq 在受理基线之后，并容忍远程文件附带的 `@路径` 说明。
    private static func busySendTextMatches(_ pendingText: String, _ itemText: String) -> Bool {
        let expected = pendingText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expected.isEmpty else { return false }
        let actual = itemText.trimmingCharacters(in: .whitespacesAndNewlines)
        if actual == expected { return true }
        return actual.hasPrefix(expected + "\n\n已上传文件（电脑端收件箱")
    }

    /// 权威历史更新后对账（historyItemsDidChange → 首屏/刷新/resync/翻页/turn 结束后的 refreshRemote）。
    internal func reconcilePendingBusySendsWithHistory(_ items: [RemoteHistoryItem]) {
        guard !pendingBusySends.isEmpty else { return }
        let sid = sessionID
        var removedIDs: [String] = []
        let kept = pendingBusySends.filter { pending in
            guard pending.sessionID == sid else { return true }
            let baseline = busySendBaselineSeq[pending.id] ?? 0
            let matched = items.contains { item in
                guard item.role == "user" else { return false }
                if let cid = normalizedClientMessageID(item.clientMessageId), cid == pending.id { return true }
                return item.seq > baseline && Self.busySendTextMatches(pending.text, item.text)
            }
            if matched { removedIDs.append(pending.id) }
            return !matched
        }
        guard !removedIDs.isEmpty else { return }
        pendingBusySends = kept
        for id in removedIDs { busySendBaselineSeq.removeValue(forKey: id) }
    }

    /// SSE `user/message` 到达：按 clientMessageId（含 `mobile:` rpcId）精确移除；
    /// 无精确命中时才用文本兜底，且要求事件 seq 严格大于该条待发条的受理基线（与历史侧一致）；
    /// 事件无 seq（重连/乱序）时保守地不靠文本删除，等 cid 精确命中或历史刷新对账。
    internal func reconcilePendingBusySendOnLiveUserMessage(clientMessageId: String?, text: String, seq: Int?) {
        guard !pendingBusySends.isEmpty else { return }
        let exactHit = clientMessageId.map { cid in
            pendingBusySends.contains { $0.sessionID == sessionID && $0.id == cid }
        } ?? false
        var removedIDs: [String] = []
        for pending in pendingBusySends where pending.sessionID == sessionID {
            if let cid = clientMessageId, cid == pending.id {
                removedIDs.append(pending.id)
            } else if !exactHit, let seq {
                // 文本兜底：仅在无精确命中、事件带 seq 且严格晚于该条受理基线时使用，避免同文旧消息/回放提前删待发条。
                let baseline = busySendBaselineSeq[pending.id] ?? 0
                if seq > baseline, Self.busySendTextMatches(pending.text, text) {
                    removedIDs.append(pending.id)
                }
            }
        }
        guard !removedIDs.isEmpty else { return }
        let removedSet = Set(removedIDs)
        pendingBusySends.removeAll { removedSet.contains($0.id) }
        for id in removedIDs { busySendBaselineSeq.removeValue(forKey: id) }
    }

    // MARK: - 停止（仅请求取消；等 turn/end 决定状态）

    func cancelCurrentTurn() {
        guard isSending, capabilities.canStop, !stopRequestInFlight else { return }
        if let cid = activeSendClientMessageID, !didHandOffActiveSend {
            // 上传/等待受理阶段尚未把 prompt 交给电脑端：本地取消并恢复草稿，不发 stopSession。
            let snapshot = activeRestoreSnapshot
            sendTask?.cancel()
            sendTask = nil
            let restoreText = snapshot?.text ?? optimisticSends.first(where: { $0.clientMessageId == cid })?.text ?? ""
            let restoreImages = snapshot?.images ?? optimisticSends.first(where: { $0.clientMessageId == cid })?.restoreImages ?? []
            failPendingSend(clientMessageId: cid,
                            restoreText: restoreText,
                            restoreImages: restoreImages,
                            errorMessage: "已取消发送，草稿已恢复。",
                            keepRetryID: false)
            // 用户主动取消不是错误：草稿已恢复，不显示红色错误横幅。
            transientErrorText = nil
            streamNoticeText = nil
            return
        }
        stopRequestInFlight = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.stopRequestInFlight = false }
            do {
                let client = try self.makeClient()
                let reply = try await client.stopSession(sessionId: self.sessionID)
                guard (reply["accepted"] as? Bool) == true else { throw AIHubDirectError.invalidResponse }
                // 成功只表示取消已受理：保持 isSending，等待流中的 turn/end。
            } catch {
                self.handleStopFailure(error)
            }
        }
    }

    private func handleStopFailure(_ error: Error) {
        if let hub = error as? AIHubDirectError {
            if case .http(let status, _, _, _) = hub, status == 403 {
                downgradeToReadOnly()
            } else if case .permissionDenied = hub {
                downgradeToReadOnly()
            }
        }
        setActionError("停止请求失败：\(errorMessage(of: error))")
    }


    // MARK: - 其余只读安全默认（不支持的命令）

    func executeSlashCommand(_ line: String, images: [Data]) async -> SlashCommandResult {
        SlashCommandResult(kind: .error, text: "远程会话当前仅支持文本消息，暂不支持执行斜杠命令。")
    }

    /// 提交远程审批结论（POST `approval/respond`）。仅 `accepted: true` 才清卡；
    /// 409 not-pending / 403 / 网络等错误保留卡片并写入真实错误，绝不静默清卡。
    /// 在途 Task 绑定本次令牌与卡身份：只有令牌仍当前、会话未切、当前卡与发起时一致，才清卡/写错误；
    /// defer 也只复位自己那次 busy，换卡/resync/结算后旧 Task 返回不得影响新卡。

}
