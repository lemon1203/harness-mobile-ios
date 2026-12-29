import Foundation
import Combine
import SwiftUI
import UIKit

struct SessionDeleteReceipt {
    let id: String
    let action: String
    let ok: Bool
    let value: JSONObject?
    let rawValue: Any?
    let errorCode: String?
    let errorMessage: String?
}

@MainActor
extension ConversationStore {

    // MARK: - 会话删除（后端 session-delete 插件：普通 HTTP 路由，非 client-request envelope）

    private static let sessionDeletePingPath = "/api/dsh-session-delete-api/ping"
    internal static let sessionDeleteApplyPath = "/api/dsh-session-delete-api/apply"
    internal static let sessionDeleteListPath = "/api/dsh-session-delete-api/list"
    internal static let sessionDeleteArchiveListPath = "/api/dsh-session-delete-api/archive-list"

    /// 探测删除插件：GET ping 必须返回 pong；404/异常均给出中文「删除插件暂不可用」，绝不继续调用 apply。
    internal func ensureSessionDeleteAvailable(_ client: ChatTransport) async throws {
        guard client.supportsSessionDelete else {
            throw WebEngineError(message: "删除插件暂不可用（此连接不支持 session-delete）", statusCode: 404, code: "plugin-unavailable")
        }
        do {
            let value = try await client.rawRouteJSON(path: Self.sessionDeletePingPath, method: "GET", timeout: 8)
            guard let pong = value as? String, pong == "pong" else {
                throw WebEngineError(message: "删除插件暂不可用：ping 响应异常")
            }
        } catch let error as WebEngineError {
            if error.statusCode == 404 || error.code == "not-found" {
                throw WebEngineError(message: "删除插件暂不可用（后端未加载 session-delete）", statusCode: 404, code: "plugin-unavailable")
            }
            throw WebEngineError(message: "删除插件暂不可用：\(error.localizedDescription)", statusCode: error.statusCode, code: error.code)
        } catch {
            throw WebEngineError(message: "删除插件暂不可用：\(error.localizedDescription)")
        }
    }

    internal func parseSessionDeleteReceipts(_ raw: Any) -> [SessionDeleteReceipt] {
        var items: [JSONObject] = []
        if let list = raw as? [JSONObject] { items = list }
        else if let single = raw as? JSONObject { items = [single] }
        return items.map { item in
            let rawValue = item["value"]
            let value = rawValue as? JSONObject
            let error = item["error"] as? JSONObject
            return SessionDeleteReceipt(id: item["id"] as? String ?? "",
                                        action: item["action"] as? String ?? "",
                                        ok: (item["ok"] as? Bool) ?? false,
                                        value: value,
                                        rawValue: rawValue,
                                        errorCode: (error?["code"] as? String) ?? (item["code"] as? String),
                                        errorMessage: (error?["message"] as? String) ?? (item["message"] as? String))
        }
    }

    /// 把插件/路由错误翻译为中文，保留关键信息（sessiondelete/live → 先停止；not-found 等）。
    internal func friendlySessionDeleteError(code: String?, message: String?, action: String) -> String {
        let raw = (message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerCode = (code ?? "").lowercased()
        let lowerMessage = raw.lowercased()
        let isLive = lowerCode.contains("live") || lowerCode.contains("running") || lowerCode.contains("busy")
            || lowerMessage.contains("sessiondelete/live") || lowerMessage.contains("is running") || lowerMessage.contains("currently running")
        if isLive {
            let verb: String
            switch action {
            case "restore": verb = "恢复"
            case "unarchive": verb = "取消归档"
            default: verb = "删除"
            }
            return "该会话正在运行，请先停止后再\(verb)。\(raw.isEmpty ? "" : "（\(raw)）")"
        }
        let isMissing = lowerCode.contains("not-found") || lowerCode.contains("notfound") || lowerCode.contains("missing")
            || lowerMessage.contains("not found") || lowerMessage.contains("no such")
        if isMissing {
            return "会话不存在或已被移走（可能已被删除），请刷新会话列表。\(raw.isEmpty ? "" : "（\(raw)）")"
        }
        let actionName: String
        switch action {
        case "purge": actionName = "彻底删除失败"
        case "restore": actionName = "恢复失败"
        case "unarchive": actionName = "取消归档失败"
        case "delete": actionName = "移入回收站失败"
        default: actionName = "操作失败"
        }
        if !raw.isEmpty {
            if let code, !code.isEmpty { return "\(actionName)：\(raw)（\(code)）" }
            return "\(actionName)：\(raw)"
        }
        if let code, !code.isEmpty { return "\(actionName)：\(code)" }
        return "\(actionName)，请稍后重试"
    }

    internal func mappedSessionDeleteEngineError(_ error: WebEngineError, action: String) -> WebEngineError {
        if error.statusCode == 404 || error.code == "not-found" || error.code == "plugin-unavailable" {
            return WebEngineError(message: "删除插件暂不可用（后端未加载 session-delete）", statusCode: 404, code: "plugin-unavailable")
        }
        let alreadyFriendly = error.message.hasPrefix("删除插件暂不可用")
            || error.message.hasPrefix("移入回收站失败")
            || error.message.hasPrefix("彻底删除失败")
            || error.message.hasPrefix("恢复失败")
            || error.message.hasPrefix("取消归档失败")
            || error.message.hasPrefix("该会话正在运行")
            || error.message.hasPrefix("会话不存在或已被移走")
        if alreadyFriendly { return error }
        return WebEngineError(message: friendlySessionDeleteError(code: error.code, message: error.localizedDescription, action: action),
                              statusCode: error.statusCode,
                              code: error.code)
    }

    /// 删除当前会话前先脱离活动状态（取消 follow、清 sessionId/messages 等），
    /// 防止 task-8 的 createOrReuseBlankSession 把即将被删除的 id 当作可复用 blank。
    private func detachActiveSessionForDelete() -> (id: String, title: String)? {
        guard let id = sessionId else { return nil }
        let previousTitle = currentTitle
        errorText = nil
        followTask?.cancel()
        followTask = nil
        resetHistoryState()
        pendingBusySends.removeAll { $0.sessionID == id }
        statsRefreshTask?.cancel()
        statsRefreshTask = nil
        sessionId = nil
        messages = []
        toolCalls = [:]
        liveAssistantId = nil
        pendingApproval = nil
        currentTitle = "新会话"
        isReady = false
        activityItems = []
        activityIndexByCallId = [:]
        reasoningIndex = nil
        turnStartedAt = nil
        turnEndedAt = nil
        lastTurnFailed = false
        resetSessionStats()
        slashCommands = []
        return (id, previousTitle)
    }

    /// 删除失败（如插件拒绝运行中的会话）时恢复被脱离的当前会话：重新打开 follow 拉回历史快照与投影。
    private func restoreActiveSessionAfterFailedDelete(id: String, title: String) async {
        guard let client, let mux else { return }
        errorText = nil
        followTask?.cancel()
        followTask = nil
        sessionId = id
        currentTitle = title
        messages = []
        toolCalls = [:]
        liveAssistantId = nil
        pendingApproval = nil
        activityItems = []
        activityIndexByCallId = [:]
        reasoningIndex = nil
        turnStartedAt = nil
        turnEndedAt = nil
        lastTurnFailed = false
        resetSessionStats()
        slashCommands = []
        do {
            if let choice = selectedModel { try await applyModel(choice, effort: selectedEffort) }
            try await openFollow(mux, sessionId: id)
            isReady = true
        } catch {
            errorText = error.localizedDescription
        }
        await loadSessions()
        await refreshSlashCommands()
    }

    /// 把会话（含其子会话组）移入本机回收站，可恢复。成功后从本地列表/工作区移除。
    /// 当前会话：先从活动状态脱离（失败会恢复原会话）；成功后只恢复引擎就绪态并刷新列表，不自动新建空白会话。
    /// 失败（插件不可用 / 运行中 sessiondelete/live / 回执失败）一律 throw 中文错误，不把失败当成功、不误删本地行。
    func moveSessionToTrash(id: String) async throws -> SessionTrashOutcome {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let isCurrent = id == sessionId
        if isCurrent, isSending {
            throw WebEngineError(message: "当前会话正在生成，请先停止后再删除。")
        }
        let fallbackTitle = sessions.first(where: { $0.id == id })?.title ?? (isCurrent ? currentTitle : "会话")
        try await ensureSessionDeleteAvailable(client)

        var detached: (id: String, title: String)?
        if isCurrent {
            detached = detachActiveSessionForDelete()
        }

        var parsedReceipt: SessionDeleteReceipt?
        do {
            let raw = try await client.rawRouteJSON(path: Self.sessionDeleteApplyPath,
                                                    method: "POST",
                                                    body: ["action": "delete", "ids": [id]],
                                                    timeout: 25)
            let receipts = parseSessionDeleteReceipts(raw)
            guard let receipt = receipts.first(where: { $0.id == id }) ?? receipts.first else {
                throw WebEngineError(message: "移入回收站失败：接口未返回操作回执", code: "empty-receipt")
            }
            guard receipt.ok, receipt.action == "delete",
                  let entryID = receipt.value?["id"] as? String, !entryID.isEmpty else {
                throw WebEngineError(message: friendlySessionDeleteError(code: receipt.errorCode, message: receipt.errorMessage, action: "delete"),
                                     code: receipt.errorCode)
            }
            parsedReceipt = receipt
        } catch {
            if let detached {
                await restoreActiveSessionAfterFailedDelete(id: detached.id, title: detached.title)
            }
            if let engineError = error as? WebEngineError {
                throw mappedSessionDeleteEngineError(engineError, action: "delete")
            }
            throw WebEngineError(message: "移入回收站失败：\(error.localizedDescription)")
        }

        guard let receipt = parsedReceipt, let trashEntryID = receipt.value?["id"] as? String, !trashEntryID.isEmpty else {
            if let detached {
                await restoreActiveSessionAfterFailedDelete(id: detached.id, title: detached.title)
            }
            throw WebEngineError(message: "移入回收站失败：接口未返回回收站条目 id", code: "empty-receipt")
        }

        // 只有确认回执 ok 后才更新本地状态；排除集防止 helper 在本进程内再次复用该 id。
        excludedBlankSessionIDs.insert(id)
        clearDraft(for: id)
        pendingBusySends.removeAll { $0.sessionID == id }
        sessions.removeAll { $0.id == id }
        pinnedSessionIDs.removeAll { $0 == id }
        archivedSessionIDs.remove(id)
        workspaces = workspaces.map { row in
            guard row.sessionIds.contains(id) else { return row }
            return WorkspaceRow(id: row.id,
                                title: row.title,
                                path: row.path,
                                sessionIds: row.sessionIds.filter { $0 != id })
        }

        var resolvedTitle = fallbackTitle
        if let rawTitle = receipt.value?["title"] as? String {
            let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { resolvedTitle = trimmed }
        }
        let sizeBytes = (receipt.value?["sizeBytes"] as? NSNumber)?.intValue

        if isCurrent {
            // 当前会话已成功移入回收站：客户端/Mux 仍在线，仅无活动会话；不擅自新建，由用户显式点「新会话」。
            isReady = true
            await loadSessions()
        } else {
            await loadSessions()
        }
        return SessionTrashOutcome(sessionID: id, trashEntryID: trashEntryID, title: resolvedTitle, sizeBytes: sizeBytes)
    }

    /// 彻底清除回收站条目（不可恢复，调用方必须先做二次确认）。成功后条目 id 对应的会话已永久移除。
    func purgeSession(trashEntryID: String) async throws -> SessionPurgeOutcome {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let entryID = trashEntryID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entryID.isEmpty else { throw WebEngineError(message: "回收站条目无效") }
        try await ensureSessionDeleteAvailable(client)
        do {
            let raw = try await client.rawRouteJSON(path: Self.sessionDeleteApplyPath,
                                                    method: "POST",
                                                    body: ["action": "purge", "ids": [entryID]],
                                                    timeout: 30)
            let receipts = parseSessionDeleteReceipts(raw)
            guard let receipt = receipts.first(where: { $0.id == entryID }) ?? receipts.first else {
                throw WebEngineError(message: "彻底删除失败：接口未返回操作回执", code: "empty-receipt")
            }
            guard receipt.ok, receipt.action == "purge" else {
                throw WebEngineError(message: friendlySessionDeleteError(code: receipt.errorCode, message: receipt.errorMessage, action: "purge"),
                                     code: receipt.errorCode)
            }
            let removed = (receipt.value?["removed"] as? NSNumber)?.intValue
            let freed = (receipt.value?["freedBytes"] as? NSNumber)?.intValue
            return SessionPurgeOutcome(trashEntryID: entryID, removedCount: removed, freedBytes: freed)
        } catch {
            if let engineError = error as? WebEngineError {
                throw mappedSessionDeleteEngineError(engineError, action: "purge")
            }
            throw WebEngineError(message: "彻底删除失败：\(error.localizedDescription)")
        }
    }

    /// 彻底删除会话：先移入回收站拿 trashEntryId，再 purge。仅 UI 完成二次确认后调用。
    /// 移入阶段失败 → throw（原会话保持/恢复）；移入成功但 purge 失败 → 返回 purged=false + purgeErrorMessage（不谎报成功）。
    func deleteSessionPermanently(id: String) async throws -> SessionDeleteOutcome {
        let trashed = try await moveSessionToTrash(id: id)
        do {
            let purged = try await purgeSession(trashEntryID: trashed.trashEntryID)
            return SessionDeleteOutcome(sessionID: id,
                                        trashEntryID: trashed.trashEntryID,
                                        purged: true,
                                        freedBytes: purged.freedBytes,
                                        removedCount: purged.removedCount,
                                        purgeErrorMessage: nil)
        } catch {
            let message = (error as? WebEngineError)?.message ?? error.localizedDescription
            return SessionDeleteOutcome(sessionID: id,
                                        trashEntryID: trashed.trashEntryID,
                                        purged: false,
                                        freedBytes: nil,
                                        removedCount: nil,
                                        purgeErrorMessage: message)
        }
    }


}
