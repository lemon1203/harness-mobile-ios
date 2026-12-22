import Foundation
import Combine

struct ChatMessage: Identifiable, Equatable {
    enum Role: Equatable {
        case user
        case assistant
    }

    let id: UUID
    let role: Role
    let text: String
}

/// 与本机 Node 宿主的聊天接口通信。
/// 依据：DSH SDK 协议 `session/query` 接收 `{sessionId, contentBlocks, timeZone}`；
/// 引擎的 `session.event` 中 `assistant/message` 携带完整助手文本，`turn/end`
/// 标记本轮结束。Node 宿主把这些归一化为 `/api/chat/events` 的小事件列表。
@MainActor
final class ChatStore: ObservableObject {
    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var isSending = false
    @Published private(set) var errorText: String?
    @Published private(set) var hasAPIKey: Bool

    private var baseURL: String?
    private let sessionId = UUID().uuidString.lowercased()
    private var lastSeq = 0
    private let turnTimeout: TimeInterval = 300

    init() {
        hasAPIKey = KeychainStore.readAPIKey() != nil
    }

    func configure(baseURL: String) {
        if self.baseURL == nil {
            self.baseURL = baseURL
        }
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
        messages.append(ChatMessage(id: UUID(), role: .user, text: text))
        isSending = true
        errorText = nil
        Task { [weak self] in
            await self?.performTurn(text: text, baseURL: baseURL)
        }
    }

    // MARK: - 网络

    private struct ChatRequestBody: Encodable {
        let sessionId: String
        let text: String
        let timeZone: String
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
    }

    private struct EventsEnvelope: Decodable {
        let ok: Bool
        let events: [EngineEvent]
        let status: String
        let error: String?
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
        default:
            return code?.isEmpty == false ? code! : "请求失败"
        }
    }

    private func performTurn(text: String, baseURL: String) async {
        defer { isSending = false }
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
                var finished = false
                for event in envelope.events {
                    if event.seq > lastSeq { lastSeq = event.seq }
                    switch event.type {
                    case "assistant":
                        if let text = event.text, !text.isEmpty {
                            messages.append(ChatMessage(id: UUID(), role: .assistant, text: text))
                        }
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
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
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
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw ServerError(message: "读取本机引擎事件失败（HTTP \(status)）")
        }
        return try JSONDecoder().decode(EventsEnvelope.self, from: data)
    }
}
