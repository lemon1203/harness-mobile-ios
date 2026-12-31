import Foundation
import Combine
import SwiftUI
import UIKit

@MainActor
extension ConversationStore {

    func refreshOfficialDeepSeekKeyState() {
        hasOfficialDeepSeekKey = ConversationStore.storedOfficialDeepSeekKeyExists()
    }

    func configure(launchURL: String) {
        guard !didConfigure else { return }
        didConfigure = true
        startConfigure(launchURL: launchURL)
    }

    /// 仅在本机引擎尚未就绪时重试握手/初始化；不重启 Node，不修改 localhost/ATS/端口。
    func retryConfigure(launchURL: String) {
        guard !isReady else { return }
        configureTask?.cancel()
        configureTask = nil
        eventsTask?.cancel()
        eventsTask = nil
        workspaceTask?.cancel()
        workspaceTask = nil
        client = nil
        mux = nil
        didConfigure = false
        errorText = nil
        LocalConnectionDiagnostics.record("retry requested")
        configure(launchURL: launchURL)
    }

    private func startConfigure(launchURL: String) {
        configureTask?.cancel()
        configureTask = Task { [weak self] in
            do {
                guard let url = URL(string: launchURL) else { throw WebEngineError(message: "启动地址无效") }
                let client = WebEngineClient(launchURL: url)
                try await client.authenticate()
                guard !Task.isCancelled else { return }
                await self?.setUp(transport: client)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.errorText = error.localizedDescription
                LocalConnectionDiagnostics.recordHandshakeFailure(stage: "本机连接认证", error: error)
            }
        }
    }

    /// Inject an already-authenticated transport (local engine or remote DSH host).
    /// `configure(launchURL:)` degrades to constructing `WebEngineClient` and
    /// calling this same setup path, so local behavior stays identical.
    func configure(transport: ChatTransport) {
        guard !didConfigure else { return }
        didConfigure = true
        Task { [weak self] in await self?.setUp(transport: transport) }
    }

    private func setUp(transport: ChatTransport) async {
        do {
            let client = transport
            self.client = client
            guard let mux = client.makeMux() else { throw WebEngineError(message: "无法创建官方流式通道") }
            self.mux = mux
            try await openEvents(mux)
            try await openWorkspaceFollow(mux)

            // 模型目录缺失/无 Key 只代表暂未配置模型，不是引擎未就绪：目录读取失败也不能阻断启动。
            var catalog: JSONObject = [:]
            do {
                catalog = try await client.call("models/catalog") as? JSONObject ?? [:]
            } catch {
                catalog = [:]
            }
            parseCatalog(catalog)
            await loadPermissionCatalog(client)
            await refreshBusyEnterSetting()
            await refreshAgentPresets()

            // Local WebEngineClient supplies the exact App sandbox path (unchanged);
            // remote transports with nil skip local default workspace creation.
            let workdir = transport.defaultWorkspacePath
            let workspace: WorkspaceRow?
            if let workdir {
                workspace = await ensureDefaultWorkspace(client, path: workdir)
            } else {
                workspace = nil
            }
            defaultWorkspaceId = workspace?.id
            // 冷启动只准备默认工作区并加载已有会话列表；不自动创建/复用空白会话，也不占用 follow 通道。
            // 无论 models / selectedModel 是否为空，握手、事件通道与工作区就绪后引擎即就绪；
            // 无模型时仅不调用模型绑定/发送，会话列表、抽屉、设置、扩展仍可使用。
            isReady = true
            errorText = nil
            await loadSessions()
        } catch {
            errorText = error.localizedDescription
            LocalConnectionDiagnostics.recordHandshakeFailure(stage: "本机引擎初始化", error: error)
        }
    }

    internal func parseCatalog(_ catalog: JSONObject) {
        var choices: [ModelChoice] = []
        for group in catalog["groups"] as? [JSONObject] ?? [] {
            let provider = (group["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !provider.isEmpty else { continue }
            let rawProviderName = (group["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let providerName = rawProviderName.isEmpty ? provider : rawProviderName
            for model in group["models"] as? [JSONObject] ?? [] {
                let id = (model["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty else { continue }
                let rawName = (model["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let name = rawName.isEmpty ? id : rawName
                let reasoning = model["reasoning"] as? JSONObject
                let efforts = (reasoning?["efforts"] as? [JSONObject] ?? []).compactMap { $0["id"] as? String }
                let def = reasoning?["defaultEffort"] as? String
                choices.append(ModelChoice(provider: provider, providerName: providerName, model: id, name: name, efforts: efforts, defaultEffort: def))
            }
        }
        models = choices
        let def = catalog["default"] as? JSONObject
        let provider = def?["provider"] as? String
        let model = def?["model"] as? String
        let wantedEffort = def?["reasoningEffort"] as? String
        if let match = choices.first(where: { $0.provider == provider && $0.model == model }) {
            selectedModel = match
            selectedEffort = wantedEffort ?? match.defaultEffort
        } else if let current = selectedModel,
                  let kept = choices.first(where: { $0.id == current.id }) {
            // 默认模型不匹配但原选择仍在目录中：保留原选择（旧推理档位仍有效则沿用，否则回退默认）。
            selectedModel = kept
            if let effort = selectedEffort, kept.efforts.contains(effort) {
                selectedEffort = effort
            } else {
                selectedEffort = kept.defaultEffort
            }
        } else if let first = choices.first {
            selectedModel = first
            selectedEffort = first.defaultEffort
        } else {
            // 目录为空（无官方 Key / 供应商全删）：清掉陈旧选择，避免残留已删除的模型。
            selectedModel = nil
            selectedEffort = nil
        }
    }

    internal func ensureDefaultWorkspace(_ client: ChatTransport, path: String) async -> WorkspaceRow? {
        do {
            let value = try await client.call("workspace/create", args: ["request": ["path": path]]) as? JSONObject
            if let workspace = value?["workspace"] as? JSONObject, let row = parseWorkspace(workspace) {
                if row.title == "workspace",
                   let raw = try? await client.call("workspace/rename", args: ["request": ["workspaceId": row.id, "title": "默认工作区"]]),
                   let renamed = raw as? JSONObject,
                   let view = renamed["workspace"] as? JSONObject,
                   let renamedRow = parseWorkspace(view) {
                    if let index = workspaces.firstIndex(where: { $0.id == renamedRow.id }) { workspaces[index] = renamedRow }
                    else { workspaces.append(renamedRow) }
                    return renamedRow
                }
                if let index = workspaces.firstIndex(where: { $0.id == row.id }) { workspaces[index] = row }
                else { workspaces.append(row) }
                return row
            }
        } catch { /* fallback to cwd session below */ }
        return workspaces.first(where: { $0.path == path })
    }

    private func openEvents(_ mux: WebEngineStreamMux) async throws {
        let stream = try await mux.open("$events", [:])
        eventsTask = Task { [weak self] in
            do {
                for try await frame in stream {
                    guard let self else { return }
                    await self.handleEventFrame(frame)
                }
            } catch {
                guard !Task.isCancelled else { return }
                await self?.scheduleReconnect()
            }
        }
    }

    private func openWorkspaceFollow(_ mux: WebEngineStreamMux) async throws {
        let stream = try await mux.open("workspace/follow", [:])
        workspaceTask = Task { [weak self] in
            do {
                for try await frame in stream {
                    guard let self else { return }
                    await self.handleWorkspaceFrame(frame)
                }
            } catch {
                guard !Task.isCancelled else { return }
                await self?.scheduleReconnect()
            }
        }
    }

    private func handleWorkspaceFrame(_ frame: JSONObject) {
        switch frame["type"] as? String ?? "" {
        case "baseline":
            if let value = frame["value"] as? JSONObject { applyWorkspaceBaseline(value) }
        case "replace":
            if let value = frame["value"] as? JSONObject { applyWorkspaceBaseline(value) }
        case "upsert":
            if let view = frame["workspace"] as? JSONObject, let row = parseWorkspace(view) {
                if let index = workspaces.firstIndex(where: { $0.id == row.id }) { workspaces[index] = row }
                else { workspaces.append(row) }
            }
        case "remove":
            if let id = frame["workspaceId"] as? String { workspaces.removeAll { $0.id == id } }
        case "archived":
            archivedSessionIDs = Set(frame["archivedSessionIds"] as? [String] ?? [])
        case "pinned":
            pinnedSessionIDs = frame["pinnedSessionIds"] as? [String] ?? []
        default:
            break
        }
    }

    private func applyWorkspaceBaseline(_ value: JSONObject) {
        workspaces = (value["items"] as? [JSONObject] ?? []).compactMap { parseWorkspace($0) }
        archivedSessionIDs = Set(value["archivedSessionIds"] as? [String] ?? [])
        pinnedSessionIDs = value["pinnedSessionIds"] as? [String] ?? []
    }

    internal func parseWorkspace(_ view: JSONObject) -> WorkspaceRow? {
        guard let id = view["workspaceId"] as? String else { return nil }
        return WorkspaceRow(id: id,
                            title: view["title"] as? String ?? "工作区",
                            path: view["path"] as? String ?? "",
                            sessionIds: view["sessionIds"] as? [String] ?? [])
    }

    private func handleEventFrame(_ frame: JSONObject) async {
        let type = frame["type"] as? String ?? ""
        if type == "ready" {
            eventsClientId = frame["clientId"] as? String
            return
        }
        if type == "cancel" {
            if let eventId = frame["eventId"] as? String, pendingApproval?.requestId == eventId { pendingApproval = nil }
            return
        }
        guard type == "waterfall" else { return }
        guard let eventId = frame["eventId"] as? String else { return }
        let event = frame["event"] as? String ?? ""
        if event == "approval/request" {
            let request = frame["request"] as? JSONObject ?? [:]
            let toolName = request["toolName"] as? String ?? "tool"
            let callId = request["callId"] as? String
            var reason: String?
            if let text = request["displayReason"] as? String { reason = text }
            else if let text = request["reason"] as? String { reason = text }
            let detail = callId.flatMap { toolCalls[$0]?.detail }
            pendingApproval = ApprovalInfo(requestId: eventId, toolName: toolName, callId: callId, detail: detail, reason: reason)
        } else {
            await respond(eventId: eventId, outcome: ["kind": "next"])
        }
    }

    private func respond(eventId: String, outcome: JSONObject) async {
        guard let client, let eventsClientId else { return }
        let args: JSONObject = ["clientId": eventsClientId, "eventId": eventId, "outcome": outcome]
        do { _ = try await client.call("$events/result", args: args) }
        catch { errorText = error.localizedDescription }
    }

    func respondApproval(allow: Bool) {
        guard let approval = pendingApproval, !isRespondingApproval else { return }
        isRespondingApproval = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isRespondingApproval = false }
            await self.respond(eventId: approval.requestId, outcome: ["kind": "result", "value": allow ? "allowed-once" : "rejected"])
            if self.pendingApproval?.requestId == approval.requestId { self.pendingApproval = nil }
        }
    }

    /// 期望代次非空时，在 mux.open 返回后、创建消费 Task 前校验：代次已变则丢弃 stream，不污染 messages。
    internal func openFollow(_ mux: WebEngineStreamMux, sessionId: String, expectedGeneration: Int? = nil) async throws {
        let request: JSONObject = [
            "address": ["kind": "session", "sessionId": sessionId],
            "assistantStream": true,
            "maxMessages": 500,
            "turnWindow": ["minMessages": 50, "minTurns": 2],
        ]
        let stream = try await mux.open("session/follow", ["request": request])
        if let expectedGeneration, localNavigationGeneration != expectedGeneration { return }
        followTask?.cancel()
        activeFollowSessionID = sessionId
        followTask = Task { [weak self] in
            do {
                for try await frame in stream {
                    guard let self else { return }
                    await self.handleFollowFrame(frame, followSessionID: sessionId)
                }
            } catch {
                guard !Task.isCancelled else { return }
                if let self { self.errorText = error.localizedDescription }
                await self?.scheduleReconnect()
            }
        }
    }

    private func scheduleReconnect() {
        guard reconnectTask == nil else { return }
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self else { return }
            self.reconnectTask = nil
            await self.reconnectStreams()
        }
    }

    /// 回到前台后调用：官方监听恢复由 Node 宿主插件完成，这里重建 WebSocket 与三个逻辑流。
    func reconnectAfterForeground() async {
        await reconnectStreams()
    }

    private func reconnectStreams() async {
        guard let client, let oldMux = mux, !isReconnecting else { return }
        isReconnecting = true
        defer { isReconnecting = false }
        oldMux.close()
        eventsTask?.cancel(); followTask?.cancel(); workspaceTask?.cancel()
        guard let newMux = client.makeMux() else { return }
        mux = newMux
        do {
            try await openEvents(newMux)
            try await openWorkspaceFollow(newMux)
            if let sid = sessionId { try await openFollow(newMux, sessionId: sid) }
            errorText = nil
        } catch {
            errorText = error.localizedDescription
            scheduleReconnect()
        }
    }

    private func handleFollowFrame(_ frame: JSONObject, followSessionID: String) {
        let type = frame["type"] as? String ?? ""
        switch type {
        case "snapshot":
            let snapshotEvents = (frame["records"] as? [JSONObject] ?? []).compactMap { $0["event"] as? JSONObject }
            historyGeneration &+= 1
            historyLoadToken = nil
            isLoadingOlderHistory = false
            olderHistoryError = nil
            historyEvents = snapshotEvents
            // 权威快照：全量重建按 turn 分桶/retry 小表并整表失效 flow 缓存（切会话/重连不回显旧缓存）。
            rebuildHistoryEventIndexes()
            let snapshotCursor = (frame["cursor"] as? NSNumber)?.intValue
            historyCursor = snapshotCursor ?? snapshotEvents.compactMap(Self.eventSeq).max()
            hasMoreHistory = (frame["hasMore"] as? Bool) ?? false
            historySnapshotVersion &+= 1
            resetMessageDerivedStateForHistory()
            // 新的权威快照到达：清掉上一次会话/实时请求留下的 transient 错误，历史失败轮只保留 lastTurnFailed/footer。
            errorText = nil
            todos = []; goal = nil; turnOutline = []
            if let projections = frame["projections"] as? JSONObject,
               let values = projections["values"] as? JSONObject {
                if let team = values["agentTeam"] as? JSONObject {
                    teamEnabled = (team["enabled"] as? Bool) ?? false
                }
                if let permissions = values["permissions"] as? JSONObject,
                   let current = permissions["currentValue"] as? String, !current.isEmpty {
                    currentPermission = current
                }
                if let preset = values["agentPreset"] as? String, !preset.isEmpty {
                    selectedPreset = preset
                }
                sessionStats = ConversationStore.parseSessionStats(values)
                todos = ConversationStore.parseTodos(values)
                goal = ConversationStore.parseGoal(values)
                turnOutline = ConversationStore.parseTurnOutline(values)
            }
            for event in historyEvents { applyEvent(event, fromSnapshot: true) }
            if let sid = sessionId {
                // 快照若已包含某条待落位繁忙发送的正文，说明它已经进入对话流，清掉待落位条目避免重复落位。
                let snapshotUserTexts = Set(messages.filter { $0.role == .user && !$0.text.isEmpty }.map(\.text))
                if !snapshotUserTexts.isEmpty {
                    pendingBusySends.removeAll { $0.sessionID == sid && !$0.text.isEmpty && snapshotUserTexts.contains($0.text) }
                }
                loadMissingAttachments(sessionID: sid)
            }
            // 首帧就绪信号（P0-A）：快照完整应用（含空会话）后置位；仅当该流仍归属当前会话与当前活动 follow，
            // 避免旧 follow 的迟到快照把新会话误标为就绪。切换/重置时 resetHistoryState 已清 nil。
            if followSessionID == sessionId, followSessionID == activeFollowSessionID {
                lastSnapshotAppliedSessionID = followSessionID
            }
            scheduleStatsRefresh()
        case "event":
            if let event = frame["event"] as? JSONObject {
                appendLiveHistoryEvent(event)
                applyEvent(event, fromSnapshot: false)
            }
        case "assistant-stream":
            if let inner = frame["frame"] as? JSONObject { applyStream(inner) }
        default:
            break
        }
    }


}
