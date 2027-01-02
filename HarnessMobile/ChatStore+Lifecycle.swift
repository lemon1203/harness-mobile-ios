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
        replaceConnection(with: nil)
        client = nil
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
        configureTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await self?.setUp(transport: transport)
        }
    }

    private func setUp(transport: ChatTransport) async {
        do {
            let client = transport
            self.client = client
            guard let mux = client.makeMux() else { throw WebEngineError(message: "无法创建官方流式通道") }
            replaceConnection(with: mux)
            try await openEvents(mux)
            try await openWorkspaceFollow(mux)

            // 模型目录缺失/无 Key 只代表暂未配置模型，不是引擎未就绪：目录读取失败也不能阻断启动。
            var catalog: JSONObject = [:]
            do {
                catalog = try await client.call("models/catalog") as? JSONObject ?? [:]
            } catch {
                catalog = [:]
            }
            guard !Task.isCancelled, self.client === client else { return }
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
            guard !Task.isCancelled, self.client === client else { return }
            defaultWorkspaceId = workspace?.id
            // 冷启动只准备默认工作区并加载已有会话列表；不自动创建/复用空白会话，也不占用 follow 通道。
            // 无论 models / selectedModel 是否为空，握手、事件通道与工作区就绪后引擎即就绪；
            // 无模型时仅不调用模型绑定/发送，会话列表、抽屉、设置、扩展仍可使用。
            isReady = true
            errorText = nil
            await loadSessions()
        } catch {
            guard !Task.isCancelled, self.client === transport else { return }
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
        let generation = connectionGeneration
        let stream = try await mux.open("$events", [:])
        guard !Task.isCancelled, self.mux === mux, generation == connectionGeneration else {
            throw CancellationError()
        }
        eventsTask = Task { [weak self] in
            do {
                for try await frame in stream {
                    guard let self, !Task.isCancelled, self.connectionGeneration == generation,
                          self.mux === mux else { return }
                    await self.handleEventFrame(frame, connection: generation)
                }
            } catch {
                // 正常 EOF 和异常关闭都需要重新订阅。
            }
            guard let self, !Task.isCancelled, self.connectionGeneration == generation, self.mux === mux else { return }
            self.eventsTask = nil
            self.eventsClientId = nil
            self.clearLocalApprovals()
            self.scheduleReconnect()
        }
    }

    private func openWorkspaceFollow(_ mux: WebEngineStreamMux) async throws {
        let generation = connectionGeneration
        let stream = try await mux.open("workspace/follow", [:])
        guard !Task.isCancelled, self.mux === mux, generation == connectionGeneration else {
            throw CancellationError()
        }
        workspaceTask = Task { [weak self] in
            do {
                for try await frame in stream {
                    guard let self, !Task.isCancelled, self.connectionGeneration == generation,
                          self.mux === mux else { return }
                    self.handleWorkspaceFrame(frame)
                }
            } catch {
                // 与事件流共用重连任务。
            }
            guard let self, !Task.isCancelled, self.connectionGeneration == generation, self.mux === mux else { return }
            self.workspaceTask = nil
            self.scheduleReconnect()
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

    struct ApprovalKey: Hashable {
        let agentID: String
        let eventID: String
    }

    struct LocalApproval {
        let key: ApprovalKey
        let info: ApprovalInfo
    }

    internal func clearLocalApprovals() {
        localApprovals.removeAll()
        pendingApproval = nil
        approvalResponseID = nil
        isRespondingApproval = false
    }

    private func retireApproval(_ key: ApprovalKey) {
        guard key.agentID == sessionId,
              let index = localApprovals.firstIndex(where: { $0.key == key }) else { return }
        localApprovals.remove(at: index)
        if index == 0 {
            pendingApproval = localApprovals.first?.info
            approvalResponseID = nil
            isRespondingApproval = false
        }
        // 工具可能还在执行。没有轮次边界时保持现状到 state 返回。
        if isSending && localRun.turn == nil { localRun.stateRunning = true }
        checkLocalState(after: 0)
    }

    private func handleEventFrame(_ frame: JSONObject, connection: Int) async {
        guard connection == connectionGeneration else { return }
        let type = frame["type"] as? String
        if type == "ready" {
            if let clientID = frame["clientId"] as? String { eventsClientId = clientID }
            return
        }
        guard let eventID = frame["eventId"] as? String, let clientID = eventsClientId else { return }
        if type == "cancel" {
            // 官方 cancel 只有 eventId，外层消费任务已校验 mux 和连接代次。
            guard let sid = sessionId, (frame["agentId"] as? String ?? sid) == sid else { return }
            retireApproval(ApprovalKey(agentID: sid, eventID: eventID))
            return
        }
        guard type == "waterfall" else { return }
        guard frame["event"] as? String == "approval/request",
              let owner = frame["agentId"] as? String, owner == sessionId,
              let request = frame["request"] as? JSONObject else {
            let generation = connectionGeneration
            do {
                try await respond(clientID: clientID, eventID: eventID, outcome: ["kind": "next"])
            } catch {
                if !Task.isCancelled, generation == connectionGeneration { scheduleReconnect() }
            }
            return
        }
        let identity = ApprovalKey(agentID: owner, eventID: eventID)
        guard !acceptedApprovals.contains(identity), !localApprovals.contains(where: { $0.key == identity }) else { return }
        let callID = request["callId"] as? String
        let reason = request["displayReason"] as? String ?? request["reason"] as? String
        let info = ApprovalInfo(requestId: eventID, toolName: request["toolName"] as? String ?? "tool",
                                callId: callID, detail: callID.flatMap { toolCalls[$0]?.detail }, reason: reason)
        localApprovals.append(LocalApproval(key: identity, info: info))
        if localApprovals.count == 1 { pendingApproval = info }
        checkLocalState(after: 15)
        refreshLocalSending()
    }

    private func respond(clientID: String, eventID: String, outcome: JSONObject) async throws {
        guard let client else { throw WebEngineError(message: "事件通道尚未就绪") }
        let args: JSONObject = ["clientId": clientID, "eventId": eventID, "outcome": outcome]
        let response = try await client.call("$events/result", args: args)
        // WebEngineClient 已解包 RPC 的 ok/error。当前协议成功值为空，显式拒绝仍算失败。
        if let result = response as? JSONObject {
            if result["accepted"] as? Bool == false || result["ok"] as? Bool == false || result["error"] != nil {
                throw WebEngineError(message: "审批结果未被接受")
            }
        } else if !(response is NSNull), response as? Bool != true {
            throw WebEngineError(message: "审批结果未被确认")
        }
    }

    /// 上游 $events/result 对已消费事件返回幂等成功；若后续版本返回明确 not-pending/已消费错误也按已接受收口。
    private func isApprovalAlreadySettledError(_ error: Error) -> Bool {
        let code = ((error as? WebEngineError)?.code ?? "").lowercased()
        let message = error.localizedDescription.lowercased()
        let needles = ["not-pending", "not_pending", "no longer pending", "already answered",
                       "already consumed", "already settled", "event not found", "unknown event"]
        return needles.contains { code.contains($0) || message.contains($0) }
    }

    /// “服务端已接受事实”与“当前 UI 等待态”分离：连接代次/clientId 变化不抹掉 accepted，只在同会话/导航下按 key 收卡。
    private func recordAcceptedApproval(_ key: ApprovalKey, navigation: Int) {
        guard localNavigationGeneration == navigation, sessionId == key.agentID else { return }
        acceptedApprovals.insert(key)
        retireApproval(key)
    }

    func respondApproval(allow: Bool) {
        guard let approval = localApprovals.first, approval.key.agentID == sessionId,
              let clientID = eventsClientId, !isRespondingApproval else { return }
        let key = approval.key
        let responseID = UUID()
        let navigation = localNavigationGeneration
        approvalResponseID = responseID
        isRespondingApproval = true
        Task { [weak self] in
            guard let self, self.localNavigationGeneration == navigation,
                  self.sessionId == key.agentID else { return }
            do {
                try await self.respond(clientID: clientID, eventID: key.eventID,
                                       outcome: ["kind": "result", "value": allow ? "allowed-once" : "rejected"])
                // 不校验 connectionGeneration/eventsClientId/approvalResponseID：RPC 期间 EOF/重连不能丢已接受事实。
                self.recordAcceptedApproval(key, navigation: navigation)
            } catch {
                if self.isApprovalAlreadySettledError(error) {
                    self.recordAcceptedApproval(key, navigation: navigation)
                } else {
                    // 普通失败保留卡可重试；旧 UI 票据只能清理自己的等待态，绝不动新卡或新票据。
                    guard self.approvalResponseID == responseID,
                          self.localNavigationGeneration == navigation else { return }
                    self.approvalResponseID = nil
                    self.isRespondingApproval = false
                    if self.sessionId == key.agentID { self.errorText = error.localizedDescription }
                }
            }
        }
    }

    struct FollowSubscription: Equatable {
        let sessionID: String
        let navigation: Int
        let connection: Int
        let id = UUID()
    }

    internal func invalidateFollow() {
        promptLookupTask?.cancel()
        promptLookupTask = nil
        statsRefreshTask?.cancel()
        statsRefreshTask = nil
        settlementTimeout?.cancel()
        settlementTimeout = nil
        openingFollow?.task.cancel()
        openingFollow = nil
        followSubscription = nil
        followTask?.cancel()
        followTask = nil
        activeFollowSessionID = nil
        lastSnapshotAppliedSessionID = nil
        cancelStateCheck()
    }

    /// 导航可能在创建会话或绑定模型前捕获 mux。每次尝试均重新读取当前连接。
    internal func openFollow(_: WebEngineStreamMux, sessionId: String, expectedGeneration: Int? = nil) async throws {
        let navigation = expectedGeneration ?? localNavigationGeneration
        guard navigation == localNavigationGeneration, self.sessionId == sessionId else { return }
        followTargetSessionID = sessionId
        var attempt = 0
        let maxAttempts = 6
        while navigation == localNavigationGeneration, self.sessionId == sessionId, followTargetSessionID == sessionId {
            try Task.checkCancellation()
            guard let current = mux else { throw WebEngineError(message: "事件通道尚未就绪") }
            let generation = connectionGeneration
            if let active = followSubscription, active.sessionID == sessionId, active.navigation == navigation,
               active.connection == generation, followTask?.isCancelled == false { return }
            let opening: (subscription: FollowSubscription, task: Task<Void, Error>)
            if let existing = openingFollow, existing.subscription.sessionID == sessionId,
               existing.subscription.navigation == navigation, existing.subscription.connection == generation {
                opening = existing
            } else {
                let subscription = FollowSubscription(sessionID: sessionId, navigation: navigation, connection: generation)
                let task = Task<Void, Error> { [weak self] in
                    guard let self, !Task.isCancelled, self.openingFollow?.subscription == subscription,
                          self.mux === current else { return }
                    let request: JSONObject = [
                        "address": ["kind": "session", "sessionId": sessionId],
                        "assistantStream": true,
                        "maxMessages": 500,
                        "turnWindow": ["minMessages": 50, "minTurns": 2],
                    ]
                    let stream = try await current.open("session/follow", ["request": request])
                    guard !Task.isCancelled, self.mux === current, self.connectionGeneration == generation,
                          self.localNavigationGeneration == navigation, self.sessionId == sessionId,
                          self.openingFollow?.subscription == subscription else { return }
                    self.installFollow(stream, subscription: subscription)
                }
                opening = (subscription, task)
                openingFollow = opening
            }
            let result = await opening.task.result
            if openingFollow?.subscription == opening.subscription { openingFollow = nil }
            try Task.checkCancellation()
            guard navigation == localNavigationGeneration, self.sessionId == sessionId else { return }
            if generation == connectionGeneration, mux === current {
                try result.get()
                if followSubscription == opening.subscription { return }
            }
            // 连接代次变化或订阅未装上：有界退避后重试，超限明确抛错，绝不无限 continue。
            attempt += 1
            guard attempt < maxAttempts else {
                throw WebEngineError(message: "会话订阅多次被连接变化中断，请稍后重试")
            }
            try await Task.sleep(for: .milliseconds(200 * (1 << min(attempt, 4))))
        }
    }

    private func installFollow(_ stream: AsyncThrowingStream<JSONObject, Error>, subscription: FollowSubscription) {
        followTask?.cancel()
        followSubscription = subscription
        activeFollowSessionID = subscription.sessionID
        followTask = Task { [weak self] in
            var failure: Error?
            do {
                for try await frame in stream {
                    guard let self, !Task.isCancelled, self.ownsFollow(subscription) else { return }
                    try await self.handleFollowFrame(frame, subscription: subscription)
                }
            } catch { failure = error }
            guard let self, !Task.isCancelled, self.ownsFollow(subscription) else { return }
            self.invalidateFollow()
            if let failure { self.errorText = failure.localizedDescription }
            self.scheduleReconnect()
        }
    }

    private func ownsFollow(_ subscription: FollowSubscription) -> Bool {
        followSubscription == subscription && connectionGeneration == subscription.connection
            && localNavigationGeneration == subscription.navigation && sessionId == subscription.sessionID
    }

    private func cancelScheduledReconnect() {
        reconnectTicket = nil
        reconnectTask?.cancel()
        reconnectTask = nil
    }

    internal func scheduleReconnect() {
        guard reconnectTask == nil, client != nil else { return }
        let ticket = UUID()
        let generation = connectionGeneration
        reconnectTicket = ticket
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled, self.reconnectTicket == ticket,
                  self.connectionGeneration == generation else { return }
            self.reconnectTicket = nil
            self.reconnectTask = nil
            if self.isReconnecting {
                self.scheduleReconnect()
                return
            }
            await self.reconnectStreams(expectedConnection: generation)
        }
    }

    private func replaceConnection(with newMux: WebEngineStreamMux?) {
        cancelScheduledReconnect()
        connectionGeneration &+= 1
        eventsTask?.cancel()
        eventsTask = nil
        workspaceTask?.cancel()
        workspaceTask = nil
        eventsClientId = nil
        // 新一代只展示真正重投的 waterfall；没有重投时不留下无法作答的旧按钮。
        clearLocalApprovals()
        invalidateFollow()
        mux?.close()
        mux = newMux
        isReconnecting = false
    }

    func reconnectAfterForeground() async {
        guard isReady, !isReconnecting else { return }
        cancelScheduledReconnect()
        await reconnectStreams(expectedConnection: connectionGeneration)
    }

    private func reconnectStreams(expectedConnection: Int) async {
        guard expectedConnection == connectionGeneration, !isReconnecting, let client else { return }
        guard let newMux = client.makeMux() else {
            scheduleReconnect()
            return
        }
        replaceConnection(with: newMux)
        let generation = connectionGeneration
        isReconnecting = true
        defer { if connectionGeneration == generation { isReconnecting = false } }
        do {
            try await openEvents(newMux)
            try await openWorkspaceFollow(newMux)
            guard connectionGeneration == generation, mux === newMux else { return }
            if let sid = followTargetSessionID, sid == sessionId {
                try await openFollow(newMux, sessionId: sid, expectedGeneration: localNavigationGeneration)
            }
            guard connectionGeneration == generation, mux === newMux else { return }
            if eventsTask == nil || workspaceTask == nil { scheduleReconnect() }
        } catch {
            guard connectionGeneration == generation, mux === newMux else { return }
            errorText = error.localizedDescription
            scheduleReconnect()
        }
    }

    private func handleFollowFrame(_ frame: JSONObject, subscription: FollowSubscription) async throws {
        let followSessionID = subscription.sessionID
        guard followSessionID == sessionId, followSessionID == activeFollowSessionID else { return }
        let type = frame["type"] as? String ?? ""
        switch type {
        case "snapshot":
            let cold = historyEvents.isEmpty
            let window = try await prepareFollowWindow(frame, subscription: subscription)
            guard !Task.isCancelled, ownsFollow(subscription), activeFollowSessionID == followSessionID else { return }
            historyGeneration &+= 1
            historyLoadToken = nil
            isLoadingOlderHistory = false
            olderHistoryError = window.olderError
            historyEvents = window.events
            // 完整前缀和权威尾窗作为一次事务重放，原有 seq 对应的 UUID 不换。
            rebuildHistoryEventIndexes()
            historyCursor = window.cursor
            hasMoreHistory = window.more
            historySnapshotVersion &+= 1
            if promptErrorID == nil { errorText = nil }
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
            replayFollowSnapshot(frame["assistantStream"] as? JSONObject)
            loadMissingAttachments(sessionID: followSessionID)
            lastSnapshotAppliedSessionID = followSessionID
            if cold { scheduleSparseOpeningFill(subscription: subscription) }
            scheduleStatsRefresh()
        case "event":
            if let event = frame["event"] as? JSONObject { receiveDurableEvent(event) }
        case "assistant-stream":
            if let inner = frame["frame"] as? JSONObject { applyStream(inner) }
        default:
            break
        }
    }


}
