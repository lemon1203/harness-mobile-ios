import Foundation
import Combine
import SwiftUI
import UIKit

@MainActor
extension RemoteConversationStore {

    // MARK: - 远程模型目录 / 切换（仅会话级，不修改电脑默认）

    /// 主动读取当前会话权限（使用 makeClient() 调用 RemotePermissionSupport.load）；门控不满足时直接返回。
    func loadRemotePermission() async {
        await loadRemotePermission(sessionID: sessionID)
    }

    private func loadRemotePermission(sessionID sid: String) async {
        if let blocked = remotePermissionGate?() {
            remotePermissionLoadErrorText = blocked
            return
        }
        do {
            let client = try makeClient()
            let snapshot = try await RemotePermissionSupport.load(client: client, sessionId: sid)
            try Task.checkCancellation()
            guard sessionID == sid else { return }
            remotePermissionValue = snapshot.value
            remotePermissionOptions = snapshot.options
            remotePermissionErrorText = nil
            remotePermissionLoadErrorText = nil
            appendDiagnostic("permission loaded options=\(snapshot.options.count)")
        } catch is CancellationError {
            return
        } catch {
            guard sessionID == sid else { return }
            remotePermissionLoadErrorText = errorMessage(of: error)
            appendDiagnostic("permission load failed \(diagnosticErrorSummary(error))")
        }
    }

    /// 切换当前会话权限（使用 makeClient() 调用 RemotePermissionSupport.set）；成功用返回值更新真实状态。
    func setRemotePermission(_ value: String) async {
        guard !remotePermissionBusy else { return }
        if let blocked = remotePermissionGate?() {
            remotePermissionErrorText = blocked
            return
        }
        let sid = sessionID
        guard !sid.isEmpty else {
            remotePermissionErrorText = "远程会话尚未就绪，无法切换权限。"
            return
        }
        remotePermissionBusy = true
        remotePermissionErrorText = nil
        remotePermissionLoadErrorText = nil
        defer { remotePermissionBusy = false }
        do {
            let client = try makeClient()
            let snapshot = try await RemotePermissionSupport.set(client: client, sessionId: sid, value: value)
            try Task.checkCancellation()
            guard sessionID == sid else { return }
            remotePermissionValue = snapshot.value
            remotePermissionOptions = snapshot.options
            remotePermissionErrorText = nil
            remotePermissionLoadErrorText = nil
            appendDiagnostic("permission set ok options=\(snapshot.options.count)")
        } catch is CancellationError {
            return
        } catch {
            guard sessionID == sid else { return }
            remotePermissionErrorText = errorMessage(of: error)
            appendDiagnostic("permission set failed \(diagnosticErrorSummary(error))")
        }
    }

    var remotePermissionName: String {
        guard !remotePermissionValue.isEmpty else { return "" }
        if let hit = remotePermissionOptions.first(where: { $0.value == remotePermissionValue }) {
            return hit.name
        }
        return ConversationStore.permissionDisplayName(value: remotePermissionValue, fallback: remotePermissionValue)
    }

    /// 异步读取 session/models；不阻塞 load()/isReady，失败保留当前显示并记录真实错误。
    func startModelCatalogLoad(fresh: Bool = false) {
        modelCatalogTask?.cancel()
        let sid = sessionID
        guard !sid.isEmpty else { return }
        if models.isEmpty { modelCatalogState = .loading }
        modelCatalogTask = Task { @MainActor [weak self] in
            await self?.loadModelCatalog(fresh: fresh, sessionID: sid)
        }
    }

    private func loadModelCatalog(fresh: Bool, sessionID sid: String) async {
        do {
            let client = try makeClient()
            let reply = try await client.sessionModels(sessionId: sid, fresh: fresh)
            try Task.checkCancellation()
            guard sessionID == sid else { return }
            guard (reply["ok"] as? Bool) != false else { throw AIHubDirectError.invalidResponse }
            applyModelCatalog(reply)
            appendDiagnostic("models loaded count=\(models.count)")
        } catch is CancellationError {
            return
        } catch {
            guard sessionID == sid else { return }
            if models.isEmpty {
                modelCatalogState = .unavailable(errorMessage(of: error))
            }
            appendDiagnostic("models load failed \(diagnosticErrorSummary(error))")
        }
    }

    private func applyModelCatalog(_ reply: JSONObject) {
        var choices: [ModelChoice] = []
        for group in reply["groups"] as? [JSONObject] ?? [] {
            let provider = (group["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !provider.isEmpty else { continue }
            let rawProviderName = (group["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let providerName = rawProviderName.isEmpty ? provider : rawProviderName
            for raw in group["models"] as? [JSONObject] ?? [] {
                let modelID = (raw["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !modelID.isEmpty else { continue }
                let rawName = (raw["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let name = rawName.isEmpty ? modelID : rawName
                let reasoning = raw["reasoning"] as? JSONObject
                var efforts: [String] = []
                var seenEfforts = Set<String>()
                for item in reasoning?["efforts"] as? [JSONObject] ?? [] {
                    let rawID = (item["id"] as? String ?? item["name"] as? String ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !rawID.isEmpty, seenEfforts.insert(rawID).inserted else { continue }
                    efforts.append(rawID)
                }
                let rawDefault = (reasoning?["defaultEffort"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                choices.append(ModelChoice(provider: provider,
                                           providerName: providerName,
                                           model: modelID,
                                           name: name,
                                           efforts: efforts,
                                           defaultEffort: rawDefault.isEmpty ? nil : rawDefault))
            }
        }
        models = choices

        let current = (reply["current"] as? JSONObject) ?? (reply["defaultModel"] as? JSONObject)
        let provider = (current?["provider"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (current?["model"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawEffort = (current?["reasoningEffort"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let effort = rawEffort.isEmpty ? nil : rawEffort
        if !provider.isEmpty, !model.isEmpty {
            if let match = choices.first(where: { $0.provider == provider && $0.model == model }) {
                selectedModel = match
                selectedEffort = effort ?? match.defaultEffort
            } else {
                // 当前模型不在返回目录里：保留真实 provider/model 作展示，不伪造目录项或 provider 名称。
                selectedModel = ModelChoice(provider: provider,
                                            providerName: provider,
                                            model: model,
                                            name: model,
                                            efforts: effort.map { [$0] } ?? [],
                                            defaultEffort: effort)
                selectedEffort = effort
            }
        } else if let first = choices.first {
            selectedModel = first
            selectedEffort = first.defaultEffort
        } else {
            selectedModel = nil
            selectedEffort = nil
        }
        modelCatalogState = choices.isEmpty ? .unavailable("远程电脑没有返回可切换的模型。") : .ready
        modelErrorText = nil
    }

    /// 对话页 header 用：目录已加载时优先会话当前选择；未加载/失败时回退历史真实最新模型，不猜默认值。
    var headerModelDisplayName: String? {
        if let selected = selectedModel?.name.trimmingCharacters(in: .whitespacesAndNewlines), !selected.isEmpty {
            return selected
        }
        return latestModelDisplayName
    }

    /// 统计只随首屏/权威刷新/生成收口拉取，不跟每个 token 走；迟到响应按 sessionID + 代次丢弃，失败保留旧值或空态。
    internal func scheduleStatsRefresh(delayMilliseconds: Int = 0) {
        diagnosticFlag("stats(\(delayMilliseconds)ms)")
        statsTask?.cancel()
        let sid = sessionID
        let generation = UUID()
        statsGeneration = generation
        statsTask = Task { @MainActor [weak self] in
            if delayMilliseconds > 0 {
                do {
                    try await Task.sleep(for: .milliseconds(delayMilliseconds))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, let self,
                  self.sessionID == sid,
                  self.statsGeneration == generation else { return }
            do {
                let client = try self.makeClient()
                // 基线请求开始时记录投影 seq：期间若 SSE 已推进 `session/projection`，迟到基线不得覆盖新值（防来回闪）。
                let projectionSeqAtStart = self.goalProjection.lastSeq
                let projectionVersion = self.goalProjection.projectionVersion
                let projections = try await client.sessionStats(sessionId: sid)
                guard !Task.isCancelled,
                      self.sessionID == sid,
                      self.statsGeneration == generation,
                      self.statsSessionID == nil || self.statsSessionID == sid else { return }
                self.sessionStats = ConversationStore.parseSessionStats(projections)
                // 同 seq 的完整投影、动作回执和连接重置也能取代正在加载的基线。
                if projectionVersion == self.goalProjection.projectionVersion {
                    self.applyGoalStatsBaseline(projections, sessionID: sid, seqAtRequestStart: projectionSeqAtStart)
                }
                self.statsSessionID = sid
                self.reconcileRuntimeStateWithAuthoritativeHistory("stats")
            } catch is CancellationError {
                // 被更新的请求或取消取代。
            } catch {
                guard !Task.isCancelled, self.sessionID == sid, self.statsGeneration == generation else { return }
                // 普通网络失败保留上次快照；读取权限被撤销时不能继续展示上次的任务板。
                if AIHubGoalRules.failureKind(for: error) == .permissionDenied {
                    self.downgradeToReadOnly()
                    self.invalidateTeamProjection()
                }
            }
        }
    }

    /// 与目标/待办共用整帧守卫，不能先于 reducer 单独应用一份可能已过时的 stats 团队值。
    internal func applyTeamProjection(_ team: AgentTeamProjection?) {
        var updated = capabilities
        updated.canManageTeam = updated.canSend && team?.enabled != nil
        if capabilities != updated { capabilities = updated }
        let enabled = team?.enabled ?? false
        if teamEnabled != enabled { teamEnabled = enabled }
        if sharedTaskBoard != team?.board { sharedTaskBoard = team?.board }
    }

    internal func invalidateTeamProjection() {
        goalProjection.invalidateTeam()
        applyTeamProjection(nil)
    }


    var permissionOptions: [PermissionOption] { [] }
    var currentPermission: String { "readonly" }
    var currentPermissionDisplayName: String { capabilities.canSend ? "可输入" : "只读" }
    /// 既有远程会话无法真实读取/切换当前会话的 Agent 档：不把 roster 当当前档暴露给 composer，避免假 preset。
    var agentPresets: [AgentPresetOption] { [] }
    var agentPresetError: String? { nil }
    var selectedPreset: String { "" }
    var hidesAgentChip: Bool { true }
    var slashCommands: [SlashCommandOption] { [] }
    var sessions: [SessionRow] { [] }
    var workspaces: [WorkspaceRow] { [] }
    var workspaceForNewSession: String? { nil }

    func setPermission(_ value: String) async {
        await setRemotePermission(value)
    }

    func refreshAgentPresets() async {
        // GET /api/mobile/v1/agent-presets（VIEW）；旧宿主/无目录返回合法空列表，不伪造预设。
        do {
            let client = try makeClient()
            let reply = try await client.agentPresets()
            guard (reply["ok"] as? Bool) != false else { throw AIHubDirectError.invalidResponse }
            let raw = reply["presets"] as? [JSONObject] ?? []
            let parsed: [AgentPresetOption] = raw.compactMap { item in
                guard let id = (item["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !id.isEmpty else { return nil }
                let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let description = (item["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return AgentPresetOption(id: id,
                                         name: name ?? "",
                                         description: description?.isEmpty == true ? nil : description,
                                         isDefault: (item["isDefault"] as? Bool) ?? false,
                                         broken: Self.parsePresetBroken(item["broken"]))
            }
            remoteAgentPresets = parsed
            if remoteSelectedPreset.isEmpty || !parsed.contains(where: { $0.id == remoteSelectedPreset && $0.broken == nil }) {
                remoteSelectedPreset = parsed.first(where: { $0.isDefault && $0.broken == nil })?.id
                    ?? parsed.first(where: { $0.broken == nil })?.id ?? ""
            }
            remoteAgentPresetError = parsed.isEmpty ? "当前电脑未返回可用预设（旧宿主或预设目录为空）" : nil
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            // 与草稿 store 一致：拉取失败清空旧 roster，只暴露真实错误，不保留可能过期的预设。
            remoteAgentPresets = []
            remoteSelectedPreset = ""
            remoteAgentPresetError = "读取远程 Agent 预设失败：\(error.localizedDescription)"
        }
    }

    func refreshSlashCommands() async {
        // 远程不加载本机命令目录。
    }

    func switchPreset(_ preset: String) async {
        // 移动端没有既有会话切换预设端点；composer 已隐藏假 chip，此处仅留安全空实现。
    }

    internal static func parsePresetBroken(_ raw: Any?) -> String? {
        if let text = raw as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let flag = raw as? Bool { return flag ? "预设组合异常" : nil }
        return nil
    }

    /// 切换远程会话当前模型（POST session/select-model，input 权限）；成功后更新当前选择，失败保留原选择并暴露真实错误。
    func selectModel(_ choice: ModelChoice, effort: String?) async {
        let sid = sessionID
        guard !sid.isEmpty else {
            modelErrorText = "会话尚未就绪，无法切换模型。"
            return
        }
        let previousModel = selectedModel
        let previousEffort = selectedEffort
        modelErrorText = nil
        do {
            let client = try makeClient()
            let reply = try await client.selectModel(sessionId: sid,
                                                     provider: choice.provider,
                                                     model: choice.model,
                                                     reasoningEffort: effort)
            guard sessionID == sid else { return }
            guard (reply["ok"] as? Bool) != false else { throw AIHubDirectError.invalidResponse }
            selectedModel = models.first(where: { $0.id == choice.id }) ?? choice
            let selected = reply["selected"] as? JSONObject
            let current = reply["current"] as? JSONObject
            let repliedEffort = (selected?["reasoningEffort"] as? String ?? current?["reasoningEffort"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !repliedEffort.isEmpty {
                selectedEffort = repliedEffort
            } else {
                selectedEffort = effort ?? selectedModel?.defaultEffort
            }
            modelErrorText = nil
            appendDiagnostic("model select ok provider=\(choice.provider)")
        } catch {
            guard sessionID == sid else { return }
            selectedModel = previousModel
            selectedEffort = previousEffort
            modelErrorText = "切换模型失败：\(errorMessage(of: error))"
            appendDiagnostic("model select failed \(diagnosticErrorSummary(error))")
        }
    }

    func setTeamEnabled(_ enabled: Bool) async {
        guard capabilities.canManageTeam else {
            transientErrorText = "当前电脑端不支持切换智能体团队协作。"
            return
        }
        if let blocked = remotePermissionGate?() {
            transientErrorText = blocked
            return
        }
        guard !isSending else {
            transientErrorText = "正在生成，停止后可切换智能体团队协作。"
            return
        }
        let sid = sessionID
        guard !sid.isEmpty else {
            transientErrorText = "远程会话尚未就绪，无法切换智能体团队协作。"
            return
        }
        let version = goalProjection.projectionVersion
        let streamToken = streamTaskToken
        do {
            let client = try makeClient()
            let reply = try await client.setTeamMode(sessionId: sid, enabled: enabled)
            try Task.checkCancellation()
            guard sessionID == sid, streamTaskToken == streamToken else { return }
            guard (reply["ok"] as? Bool) != false else { throw AIHubDirectError.invalidResponse }
            if version == goalProjection.projectionVersion, capabilities.canManageTeam {
                teamEnabled = (reply["enabled"] as? Bool) ?? enabled
                if !teamEnabled { sharedTaskBoard = nil }
            }
            transientErrorText = nil
            scheduleStatsRefresh()
        } catch is CancellationError {
            return
        } catch {
            guard sessionID == sid, streamTaskToken == streamToken else { return }
            // 没有乐观写开关，无需把期间来自其他端的新投影回滚到发请求时的值。
            if AIHubGoalRules.failureKind(for: error) == .permissionDenied { downgradeToReadOnly() }
            transientErrorText = Self.teamModeErrorMessage(error, enabled: enabled)
            appendDiagnostic("team mode set failed \(diagnosticErrorSummary(error))")
        }
    }

    private static func teamModeErrorMessage(_ error: Error, enabled: Bool) -> String {
        let action = enabled ? "开启" : "关闭"
        if let hub = error as? AIHubDirectError {
            switch hub.failureCode {
            case "host-unavailable":
                return "电脑端未启用团队协作能力，无法\(action)智能体团队协作。"
            case "TEAM_LEAD_REQUIRED":
                return "只有根会话可以\(action)智能体团队协作，子会话无法修改。"
            default:
                break
            }
        }
        return "无法\(action)智能体团队协作：\(error.localizedDescription)"
    }

    @discardableResult
    func startNewSession(in workspace: WorkspaceRow?) async -> Bool {
        // 远程不新建会话。
        return false
    }

    func createWorkspace(title: String) async throws -> WorkspaceRow {
        throw AIHubDirectError.invalidRequest("远程会话暂不支持新建工作区。")
    }

    // 目标动作（pauseGoal/resumeGoal/editGoal/clearGoal）见 `RemoteConversationStore+Goal.swift`（build 135）。
}
