import Foundation

extension AIHubDirectClient {

    // MARK: - M2a 写入（发送/停止需要 input 权限；仅完整配对档具备，readonly/approve 会得到 403）

    // MARK: - 远程图片上传（仅 v2 JSON 分片，不协商 caps.wire=bin；权限与请求上限由插件处理）

    /// POST `/api/mobile/v1/upload/begin` → `upload/chunk` → `upload/finish`（v2 JSON 分支，不传 caps/destPath）。
    /// 成功后返回 uploadId，可交给 `AIHubOutboundImage.Source.uploaded(uploadId:)` 随 `session/send` 发送。
    /// 任一步失败/取消都会尽力 `upload/abort`（取消时先发 abort 再抛 CancellationError），再抛原错误。
    /// 不记录/打印图片字节、base64 或上传内容；错误沿用现有 AIHubDirectError 映射。
    func uploadImage(sessionId: String, data: Data, mediaType: String, name: String) async throws -> String {
        let trimmedSessionId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionId.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        guard !data.isEmpty else { throw AIHubDirectError.invalidRequest("图片数据不能为空。") }
        let safeName = Self.safeUploadName(name)
        let result = try await performUpload(sessionId: trimmedSessionId, data: data, name: safeName)
        return result.uploadId
    }

    /// 上传任意文件到电脑端本会话收件箱（v2 JSON 分片，不传 caps/destPath）；finish 返回宿主绝对路径，
    /// 调用方按插件约定在消息正文中写成 `@路径`（含空格用 `@"路径"`）供宿主解析。
    /// 失败/取消同样尽力 abort，不记录文件字节或内容。
    func uploadInboxFile(sessionId: String, data: Data, name: String) async throws -> AIHubUploadedFile {
        let trimmedSessionId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionId.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        guard !data.isEmpty else { throw AIHubDirectError.invalidRequest("附件数据不能为空。") }
        let safeName = Self.safeUploadName(name, fallback: "file")
        let result = try await performUpload(sessionId: trimmedSessionId, data: data, name: safeName)
        guard let rawPath = result.finish["path"] as? String else {
            throw AIHubDirectError.invalidResponse
        }
        let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { throw AIHubDirectError.invalidResponse }
        let rawName = (result.finish["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let bytes = (result.finish["bytes"] as? NSNumber)?.intValue ?? data.count
        return AIHubUploadedFile(uploadId: result.uploadId,
                                 path: path,
                                 name: rawName.isEmpty ? safeName : rawName,
                                 bytes: bytes)
    }

    /// 共享 v2 JSON 分片上传：begin → chunk → finish；失败/取消尽力 abort。
    private func performUpload(sessionId: String, data: Data, name: String) async throws -> (uploadId: String, finish: JSONObject) {
        try Task.checkCancellation()
        let beginReply = try await send(method: "POST",
                                        path: "upload/begin",
                                        jsonBody: ["name": name, "sessionId": sessionId])
        guard (beginReply["ok"] as? Bool) == true,
              let rawUploadID = beginReply["uploadId"] as? String else {
            throw AIHubDirectError.invalidResponse
        }
        let uploadId = rawUploadID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !uploadId.isEmpty else { throw AIHubDirectError.invalidResponse }
        let chunkSize = Self.uploadChunkSize(from: beginReply["chunkSize"])

        do {
            var offset = 0
            var index = 0
            while offset < data.count {
                try Task.checkCancellation()
                let end = min(offset + chunkSize, data.count)
                let slice = data.subdata(in: offset..<end)
                let reply = try await send(method: "POST",
                                           path: "upload/chunk",
                                           jsonBody: [
                                               "uploadId": uploadId,
                                               "index": index,
                                               "data": slice.base64EncodedString(),
                                           ])
                try Task.checkCancellation()
                // 插件 v2 成功回 `{ok:true, received, receivedBytes}`；只要没有明确 ok:false 即视为该片已收。
                if (reply["ok"] as? Bool) == false { throw AIHubDirectError.invalidResponse }
                offset = end
                index += 1
            }

            try Task.checkCancellation()
            let finishReply = try await send(method: "POST",
                                             path: "upload/finish",
                                             jsonBody: ["uploadId": uploadId])
            guard (finishReply["ok"] as? Bool) == true else { throw AIHubDirectError.invalidResponse }
            return (uploadId, finishReply)
        } catch {
            await abortUpload(uploadId: uploadId)
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    /// 尽力回收未完成的上传；abort 自身的任何失败都忽略。
    /// 用非结构化 Task 脱离调用方的取消状态：已取消的 Task 里直接 await URLSession 会被立即取消，abort 就发不出去。
    private func abortUpload(uploadId: String) async {
        let client = self
        let task = Task {
            _ = try? await client.send(method: "POST",
                                       path: "upload/abort",
                                       jsonBody: ["uploadId": uploadId])
        }
        await task.value
    }

    /// 上传文件名清洗（与插件 sanitizeName 同口径）：只取最后一段、替换文件系统保留/控制字符、压缩空白、
    /// 去前导点、限长 120 字符并尽量保留扩展名；清洗后为空则用 fallback。
    private static func safeUploadName(_ raw: String, fallback: String = "image.jpg") -> String {
        let slashed = raw.replacingOccurrences(of: "\\", with: "/")
        let base = slashed.split(separator: "/", omittingEmptySubsequences: false).last.map { String($0) } ?? ""
        var replaced = ""
        replaced.reserveCapacity(base.count)
        for ch in base {
            let hasControlScalar = ch.unicodeScalars.contains { scalar in
                scalar.value < 0x20 || scalar.value == 0x7f
            }
            let isReserved = ch == "/" || ch == "\\" || ch == ":" || ch == "*"
                || ch == "?" || ch == "\"" || ch == "<" || ch == ">" || ch == "|"
            replaced.append((hasControlScalar || isReserved) ? "_" : ch)
        }
        var cleaned = replaced
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return fallback }
        guard cleaned.count > 120 else { return cleaned }

        var ext = ""
        if let dot = cleaned.lastIndex(of: "."), dot > cleaned.startIndex {
            ext = String(cleaned[dot...].prefix(16))
        }
        let stem = cleaned.prefix(max(0, 120 - ext.count))
        return String(stem) + ext
    }

    /// 读取 upload/begin 的 chunkSize（NSNumber/Int/Double 均可，取整）；非有限、非正或缺失回退 256 KiB，上限夹到 2 MiB。
    private static func uploadChunkSize(from raw: Any?) -> Int {
        let fallback = 256 * 1024
        let maximum = 2 * 1024 * 1024
        let numeric: Double?
        if let number = raw as? NSNumber {
            numeric = number.doubleValue
        } else if let value = raw as? Int {
            numeric = Double(value)
        } else if let value = raw as? Double {
            numeric = value
        } else {
            numeric = nil
        }
        guard let numeric, numeric.isFinite, numeric >= 1 else { return fallback }
        let integral = numeric.rounded(.down)
        guard integral >= 1 else { return fallback }
        return Int(min(integral, Double(maximum)))
    }

    /// POST `/api/mobile/v1/session/send`：发送文本、图片（内联 data 或分片上传后的 uploadId）或纯图片消息；
    /// clientMessageId 幂等。`images` 放在参数末尾并带默认值，旧的 `sendMessage(sessionId:text:mode:clientMessageId:)` 调用保持兼容。
    func sendMessage(sessionId: String,
                     text: String,
                     mode: String? = nil,
                     clientMessageId: String = UUID().uuidString.lowercased(),
                     images: [AIHubOutboundImage] = []) async throws -> JSONObject {
        let trimmedSessionId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionId.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        let trimmedClientID = clientMessageId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientID.isEmpty, trimmedClientID.count <= 200 else {
            throw AIHubDirectError.invalidRequest("clientMessageId 无效：需要 1–200 个字符。")
        }
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 允许纯图片：text 去空白为空但 images 非空；两者都空才拒绝。
        guard !trimmedText.isEmpty || !images.isEmpty else {
            throw AIHubDirectError.invalidRequest("消息内容不能为空。")
        }
        if let mode, mode != "queue" && mode != "steer" {
            throw AIHubDirectError.invalidRequest("mode 仅支持 queue 或 steer。")
        }
        var content: [JSONObject] = []
        if !trimmedText.isEmpty {
            content.append(["type": "text", "text": text])
        }
        for image in images {
            var block: JSONObject = ["type": "image", "mediaType": image.mediaType]
            if let name = image.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                block["name"] = name
            }
            switch image.source {
            case .inline(let data):
                guard !data.isEmpty else { throw AIHubDirectError.invalidRequest("图片数据不能为空。") }
                block["data"] = data.base64EncodedString()
            case .uploaded(let uploadId):
                let trimmedUploadID = uploadId.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedUploadID.isEmpty else {
                    throw AIHubDirectError.invalidRequest("图片 uploadId 不能为空。")
                }
                block["uploadId"] = trimmedUploadID
            }
            content.append(block)
        }
        var body: JSONObject = [
            "sessionId": trimmedSessionId,
            "content": content,
            "clientMessageId": trimmedClientID,
        ]
        if let mode { body["mode"] = mode }
        return try await send(method: "POST", path: "session/send", jsonBody: body)
    }

    /// POST `/api/mobile/v1/session/stop`：停止当前会话生成。
    func stopSession(sessionId: String) async throws -> JSONObject {
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        return try await send(method: "POST", path: "session/stop", jsonBody: ["sessionId": trimmed])
    }

    /// POST `/api/mobile/v1/session/queue/update`（input）：对一条会话排队项执行编辑 / 撤回 / 提前插话。
    /// body `{sessionId, itemId, action}`；`action` 形状见 `AIHubQueueUpdateAction.body`
    /// （`edit` 只发 text 块；`steer` 仅运行中、仅 next-turn 排队项）。
    /// 宿主错误统一 HTTP 400 + `error.code`（如 `session/queue-item-not-found`、`session/steer-unavailable`、`gateway/bad-request`；
    /// 403 只读）由 `send` 原样抛出 `AIHubDirectError`，调用方保留真实原因，不静默成功。
    func queueUpdate(sessionId: String,
                     itemId: String,
                     action: AIHubQueueUpdateAction) async throws -> JSONObject {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        let iid = itemId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !iid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少排队项 itemId。") }
        if case .edit(let text) = action,
           text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw AIHubDirectError.invalidRequest("编辑内容不能为空。")
        }
        let body: JSONObject = [
            "sessionId": sid,
            "itemId": iid,
            "action": action.body,
        ]
        return try await send(method: "POST", path: "session/queue/update", jsonBody: body)
    }

    /// POST `/api/mobile/v1/approval/respond`：把手机侧的审批结论交回电脑端。
    /// body `{rpcId, sessionId, approvalId, outcome, reason?}`；`outcome` 仅 `allowed-once` / `rejected`（本地 guard）。
    /// `reason` 去空白后非空才携带。409 `not-pending` / 403 等错误由调用方保留卡片并显示真实错误。
    func respondApproval(sessionId: String,
                         rpcId: String,
                         approvalId: String,
                         outcome: String,
                         reason: String? = nil) async throws -> JSONObject {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        let rid = rpcId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 rpcId。") }
        let aid = approvalId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !aid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 approvalId。") }
        guard outcome == "allowed-once" || outcome == "rejected" else {
            throw AIHubDirectError.invalidRequest("outcome 仅支持 allowed-once 或 rejected。")
        }
        var body: JSONObject = [
            "rpcId": rid,
            "sessionId": sid,
            "approvalId": aid,
            "outcome": outcome,
        ]
        if let reason {
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { body["reason"] = trimmed }
        }
        return try await send(method: "POST", path: "approval/respond", jsonBody: body)
    }

    /// POST `/api/mobile/v1/question/respond`：交回手机侧的提问答案。
    /// body `{rpcId, sessionId, answer:{answers:[{id, selected, custom?}]}}`。
    /// 409 `not-pending` / 400 `bad-request` 由调用方保留卡片并显示真实错误。
    func respondQuestion(sessionId: String, rpcId: String, answers: [[String: Any]]) async throws -> JSONObject {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        let rid = rpcId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 rpcId。") }
        return try await send(method: "POST",
                              path: "question/respond",
                              jsonBody: ["rpcId": rid,
                                         "sessionId": sid,
                                         "answer": ["answers": answers]])
    }

    /// GET `/api/mobile/v1/session/delivery`：核对宿主是否接受某条 clientMessageId。
    func getDelivery(sessionId: String, clientMessageId: String) async throws -> JSONObject {
        let trimmedSessionID = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedClientID = clientMessageId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSessionID.isEmpty, !trimmedClientID.isEmpty else {
            throw AIHubDirectError.invalidRequest("缺少 sessionId 或 clientMessageId。")
        }
        return try await send(method: "GET",
                              path: "session/delivery",
                              query: Self.queryString([("sessionId", trimmedSessionID),
                                                       ("clientMessageId", trimmedClientID)]))
    }

    /// 对任意候选地址做公开 `/health` 延迟探测；带 instanceId 时附 X-Dsh-Instance 供自建中转路由。
    static func probeHealth(baseURL: URL,
                            instanceId: String? = nil,
                            timeout: TimeInterval = 3.5) async -> Result<Int, AIHubDirectError> {
        guard let normalized = try? normalizedBaseURL(baseURL),
              let url = URL(string: normalized.absoluteString + apiBasePath + "health") else {
            return .failure(.invalidBaseURL)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        if let instanceId = instanceId?.trimmingCharacters(in: .whitespacesAndNewlines), !instanceId.isEmpty {
            request.setValue(instanceId, forHTTPHeaderField: "X-Dsh-Instance")
        }
        let started = Date()
        do {
            let (data, response) = try await probeSession.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failure(.invalidResponse) }
            guard http.statusCode == 200 else {
                return .failure(mapFailure(parseServerFailure(data: data, statusCode: http.statusCode, retryAfter: nil)))
            }
            guard let raw = jsonObject(data), !isFailurePayload(raw) else { return .failure(.invalidResponse) }
            let elapsedMs = Int(Date().timeIntervalSince(started) * 1000.0)
            return .success(max(elapsedMs, 0))
        } catch let error as URLError {
            return .failure(.network(friendlyNetworkMessage(for: error)))
        } catch is CancellationError {
            return .failure(.network("请求已取消。"))
        } catch {
            return .failure(.network("网络请求失败：\(error.localizedDescription)"))
        }
    }


}
