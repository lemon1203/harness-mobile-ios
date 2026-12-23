import Foundation
import Combine

struct TurnUsageFooter: Equatable {
    let totalTokens: Int
    let time: Date
}

struct TurnChangedFile: Identifiable, Equatable {
    let path: String
    let added: Int?
    let removed: Int?
    var id: String { path }
}

struct ChatMessage: Identifiable, Equatable {
    enum Role: Equatable { case user, assistant, tool }
    enum ToolStatus: Equatable { case running, succeeded, failed }
    let id: UUID
    let role: Role
    var text: String
    var toolName: String?
    var toolDetail: String?
    var toolStatus: ToolStatus?
    var toolCallId: String?
    var images: [Data]
    var footer: TurnUsageFooter?
    var changedFiles: [TurnChangedFile]

    init(role: Role, text: String, images: [Data] = []) {
        self.id = UUID(); self.role = role; self.text = text
        self.toolName = nil; self.toolDetail = nil; self.toolStatus = nil; self.toolCallId = nil
        self.images = images
        self.footer = nil
        self.changedFiles = []
    }

    init(toolName: String, detail: String?, callId: String) {
        self.id = UUID(); self.role = .tool; self.text = ""
        self.toolName = toolName; self.toolDetail = detail; self.toolStatus = .running; self.toolCallId = callId
        self.images = []
        self.footer = nil
        self.changedFiles = []
    }
}

struct ApprovalInfo: Identifiable, Equatable {
    let requestId: String
    let toolName: String
    let callId: String?
    let detail: String?
    let reason: String?
    var id: String { requestId }
}

struct ActivityItem: Identifiable, Equatable {
    enum Kind: Equatable { case reasoning, tool }
    let id: UUID
    let kind: Kind
    var name: String?
    var detail: String?
    var text: String
    var status: ChatMessage.ToolStatus
    var callId: String?
}

struct SessionStatsSummary: Equatable {
    var turns = 0
    var steps = 0
    var tokensPerSecond: Int?
    var totalTokens = 0
    var cacheHitPercent: Int?
    var contextPercent: Int?

    var hasVisibleStats: Bool {
        turns > 0 || steps > 0 || totalTokens > 0 || tokensPerSecond != nil || cacheHitPercent != nil || contextPercent != nil
    }
}

struct SessionTodoItem: Identifiable, Equatable {
    let content: String
    let status: String
    var id: String { content }
}

struct SessionGoal: Equatable {
    let id: String
    let revision: Int
    let objective: String
    let phase: String
    let blockedMessage: String?
}

struct PermissionOption: Identifiable, Equatable {
    let value: String
    let name: String
    let description: String?
    var id: String { value }
}

struct ModelChoice: Identifiable, Equatable {
    let provider: String
    let providerName: String
    let model: String
    let name: String
    let efforts: [String]
    let defaultEffort: String?
    var id: String { provider + "/" + model }
}

struct SessionRow: Identifiable, Equatable {
    let id: String
    let title: String
    let running: Bool
    let cwd: String?
    let updatedAt: Double
    let blank: Bool
}

struct WorkspaceRow: Identifiable, Equatable {
    let id: String
    let title: String
    let path: String
    let sessionIds: [String]
}

struct WorkspaceFileEntry: Identifiable, Equatable {
    let name: String
    let type: String
    let size: Int?
    let path: String
    var id: String { path }
    var isDirectory: Bool { type == "directory" }
}

struct WorkbenchContextRow: Identifiable, Equatable {
    let title: String
    let value: String
    var id: String { title }
}

struct WorkspaceFileText: Equatable {
    let text: String
    let offset: Int
    let lines: Int
    let eof: Bool
}

struct ModelConfigDraft: Identifiable, Equatable {
    var id: String
    var name: String
    var includeText: Bool
    var includeImage: Bool
    var reasoningEnabled: Bool
    var efforts: [String]

    init(id: String, name: String? = nil, includeText: Bool = true, includeImage: Bool = false,
         reasoningEnabled: Bool = false, efforts: [String] = []) {
        self.id = id
        self.name = name ?? id
        self.includeText = includeText
        self.includeImage = includeImage
        self.reasoningEnabled = reasoningEnabled
        self.efforts = efforts
    }
}

struct ProviderConfigDraft: Identifiable, Equatable {
    var id: String
    var displayName: String
    var api: String
    var baseURL: String
    var keyRef: String
    var models: [ModelConfigDraft]
}

@MainActor
final class ChatStore: ObservableObject {
    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var isSending = false
    @Published private(set) var errorText: String?
    @Published private(set) var hasAPIKey: Bool
    @Published private(set) var pendingApproval: ApprovalInfo?
    @Published private(set) var isRespondingApproval = false
    @Published private(set) var isReady = false
    @Published private(set) var models: [ModelChoice] = []
    @Published private(set) var selectedModel: ModelChoice?
    @Published private(set) var selectedEffort: String?
    @Published private(set) var sessions: [SessionRow] = []
    @Published private(set) var workspaces: [WorkspaceRow] = []
    @Published private(set) var archivedSessionIDs: Set<String> = []
    @Published private(set) var pinnedSessionIDs: [String] = []
    @Published private(set) var currentTitle = "新会话"
    @Published private(set) var teamEnabled = false
    // 默认沿用 build 8 已验证稳定的官方 chat preset。
    // Agent（含文件工具等）由空白页胶囊显式切换，避免默认多工具集与多步工具调用放大上游请求。
    @Published private(set) var selectedPreset = "chat"
    @Published private(set) var activityItems: [ActivityItem] = []
    @Published private(set) var turnStartedAt: Date?
    @Published private(set) var turnEndedAt: Date?
    @Published private(set) var lastTurnFailed = false
    @Published private(set) var permissionOptions: [PermissionOption] = []
    @Published private(set) var currentPermission = "workspace-write"
    @Published private(set) var sessionStats = SessionStatsSummary()
    @Published private(set) var todos: [SessionTodoItem] = []
    @Published private(set) var goal: SessionGoal?

    private var client: WebEngineClient?
    private var mux: WebEngineStreamMux?
    private var sessionId: String?
    private var eventsTask: Task<Void, Never>?
    private var followTask: Task<Void, Never>?
    private var workspaceTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var statsRefreshTask: Task<Void, Never>?
    private var isReconnecting = false
    private var eventsClientId: String?
    private var liveAssistantId: UUID?
    private var toolCalls: [String: (name: String, detail: String)] = [:]
    private var activityIndexByCallId: [String: Int] = [:]
    private var reasoningIndex: Int?
    private var turnUsage: [Int: TurnUsageTotals] = [:]
    private var lastAssistantByTurn: [Int: UUID] = [:]
    private var pendingFileCalls: [String: PendingFileCall] = [:]
    private var turnFiles: [Int: TurnFileAccumulator] = [:]
    private var didConfigure = false
    private var defaultWorkspaceId: String?

    private struct TurnUsageTotals {
        var uncachedInput = 0
        var output = 0
        var cacheRead = 0
        var cacheWrite = 0

        var total: Int { uncachedInput + output + cacheRead + cacheWrite }
    }

    private struct PendingFileCall {
        let turn: Int
        let name: String
        let path: String
        let newText: String?
        let noChange: Bool
    }

    private struct TurnFileState {
        var oldText: String?
        var newText: String?
    }

    private final class TurnFileAccumulator {
        var states: [String: TurnFileState] = [:]
        var order: [String] = []
        var textSize = 0
        var truncated = false
        var complete = false
    }

    init() { hasAPIKey = KeychainStore.readAPIKey() != nil }

    var currentSessionID: String? { sessionId }
    var workspaceForNewSession: String? { defaultWorkspaceId ?? workspaces.first?.id }
    var currentPermissionDisplayName: String {
        if let match = permissionOptions.first(where: { $0.value == currentPermission }) { return match.name }
        return ChatStore.permissionDisplayName(value: currentPermission, fallback: currentPermission)
    }

    func refreshAPIKeyState() { hasAPIKey = KeychainStore.readAPIKey() != nil }

    func configure(launchURL: String) {
        guard !didConfigure else { return }
        didConfigure = true
        Task { [weak self] in await self?.setUp(launchURL: launchURL) }
    }

    private func setUp(launchURL: String) async {
        do {
            guard let url = URL(string: launchURL) else { throw WebEngineError(message: "启动地址无效") }
            let client = WebEngineClient(launchURL: url)
            try await client.authenticate()
            self.client = client
            guard let mux = client.makeMux() else { throw WebEngineError(message: "无法创建官方流式通道") }
            self.mux = mux
            try await openEvents(mux)
            try await openWorkspaceFollow(mux)

            let catalog = try await client.call("models/catalog") as? JSONObject ?? [:]
            parseCatalog(catalog)
            await loadPermissionCatalog(client)
            guard let choice = selectedModel else {
                errorText = nil
                return
            }

            let workdir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("harness-mobile/workspace", isDirectory: true).path
            let workspace = await ensureDefaultWorkspace(client, path: workdir)
            defaultWorkspaceId = workspace?.id
            var request: JSONObject = ["agentPreset": selectedPreset]
            if let workspace { request["workspaceId"] = workspace.id } else { request["cwd"] = workdir }
            let createArgs: JSONObject = ["request": request]
            let created = try await client.call("session/create", args: createArgs) as? JSONObject
            guard let sid = created?["sessionId"] as? String else { throw WebEngineError(message: "官方会话创建失败") }
            sessionId = sid
            try await applyModel(choice, effort: selectedEffort)
            try await openFollow(mux, sessionId: sid)
            isReady = true
            await loadSessions()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func parseCatalog(_ catalog: JSONObject) {
        var choices: [ModelChoice] = []
        for group in catalog["groups"] as? [JSONObject] ?? [] {
            let provider = group["id"] as? String ?? ""
            let providerName = group["name"] as? String ?? provider
            for model in group["models"] as? [JSONObject] ?? [] {
                let id = model["id"] as? String ?? ""
                let name = model["name"] as? String ?? id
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
        } else if let first = choices.first {
            selectedModel = first
            selectedEffort = first.defaultEffort
        }
    }

    private func ensureDefaultWorkspace(_ client: WebEngineClient, path: String) async -> WorkspaceRow? {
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

    private func parseWorkspace(_ view: JSONObject) -> WorkspaceRow? {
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

    private func openFollow(_ mux: WebEngineStreamMux, sessionId: String) async throws {
        let request: JSONObject = [
            "address": ["kind": "session", "sessionId": sessionId],
            "assistantStream": true,
            "maxMessages": 500,
            "turnWindow": ["minMessages": 50, "minTurns": 2],
        ]
        let stream = try await mux.open("session/follow", ["request": request])
        followTask = Task { [weak self] in
            do {
                for try await frame in stream {
                    guard let self else { return }
                    await self.handleFollowFrame(frame)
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

    private func handleFollowFrame(_ frame: JSONObject) {
        let type = frame["type"] as? String ?? ""
        switch type {
        case "snapshot":
            messages = []; liveAssistantId = nil; toolCalls = [:]
            activityItems = []; activityIndexByCallId = [:]; reasoningIndex = nil
            turnStartedAt = nil; turnEndedAt = nil; lastTurnFailed = false
            turnUsage.removeAll(); lastAssistantByTurn.removeAll()
            pendingFileCalls.removeAll(); turnFiles.removeAll()
            todos = []; goal = nil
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
                sessionStats = ChatStore.parseSessionStats(values)
                todos = ChatStore.parseTodos(values)
                goal = ChatStore.parseGoal(values)
            }
            for record in frame["records"] as? [JSONObject] ?? [] {
                if let event = record["event"] as? JSONObject { applyEvent(event, fromSnapshot: true) }
            }
            scheduleStatsRefresh()
        case "event":
            if let event = frame["event"] as? JSONObject { applyEvent(event, fromSnapshot: false) }
        case "assistant-stream":
            if let inner = frame["frame"] as? JSONObject { applyStream(inner) }
        default:
            break
        }
    }

    private func applyStream(_ frame: JSONObject) {
        let type = frame["type"] as? String ?? ""
        if type == "start" { liveAssistantId = nil; return }
        guard type == "chunk" else { return }
        let chunk = frame["chunk"] as? JSONObject ?? [:]
        let chunkType = chunk["type"] as? String ?? ""
        if chunkType == "reasoning-delta" {
            if let delta = chunk["text"] as? String { appendReasoning(delta) }
            return
        }
        guard chunkType == "text-delta", let delta = chunk["text"] as? String, !delta.isEmpty else { return }
        if let live = liveAssistantId, let index = messages.firstIndex(where: { $0.id == live }) {
            messages[index].text += delta
        } else {
            let message = ChatMessage(role: .assistant, text: delta)
            liveAssistantId = message.id
            messages.append(message)
        }
    }

    private func applyEvent(_ event: JSONObject, fromSnapshot: Bool) {
        let type = event["type"] as? String ?? ""
        let data = event["data"] as? JSONObject ?? [:]
        switch type {
        case "turn/start":
            if let turnNumber = data["turn"] as? NSNumber {
                fileAccumulator(for: turnNumber.intValue).complete = true
            }
            if fromSnapshot { resetActivity(at: eventDate(event)) }
            else if turnStartedAt == nil { resetActivity() }
        case "user/message":
            if fromSnapshot, let source = data["source"] as? JSONObject, source["kind"] as? String == "user" {
                let text = textBlocks(data["content"])
                if !text.isEmpty { messages.append(ChatMessage(role: .user, text: text)) }
            }
        case "assistant/message":
            let message = data["message"] as? JSONObject ?? [:]
            let text = textBlocks(message["content"])
            if let blocks = message["content"] as? [JSONObject] {
                let reasoning = blocks.compactMap { block -> String? in
                    let kind = block["type"] as? String ?? ""
                    guard kind == "reasoning" || kind == "thinking" else { return nil }
                    return block["text"] as? String
                }.joined()
                if !reasoning.isEmpty, reasoningIndex == nil { appendReasoning(reasoning) }
            }
            var assistantMessageID: UUID?
            if !text.isEmpty {
                if let live = liveAssistantId, let index = messages.firstIndex(where: { $0.id == live }) {
                    messages[index].text = text
                    assistantMessageID = live
                } else {
                    let appended = ChatMessage(role: .assistant, text: text)
                    messages.append(appended)
                    assistantMessageID = appended.id
                }
                liveAssistantId = nil
            }
            if let turnNumber = data["turn"] as? NSNumber {
                let turn = turnNumber.intValue
                if let assistantMessageID { lastAssistantByTurn[turn] = assistantMessageID }
                if let usage = (data["usage"] as? JSONObject) ?? (message["usage"] as? JSONObject) {
                    var totals = turnUsage[turn] ?? TurnUsageTotals()
                    totals.uncachedInput += integerValue(usage["inputTokens"])
                    totals.output += integerValue(usage["outputTokens"])
                    totals.cacheRead += integerValue(usage["cacheReadTokens"])
                    totals.cacheWrite += integerValue(usage["cacheWriteTokens"])
                    turnUsage[turn] = totals
                }
            }
            if !fromSnapshot { scheduleStatsRefresh() }
        case "tool/call":
            let callId = data["callId"] as? String ?? ""
            let name = data["name"] as? String ?? "tool"
            let detail = describeTool(data["arguments"] as? String)
            toolCalls[callId] = (name, detail)
            let item = ActivityItem(id: UUID(), kind: .tool, name: name, detail: detail, text: "", status: .running, callId: callId)
            activityIndexByCallId[callId] = activityItems.count
            activityItems.append(item)
            if !callId.isEmpty, let turnNumber = data["turn"] as? NSNumber, name == "write" || name == "edit" {
                recordFileCall(callId: callId, turn: turnNumber.intValue, name: name, rawArguments: data["arguments"] as? String)
            }
        case "tool/result":
            let message = data["message"] as? JSONObject ?? [:]
            let callId = message["toolCallId"] as? String ?? ""
            let isError = (message["isError"] as? Bool) == true || data["error"] != nil
            if let index = activityIndexByCallId[callId], index < activityItems.count {
                activityItems[index].status = isError ? .failed : .succeeded
            }
            recordFileResult(callId: callId, data: data, isError: isError)
            if !fromSnapshot { scheduleStatsRefresh() }
        case "step/end":
            if !fromSnapshot { scheduleStatsRefresh() }
        case "turn/end":
            isSending = false
            pendingApproval = nil
            turnEndedAt = fromSnapshot ? eventDate(event) : Date()
            let reason = data["reason"] as? JSONObject
            let kind = reason?["kind"] as? String ?? "unknown"
            lastTurnFailed = kind != "completed"
            if kind != "completed" {
                let error = reason?["error"] as? JSONObject
                errorText = error?["message"] as? String ?? "本轮未正常完成（\(kind)）"
            }
            if let turnNumber = data["turn"] as? NSNumber {
                let turn = turnNumber.intValue
                if let messageID = lastAssistantByTurn[turn],
                   let index = messages.firstIndex(where: { $0.id == messageID }) {
                    let total = turnUsage[turn]?.total ?? 0
                    messages[index].footer = TurnUsageFooter(totalTokens: total, time: eventDate(event))
                    messages[index].changedFiles = finalizedChangedFiles(for: turn)
                }
            }
            if !fromSnapshot { scheduleStatsRefresh() }
        case "permission/preset":
            if let preset = data["preset"] as? String, !preset.isEmpty { currentPermission = preset }
        case "sandbox/mode", "approval/policy":
            break
        case "session/title":
            if let title = data["title"] as? String, !title.isEmpty {
                currentTitle = title
                if let sid = sessionId, let index = sessions.firstIndex(where: { $0.id == sid }) {
                    let old = sessions[index]
                    sessions[index] = SessionRow(id: old.id, title: title, running: old.running, cwd: old.cwd, updatedAt: old.updatedAt, blank: old.blank)
                }
            }
        default:
            break
        }
    }

    private func textBlocks(_ value: Any?) -> String {
        guard let blocks = value as? [JSONObject] else { return value as? String ?? "" }
        return blocks.compactMap { block -> String? in
            guard block["type"] as? String == "text" else { return nil }
            return block["text"] as? String
        }.joined()
    }

    private func integerValue(_ value: Any?) -> Int {
        (value as? NSNumber)?.intValue ?? 0
    }

    private func describeTool(_ rawArguments: String?) -> String {
        guard let rawArguments, let data = rawArguments.data(using: .utf8),
              let args = try? JSONSerialization.jsonObject(with: data) as? JSONObject else { return "" }
        for key in ["file_path", "path", "command", "query", "url"] {
            if let value = args[key] as? String, !value.isEmpty { return value }
        }
        return ""
    }

    private func parsedArguments(_ raw: String?) -> JSONObject? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? JSONObject
    }

    private func fileAccumulator(for turn: Int) -> TurnFileAccumulator {
        if let existing = turnFiles[turn] { return existing }
        let created = TurnFileAccumulator()
        turnFiles[turn] = created
        return created
    }

    private func keepChangeText(_ value: String?, accumulator: TurnFileAccumulator) -> String? {
        guard let value else { return nil }
        if value.count > 200_000 || accumulator.textSize + value.count > 1_000_000 {
            accumulator.truncated = true
            return nil
        }
        accumulator.textSize += value.count
        return value
    }

    /// 只记录会改动文件的工具参数；真实前后正文以 tool/result 的官方 meta.diffs 为准。
    private func recordFileCall(callId: String, turn: Int, name: String, rawArguments: String?) {
        let args = parsedArguments(rawArguments) ?? [:]
        let path = (args["file_path"] as? String) ?? (args["path"] as? String) ?? ""
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var newText: String?
        if name == "write", let content = args["content"] as? String {
            newText = keepChangeText(content, accumulator: fileAccumulator(for: turn))
        }
        let noChange: Bool
        if name == "edit", let oldString = args["old_string"] as? String, let newString = args["new_string"] as? String {
            noChange = oldString == newString
        } else {
            noChange = false
        }
        pendingFileCalls[callId] = PendingFileCall(turn: turn, name: name, path: trimmed, newText: newText, noChange: noChange)
    }

    private func recordFileResult(callId: String, data: JSONObject, isError: Bool) {
        let pending = pendingFileCalls.removeValue(forKey: callId)
        let turn: Int? = (data["turn"] as? NSNumber)?.intValue ?? pending?.turn
        guard let turn else { return }
        if isError { return }
        let accumulator = fileAccumulator(for: turn)
        var diffPaths = Set<String>()
        if let meta = data["meta"] as? JSONObject, let diffs = meta["diffs"] as? [JSONObject] {
            for diff in diffs {
                guard let path = diff["path"] as? String else { continue }
                let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let rawOld = diff["oldText"]
                let rawNew = diff["newText"]
                let oldKnown: String? = rawOld is NSNull ? "" : rawOld as? String
                let newKnown: String? = rawNew is NSNull ? "" : rawNew as? String
                let oldText = keepChangeText(oldKnown, accumulator: accumulator)
                let newText = keepChangeText(newKnown, accumulator: accumulator)
                diffPaths.insert(trimmed)
                if let oldText, let newText, oldText == newText { continue }
                addFileChange(turn: turn, path: trimmed, oldText: oldText, newText: newText)
            }
        }
        guard let pending, !pending.path.isEmpty, !pending.noChange else { return }
        if !diffPaths.contains(pending.path) {
            if pending.name == "write" {
                addFileChange(turn: turn, path: pending.path, oldText: nil, newText: pending.newText)
            } else if pending.name == "edit" {
                addFileChange(turn: turn, path: pending.path, oldText: nil, newText: nil)
            }
        }
    }

    private func addFileChange(turn: Int, path: String, oldText: String?, newText: String?) {
        let accumulator = fileAccumulator(for: turn)
        if var state = accumulator.states[path] {
            // 中间版本缺失或前后对不上时保留路径，但不以片段冒充整份文件计算净行数。
            if state.newText == nil || oldText == nil || state.newText != oldText {
                state.oldText = nil
            }
            state.newText = newText
            accumulator.states[path] = state
        } else {
            accumulator.states[path] = TurnFileState(oldText: oldText, newText: newText)
            accumulator.order.append(path)
        }
    }

    private func finalizedChangedFiles(for turn: Int) -> [TurnChangedFile] {
        guard let accumulator = turnFiles[turn] else { return [] }
        var result: [TurnChangedFile] = []
        for path in accumulator.order {
            guard let state = accumulator.states[path] else { continue }
            if let old = state.oldText, let new = state.newText, old == new { continue }
            var added: Int?
            var removed: Int?
            if accumulator.complete, !accumulator.truncated,
               let old = state.oldText, let new = state.newText,
               let counts = lineDiffCounts(old: old, new: new),
               counts.added > 0 || counts.removed > 0 {
                added = counts.added
                removed = counts.removed
            }
            result.append(TurnChangedFile(path: path, added: added, removed: removed))
        }
        return result
    }

    /// 按行求最短增删数：去公共首尾，剩余部分做 LCS；过大文本返回 nil 只显示路径。
    private func lineDiffCounts(old: String, new: String) -> (added: Int, removed: Int)? {
        if old == new { return (0, 0) }
        func lines(_ text: String) -> [Substring] {
            if text.isEmpty { return [] }
            var parts = text.split(separator: "\n", omittingEmptySubsequences: false)
            if text.hasSuffix("\n") { parts.removeLast() }
            return parts
        }
        let oldLines = lines(old)
        let newLines = lines(new)
        var start = 0
        while start < oldLines.count, start < newLines.count, oldLines[start] == newLines[start] {
            start += 1
        }
        var oldEnd = oldLines.count
        var newEnd = newLines.count
        while oldEnd > start, newEnd > start, oldLines[oldEnd - 1] == newLines[newEnd - 1] {
            oldEnd -= 1
            newEnd -= 1
        }
        let removed = oldEnd - start
        let added = newEnd - start
        if removed == 0, added == 0, old.hasSuffix("\n") != new.hasSuffix("\n") {
            return (1, 1)
        }
        if removed == 0 || added == 0 { return (added, removed) }
        if removed * added > 2_000_000 { return nil }
        var row = [Int](repeating: 0, count: added + 1)
        for i in start..<oldEnd {
            var diagonal = 0
            for j in 1...added {
                let previous = row[j]
                if oldLines[i] == newLines[start + j - 1] {
                    row[j] = diagonal + 1
                } else {
                    row[j] = max(row[j], row[j - 1])
                }
                diagonal = previous
            }
        }
        let common = row[added]
        return (added - common, removed - common)
    }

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
        let decodeMs = number(stats["decodeMs"])
        let decodeTokens = number(stats["decodeTokens"])
        if summary.steps > 0, decodeMs > 0, decodeTokens > 0 {
            summary.tokensPerSecond = Int((decodeTokens / (decodeMs / 1000)).rounded())
        }

        let usage = values["tokenUsage"] as? JSONObject ?? [:]
        let cacheRead = integer(usage["cacheReadTokens"])
        let cacheWrite = integer(usage["cacheWriteTokens"])
        let output = integer(usage["outputTokens"])
        var promptTokens = 0
        promptTokens += integer(usage["uncachedInputTokens"])
        promptTokens += integer(usage["cacheReadTokens"])
        promptTokens += integer(usage["cacheWriteTokens"])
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
            }
        }
        return summary
    }

    nonisolated static func parseTodos(_ values: JSONObject) -> [SessionTodoItem] {
        guard let raw = values["todos"] as? [JSONObject] else { return [] }
        return raw.compactMap { item in
            guard let content = item["content"] as? String, !content.isEmpty,
                  let status = item["status"] as? String,
                  ["pending", "in_progress", "completed"].contains(status) else { return nil }
            return SessionTodoItem(content: content, status: status)
        }
    }

    nonisolated static func parseGoal(_ values: JSONObject) -> SessionGoal? {
        guard var raw = values["goal"] as? JSONObject else { return nil }
        if let nested = raw["goal"] as? JSONObject { raw = nested }
        guard let id = raw["id"] as? String, !id.isEmpty,
              let objective = raw["objective"] as? String, !objective.isEmpty,
              let phase = raw["phase"] as? String, phase != "complete" else { return nil }
        let revision = (raw["revision"] as? NSNumber)?.intValue ?? 0
        let blocked = (raw["blockedReason"] as? JSONObject)?["message"] as? String
        return SessionGoal(id: id, revision: revision, objective: objective, phase: phase, blockedMessage: blocked)
    }

    private func scheduleStatsRefresh() {
        guard let client, let sid = sessionId else { return }
        statsRefreshTask?.cancel()
        statsRefreshTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                let value = try await client.call("session/projections", args: ["request": ["sessionId": sid]]) as? JSONObject
                guard !Task.isCancelled, let self, self.sessionId == sid else { return }
                if let values = value?["values"] as? JSONObject {
                    self.sessionStats = ChatStore.parseSessionStats(values)
                    self.todos = ChatStore.parseTodos(values)
                    self.goal = ChatStore.parseGoal(values)
                }
            } catch is CancellationError {
            } catch {
                // 统计条是辅助信息；投影读取失败不影响聊天和错误提示。
            }
        }
    }

    private func resetSessionStats() {
        statsRefreshTask?.cancel()
        statsRefreshTask = nil
        sessionStats = SessionStatsSummary()
        todos = []
        goal = nil
        turnUsage.removeAll()
        lastAssistantByTurn.removeAll()
        pendingFileCalls.removeAll()
        turnFiles.removeAll()
    }

    private func loadPermissionCatalog(_ client: WebEngineClient) async {
        do {
            let value = try await client.call("permissionPresets/catalog", args: [:]) as? JSONObject
            let raw = value?["options"] as? [JSONObject] ?? []
            let options = raw.compactMap { item -> PermissionOption? in
                guard let rawValue = item["value"] as? String else { return nil }
                let fallback = item["name"] as? String ?? rawValue
                return PermissionOption(value: rawValue,
                                        name: ChatStore.permissionDisplayName(value: rawValue, fallback: fallback),
                                        description: item["description"] as? String)
            }
            if !options.isEmpty { permissionOptions = options }
            if let def = value?["defaultPreset"] as? String, !def.isEmpty, turnStartedAt == nil {
                currentPermission = def
            }
        } catch { /* 权限目录不可用时隐藏权限菜单，不影响聊天 */ }
    }

    func setPermission(_ value: String) async {
        guard let client, let sessionId else { return }
        do {
            let args: JSONObject = ["request": ["sessionId": sessionId, "preset": value]]
            let result = try await client.call("permissionPresets/set", args: args) as? JSONObject
            currentPermission = result?["currentValue"] as? String ?? value
            errorText = nil
        } catch { errorText = error.localizedDescription }
    }

    private func resetActivity(at date: Date? = nil) {
        activityItems = []
        activityIndexByCallId = [:]
        reasoningIndex = nil
        turnStartedAt = date ?? Date()
        turnEndedAt = nil
        lastTurnFailed = false
    }

    private func appendReasoning(_ delta: String) {
        guard !delta.isEmpty else { return }
        if let index = reasoningIndex, index < activityItems.count {
            activityItems[index].text += delta
        } else {
            reasoningIndex = activityItems.count
            activityItems.append(ActivityItem(id: UUID(), kind: .reasoning, name: nil, detail: nil, text: delta, status: .succeeded, callId: nil))
        }
    }

    private func eventDate(_ event: JSONObject) -> Date {
        if let ms = event["time"] as? Double { return Date(timeIntervalSince1970: ms / 1000) }
        return Date()
    }

    func cancelCurrentTurn() {
        guard isSending, let client, let sessionId else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let args: JSONObject = ["request": ["sessionId": sessionId]]
                _ = try await client.call("session/cancel", args: args)
            } catch { self.errorText = error.localizedDescription }
        }
    }

    func selectModel(_ choice: ModelChoice, effort: String?) async {
        guard isReady, !isSending else { return }
        do {
            try await applyModel(choice, effort: effort)
        } catch { errorText = error.localizedDescription }
    }

    private func applyModel(_ choice: ModelChoice, effort: String?) async throws {
        guard let client, let sessionId else { throw WebEngineError(message: "会话尚未就绪") }
        var request: JSONObject = ["sessionId": sessionId, "provider": choice.provider, "model": choice.model]
        if let effort, !effort.isEmpty { request["reasoningEffort"] = effort }
        let args: JSONObject = ["request": request]
        let result = try await client.call("session/selectModel", args: args) as? JSONObject
        let selected = result?["selected"] as? JSONObject
        if (selected?["provider"] as? String) != nil {
            selectedModel = choice
            selectedEffort = selected?["reasoningEffort"] as? String ?? effort
        }
    }

    func send(_ rawText: String, images: [Data] = []) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!text.isEmpty || !images.isEmpty), !isSending, isReady, let client, let sessionId else { return }
        messages.append(ChatMessage(role: .user, text: text, images: images))
        resetActivity()
        isSending = true; errorText = nil; pendingApproval = nil; liveAssistantId = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                var content: [[String: Any]] = []
                if !text.isEmpty { content.append(["type": "text", "text": text]) }
                for (index, data) in images.enumerated() {
                    content.append([
                        "type": "image",
                        "mediaType": "image/jpeg",
                        "data": data.base64EncodedString(),
                        "name": "photo-\(index + 1).jpg",
                    ])
                }
                let request: JSONObject = [
                    "requestId": UUID().uuidString.lowercased(),
                    "sessionId": sessionId,
                    "mode": "queue",
                    "content": content,
                    "clientTimeZone": TimeZone.current.identifier,
                ]
                _ = try await client.call("session/prompt", args: ["request": request])
            } catch {
                self.isSending = false
                self.turnEndedAt = Date()
                self.lastTurnFailed = true
                self.errorText = error.localizedDescription
            }
        }
    }

    // MARK: - 官方模型提供商管理（settings/update + credentials/set）

    nonisolated static func providerIdentity(from name: String) -> (id: String, keyRef: String) {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var cleaned = String(lower.unicodeScalars.filter { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_")
        }.map { Character($0) })
        if cleaned.isEmpty { cleaned = "provider-" + UUID().uuidString.prefix(6).lowercased() }
        let keyRef = cleaned.uppercased().replacingOccurrences(of: "-", with: "_") + "_API_KEY"
        return (cleaned, keyRef)
    }

    private func storedProviders(_ client: WebEngineClient) async throws -> JSONObject {
        let described = try await client.call("settings/describe") as? JSONObject ?? [:]
        for ns in described["namespaces"] as? [JSONObject] ?? [] {
            if ns["ns"] as? String == "llm-pi-ai",
               let value = ns["value"] as? JSONObject,
               let providers = value["providers"] as? JSONObject {
                return providers
            }
        }
        return [:]
    }

    private static let effortOrder = ["minimal", "low", "medium", "high", "xhigh", "max"]

    func loadProviderConfigs() async -> [ProviderConfigDraft] {
        guard let client else { return [] }
        do {
            let providers = try await storedProviders(client)
            var rows: [ProviderConfigDraft] = []
            for (id, raw) in providers {
                guard let p = raw as? JSONObject else { continue }
                let display = p["displayName"] as? String ?? id
                let api = p["api"] as? String ?? "openai-completions"
                let baseURL = p["baseURL"] as? String ?? ""
                let keyRef = p["apiKeyEnv"] as? String ?? ChatStore.providerIdentity(from: display).keyRef
                var models: [ModelConfigDraft] = []
                for m in p["models"] as? [JSONObject] ?? [] {
                    guard let mid = m["id"] as? String else { continue }
                    let name = m["name"] as? String ?? mid
                    let input = m["input"] as? [String] ?? ["text"]
                    var efforts: [String] = []
                    if let map = m["reasoningEfforts"] as? JSONObject {
                        efforts = map.keys.sorted { a, b in
                            let ia = ChatStore.effortOrder.firstIndex(of: a) ?? Int.max
                            let ib = ChatStore.effortOrder.firstIndex(of: b) ?? Int.max
                            return ia == ib ? a < b : ia < ib
                        }
                    }
                    models.append(ModelConfigDraft(
                        id: mid, name: name,
                        includeText: input.contains("text"),
                        includeImage: input.contains("image"),
                        reasoningEnabled: !efforts.isEmpty,
                        efforts: efforts
                    ))
                }
                rows.append(ProviderConfigDraft(id: id, displayName: display, api: api, baseURL: baseURL, keyRef: keyRef, models: models))
            }
            return rows.sorted { $0.displayName.localizedCompare($1.displayName) == .orderedAscending }
        } catch {
            errorText = error.localizedDescription
            return []
        }
    }

    func saveProviderConfig(_ draft: ProviderConfigDraft, apiKey: String?) async throws {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let id = draft.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WebEngineError(message: "请填写供应商名称与 Base URL")
        }
        guard !draft.models.isEmpty else { throw WebEngineError(message: "请先获取并勾选至少一个模型") }
        if let apiKey, !apiKey.isEmpty {
            _ = try await client.call("credentials/set", args: ["ref": draft.keyRef, "value": apiKey])
        }
        var providers = try await storedProviders(client)
        let oldProvider = providers[id] as? JSONObject ?? [:]
        var oldModels: [String: JSONObject] = [:]
        for rawModel in oldProvider["models"] as? [JSONObject] ?? [] {
            if let mid = rawModel["id"] as? String { oldModels[mid] = rawModel }
        }
        var modelRows: [JSONObject] = []
        for model in draft.models {
            let mid = model.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !mid.isEmpty else { continue }
            var input: [String] = []
            if model.includeText { input.append("text") }
            if model.includeImage { input.append("image") }
            if input.isEmpty { input = ["text"] }
            var row = oldModels[mid] ?? [:]
            row["id"] = mid
            row["name"] = model.name.isEmpty ? mid : model.name
            row["input"] = input
            let levels = model.efforts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if model.reasoningEnabled, !levels.isEmpty {
                var map: JSONObject = [:]
                for level in levels { map[level] = level }
                row["reasoningEfforts"] = map
            } else {
                row["reasoningEfforts"] = false
            }
            modelRows.append(row)
        }
        var provider = oldProvider
        provider["displayName"] = draft.displayName.isEmpty ? id : draft.displayName
        provider["apiKeyEnv"] = draft.keyRef
        provider["api"] = draft.api.isEmpty ? "openai-completions" : draft.api
        provider["baseURL"] = draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        provider["models"] = modelRows
        providers[id] = provider
        _ = try await client.call("settings/update", args: ["ns": "llm-pi-ai", "patch": ["providers": providers]])
        await refreshAfterProviderChange()
    }

    func saveProvider(id: String, displayName: String, api: String, baseURL: String, apiKey: String,
                      modelIDs: [String], includeImages: Bool, reasoningLevels: [String]) async throws {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let providerID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !providerID.isEmpty, !modelIDs.isEmpty else { throw WebEngineError(message: "请填写提供商 ID 与至少一个模型") }
        let keyRef = providerID.uppercased().replacingOccurrences(of: "-", with: "_") + "_API_KEY"
        if !apiKey.isEmpty {
            _ = try await client.call("credentials/set", args: ["ref": keyRef, "value": apiKey])
        }
        let described = try await client.call("settings/describe") as? JSONObject ?? [:]
        var existingProviders: JSONObject = [:]
        for ns in described["namespaces"] as? [JSONObject] ?? [] {
            if ns["ns"] as? String == "llm-pi-ai", let value = ns["value"] as? JSONObject,
               let providers = value["providers"] as? JSONObject {
                existingProviders = providers
            }
        }
        var models: [JSONObject] = []
        for raw in modelIDs where !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let modelID = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            var model: JSONObject = ["id": modelID, "name": modelID, "input": includeImages ? ["text", "image"] : ["text"]]
            if reasoningLevels.isEmpty {
                model["reasoningEfforts"] = false
            } else {
                var efforts: JSONObject = [:]
                for level in reasoningLevels { efforts[level] = level }
                model["reasoningEfforts"] = efforts
            }
            models.append(model)
        }
        var provider: JSONObject = ["displayName": displayName.isEmpty ? providerID : displayName, "apiKeyEnv": keyRef, "api": api, "baseURL": baseURL, "models": models]
        if api.isEmpty { provider.removeValue(forKey: "api") }
        existingProviders[providerID] = provider
        let patch: JSONObject = ["providers": existingProviders]
        _ = try await client.call("settings/update", args: ["ns": "llm-pi-ai", "patch": patch])
        await refreshAfterProviderChange()
    }

    func refreshAfterProviderChange() async {
        guard let client, let mux else { return }
        do {
            let catalog = try await client.call("models/catalog") as? JSONObject ?? [:]
            parseCatalog(catalog)
            guard let choice = selectedModel else { isReady = false; return }
            if let sid = sessionId {
                try await applyModel(choice, effort: selectedEffort)
                _ = sid
            } else {
                let workdir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("harness-mobile/workspace", isDirectory: true).path
                let workspace = await ensureDefaultWorkspace(client, path: workdir)
                defaultWorkspaceId = workspace?.id
                var request: JSONObject = ["agentPreset": selectedPreset]
                if let workspace { request["workspaceId"] = workspace.id } else { request["cwd"] = workdir }
                let created = try await client.call("session/create", args: ["request": request]) as? JSONObject
                guard let sid = created?["sessionId"] as? String else { throw WebEngineError(message: "官方会话创建失败") }
                sessionId = sid
                try await applyModel(choice, effort: selectedEffort)
                try await openFollow(mux, sessionId: sid)
            }
            isReady = true
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
    }

    func configuredProviders() async -> [String] {
        guard let client, let described = try? await client.call("settings/describe") as? JSONObject else { return [] }
        for ns in described["namespaces"] as? [JSONObject] ?? [] where ns["ns"] as? String == "llm-pi-ai" {
            if let value = ns["value"] as? JSONObject, let providers = value["providers"] as? JSONObject {
                return providers.keys.sorted()
            }
        }
        return []
    }

    func loadSessions() async {
        guard let client else { return }
        do {
            let args: JSONObject = ["_request": [:]]
            let value = try await client.call("session/list", args: args) as? JSONObject
            var rows: [SessionRow] = []
            for item in value?["items"] as? [JSONObject] ?? [] {
                guard let id = item["sessionId"] as? String else { continue }
                var title = "新会话"
                if let projections = item["projections"] as? JSONObject,
                   let values = projections["values"] as? JSONObject,
                   let t = values["title"] as? String, !t.isEmpty { title = t }
                rows.append(SessionRow(id: id, title: title,
                                       running: (item["running"] as? Bool) ?? false,
                                       cwd: item["cwd"] as? String,
                                       updatedAt: (item["updatedAt"] as? Double) ?? 0,
                                       blank: (item["blank"] as? Bool) ?? false))
            }
            sessions = rows
            if let sid = sessionId, let current = rows.first(where: { $0.id == sid }) { currentTitle = current.title }
        } catch { errorText = error.localizedDescription }
    }

    func startNewSession(in workspace: WorkspaceRow? = nil) async {
        guard let client, let mux, let choice = selectedModel, !isSending else { return }
        do {
            followTask?.cancel()
            let workdir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("harness-mobile/workspace", isDirectory: true).path
            var request: JSONObject = ["agentPreset": selectedPreset]
            let targetWorkspace = workspace ?? workspaces.first(where: { $0.id == defaultWorkspaceId }) ?? workspaces.first
            if let targetWorkspace { request["workspaceId"] = targetWorkspace.id }
            else { request["cwd"] = workdir }
            let created = try await client.call("session/create", args: ["request": request]) as? JSONObject
            guard let sid = created?["sessionId"] as? String else { throw WebEngineError(message: "官方会话创建失败") }
            sessionId = sid; messages = []; toolCalls = [:]; liveAssistantId = nil; pendingApproval = nil; currentTitle = "新会话"
            activityItems = []; activityIndexByCallId = [:]; reasoningIndex = nil; turnStartedAt = nil; turnEndedAt = nil; lastTurnFailed = false
            resetSessionStats()
            try await applyModel(choice, effort: selectedEffort)
            try await openFollow(mux, sessionId: sid)
            isReady = true
            await loadSessions()
        } catch { errorText = error.localizedDescription }
    }

    func switchSession(_ id: String) async {
        guard let client, let mux, id != sessionId, !isSending else { return }
        followTask?.cancel()
        sessionId = id; messages = []; toolCalls = [:]; liveAssistantId = nil; pendingApproval = nil
        activityItems = []; activityIndexByCallId = [:]; reasoningIndex = nil; turnStartedAt = nil; turnEndedAt = nil; lastTurnFailed = false
        resetSessionStats()
        currentTitle = sessions.first(where: { $0.id == id })?.title ?? "新会话"
        do {
            if let choice = selectedModel { try await applyModel(choice, effort: selectedEffort) }
            try await openFollow(mux, sessionId: id)
            isReady = true
        } catch { errorText = error.localizedDescription }
    }

    // MARK: - 官方会话管理（rename / fork / archive / pin / search）

    func renameSession(id: String, title: String) async {
        guard let client else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let args: JSONObject = ["request": ["sessionId": id, "title": trimmed]]
            _ = try await client.call("session/rename", args: args)
            if let index = sessions.firstIndex(where: { $0.id == id }) {
                let old = sessions[index]
                sessions[index] = SessionRow(id: old.id, title: trimmed, running: old.running, cwd: old.cwd, updatedAt: old.updatedAt, blank: old.blank)
            }
            if sessionId == id { currentTitle = trimmed }
        } catch { errorText = error.localizedDescription }
    }

    @discardableResult
    func forkSession(id: String) async -> String? {
        guard let client else { return nil }
        do {
            let args: JSONObject = ["request": ["sessionId": id]]
            let value = try await client.call("session/fork", args: args) as? JSONObject
            guard let child = value?["sessionId"] as? String else { return nil }
            await loadSessions()
            return child
        } catch {
            errorText = error.localizedDescription
            return nil
        }
    }

    func archiveSession(id: String, stopActivity: Bool = false) async {
        guard let client else { return }
        do {
            var request: JSONObject = ["sessionId": id]
            if stopActivity { request["stopActivity"] = true }
            let value = try await client.call("workspace/archiveSession", args: ["request": request]) as? JSONObject
            if let archived = value?["archivedSessionIds"] as? [String] { archivedSessionIDs = Set(archived) }
            if sessionId == id {
                // 当前会话归档后回到空白新会话状态
                sessionId = nil; messages = []; currentTitle = "新会话"; isReady = false
                activityItems = []; activityIndexByCallId = [:]; reasoningIndex = nil; turnStartedAt = nil; turnEndedAt = nil; lastTurnFailed = false
                resetSessionStats()
                followTask?.cancel()
            }
            await loadSessions()
        } catch { errorText = error.localizedDescription }
    }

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

    /// 空白页 Agent / 聊天 模式切换：Agent = 官方原版 standard preset（与 Fish Pocket/桌面一致），聊天 = 官方 chat preset。
    func switchPreset(_ preset: String) async {
        guard preset != selectedPreset, !isSending else { return }
        selectedPreset = preset
        if isReady { await startNewSession() }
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
