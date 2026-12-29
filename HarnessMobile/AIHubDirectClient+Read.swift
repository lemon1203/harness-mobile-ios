import Foundation

extension AIHubDirectClient {

    // MARK: - 只读接口

    /// GET `/api/mobile/v1/sessions`：archived 只看归档；fresh 跳过缓存/投影。返回解密后的原始 JSON。
    func listSessions(archived: Bool = false, fresh: Bool = false) async throws -> JSONObject {
        var pairs: [(name: String, value: String)] = []
        if archived { pairs.append(("archived", "1")) }
        if fresh { pairs.append(("fresh", "1")) }
        return try await send(method: "GET", path: "sessions", query: Self.queryString(pairs))
    }

    /// GET `/api/mobile/v1/workspaces`：只读工作区清单（v2 E2EE）；fresh 按需跳电脑端仓库识别缓存。
    func listWorkspaces(fresh: Bool = false) async throws -> JSONObject {
        var pairs: [(name: String, value: String)] = []
        if fresh { pairs.append(("fresh", "1")) }
        return try await send(method: "GET", path: "workspaces", query: Self.queryString(pairs))
    }

    /// GET `/api/mobile/v1/connection-info`：BASE 权限 proto2 整包信封，解密后扁平字段含最新地址。
    func getConnectionInfo() async throws -> JSONObject {
        return try await send(method: "GET", path: "connection-info")
    }

    /// GET `/api/mobile/v1/session`：读取单个远程会话的只读元数据（标题/cwd/blank/lastSeq）。
    func getSession(sessionId: String) async throws -> JSONObject {
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        return try await send(method: "GET",
                              path: "session",
                              query: Self.queryString([("sessionId", trimmed)]))
    }

    /// GET `/api/mobile/v1/session/stats`：只读会话统计投影（sessionStats / tokenUsage / contextPressure / contextBreakdown / agentTeam）。
    /// `projections.agentTeam.enabled` 是当前会话「智能体团队协作」开关值（读走投影，写走 `setTeamMode`）。
    /// 响应 `{ok:true, projections:{...}}`，仅返回 projections；失败抛错，由调用方保留旧值/空态。
    func sessionStats(sessionId: String) async throws -> JSONObject {
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        let reply = try await send(method: "GET",
                                   path: "session/stats",
                                   query: Self.queryString([("sessionId", trimmed)]))
        guard (reply["ok"] as? Bool) == true,
              let projections = reply["projections"] as? JSONObject else {
            throw AIHubDirectError.invalidResponse
        }
        return projections
    }

    /// POST `/api/mobile/v1/workspace/unarchive-session`：把归档会话恢复到活跃列表（需 files.write 权限）。
    func unarchiveSession(sessionId: String, requestId: String = UUID().uuidString) async throws -> JSONObject {
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        var body: JSONObject = ["sessionId": trimmed]
        let trimmedRequestID = requestId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRequestID.isEmpty { body["requestId"] = trimmedRequestID }
        return try await send(method: "POST", path: "workspace/unarchive-session", jsonBody: body)
    }


}
