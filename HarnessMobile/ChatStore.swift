import Foundation
import Combine

struct ChatMessage: Identifiable, Equatable {
    enum Role: Equatable {
        case user
        case assistant
        case tool
    }

    enum ToolStatus: Equatable {
        case running
        case succeeded
        case failed
    }

    let id: UUID
    let role: Role
    var text: String
    var toolName: String?
    var toolDetail: String?
    var toolStatus: ToolStatus?
    var toolCallId: String?

    init(role: Role, text: String) {
        self.id = UUID()
        self.role = role
        self.text = text
        self.toolName = nil
        self.toolDetail = nil
        self.toolStatus = nil
        self.toolCallId = nil
    }

    init(toolName: String, detail: String?, callId: String) {
        self.id = UUID()
        self.role = .tool
        self.text = ""
        self.toolName = toolName
        self.toolDetail = detail
        self.toolStatus = .running
        self.toolCallId = callId
    }
}

struct ApprovalInfo: Identifiable, Equatable, Decodable {
    let requestId: String
    let toolName: String
    let callId: String?
    let detail: String?
    let reason: String?

    var id: String { requestId }
}

/// 与本机 Node 宿主的聊天接口通信。
/// 依据：DSH SDK 协议 `session/query` 接收 `{sessionId, contentBlocks, timeZone}`；
/// 引擎的 `session.event` 中 `assistant/message` 携带完整助手文本，`tool/call` 与
/// `tool/result` 描述文件工具调用，`approval/request` 需要客户端明确回答
/// `allowed-once` / `rejected`。Node 宿主把这些归一化为本机 HTTP 事件与待审批列表。
@MainActor
final class ChatStore: ObservableObject {
    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var isSending = false
    @Published private(set) var errorText: String?
    @Published private(set) var hasAPIKey: Bool
    @Published private(set) var pendingApproval: ApprovalInfo?
    @Published private(set) var isRespondingApproval = false

    private var baseURL: String?
    private let sessionId = UUID().uuidString.lowercased()
    private var lastSeq = 0
    private let turnTimeout: TimeInterval = 300

    init() {
        hasAPIKey = KeychainStore.readAPIKey() != nil
    }

    func configure(baseURL: String) {
        self.baseURL = baseURL
    }

    func refreshAPIKeyState() {
        hasAPIKey = KeychainStore.readAPIKey() != nil
    }

    func send(_ rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending else { return }
        guard hasAPIKey else {
            errorText = "还没有配置 API Key，请点右上角齿轮填写。"
            return
        }
        guard let baseURL else {
            errorText = "引擎尚未就绪，请稍候。"
            return
        }
        messages.append(ChatMessage(role: .user, text: text))
        isSending = true
        errorText = nil
        pendingApproval = nil
        Task { [weak self] in
            await self?.performTurn(text: text, baseURL: baseURL)
        }
    }

    func respondApproval(allow: Bool) {
        guard let approval = pendingApproval, let baseURL, !isRespondingApproval else { return }
        isRespondingApproval = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isRespondingApproval = false }
            do {
                try await self.postApproval(
                    baseURL: baseURL,
                    requestId: approval.requestId,
                    decision: allow ? "allow" : "reject"
                )
                if self.pendingApproval?.requestId == approval.requestId {
                    self.pendingApproval = nil
                }
            } catch {
                self.errorText = error.localizedDescription
            }
        }
    }

    // MARK: - 网络

    private struct ChatRequestBody: Encodable {
        let sessionId: String
        let text: String
        let timeZone: String
    }

    private struct ApprovalRequestBody: Encodable {
        let sessionId: String
        let requestId: String
        let decision: String
    }

    private struct ChatReply: Decodable {
        let ok: Bool
        let error: String?
    }

    private struct EngineEvent: Decodable {
        let seq: Int
        let type: String
        let text: String?
        let reason: String?
        let detail: String?
        let name: String?
        let callId: String?
        let isError: Bool?
    }

    private struct EventsEnvelope: Decodable {
        let ok: Bool
        let events: [EngineEvent]
        let status: String
        let error: String?
        let approvals: [ApprovalInfo]?
    }

    private struct ServerError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func friendly(_ code: String?) -> String {
        switch code ?? "" {
        case "missing_api_key":
            return "没有可用的 API Key，请到设置中重新填写后重启 App。"
        case "engine_not_ready":
            return "引擎尚未就绪，请稍候重试。"
        case "missing_session_or_text":
            return "消息内容为空。"
        case "approval_not_found":
            return "这次审批请求已失效，请等待模型继续。"
        default:
            return code?.isEmpty == false ? code! : "请求失败"
        }
    }

    private func performTurn(text: String, baseURL: String) async {
        defer {
            isSending = false
            pendingApproval = nil
        }
        do {
            try await postChat(baseURL: baseURL, text: text)
        } catch {
            errorText = error.localizedDescription
            return
        }

        let deadline = Date().addingTimeInterval(turnTimeout)
        while Date() < deadline {
            if Task.isCancelled { return }
            do {
                let envelope = try await fetchEvents(baseURL: baseURL)
                if !envelope.ok {
                    errorText = friendly(envelope.error)
                    return
                }
                let approvals = envelope.approvals ?? []
                if let first = approvals.first {
                    if pendingApproval == nil {
                        pendingApproval = first
                    }
                } else if !isRespondingApproval {
                    pendingApproval = nil
                }
                var finished = false
                for event in envelope.events {
                    if event.seq > lastSeq { lastSeq = event.seq }
                    switch event.type {
                    case "assistant":
                        if let text = event.text, !text.isEmpty {
                            messages.append(ChatMessage(role: .assistant, text: text))
                        }
                    case "tool_call":
                        if let name = event.name {
                            messages.append(ChatMessage(
                                toolName: name,
                                detail: event.detail,
                                callId: event.callId ?? ""
                            ))
                        }
                    case "tool_result":
                        applyToolResult(event)
                    case "turn_end":
                        finished = true
                        if let reason = event.reason, reason != "completed" {
                            errorText = event.detail ?? "本轮未正常完成（\(reason)）"
                        }
                    default:
                        break
                    }
                }
                if finished { return }
            } catch {
                errorText = error.localizedDescription
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        errorText = "等待回复超时（\(Int(turnTimeout)) 秒），请稍后重试。"
    }

    private func applyToolResult(_ event: EngineEvent) {
        let status: ChatMessage.ToolStatus = event.isError == true ? .failed : .succeeded
        let callId = event.callId ?? ""
        if let index = messages.lastIndex(where: { $0.role == .tool && $0.toolCallId == callId }) {
            var updated = messages[index]
            updated.toolStatus = status
            messages[index] = updated
        } else {
            var card = ChatMessage(toolName: event.name ?? "tool", detail: event.detail, callId: callId)
            card.toolStatus = status
            messages.append(card)
        }
    }

    private func postChat(baseURL: String, text: String) async throws {
        guard let url = URL(string: baseURL + "/api/chat") else {
            throw ServerError(message: "本机地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload = ChatRequestBody(sessionId: sessionId, text: text, timeZone: TimeZone.current.identifier)
        request.httpBody = try JSONEncoder().encode(payload)
        let (data, status) = try await performLocalRequest(request)
        let reply = try? JSONDecoder().decode(ChatReply.self, from: data)
        if status != 200 || reply?.ok != true {
            throw ServerError(message: friendly(reply?.error ?? (status == 0 ? "无法连接本机引擎" : "HTTP \(status)")))
        }
    }

    private func postApproval(baseURL: String, requestId: String, decision: String) async throws {
        guard let url = URL(string: baseURL + "/api/chat/approval") else {
            throw ServerError(message: "本机地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload = ApprovalRequestBody(sessionId: sessionId, requestId: requestId, decision: decision)
        request.httpBody = try JSONEncoder().encode(payload)
        let (data, status) = try await performLocalRequest(request)
        let reply = try? JSONDecoder().decode(ChatReply.self, from: data)
        if status != 200 || reply?.ok != true {
            throw ServerError(message: friendly(reply?.error ?? (status == 0 ? "无法连接本机引擎" : "HTTP \(status)")))
        }
    }

    private func fetchEvents(baseURL: String) async throws -> EventsEnvelope {
        var components = URLComponents(string: baseURL + "/api/chat/events")
        components?.queryItems = [
            URLQueryItem(name: "sessionId", value: sessionId),
            URLQueryItem(name: "after", value: String(lastSeq)),
        ]
        guard let url = components?.url else {
            throw ServerError(message: "本机地址无效")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        let (data, status) = try await performLocalRequest(request)
        guard status == 200 else {
            throw ServerError(message: "读取本机引擎事件失败（HTTP \(status)）")
        }
        return try JSONDecoder().decode(EventsEnvelope.self, from: data)
    }

    /// 发往 127.0.0.1 的请求统一走这里：遇到本地连接类错误时，先请 Node 恢复监听再重试一次。
    private func performLocalRequest(_ request: URLRequest) async throws -> (Data, Int) {
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            guard isLocalConnectionFailure(error) else { throw error }
            let recovered = await NodeHost.shared.recoverLocalListener()
            guard recovered else {
                throw ServerError(message: "本机引擎连接中断（可能被系统挂起后回收了监听），自动恢复未成功。请退出并重新打开 App。")
            }
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
            } catch {
                throw ServerError(message: "本机引擎监听已恢复，但请求仍失败。请稍后重试或重新打开 App。")
            }
        }
    }

    private func isLocalConnectionFailure(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .cannotConnectToHost, .networkConnectionLost, .timedOut:
            return true
        default:
            return false
        }
    }
}
