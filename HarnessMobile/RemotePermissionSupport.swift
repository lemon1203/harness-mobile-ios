import Foundation

/// 远程会话当前权限快照：`value` 是电脑端返回的当前/切换后的预设值，`options` 是 `/permission` 列出的可用档位。
struct RemotePermissionSnapshot: Equatable {
    let value: String
    let options: [PermissionOption]
}

/// 远程 Agent 权限的数据层桥接：已安装的 dsh-mobile-plugin 没有专用 session permission 路由，
/// 因此通过 `/session/send` 发送 `/permission` 斜杠命令，再短轮询 `/session/messages` 里的
/// `kind:"command", name:"permission", status:"done"` 行解析结果。不记录命令正文/凭据日志。
enum RemotePermissionSupport {
    private static let historyLimit = 20
    /// build 135：冷启动/弱网下电脑端回写 permission 命令行可能慢于 1.8s，轮询窗口延长到 20×200ms=4s；
    /// 其它请求/解析逻辑不变（首轮立即读取，命中即返回，不额外等待）。
    private static let pollAttempts = 20
    private static let pollIntervalNanoseconds: UInt64 = 200_000_000
    private static let maxPresetLength = 120
    private static let maxErrorLength = 300

    // MARK: - 对外接口

    /// 读取当前会话权限：发送裸 `/permission`（每次唯一 clientMessageId），短轮询新的 permission 命令 done 行，
    /// 解析 `current preset <name> (available: a, b, c)`，格式不符或电脑端报错时抛 `invalidRequest`。
    static func load(client: AIHubDirectClient, sessionId: String) async throws -> RemotePermissionSnapshot {
        let sid = try validatedSessionID(sessionId)
        let baseline: Int? = try? await latestPermissionSeq(client: client, sessionId: sid)
        let reply = try await client.sendMessage(sessionId: sid,
                                                 text: "/permission",
                                                 clientMessageId: uniqueClientMessageID(prefix: "hm-permission-load"))
        try ensureCommandHandled(reply)
        let rows = try await waitForNewPermissionRow(client: client, sessionId: sid, after: baseline)
        guard let row = newestNewPermissionRow(in: rows, after: baseline) else {
            throw AIHubDirectError.invalidRequest("等待电脑端返回权限信息超时，请重试。")
        }
        if row.resultKind != "error", let parsed = parseCurrentPresetOutput(row.text) {
            return RemotePermissionSnapshot(value: parsed.value, options: makeOptions(parsed.available))
        }
        throw AIHubDirectError.invalidRequest(loadFailureReason(from: row.text, resultKind: row.resultKind))
    }

    /// 切换当前会话权限：先读一次裸 `/permission` 拿到可用档位（读取失败时尚未改动任何状态），
    /// 再发送 `/permission <value>` 并短轮询新的 permission 命令行；成功返回新 value 与可用选项，
    /// 未知档位等电脑端错误转为 `AIHubDirectError.invalidRequest(真实中文原因)`。
    static func set(client: AIHubDirectClient,
                    sessionId: String,
                    value: String) async throws -> RemotePermissionSnapshot {
        let sid = try validatedSessionID(sessionId)
        let target = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidPresetValue(target) else {
            throw AIHubDirectError.invalidRequest("权限档位名称无效。")
        }
        let catalog = try await load(client: client, sessionId: sid)
        let baseline: Int? = try? await latestPermissionSeq(client: client, sessionId: sid)
        let reply = try await client.sendMessage(sessionId: sid,
                                                 text: "/permission \(target)",
                                                 clientMessageId: uniqueClientMessageID(prefix: "hm-permission-set"))
        try ensureCommandHandled(reply)
        let rows = try await waitForNewPermissionRow(client: client, sessionId: sid, after: baseline)
        guard let row = newestNewPermissionRow(in: rows, after: baseline) else {
            throw AIHubDirectError.invalidRequest("等待电脑端返回权限结果超时，请重试。")
        }
        if row.resultKind != "error", let confirmed = parsePresetConfirmation(row.text) {
            guard confirmed == target else {
                throw AIHubDirectError.invalidRequest("电脑端将权限切换为「\(confirmed)」，与请求的「\(target)」不一致，请重试。")
            }
            return RemotePermissionSnapshot(value: target, options: catalog.options)
        }
        throw AIHubDirectError.invalidRequest(setFailureReason(from: row.text, target: target, resultKind: row.resultKind))
    }

    /// 解析会话 SSE 的 `permission/preset` 事件：仅接受 `payload.type == "permission/preset"` 且 `data.preset` 为非空字符串。
    static func permissionValue(from event: AIHubSSEEvent) -> String? {
        guard event.type == "permission/preset",
              let data = event.payload["data"] as? JSONObject,
              let raw = data["preset"] as? String else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidPresetValue(value) else { return nil }
        return value
    }

    // MARK: - 内部类型

    private struct PermissionCommandRow {
        let seq: Int?
        let resultKind: String?
        let text: String
    }

    private struct CurrentPresetOutput {
        let value: String
        let available: [String]
    }

    // MARK: - 发送与短轮询

    private static func validatedSessionID(_ raw: String) throws -> String {
        let sid = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        return sid
    }

    private static func uniqueClientMessageID(prefix: String) -> String {
        "\(prefix)-\(UUID().uuidString.lowercased())"
    }

    /// 命令必须真的被电脑端按斜杠命令执行；未命中时插件会回落成普通消息，必须报错而不是假装成功。
    private static func ensureCommandHandled(_ reply: JSONObject) throws {
        if (reply["ok"] as? Bool) == false || (reply["accepted"] as? Bool) == false {
            throw AIHubDirectError.invalidRequest("电脑端未接受权限命令，请稍后重试。")
        }
        guard (reply["handledAs"] as? String) == "command" else {
            throw AIHubDirectError.invalidRequest("当前电脑端没有把 /permission 当作命令处理（可能已作为普通消息发送）；请确认电脑端权限预设命令可用。")
        }
    }

    private static func fetchPermissionRows(client: AIHubDirectClient,
                                            sessionId: String) async throws -> [PermissionCommandRow] {
        let reply = try await client.sessionMessages(sessionId: sessionId, limit: historyLimit)
        return permissionRows(from: reply)
    }

    /// 从 `/session/messages` 的 `items` 中筛出 permission 命令的 done 行；畸形/缺字段项直接跳过，不崩溃。
    private static func permissionRows(from reply: JSONObject) -> [PermissionCommandRow] {
        guard let items = reply["items"] as? [Any] else { return [] }
        return items.compactMap(parsePermissionRow)
    }

    private static func parsePermissionRow(_ raw: Any) -> PermissionCommandRow? {
        guard let item = raw as? JSONObject,
              (item["kind"] as? String) == "command",
              (item["status"] as? String) == "done" else { return nil }
        let text = (item["text"] as? String) ?? ""
        let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // 正常行走 command/run + command/done，name 为 "permission"；done 先到时宿主可能不写 name，
        // 仅当文本明确是 /permission 的输出形状时才作为无 name 行接收，避免误认其他命令。
        guard name == "permission" || (name.isEmpty && looksLikePermissionOutput(text)) else { return nil }
        let resultKind = (item["resultKind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var seq: Int?
        if let number = item["seq"] as? NSNumber, number.doubleValue.isFinite {
            seq = number.intValue
        }
        return PermissionCommandRow(seq: seq, resultKind: resultKind, text: text)
    }

    private static func looksLikePermissionOutput(_ text: String) -> Bool {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.hasPrefix("current preset ") && normalized.hasSuffix(")") { return true }
        if normalized.hasPrefix("preset ") { return true }
        return normalized.hasPrefix("unknown preset")
    }

    private static func latestPermissionSeq(client: AIHubDirectClient,
                                            sessionId: String) async throws -> Int? {
        let rows = try await fetchPermissionRows(client: client, sessionId: sessionId)
        return rows.compactMap(\.seq).max()
    }

    /// 短轮询直到出现比 baseline 更新的 permission 完成行；读取到的响应缺字段时视作无候选并继续等待。
    private static func waitForNewPermissionRow(client: AIHubDirectClient,
                                                sessionId: String,
                                                after baselineSeq: Int?) async throws -> [PermissionCommandRow] {
        for attempt in 0..<pollAttempts {
            let rows = try await fetchPermissionRows(client: client, sessionId: sessionId)
            if newestNewPermissionRow(in: rows, after: baselineSeq) != nil {
                return rows
            }
            if attempt < pollAttempts - 1 {
                try await Task.sleep(nanoseconds: pollIntervalNanoseconds)
            }
        }
        throw AIHubDirectError.invalidRequest("等待电脑端返回权限结果超时，请重试。")
    }

    /// baseline 已知时只接受 seq 更大的行，避免在命令行尚未可见时把旧的 permission 行当成这次结果。
    private static func newestNewPermissionRow(in rows: [PermissionCommandRow],
                                               after baselineSeq: Int?) -> PermissionCommandRow? {
        let candidates = rows.filter { row in
            guard let baselineSeq else { return true }
            guard let seq = row.seq else { return false }
            return seq > baselineSeq
        }
        return candidates.last
    }

    // MARK: - 文本解析

    private static func isValidPresetValue(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= maxPresetLength else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            !CharacterSet.controlCharacters.contains(scalar) && !CharacterSet.newlines.contains(scalar)
        }
    }

    private static func makeOptions(_ values: [String]) -> [PermissionOption] {
        values.map { value in
            PermissionOption(value: value,
                             name: ConversationStore.permissionDisplayName(value: value, fallback: value),
                             description: nil)
        }
    }

    /// 解析裸 `/permission` 的成功输出：`current preset <name> (available: a, b, c)`。
    private static func parseCurrentPresetOutput(_ text: String) -> CurrentPresetOutput? {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "current preset "
        guard normalized.hasPrefix(prefix), normalized.hasSuffix(")") else { return nil }
        let rest = String(normalized.dropFirst(prefix.count))
        guard let marker = rest.range(of: " (available: ", options: .backwards) else { return nil }
        let value = String(rest[..<marker.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidPresetValue(value) else { return nil }
        let listStart = marker.upperBound
        let listEnd = rest.index(before: rest.endIndex)
        guard listStart <= listEnd else { return nil }
        let available = parseAvailableNames(String(rest[listStart..<listEnd]))
        guard !available.isEmpty else { return nil }
        return CurrentPresetOutput(value: value, available: available)
    }

    /// 解析 `/permission <value>` 的成功输出：`preset <name>`。
    private static func parsePresetConfirmation(_ text: String) -> String? {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "preset "
        guard normalized.hasPrefix(prefix) else { return nil }
        let value = String(normalized.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidPresetValue(value) else { return nil }
        return value
    }

    private static func parseAvailableNames(_ raw: String) -> [String] {
        var seen = Set<String>()
        var names: [String] = []
        for part in raw.split(separator: ",", omittingEmptySubsequences: true) {
            let name = String(part).trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidPresetValue(name), seen.insert(name).inserted else { continue }
            names.append(name)
        }
        return names
    }

    /// 从 `... (available: a, b, c)` 的尾部提取可用档位；没有该结构时返回空数组。
    private static func availableNames(in text: String) -> [String] {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.hasSuffix(")"),
              let marker = normalized.range(of: " (available: ", options: .backwards) else { return [] }
        let start = marker.upperBound
        let end = normalized.index(before: normalized.endIndex)
        guard start <= end else { return [] }
        return parseAvailableNames(String(normalized[start..<end]))
    }

    private static func unknownPresetName(from text: String) -> String? {
        let leading = "unknown preset \""
        guard text.hasPrefix(leading) else { return nil }
        let rest = text.dropFirst(leading.count)
        guard let quote = rest.firstIndex(of: "\"") else { return nil }
        let name = String(rest[..<quote])
        return isValidPresetValue(name) ? name : nil
    }

    private static func loadFailureReason(from text: String, resultKind: String?) -> String {
        let line = singleLine(text)
        if !line.isEmpty {
            return "电脑端未能读取当前权限：\(clip(line, maxLength: maxErrorLength))"
        }
        if resultKind == "error" {
            return "电脑端未能读取当前权限（未返回原因）。"
        }
        return "电脑端返回的权限信息格式无法识别。"
    }

    private static func setFailureReason(from text: String, target: String, resultKind: String?) -> String {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("unknown preset") {
            let available = availableNames(in: raw)
            let requested = unknownPresetName(from: raw) ?? target
            if available.isEmpty {
                return "电脑端不认识权限档位「\(requested)」。"
            }
            return "电脑端不认识权限档位「\(requested)」（可用：\(available.joined(separator: "、"))）。"
        }
        let line = singleLine(raw)
        if !line.isEmpty {
            return "电脑端未能切换权限：\(clip(line, maxLength: maxErrorLength))"
        }
        if resultKind == "error" {
            return "电脑端未能切换权限（未返回原因）。"
        }
        return "电脑端返回的权限切换结果无法识别。"
    }

    private static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    private static func clip(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        return String(text.prefix(maxLength)) + "…"
    }
}
