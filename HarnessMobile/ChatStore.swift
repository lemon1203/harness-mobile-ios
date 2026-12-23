import Foundation
import Combine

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

    init(role: Role, text: String) {
        self.id = UUID(); self.role = role; self.text = text
        self.toolName = nil; self.toolDetail = nil; self.toolStatus = nil; self.toolCallId = nil
    }

    init(toolName: String, detail: String?, callId: String) {
        self.id = UUID(); self.role = .tool; self.text = ""
        self.toolName = toolName; self.toolDetail = detail; self.toolStatus = .running; self.toolCallId = callId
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

struct ModelChoice: Identifiable, Equatable {
    let provider: String
    let providerName: String
    let model: String
    let name: String
    let efforts: [String]
    let defaultEffort: String?
    var id: String { provider + "/" + model }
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

    private var client: WebEngineClient?
    private var mux: WebEngineStreamMux?
    private var sessionId: String?
    private var eventsTask: Task<Void, Never>?
    private var followTask: Task<Void, Never>?
    private var eventsClientId: String?
    private var liveAssistantId: UUID?
    private var toolCalls: [String: (name: String, detail: String)] = [:]
    private var didConfigure = false

    init() { hasAPIKey = KeychainStore.readAPIKey() != nil }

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

            let catalog = try await client.call("models/catalog") as? JSONObject ?? [:]
            parseCatalog(catalog)
            guard let choice = selectedModel else { throw WebEngineError(message: "没有可用模型，请先在设置中配置模型提供商") }

            let workdir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("harness-mobile/workspace", isDirectory: true).path
            let createArgs: JSONObject = ["request": ["cwd": workdir, "agentPreset": "chat"]]
            let created = try await client.call("session/create", args: createArgs) as? JSONObject
            guard let sid = created?["sessionId"] as? String else { throw WebEngineError(message: "官方会话创建失败") }
            sessionId = sid
            try await applyModel(choice, effort: selectedEffort)
            try await openFollow(mux, sessionId: sid)
            isReady = true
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

    private func openEvents(_ mux: WebEngineStreamMux) async throws {
        let stream = try await mux.open("$events", [:])
        eventsTask = Task { [weak self] in
            do {
                for try await frame in stream {
                    guard let self else { return }
                    await self.handleEventFrame(frame)
                }
            } catch { /* reconnection handled with session reconnect later */ }
        }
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
                if let self { self.errorText = error.localizedDescription }
            }
        }
    }

    private func handleFollowFrame(_ frame: JSONObject) {
        let type = frame["type"] as? String ?? ""
        switch type {
        case "snapshot":
            messages = []; liveAssistantId = nil; toolCalls = [:]
            for record in frame["records"] as? [JSONObject] ?? [] {
                if let event = record["event"] as? JSONObject { applyEvent(event, fromSnapshot: true) }
            }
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
        guard chunk["type"] as? String == "text-delta", let delta = chunk["text"] as? String, !delta.isEmpty else { return }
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
        case "user/message":
            if fromSnapshot, let source = data["source"] as? JSONObject, source["kind"] as? String == "user" {
                let text = textBlocks(data["content"])
                if !text.isEmpty { messages.append(ChatMessage(role: .user, text: text)) }
            }
        case "assistant/message":
            let message = data["message"] as? JSONObject ?? [:]
            let text = textBlocks(message["content"])
            if !text.isEmpty {
                if let live = liveAssistantId, let index = messages.firstIndex(where: { $0.id == live }) {
                    messages[index].text = text
                } else {
                    messages.append(ChatMessage(role: .assistant, text: text))
                }
                liveAssistantId = nil
            }
        case "tool/call":
            let callId = data["callId"] as? String ?? ""
            let name = data["name"] as? String ?? "tool"
            let detail = describeTool(data["arguments"] as? String)
            toolCalls[callId] = (name, detail)
            messages.append(ChatMessage(toolName: name, detail: detail, callId: callId))
        case "tool/result":
            let message = data["message"] as? JSONObject ?? [:]
            let callId = message["toolCallId"] as? String ?? ""
            let isError = (message["isError"] as? Bool) == true || data["error"] != nil
            if let index = messages.lastIndex(where: { $0.role == .tool && $0.toolCallId == callId }) {
                messages[index].toolStatus = isError ? .failed : .succeeded
            }
        case "turn/end":
            isSending = false
            pendingApproval = nil
            let reason = data["reason"] as? JSONObject
            let kind = reason?["kind"] as? String ?? "unknown"
            if kind != "completed" {
                let error = reason?["error"] as? JSONObject
                errorText = error?["message"] as? String ?? "本轮未正常完成（\(kind)）"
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

    private func describeTool(_ rawArguments: String?) -> String {
        guard let rawArguments, let data = rawArguments.data(using: .utf8),
              let args = try? JSONSerialization.jsonObject(with: data) as? JSONObject else { return "" }
        for key in ["file_path", "path", "command", "query", "url"] {
            if let value = args[key] as? String, !value.isEmpty { return value }
        }
        return ""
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

    func send(_ rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending, isReady, let client, let sessionId else { return }
        messages.append(ChatMessage(role: .user, text: text))
        isSending = true; errorText = nil; pendingApproval = nil; liveAssistantId = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let request: JSONObject = [
                    "requestId": UUID().uuidString.lowercased(),
                    "sessionId": sessionId,
                    "mode": "queue",
                    "content": [["type": "text", "text": text]],
                    "clientTimeZone": TimeZone.current.identifier,
                ]
                _ = try await client.call("session/prompt", args: ["request": request])
            } catch {
                self.isSending = false
                self.errorText = error.localizedDescription
            }
        }
    }
}
