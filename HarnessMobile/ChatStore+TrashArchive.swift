import Foundation
import Combine
import SwiftUI
import UIKit

@MainActor
extension ConversationStore {

    // MARK: - 回收站与归档管理（GET /list、GET /archive-list、apply restore/unarchive）

    private func mappedListEngineError(_ error: WebEngineError, label: String) -> WebEngineError {
        if error.statusCode == 404 || error.code == "not-found" || error.code == "plugin-unavailable"
            || error.message.hasPrefix("删除插件暂不可用") {
            return mappedSessionDeleteEngineError(error, action: "list")
        }
        return WebEngineError(message: "\(label)：\(error.localizedDescription)", statusCode: error.statusCode, code: error.code)
    }

    private func parseTrashRow(_ item: JSONObject) -> TrashSessionRow? {
        let rawID = (item["id"] as? String) ?? (item["trashEntryId"] as? String) ?? ""
        let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return nil }
        let rawSession = (item["sessionId"] as? String) ?? ""
        let sessionID = rawSession.trimmingCharacters(in: .whitespacesAndNewlines)
        let workspaceRaw = (item["workspaceId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return TrashSessionRow(
            id: id,
            sessionID: sessionID.isEmpty ? id : sessionID,
            projectDir: (item["projectDir"] as? String) ?? "",
            workspaceID: workspaceRaw.isEmpty ? nil : workspaceRaw,
            wasArchived: (item["wasArchived"] as? Bool) ?? false,
            deletedAt: (item["deletedAt"] as? NSNumber)?.doubleValue,
            title: (item["title"] as? String) ?? "",
            sizeBytes: (item["sizeBytes"] as? NSNumber)?.intValue,
            groupBytes: (item["groupBytes"] as? NSNumber)?.intValue,
            subagentCount: (item["subagentCount"] as? NSNumber)?.intValue,
            strandedSubagents: (item["strandedSubagents"] as? NSNumber)?.intValue,
            workspaceMissing: (item["workspaceMissing"] as? Bool) ?? false
        )
    }

    private func parseArchivedRow(_ item: JSONObject) -> ArchivedSessionRow? {
        let sid = ((item["sessionId"] as? String) ?? (item["id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { return nil }
        let rawLabel = (item["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ArchivedSessionRow(
            sessionID: sid,
            projectDir: (item["projectDir"] as? String) ?? "",
            title: (item["title"] as? String) ?? "",
            label: rawLabel.isEmpty ? nil : rawLabel,
            updatedAt: (item["updatedAt"] as? NSNumber)?.doubleValue,
            updatedAtSource: item["updatedAtSource"] as? String,
            sizeBytes: (item["sizeBytes"] as? NSNumber)?.intValue,
            subagent: (item["subagent"] as? Bool) ?? false,
            projectRank: (item["projectRank"] as? NSNumber)?.intValue,
            cold: (item["cold"] as? Bool) ?? false
        )
    }

    /// GET /list → 回收站条目数组。`id` 即 trashEntryId。
    func listTrashedSessions() async throws -> [TrashSessionRow] {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        try await ensureSessionDeleteAvailable(client)
        do {
            let raw = try await client.rawRouteJSON(path: Self.sessionDeleteListPath, method: "GET", timeout: 15)
            var items: [JSONObject] = []
            if raw is NSNull {
                items = []
            } else if let list = raw as? [JSONObject] {
                items = list
            } else if let object = raw as? JSONObject {
                if let list = object["items"] as? [JSONObject] { items = list }
                else if let list = object["rows"] as? [JSONObject] { items = list }
                else { throw WebEngineError(message: "读取回收站失败：返回格式异常") }
            } else {
                throw WebEngineError(message: "读取回收站失败：返回格式异常")
            }
            return items.compactMap { parseTrashRow($0) }
        } catch let error as WebEngineError {
            if error.message.hasPrefix("读取回收站失败") { throw error }
            throw mappedListEngineError(error, label: "读取回收站失败")
        } catch {
            throw WebEngineError(message: "读取回收站失败：\(error.localizedDescription)")
        }
    }

    /// GET /archive-list → 规范为 `value:{available, rows, totalBytes, missingSizeCount}`；容错 value 直接为数组，
    /// 以及 available=false 的降级态（rows 为空）。
    func listArchivedSessions() async throws -> ArchivedSessionsPayload {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        try await ensureSessionDeleteAvailable(client)
        do {
            let raw = try await client.rawRouteJSON(path: Self.sessionDeleteArchiveListPath, method: "GET", timeout: 20)
            var payload: ArchivedSessionsPayload?
            if raw is NSNull {
                payload = ArchivedSessionsPayload(available: true, rows: [], totalBytes: nil, missingSizeCount: nil)
            } else if let list = raw as? [JSONObject] {
                // 容错：万一旧版/兼容层直接返回数组。
                payload = ArchivedSessionsPayload(available: true,
                                                   rows: list.compactMap { parseArchivedRow($0) },
                                                   totalBytes: nil,
                                                   missingSizeCount: nil)
            } else if let object = raw as? JSONObject {
                let available = (object["available"] as? Bool) ?? true
                let rowObjects = (object["rows"] as? [JSONObject]) ?? (object["items"] as? [JSONObject]) ?? []
                payload = ArchivedSessionsPayload(
                    available: available,
                    rows: available ? rowObjects.compactMap { parseArchivedRow($0) } : [],
                    totalBytes: (object["totalBytes"] as? NSNumber)?.intValue,
                    missingSizeCount: (object["missingSizeCount"] as? NSNumber)?.intValue
                )
            }
            guard let payload else { throw WebEngineError(message: "读取归档列表失败：返回格式异常") }
            return payload
        } catch let error as WebEngineError {
            if error.message.hasPrefix("读取归档列表失败") { throw error }
            throw mappedListEngineError(error, label: "读取归档列表失败")
        } catch {
            throw WebEngineError(message: "读取归档列表失败：\(error.localizedDescription)")
        }
    }

    /// 恢复/取消归档后刷新本地活动会话与对应工作区成员列表（不覆盖 errorText）。
    private func refreshLocalStateAfterRestore(sessionID: String?) async {
        guard let client else { return }
        _ = await fetchFreshSessionRows(client)
        guard let sid = sessionID, let row = sessions.first(where: { $0.id == sid }) else { return }
        let cwd = ConversationStore.normalizedSessionPath(row.cwd ?? "")
        guard !cwd.isEmpty,
              let workspace = workspaces.first(where: { ConversationStore.normalizedSessionPath($0.path) == cwd }) else { return }
        _ = await refreshWorkspaceView(client, path: workspace.path)
    }

    /// 从回收站恢复（POST apply restore，ids 用 trashEntryId）。逐条 receipt 必须 ok 才视为成功；
    /// 失败 throw 中文错误（如 sessiondelete/io「目标已存在」），不改本地 archived/sessions，由页面保留该行可重试。
    func restoreTrashedSession(trashEntryID: String, originalSessionID: String? = nil) async throws -> SessionRestoreOutcome {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let entryID = trashEntryID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entryID.isEmpty else { throw WebEngineError(message: "回收站条目无效") }
        try await ensureSessionDeleteAvailable(client)
        do {
            let raw = try await client.rawRouteJSON(path: Self.sessionDeleteApplyPath,
                                                    method: "POST",
                                                    body: ["action": "restore", "ids": [entryID]],
                                                    timeout: 30)
            let receipts = parseSessionDeleteReceipts(raw)
            guard let receipt = receipts.first(where: { $0.id == entryID }) ?? receipts.first else {
                throw WebEngineError(message: "恢复失败：接口未返回操作回执", code: "empty-receipt")
            }
            let actionOK = receipt.action.isEmpty || receipt.action == "restore"
            guard receipt.ok, actionOK else {
                throw WebEngineError(message: friendlySessionDeleteError(code: receipt.errorCode, message: receipt.errorMessage, action: "restore"),
                                     code: receipt.errorCode)
            }
            var restoredSessionID = originalSessionID
            if let value = receipt.value {
                if let sid = (value["sessionId"] as? String) ?? (value["restoredSessionId"] as? String), !sid.isEmpty {
                    restoredSessionID = sid
                }
            } else if let rawID = receipt.rawValue as? String, !rawID.isEmpty {
                restoredSessionID = rawID
            }
            if let sid = restoredSessionID { excludedBlankSessionIDs.remove(sid) }
            excludedBlankSessionIDs.remove(entryID)
            await refreshLocalStateAfterRestore(sessionID: restoredSessionID)
            return SessionRestoreOutcome(trashEntryID: entryID, sessionID: restoredSessionID)
        } catch let error as WebEngineError {
            throw mappedSessionDeleteEngineError(error, action: "restore")
        } catch {
            throw WebEngineError(message: "恢复失败：\(error.localizedDescription)")
        }
    }

    /// 取消归档（POST apply unarchive，ids 用 sessionId）。成功后移除 archivedSessionIDs 并刷新 sessions/工作区；
    /// 不重置 didRunBlankCleanup，恢复的旧 blank 不会被 task-8 清理再次归档。
    func unarchiveSession(sessionId: String) async throws -> SessionUnarchiveOutcome {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { throw WebEngineError(message: "归档会话无效") }
        try await ensureSessionDeleteAvailable(client)
        do {
            let raw = try await client.rawRouteJSON(path: Self.sessionDeleteApplyPath,
                                                    method: "POST",
                                                    body: ["action": "unarchive", "ids": [sid]],
                                                    timeout: 30)
            let receipts = parseSessionDeleteReceipts(raw)
            guard let receipt = receipts.first(where: { $0.id == sid }) ?? receipts.first else {
                throw WebEngineError(message: "取消归档失败：接口未返回操作回执", code: "empty-receipt")
            }
            let actionOK = receipt.action.isEmpty || receipt.action == "unarchive"
            guard receipt.ok, actionOK else {
                throw WebEngineError(message: friendlySessionDeleteError(code: receipt.errorCode, message: receipt.errorMessage, action: "unarchive"),
                                     code: receipt.errorCode)
            }
            var restoredCount: Int?
            if let number = receipt.rawValue as? NSNumber { restoredCount = number.intValue }
            if restoredCount == nil, let value = receipt.value {
                restoredCount = (value["count"] as? NSNumber)?.intValue ?? (value["restored"] as? NSNumber)?.intValue
            }
            archivedSessionIDs.remove(sid)
            excludedBlankSessionIDs.remove(sid)
            await refreshLocalStateAfterRestore(sessionID: sid)
            return SessionUnarchiveOutcome(sessionID: sid, restoredCount: restoredCount)
        } catch let error as WebEngineError {
            throw mappedSessionDeleteEngineError(error, action: "unarchive")
        } catch {
            throw WebEngineError(message: "取消归档失败：\(error.localizedDescription)")
        }
    }


}
