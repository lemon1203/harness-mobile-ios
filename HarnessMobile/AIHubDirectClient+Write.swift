import Foundation

extension AIHubDirectClient {

    // MARK: - 远程写接口（均走现有 v2 E2EE `send`；成功返回原始 JSONObject）

    /// POST `/api/mobile/v1/session/rename`（input）`{sessionId,title}`；支持 requestId 幂等。
    func renameSession(sessionId: String, title: String, requestId: String = UUID().uuidString) async throws -> JSONObject {
        let trimmedSessionID = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionID.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { throw AIHubDirectError.invalidRequest("会话标题不能为空。") }
        return try await send(method: "POST",
                              path: "session/rename",
                              jsonBody: ["sessionId": trimmedSessionID, "title": trimmedTitle],
                              requestId: requestId)
    }

    /// POST `/api/mobile/v1/session/fork`（dispatch）`{sessionId}`；非幂等写，重试必须复用同一 requestId（插件按 requestId 幂等）。
    /// 不传 increaseTitle/atSeq；子会话 id 在成功响应的 `sessionId` 字段。
    func forkSession(sessionId: String, requestId: String = UUID().uuidString) async throws -> JSONObject {
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        return try await send(method: "POST",
                              path: "session/fork",
                              jsonBody: ["sessionId": trimmed],
                              requestId: requestId)
    }

    /// POST `/api/mobile/v1/session/new`（dispatch）`{workspaceId, agentPreset?}`；
    /// `agentPreset` 非空时随创建一起定档（插件 `lib/mobile/session-new.js:148-152` 支持），不传 isolate/cwd。
    /// 非幂等写，支持 `X-Dsh-Request-Id` 幂等（成功缓存 5 分钟）；成功响应 `{ok,sessionId,cwd?,...}`。
    func newSession(workspaceId: String,
                    agentPreset: String? = nil,
                    requestId: String = UUID().uuidString) async throws -> JSONObject {
        let trimmedWorkspaceID = workspaceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWorkspaceID.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 workspaceId。") }
        var body: JSONObject = ["workspaceId": trimmedWorkspaceID]
        if let preset = agentPreset?.trimmingCharacters(in: .whitespacesAndNewlines), !preset.isEmpty {
            body["agentPreset"] = preset
        }
        return try await send(method: "POST",
                              path: "session/new",
                              jsonBody: body,
                              requestId: requestId)
    }

    /// GET `/api/mobile/v1/session/models?sessionId=…[&fresh=1]`（view）。
    /// 返回 `{ok,current,defaultModel?,routable?,routableProviders?,groups,options?,failures?,revision?,meta}` 原始 JSON。
    func sessionModels(sessionId: String, fresh: Bool = false) async throws -> JSONObject {
        let trimmedSessionID = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionID.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        var pairs: [(name: String, value: String)] = [("sessionId", trimmedSessionID)]
        if fresh { pairs.append(("fresh", "1")) }
        return try await send(method: "GET",
                              path: "session/models",
                              query: Self.queryString(pairs))
    }

    /// POST `/api/mobile/v1/session/select-model`（input）`{sessionId,provider,model,reasoningEffort?}`。
    /// `reasoningEffort` 仅在去空白后非空时携带；只改当前会话模型，不改电脑默认。
    func selectModel(sessionId: String,
                     provider: String,
                     model: String,
                     reasoningEffort: String? = nil) async throws -> JSONObject {
        let trimmedSessionID = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionID.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        let trimmedProvider = provider.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedProvider.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 provider。") }
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 model。") }
        var body: JSONObject = [
            "sessionId": trimmedSessionID,
            "provider": trimmedProvider,
            "model": trimmedModel,
        ]
        if let reasoningEffort {
            let trimmedEffort = reasoningEffort.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedEffort.isEmpty { body["reasoningEffort"] = trimmedEffort }
        }
        return try await send(method: "POST",
                              path: "session/select-model",
                              jsonBody: body)
    }

    /// POST `/api/mobile/v1/session/team-mode`（input）`{sessionId,enabled}`：写当前会话「智能体团队协作」开关。
    /// 成功响应 `{ok:true,enabled,...}`；只有根会话能改（子会话 400 `TEAM_LEAD_REQUIRED`），
    /// 宿主未装团队插件时 400 `host-unavailable`。错误沿用现有 AIHubDirectError 映射；无幂等头。
    func setTeamMode(sessionId: String, enabled: Bool) async throws -> JSONObject {
        let trimmedSessionID = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionID.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        return try await send(method: "POST",
                              path: "session/team-mode",
                              jsonBody: ["sessionId": trimmedSessionID, "enabled": enabled])
    }

    /// POST `/api/mobile/v1/workspace/pin-session`（files.write）`{sessionId}`；响应含完整 `pinnedSessionIds`。
    func pinSession(sessionId: String, requestId: String = UUID().uuidString) async throws -> JSONObject {
        try await sessionFlagWrite(path: "workspace/pin-session", sessionId: sessionId, requestId: requestId)
    }

    /// POST `/api/mobile/v1/workspace/unpin-session`（files.write）`{sessionId}`；响应含完整 `pinnedSessionIds`。
    func unpinSession(sessionId: String, requestId: String = UUID().uuidString) async throws -> JSONObject {
        try await sessionFlagWrite(path: "workspace/unpin-session", sessionId: sessionId, requestId: requestId)
    }

    private func sessionFlagWrite(path: String, sessionId: String, requestId: String) async throws -> JSONObject {
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        return try await send(method: "POST",
                              path: path,
                              jsonBody: ["sessionId": trimmed],
                              requestId: requestId)
    }

    /// POST `/api/mobile/v1/workspace/archive-session`（files.write）`{sessionId,stopActivity?}`。
    /// 仅 `stopActivity == true` 时携带该字段；运行中未带会以 `workspace/session-active` 拒绝。
    func archiveSession(sessionId: String, stopActivity: Bool = false, requestId: String = UUID().uuidString) async throws -> JSONObject {
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        var body: JSONObject = ["sessionId": trimmed]
        if stopActivity { body["stopActivity"] = true }
        return try await send(method: "POST",
                              path: "workspace/archive-session",
                              jsonBody: body,
                              requestId: requestId)
    }

    /// POST `/api/mobile/v1/workspace/rename`（files.write）`{workspaceId,title}`；插件无幂等，返回 `workspace`。
    func renameWorkspace(workspaceId: String, title: String) async throws -> JSONObject {
        let trimmedWorkspaceID = workspaceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWorkspaceID.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 workspaceId。") }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { throw AIHubDirectError.invalidRequest("工作区名称不能为空。") }
        return try await send(method: "POST",
                              path: "workspace/rename",
                              jsonBody: ["workspaceId": trimmedWorkspaceID, "title": trimmedTitle])
    }

    /// POST `/api/mobile/v1/workspace/delete`（files.write）`{workspaceId}`；删除登记，保留目录与会话/归档集合。
    func deleteWorkspace(workspaceId: String) async throws -> JSONObject {
        let trimmedWorkspaceID = workspaceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWorkspaceID.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 workspaceId。") }
        return try await send(method: "POST",
                              path: "workspace/delete",
                              jsonBody: ["workspaceId": trimmedWorkspaceID])
    }

    /// POST `/api/mobile/v1/workspace/add-directory`（files.write）`{workspaceId,path}`；path 必须为绝对路径。
    /// 有效结果以响应的 `directories` 为准（`workspace` 字段可能为空），写后应 `fresh=1` 重读。
    func addWorkspaceDirectory(workspaceId: String, path: String) async throws -> JSONObject {
        let trimmedWorkspaceID = workspaceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWorkspaceID.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 workspaceId。") }
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIHubDirectError.invalidRequest("缺少目录 path。")
        }
        guard Self.isAbsoluteRemotePath(path) else {
            throw AIHubDirectError.invalidRequest("目录 path 必须是绝对路径。")
        }
        return try await send(method: "POST",
                              path: "workspace/add-directory",
                              jsonBody: ["workspaceId": trimmedWorkspaceID, "path": path])
    }

    /// 远端绝对路径：POSIX `/...`、UNC/Windows `\\...` 或盘符 `C:\...` / `C:/...`。
    internal static func isAbsoluteRemotePath(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        if path.hasPrefix("/") || path.hasPrefix("\\") { return true }
        let scalars = Array(path.unicodeScalars)
        guard scalars.count >= 3 else { return false }
        let first = scalars[0].value
        let isDriveLetter = (first >= 65 && first <= 90) || (first >= 97 && first <= 122)
        return isDriveLetter && scalars[1].value == 58 && (scalars[2].value == 47 || scalars[2].value == 92)
    }


}
