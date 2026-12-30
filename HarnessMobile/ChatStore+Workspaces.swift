import Foundation
import Combine
import SwiftUI
import UIKit

@MainActor
extension ConversationStore {

    func setPinned(id: String, pinned: Bool) async {
        guard let client else { return }
        do {
            let value = try await client.call(pinned ? "workspace/pinSession" : "workspace/unpinSession", args: ["request": ["sessionId": id]]) as? JSONObject
            if let ids = value?["pinnedSessionIds"] as? [String] { pinnedSessionIDs = ids }
        } catch { errorText = error.localizedDescription }
    }

    func searchSessions(_ query: String) async -> [String] {
        guard let client, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        do {
            let value = try await client.call("session/search", args: ["request": ["query": query]]) as? JSONObject
            return (value?["items"] as? [JSONObject] ?? []).compactMap { $0["sessionId"] as? String }
        } catch { return [] }
    }

    /// 官方智能体团队协作开关：`agentTeams/setEnabled {agentId, enabled}`。
    func setTeamEnabled(_ enabled: Bool) async {
        guard let client, let sessionId else { return }
        do {
            let args: JSONObject = ["agentId": sessionId, "enabled": enabled]
            _ = try await client.call("agentTeams/setEnabled", args: args)
            teamEnabled = enabled
        } catch { errorText = error.localizedDescription }
    }

    /// 新建工作区：App 沙盒下独立文件夹 + 官方 workspace/create，再用官方 workspace/rename 起标题。
    func createWorkspace(title: String) async throws -> WorkspaceRow {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw WebEngineError(message: "请填写工作区名称") }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("harness-mobile/workspaces", isDirectory: true)
        let folder = base.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let value = try await client.call("workspace/create", args: ["request": ["path": folder.path]]) as? JSONObject
        guard let view = value?["workspace"] as? JSONObject, let row = parseWorkspace(view) else {
            throw WebEngineError(message: "官方 workspace/create 未返回工作区")
        }
        var finalRow = row
        if let raw = try? await client.call("workspace/rename", args: ["request": ["workspaceId": row.id, "title": trimmed]]),
           let renamed = raw as? JSONObject,
           let workspace = renamed["workspace"] as? JSONObject,
           let updated = parseWorkspace(workspace) {
            finalRow = updated
        }
        if let index = workspaces.firstIndex(where: { $0.id == finalRow.id }) { workspaces[index] = finalRow }
        else { workspaces.append(finalRow) }
        return finalRow
    }

    /// 重命名本机工作区：官方 workspace/rename，仅改登记标题，成功后同步本地行。
    func renameWorkspace(id: String, title: String) async throws {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let workspaceID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !workspaceID.isEmpty else { throw WebEngineError(message: "缺少工作区 ID") }
        guard !trimmed.isEmpty else { throw WebEngineError(message: "工作区名称不能为空") }
        let args: JSONObject = ["request": ["workspaceId": workspaceID, "title": trimmed]]
        let raw = try await client.call("workspace/rename", args: args) as? JSONObject
        let updated: WorkspaceRow?
        if let view = raw?["workspace"] as? JSONObject, let row = parseWorkspace(view), row.id == workspaceID {
            updated = row
        } else {
            updated = nil
        }
        if let index = workspaces.firstIndex(where: { $0.id == workspaceID }) {
            if let updated {
                workspaces[index] = updated
            } else {
                let old = workspaces[index]
                workspaces[index] = WorkspaceRow(id: old.id,
                                                 title: trimmed,
                                                 path: old.path,
                                                 sessionIds: old.sessionIds)
            }
        } else if let updated {
            workspaces.append(updated)
        }
    }

    /// 删除本机工作区登记：官方 workspace/delete；保留目录和会话，只移除登记并刷新归属。
    func deleteWorkspace(id: String) async throws {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let workspaceID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !workspaceID.isEmpty else { throw WebEngineError(message: "缺少工作区 ID") }
        _ = try await client.call("workspace/delete", args: ["request": ["workspaceId": workspaceID]])
        workspaces.removeAll { $0.id == workspaceID }
        if defaultWorkspaceId == workspaceID {
            defaultWorkspaceId = workspaces.first?.id
        }
        await loadSessions()
    }

    /// 本机 DSH 0.3 工作区只支持单一主目录，没有多目录工作区 API；明确失败，不伪造成功。
    func addWorkspaceDirectory(id: String, path: String) async throws {
        let workspaceID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !workspaceID.isEmpty, !trimmedPath.isEmpty else {
            throw WebEngineError(message: "缺少工作区 ID 或目录路径")
        }
        throw WebEngineError(message: "当前本机引擎不支持多目录工作区")
    }

    /// 空白页 Agent / 聊天 模式切换：Agent = 官方原版 standard preset，聊天 = 官方 chat preset。
    /// 官方 preset 只在创建会话时确定；仅空态/空白会话（无消息且不在生成）可切换并新建/复用空白会话，
    /// 已有历史的消息禁止从任何入口换 preset，避免误改当前对话或另起空白会话丢失上下文。
    func switchPreset(_ preset: String) async {
        guard preset != selectedPreset, messages.isEmpty, !isSending else { return }
        selectedPreset = preset
        if isReady { _ = await startNewSession() }
    }

    // MARK: - 工作台（官方 workspaceFiles / session projections）

    func listWorkspaceFiles(path: String = "") async -> [WorkspaceFileEntry] {
        guard let client, let sessionId else { return [] }
        do {
            let args: JSONObject = ["workspaceFileScopeId": sessionId, "path": path.isEmpty ? "." : path]
            let value = try await client.call("workspaceFiles/list", args: args) as? JSONObject
            let base = value?["path"] as? String ?? path
            return (value?["entries"] as? [JSONObject] ?? []).map { entry in
                let name = entry["name"] as? String ?? ""
                let childPath = base.isEmpty ? name : base + "/" + name
                return WorkspaceFileEntry(name: name, type: entry["type"] as? String ?? "file", size: entry["size"] as? Int, path: childPath)
            }
        } catch { errorText = error.localizedDescription; return [] }
    }

    func readWorkspaceText(path: String, offset: Int = 1, limit: Int = 500) async throws -> WorkspaceFileText {
        guard let client, let sessionId else { throw WebEngineError(message: "当前没有活动会话") }
        let args: JSONObject = [
            "workspaceFileScopeId": sessionId,
            "path": path,
            "range": ["offset": offset, "limit": limit],
        ]
        let value = try await client.call("workspaceFiles/read", args: args) as? JSONObject
        return WorkspaceFileText(
            text: value?["text"] as? String ?? "",
            offset: value?["offset"] as? Int ?? offset,
            lines: value?["lines"] as? Int ?? 0,
            eof: (value?["eof"] as? Bool) ?? true
        )
    }

    func workbenchContextRows() async -> [WorkbenchContextRow] {
        guard let client, let sessionId else { return [] }
        do {
            let value = try await client.call("session/projections", args: ["request": ["sessionId": sessionId]]) as? JSONObject
            let values = value?["values"] as? JSONObject ?? [:]
            turnOutline = ConversationStore.parseTurnOutline(values)
            var rows: [WorkbenchContextRow] = []
            if let preset = values["agentPreset"] as? String { rows.append(WorkbenchContextRow(title: "智能体模式", value: preset)) }
            if let model = values["modelSelection"] as? JSONObject {
                let next = model["next"] as? JSONObject
                let provider = next?["provider"] as? String ?? "—"
                let id = next?["model"] as? String ?? "—"
                rows.append(WorkbenchContextRow(title: "当前模型", value: "\(provider)/\(id)"))
            }
            if let breakdown = values["contextBreakdown"] as? JSONObject {
                for key in ["systemTokens", "toolsTokens", "messageTokens"] {
                    if let n = breakdown[key] as? Int { rows.append(WorkbenchContextRow(title: key, value: "\(n) tok")) }
                }
            }
            if let pressure = values["contextPressure"] as? JSONObject, let window = pressure["contextWindow"] as? Int {
                rows.append(WorkbenchContextRow(title: "上下文窗口", value: "\(window) tok"))
            }
            if let usage = values["tokenUsage"] as? JSONObject {
                for key in ["uncachedInputTokens", "cacheReadTokens", "outputTokens"] {
                    if let n = usage[key] as? Int { rows.append(WorkbenchContextRow(title: key, value: "\(n)")) }
                }
            }
            if let permissions = values["permissions"] as? JSONObject, let mode = permissions["currentValue"] as? String {
                rows.append(WorkbenchContextRow(title: "权限模式", value: mode))
            }
            if let team = values["agentTeam"] as? JSONObject {
                rows.append(WorkbenchContextRow(title: "团队协作", value: (team["enabled"] as? Bool) == true ? "开启" : "关闭"))
            }
            return rows
        } catch { errorText = error.localizedDescription; return [] }
    }

}
