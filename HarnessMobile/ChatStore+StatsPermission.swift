import Foundation
import Combine
import SwiftUI
import UIKit

@MainActor
extension ConversationStore {

    // MARK: - 思考过程活动块 / 权限预设 / 取消

    nonisolated static func permissionDisplayName(value: String, fallback: String) -> String {
        switch value {
        case "read-only": return "只读"
        case "workspace-write": return "工作区内修改"
        case "danger-full-access": return "完全访问"
        case "auto": return "自动"
        case "custom": return "自定义"
        default: return fallback.isEmpty ? value : fallback
        }
    }

    /// 官方 session/projections → 输入区底部统计行；公式与桌面端 totalsFromProjections / ContextMeter 一致。
    nonisolated static func parseSessionStats(_ values: JSONObject) -> SessionStatsSummary {
        func number(_ value: Any?) -> Double {
            (value as? NSNumber)?.doubleValue ?? 0
        }
        func integer(_ value: Any?) -> Int {
            (value as? NSNumber)?.intValue ?? 0
        }

        var summary = SessionStatsSummary()
        let stats = values["sessionStats"] as? JSONObject ?? [:]
        summary.turns = integer(stats["turns"])
        summary.steps = integer(stats["steps"])
        summary.llmMs = number(stats["llmMs"])
        summary.toolMs = number(stats["toolMs"])
        summary.ttftMs = number(stats["ttftMs"])
        summary.ttftSteps = integer(stats["ttftSteps"])
        let decodeMs = number(stats["decodeMs"])
        let decodeTokens = number(stats["decodeTokens"])
        summary.decodeMs = decodeMs
        summary.decodeTokens = Int(decodeTokens.rounded())
        if summary.steps > 0, decodeMs > 0, decodeTokens > 0 {
            summary.tokensPerSecond = Int((decodeTokens / (decodeMs / 1000)).rounded())
        }

        let usage = values["tokenUsage"] as? JSONObject ?? [:]
        let uncached = integer(usage["uncachedInputTokens"])
        let cacheRead = integer(usage["cacheReadTokens"])
        let cacheWrite = integer(usage["cacheWriteTokens"])
        let output = integer(usage["outputTokens"])
        summary.uncachedInputTokens = uncached
        summary.cacheReadTokens = cacheRead
        summary.cacheWriteTokens = cacheWrite
        summary.outputTokens = output
        var promptTokens = 0
        promptTokens += uncached
        promptTokens += cacheRead
        promptTokens += cacheWrite
        summary.totalTokens = promptTokens + output
        if summary.steps > 0, promptTokens > 0 {
            let ratio = min(1, Double(cacheRead) / Double(promptTokens))
            summary.cacheHitPercent = Int((ratio * 100).rounded())
        }

        if let pressure = values["contextPressure"] as? JSONObject,
           let usedValue = pressure["projectedTokens"] ?? pressure["pressureTokens"],
           let windowValue = pressure["contextWindow"] {
            let used = integer(usedValue)
            let window = integer(windowValue)
            if window > 0 {
                let ratio = min(1, max(0, Double(used) / Double(window)))
                summary.contextPercent = Int((ratio * 100).rounded())
                summary.contextUsedTokens = max(0, used)
                summary.contextWindow = window
            }
        }
        let breakdown = values["contextBreakdown"] as? JSONObject ?? [:]
        summary.systemTokens = integer(breakdown["systemTokens"])
        summary.toolsTokens = integer(breakdown["toolsTokens"])
        summary.messageTokens = integer(breakdown["messageTokens"])
        return summary
    }

    /// 解析官方 `session/projections` → `values.turnOutline`（缺失/空数组/字段非法→空/跳过该条）。
    nonisolated static func parseTurnOutline(_ values: JSONObject) -> [TurnOutlineEntry] {
        guard let raw = values["turnOutline"] as? [JSONObject] else { return [] }
        var unique: [Int: TurnOutlineEntry] = [:]
        for item in raw {
            guard let entry = TurnOutlineEntry(json: item) else { continue }
            unique[entry.turn] = entry
        }
        return unique.values.sorted { lhs, rhs in
            lhs.turn == rhs.turn ? lhs.seq < rhs.seq : lhs.turn < rhs.turn
        }
    }

    // MARK: - 本机 follow 快照和 session/projections 共用整帧解析

    private var currentProjection: AIHubGoalProjectionState? {
        guard let sessionId, let projection = sessionStats.localProjection,
              projection.sessionID == sessionId else { return nil }
        return projection
    }

    var sharedTaskBoard: SharedTaskBoard? {
        guard let team = currentProjection?.agentTeam, team.enabled == nil || teamEnabled else { return nil }
        return team.board
    }

    var goalObservations: [GoalObservation] { currentProjection?.observations.entries ?? [] }

    func refreshTeamProjection() {
        // 本机没有独立任务 SSE；进面板和开关回执后用原有防抖请求补一次快照。
        scheduleStatsRefresh()
    }

    internal func applyLocalProjections(_ values: JSONObject, sessionID sid: String) {
        guard sid == sessionId, !sid.isEmpty else { return }
        var projection = currentProjection ?? AIHubGoalProjectionState(sessionID: sid)
        projection.applyStatsBaseline(sessionID: sid, values: values, seqAtRequestStart: nil)
        var stats = Self.parseSessionStats(values)
        stats.localProjection = projection
        if sessionStats != stats { sessionStats = stats }
        let newTodos = projection.todos.map { SessionTodoItem(content: $0.content, status: $0.status) }
        let newTurnOutline = Self.parseTurnOutline(values)
        let enabled = projection.agentTeam?.enabled ?? false
        if teamEnabled != enabled { teamEnabled = enabled }
        if todos != newTodos { todos = newTodos }
        if goal != projection.goal { goal = projection.goal }
        if turnOutline != newTurnOutline { turnOutline = newTurnOutline }
    }

    internal func invalidateLocalTeamProjection() {
        if teamEnabled { teamEnabled = false }
        if currentProjection == nil {
            if sessionStats.localProjection != nil { sessionStats.localProjection = nil }
        } else if sessionStats.localProjection?.agentTeam != nil {
            sessionStats.localProjection?.invalidateTeam()
        }
    }

    internal func scheduleStatsRefresh() {
        guard let client, let sid = sessionId else { return }
        statsRefreshTask?.cancel()
        statsRefreshTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                let value = try await client.call("session/projections", args: ["request": ["sessionId": sid]]) as? JSONObject
                guard !Task.isCancelled, let self, self.sessionId == sid else { return }
                if let values = value?["values"] as? JSONObject { self.applyLocalProjections(values, sessionID: sid) }
            } catch is CancellationError {
            } catch {
                // 统计条是辅助信息；投影读取失败不影响聊天和错误提示。
            }
        }
    }

    internal func resetSessionStats() {
        statsRefreshTask?.cancel()
        statsRefreshTask = nil
        sessionStats = SessionStatsSummary()
        teamEnabled = false
        todos = []
        goal = nil
        turnOutline = []
        turnUsage.removeAll()
        lastAssistantByTurn.removeAll()
        pendingFileCalls.removeAll()
        turnFiles.removeAll()
        turnPresentedFiles.removeAll()
    }

    internal func loadPermissionCatalog(_ client: ChatTransport) async {
        do {
            let value = try await client.call("permissionPresets/catalog", args: [:]) as? JSONObject
            let raw = value?["options"] as? [JSONObject] ?? []
            let options = raw.compactMap { item -> PermissionOption? in
                guard let rawValue = item["value"] as? String else { return nil }
                let fallback = item["name"] as? String ?? rawValue
                return PermissionOption(value: rawValue,
                                        name: ConversationStore.permissionDisplayName(value: rawValue, fallback: fallback),
                                        description: item["description"] as? String)
            }
            if !options.isEmpty { permissionOptions = options }
            if let def = value?["defaultPreset"] as? String, !def.isEmpty, turnStartedAt == nil {
                currentPermission = def
            }
            // —— 增量：新会话默认权限。只解析 defaultOptions / defaultPreset，绝不改写当前会话的 currentPermission。 ——
            let defaultRaw = value?["defaultOptions"] as? [JSONObject] ?? []
            let defaultOptions = defaultRaw.compactMap { item -> PermissionOption? in
                guard let rawValue = item["value"] as? String else { return nil }
                let fallback = item["name"] as? String ?? rawValue
                return PermissionOption(value: rawValue,
                                        name: ConversationStore.permissionDisplayName(value: rawValue, fallback: fallback),
                                        description: item["description"] as? String)
            }
            if !defaultOptions.isEmpty { defaultPermissionOptions = defaultOptions }
            if let effectiveDefault = value?["defaultPreset"] as? String, !effectiveDefault.isEmpty {
                defaultPermission = effectiveDefault
            }
            // catalog.defaultPreset 是有效默认；实际持久化的用户值在官方 settings 命名空间 `permission` 的 `defaultPreset`。
            // 读不到时保留上面的有效默认（安全回退），不影响聊天。
            if let raw = try? await client.call("settings/describe"), let described = raw as? JSONObject {
                for ns in described["namespaces"] as? [JSONObject] ?? [] where ns["ns"] as? String == "permission" {
                    if let view = ns["value"] as? JSONObject, let def = view["defaultPreset"] as? String, !def.isEmpty {
                        defaultPermission = def
                    }
                }
            }
        } catch { /* 权限目录不可用时隐藏权限菜单，不影响聊天 */ }
    }

    func setPermission(_ value: String) async {
        guard let client, let sessionId else { return }
        let navigation = localNavigationGeneration
        do {
            let args: JSONObject = ["request": ["sessionId": sessionId, "preset": value]]
            let result = try await client.call("permissionPresets/set", args: args) as? JSONObject
            guard self.sessionId == sessionId, localNavigationGeneration == navigation else { return }
            currentPermission = result?["currentValue"] as? String ?? value
            errorText = nil
        } catch {
            guard self.sessionId == sessionId, localNavigationGeneration == navigation else { return }
            errorText = error.localizedDescription
        }
    }

    /// 持久化新会话默认权限：官方 `settings/update {ns:"permission", patch:{defaultPreset}}`。
    /// 只影响之后新建的会话，不修改当前会话的权限。
    func setDefaultPermission(_ value: String) async throws {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        _ = try await client.call("settings/update", args: ["ns": "permission", "patch": ["defaultPreset": value]])
        defaultPermission = value
    }

    // MARK: - 繁忙时发送行为（官方 settings 命名空间 ui-conversation.busyEnter）

    /// 读取官方 `settings/describe` 中 `ui-conversation.value.busyEnter`；未返回该命名空间/字段时按官方默认 queue。
    private func readBusyEnterFromSettings(_ client: ChatTransport) async throws -> BusyEnterMode {
        let raw = try await client.call("settings/describe") as? JSONObject ?? [:]
        for ns in raw["namespaces"] as? [JSONObject] ?? [] where ns["ns"] as? String == "ui-conversation" {
            if let view = ns["value"] as? JSONObject,
               let value = view["busyEnter"] as? String,
               let mode = BusyEnterMode(rawValue: value) {
                return mode
            }
        }
        return .queue
    }

    /// 设置页打开时刷新当前值；失败保留旧值并记录中文错误。
    func refreshBusyEnterSetting() async {
        guard let client else { return }
        do {
            busyEnterMode = try await readBusyEnterFromSettings(client)
            busyEnterError = nil
        } catch {
            busyEnterError = "读取繁忙发送方式失败：\(error.localizedDescription)"
        }
    }

    /// 保存官方 `settings/update {ns:"ui-conversation", patch:{busyEnter}}`，随后回读 settings/describe 确认；
    /// 失败或不一致保留旧值并抛中文错误，绝不乐观改本地选择。
    func setBusyEnterMode(_ mode: BusyEnterMode) async throws {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        guard !busyEnterSaving else { return }
        busyEnterSaving = true
        busyEnterError = nil
        defer { busyEnterSaving = false }
        do {
            _ = try await client.call("settings/update", args: ["ns": "ui-conversation", "patch": ["busyEnter": mode.rawValue]])
            let confirmed = try await readBusyEnterFromSettings(client)
            busyEnterMode = confirmed
            guard confirmed == mode else {
                let message = "保存后回读为「\(confirmed.title)」，与所选的「\(mode.title)」不一致；已保留实际值，请重试。"
                busyEnterError = message
                throw WebEngineError(message: message)
            }
            busyEnterError = nil
        } catch let error as WebEngineError {
            if busyEnterError == nil { busyEnterError = "保存繁忙发送方式失败：\(error.localizedDescription)" }
            throw error
        } catch {
            let message = "保存繁忙发送方式失败：\(error.localizedDescription)"
            busyEnterError = message
            throw WebEngineError(message: message)
        }
    }

    // MARK: - 增量：Agent 预设目录 / 斜杠命令 / 目标操作（官方 typert remote RPC，不经过模型）

    /// 读取官方 `agentPresets/list` 名册；失败保留旧列表并记录中文错误，不影响聊天。
    func refreshAgentPresets() async {
        guard let client else { return }
        do {
            let value = try await client.call("agentPresets/list", args: [:]) as? JSONObject
            let raw = value?["presets"] as? [JSONObject] ?? []
            let rows = raw.compactMap { item -> AgentPresetOption? in
                guard let id = item["id"] as? String, !id.isEmpty else { return nil }
                var displayName = id
                if let name = item["name"] as? String, !name.isEmpty { displayName = name }
                return AgentPresetOption(id: id,
                                         name: displayName,
                                         description: item["description"] as? String,
                                         isDefault: (item["isDefault"] as? Bool) ?? false,
                                         broken: item["broken"] as? String)
            }
            if agentPresets != rows { agentPresets = rows }
            if agentPresetError != nil { agentPresetError = nil }
        } catch {
            let message = "读取预设列表失败：\(error.localizedDescription)"
            if agentPresetError != message { agentPresetError = message }
        }
    }

    /// 读取当前会话可用的官方命令（agent-scoped）。失败时保持静默（保留旧列表或空列表），不打扰聊天错误条。
    func refreshSlashCommands() async {
        guard let client, let sid = sessionId else {
            if !slashCommands.isEmpty { slashCommands = [] }
            return
        }
        do {
            let value = try await client.call("commands/list", args: ["agentId": sid])
            let raw = value as? [JSONObject] ?? []
            let parsed = raw.compactMap { item -> SlashCommandOption? in
                guard let name = item["name"] as? String, !name.isEmpty else { return nil }
                let input = item["input"] as? JSONObject
                return SlashCommandOption(name: name,
                                          description: item["description"] as? String ?? "",
                                          hint: input?["hint"] as? String,
                                          allowsAttachments: (input?["attachments"] as? Bool) ?? false)
            }
            guard sessionId == sid else { return }
            if slashCommands != parsed { slashCommands = parsed }
        } catch {
            // 命令目录是增强能力；失败时保持现有列表。
        }
    }

    /// 执行斜杠命令：官方 `commands/execute {agentId, line, submittedAttachments}`。
    /// 命令不经过模型；不改 messages / isSending，成功后刷新投影（/goal 等）并把结果交给 UI 反馈条。
    func executeSlashCommand(_ line: String, images: [Data] = []) async -> SlashCommandResult {
        guard let client, let sid = sessionId else {
            return SlashCommandResult(kind: .error, text: "引擎尚未就绪，无法执行命令")
        }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return SlashCommandResult(kind: .unknown, text: nil) }
        let commandName = trimmed.dropFirst()
            .split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
            .first.map(String.init)?.lowercased() ?? ""
        guard !commandName.isEmpty else { return SlashCommandResult(kind: .unknown, text: nil) }
        // 仅当目标命令声明 input.attachments == true 时才附带图片；否则不提交任何附件。
        var attachments: [JSONObject] = []
        if !images.isEmpty {
            guard let target = slashCommands.first(where: { $0.name.lowercased() == commandName }), target.allowsAttachments else {
                return SlashCommandResult(kind: .error, text: "该命令不支持附带图片，请先移除图片再执行。")
            }
            for (index, data) in images.enumerated() {
                attachments.append([
                    "type": "image",
                    "mediaType": "image/jpeg",
                    "data": data.base64EncodedString(),
                    "name": "photo-\(index + 1).jpg",
                ])
            }
        }
        let args: JSONObject = ["agentId": sid, "line": trimmed, "submittedAttachments": attachments]
        do {
            let raw = try await client.call("commands/execute", args: args)
            guard let value = raw as? JSONObject else {
                // undefined / null：官方未解析到命令（语法或名称不匹配）。
                return SlashCommandResult(kind: .unknown, text: nil)
            }
            let result = value["result"] as? JSONObject ?? [:]
            let kind = result["kind"] as? String ?? ""
            let text = result["text"] as? String
            if kind == "success" {
                scheduleStatsRefresh()
                return SlashCommandResult(kind: .success, text: text)
            }
            if kind == "error" { return SlashCommandResult(kind: .error, text: text) }
            return SlashCommandResult(kind: .unknown, text: text)
        } catch {
            return SlashCommandResult(kind: .error, text: "命令执行失败：\(error.localizedDescription)")
        }
    }

    private func goalTarget() throws -> (client: ChatTransport, args: JSONObject) {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        guard let sid = sessionId else { throw WebEngineError(message: "当前没有活动会话") }
        guard let goal else { throw WebEngineError(message: "当前会话没有可操作的目标") }
        return (client, ["agentId": sid, "ref": ["id": goal.id, "revision": goal.revision]])
    }

    nonisolated static func goalErrorText(_ error: Error) -> String {
        let raw = error.localizedDescription
        let lower = raw.lowercased()
        if lower.contains("revision") || lower.contains("stale") || lower.contains("conflict") {
            return "目标版本已变化（stale revision），已刷新状态，请重试。原始信息：\(raw)"
        }
        if lower.contains("not found") || lower.contains("no goal") {
            return "目标不存在或已被清除。原始信息：\(raw)"
        }
        return raw
    }

    private func runGoalAction(_ action: String, verb: String, request: JSONObject? = nil) async throws {
        let target = try goalTarget()
        let navigation = localNavigationGeneration
        let connection = connectionGeneration
        let originalGoal = goal
        var args = target.args
        if let request { args["request"] = request }
        do {
            let reply = try await target.client.call("goals/\(action)", args: args) as? JSONObject
            guard navigation == localNavigationGeneration, connection == connectionGeneration,
                  let sid = sessionId, sid == target.args["agentId"] as? String else { return }
            // 只接收真实成功回执；目标已被更新则由后续投影裁决，绝不跨会话或重连套用响应。
            if goal == originalGoal, var projection = currentProjection, (reply?["ok"] as? Bool) != false {
                let snapshot = reply.flatMap { AIHubGoalRules.parseGoalSummary($0, includingFinished: true) }
                if action == "clear" || (snapshot != nil && snapshot?.id == originalGoal?.id) {
                    projection.applyActionResponse(sessionID: sid, goal: action == "clear" ? nil : snapshot,
                                                   seqAtRequestStart: nil)
                    sessionStats.localProjection = projection
                    if goal != projection.goal { goal = projection.goal }
                }
            }
            scheduleStatsRefresh()
        } catch {
            scheduleStatsRefresh()
            throw WebEngineError(message: "\(verb)失败：\(ConversationStore.goalErrorText(error))")
        }
    }

    func pauseGoal() async throws {
        try await runGoalAction("pause", verb: "暂停目标")
    }

    func resumeGoal() async throws {
        try await runGoalAction("resume", verb: "恢复目标")
    }

    func editGoal(objective: String) async throws {
        let trimmed = objective.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw WebEngineError(message: "目标内容不能为空") }
        try await runGoalAction("edit", verb: "编辑目标", request: ["objective": trimmed])
    }

    func clearGoal() async throws {
        try await runGoalAction("clear", verb: "清除目标")
    }

    internal func resetActivity(at date: Date? = nil) {
        activityItems = []
        activityIndexByCallId = [:]
        reasoningIndex = nil
        turnStartedAt = date ?? Date()
        turnEndedAt = nil
        lastTurnFailed = false
    }

    /// 新发送等待 turn/start 期间：旧轮过程组保留为历史，但当前实时块先不指向旧轮；
    /// turn/start 到达后 ingest 会按新 turn 建组，实时 delta/tool 事件持续累积。
    internal func prepareProcessForNewSend() {
        activeProcessTurn = nil
        liveThinkStepIDsByBlockIndex.removeAll()
        liveThinkRawByID.removeAll()
        liveChunkToolCallIDByIndex.removeAll()
        liveChunkActiveToolCallID = nil
    }

    internal func appendReasoning(_ delta: String) {
        guard !delta.isEmpty else { return }
        if let index = reasoningIndex, index < activityItems.count {
            activityItems[index].text += delta
        } else {
            reasoningIndex = activityItems.count
            activityItems.append(ActivityItem(id: UUID(), kind: .reasoning, name: nil, detail: nil, text: delta, status: .succeeded, callId: nil))
        }
    }

    internal func eventDate(_ event: JSONObject) -> Date {
        if let ms = event["time"] as? Double { return Date(timeIntervalSince1970: ms / 1000) }
        return Date()
    }


}
