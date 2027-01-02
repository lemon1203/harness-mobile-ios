import Foundation

extension AIHubDirectClient {

    // MARK: - 目录浏览与新建工作区（复用现有 send；响应保留原始 JSONObject）

    /// GET `/api/mobile/v1/directory/roots`（files.read）→ `{ok:true, roots:[{name,path,hidden}]}`。
    func directoryRoots() async throws -> JSONObject {
        return try await send(method: "GET", path: "directory/roots")
    }

    /// GET `/api/mobile/v1/directory/list?path=…`（files.read）→ `{ok:true, listing:{path,home,crumbs,entries,truncated}}`。
    /// `path` 为 nil 或仅空白时不传 query（电脑端默认列主目录）；非空时原样编码，保留目录名里的空格。
    func listDirectory(path: String? = nil) async throws -> JSONObject {
        var query = ""
        if let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            query = Self.queryString([("path", path)])
        }
        return try await send(method: "GET", path: "directory/list", query: query)
    }

    /// POST `/api/mobile/v1/directory/create`（files.write）`{path,name}` → `{ok:true,path}`。
    /// `name` 必须是单个非空路径段（不含 `/` 或 `\`）；`path` 非空。
    func createDirectory(path: String, name: String) async throws -> JSONObject {
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIHubDirectError.invalidRequest("缺少目录 path。")
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIHubDirectError.invalidRequest("文件夹名称不能为空。")
        }
        guard !name.contains("/"), !name.contains("\\") else {
            throw AIHubDirectError.invalidRequest("文件夹名称不能包含路径分隔符。")
        }
        return try await send(method: "POST",
                              path: "directory/create",
                              jsonBody: ["path": path, "name": name])
    }

    /// POST `/api/mobile/v1/workspace/create`（files.write）`{path}` → `{ok:true,workspace:{workspaceId,title,path,...},created}`。
    /// 把远程已存在目录采纳为工作区（重复路径返回现有项，`created` 可能为 false）；path 必须为绝对路径。
    func createWorkspace(path: String) async throws -> JSONObject {
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              Self.isAbsoluteRemotePath(path) else {
            throw AIHubDirectError.invalidRequest("目录 path 必须是绝对路径。")
        }
        return try await send(method: "POST",
                              path: "workspace/create",
                              jsonBody: ["path": path])
    }

    /// GET `/api/mobile/v1/session/messages`：普通会话按 sessionId 读取；子代理必须同时提供 parentSessionId 与有效 mode。
    func sessionMessages(sessionId: String,
                         limit: Int = 50,
                         beforeSeq: Int? = nil,
                         afterSeq: Int? = nil,
                         thin: Bool = false,
                         parentSessionId: String? = nil,
                         mode: String? = nil) async throws -> JSONObject {
        let trimmedSessionId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionId.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        if beforeSeq != nil && afterSeq != nil {
            throw AIHubDirectError.invalidRequest("beforeSeq 与 afterSeq 不能同时使用。")
        }
        if let beforeSeq, beforeSeq < 0 {
            throw AIHubDirectError.invalidRequest("beforeSeq 不能为负数。")
        }
        if let afterSeq, afterSeq < 0 {
            throw AIHubDirectError.invalidRequest("afterSeq 不能为负数。")
        }
        var validatedParent: String?
        var validatedMode: String?
        if parentSessionId != nil || mode != nil {
            guard let parent = parentSessionId?.trimmingCharacters(in: .whitespacesAndNewlines), !parent.isEmpty,
                  let mode, mode == "one-shot" || mode == "continuable" else {
                throw AIHubDirectError.invalidRequest("子代理历史需要同时提供 parentSessionId 与有效 mode（one-shot 或 continuable）。")
            }
            validatedParent = parent
            validatedMode = mode
        }
        let effectiveLimit = min(max(limit, 1), 200)
        var pairs: [(name: String, value: String)] = [
            ("sessionId", trimmedSessionId),
            ("limit", String(effectiveLimit)),
        ]
        if let beforeSeq { pairs.append(("beforeSeq", String(beforeSeq))) }
        if let afterSeq { pairs.append(("afterSeq", String(afterSeq))) }
        // 契约规定 thin=1 只在无前后游标时生效；有游标时忽略 thin，避免把增量页裁成薄窗口。
        if thin && beforeSeq == nil && afterSeq == nil { pairs.append(("thin", "1")) }
        if let validatedParent { pairs.append(("parentSessionId", validatedParent)) }
        if let validatedMode { pairs.append(("mode", validatedMode)) }
        return try await send(method: "GET", path: "session/messages", query: Self.queryString(pairs))
    }

    /// GET `/api/mobile/v1/session/turn-outline`：只读轮次大纲（旧宿主无投影时返回 available:false 属正常）。
    /// cursor 是 turn 号（不是 seq）；q 由服务端对 prompt/response 预览做不区分大小写子串匹配，纯数字精确匹配 wire turn。
    func sessionTurnOutline(sessionId: String,
                            limit: Int = 200,
                            cursor: Int? = nil,
                            q: String? = nil) async throws -> JSONObject {
        let trimmedSessionId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionId.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        if let cursor, cursor < 0 {
            throw AIHubDirectError.invalidRequest("cursor 不能为负数。")
        }
        let effectiveLimit = min(max(limit, 1), 200)
        var pairs: [(name: String, value: String)] = [
            ("sessionId", trimmedSessionId),
            ("limit", String(effectiveLimit)),
        ]
        if let cursor { pairs.append(("cursor", String(cursor))) }
        if let q {
            let trimmedQuery = q.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedQuery.isEmpty { pairs.append(("q", trimmedQuery)) }
        }
        return try await send(method: "GET", path: "session/turn-outline", query: Self.queryString(pairs))
    }

    /// GET `/api/mobile/v1/subagents?sessionId=…`（view 权限）：宿主归一化的子代理目录（只读）。
    /// 返回原始 JSON 由 `AIHubSubagentDirectory.parse` 容错解析；旧宿主无路由（404）或网络/权限失败由 send 抛出。
    func listSubagents(sessionId: String) async throws -> JSONObject {
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        return try await send(method: "GET",
                              path: "subagents",
                              query: Self.queryString([("sessionId", trimmed)]))
    }

    /// GET `/api/mobile/v1/session/turn-steps`：一轮步骤清单向前翻页（不透明 cursor 由页面从当前最老一步身份构造）。
    /// 插件要求正整数 turn（0 号轮直接 400）；limit 1...200，默认 24。
    func sessionTurnSteps(sessionId: String,
                          turn: Int,
                          cursor: String? = nil,
                          limit: Int = 24) async throws -> JSONObject {
        let trimmedSessionId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionId.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        guard turn >= 1 else { throw AIHubDirectError.invalidRequest("turn 必须是正整数（从 1 开始）。") }
        guard limit >= 1, limit <= 200 else { throw AIHubDirectError.invalidRequest("limit 必须是 1...200 的整数。") }
        var pairs: [(name: String, value: String)] = [
            ("sessionId", trimmedSessionId),
            ("turn", String(turn)),
            ("limit", String(limit)),
        ]
        if let cursor, !cursor.isEmpty { pairs.append(("cursor", cursor)) }
        return try await send(method: "GET", path: "session/turn-steps", query: Self.queryString(pairs))
    }

    /// GET `/api/mobile/v1/session/step`：一步详情（think 需要 index，已落盘还带 seq；tool 需要 callId + seq/resultSeq 之一）。
    func sessionStep(sessionId: String,
                     kind: String,
                     callId: String? = nil,
                     index: Int? = nil,
                     seq: Int? = nil,
                     resultSeq: Int? = nil) async throws -> JSONObject {
        let trimmedSessionId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionId.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        let normalizedKind = kind == "think" ? "think" : "tool"
        var pairs: [(name: String, value: String)] = [
            ("sessionId", trimmedSessionId),
            ("kind", normalizedKind),
        ]
        if normalizedKind == "think" {
            guard let index else { throw AIHubDirectError.invalidRequest("思考步骤缺少 index，无法加载详情。") }
            pairs.append(("index", String(index)))
            if let seq { pairs.append(("seq", String(seq))) }
        } else {
            guard let callId, !callId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AIHubDirectError.invalidRequest("工具步骤缺少 callId，无法加载详情。")
            }
            pairs.append(("callId", callId))
            if let seq { pairs.append(("seq", String(seq))) }
            if let resultSeq { pairs.append(("resultSeq", String(resultSeq))) }
        }
        return try await send(method: "GET", path: "session/step", query: Self.queryString(pairs))
    }

    /// POST `/api/mobile/v1/session/attachment`：按 attachmentId 读取远程历史图片真实字节（v2 E2EE JSON）。
    /// 只传 sessionId + attachmentId；不记录/打印图片字节或 base64。
    func fetchSessionAttachment(sessionId: String, attachmentId: String) async throws -> AIHubSessionAttachment {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        let aid = attachmentId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !aid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 attachmentId。") }
        let reply = try await send(method: "POST",
                                   path: "session/attachment",
                                   jsonBody: ["sessionId": sid, "attachmentId": aid])
        guard (reply["ok"] as? Bool) != false,
              let encoded = reply["data"] as? String,
              let data = Data(base64Encoded: encoded, options: [.ignoreUnknownCharacters]),
              !data.isEmpty else {
            throw AIHubDirectError.invalidResponse
        }
        let rawType = (reply["mediaType"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return AIHubSessionAttachment(mediaType: rawType.isEmpty ? "image/jpeg" : rawType,
                                      name: reply["name"] as? String,
                                      data: data)
    }


}
