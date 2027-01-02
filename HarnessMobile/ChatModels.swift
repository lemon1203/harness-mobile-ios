import Foundation
import Combine
import SwiftUI
import UIKit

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

/// 本机 `deliverables/presented` 声明的交付文件（与「本轮改过哪些文件」分开）。
struct TurnPresentedFile: Identifiable, Equatable {
    let path: String
    let description: String?
    var id: String { path }
}

/// 一条已发送（或历史恢复）的图片：本地乐观消息直接带 data；历史消息通过 attachmentId 调官方
/// `session/attachment` 按 Gateway 权限范围读取，读取中/失败都保留占位，不串位到 Agent 侧。
struct ChatImageAttachment: Identifiable, Equatable {
    let id: String
    let attachmentId: String?
    let mediaType: String
    let name: String?
    let width: Int?
    let height: Int?
    let bytes: Int?
    var data: Data?
    var failed: Bool = false

    var isLoading: Bool { data == nil && !failed }

    var refPayload: JSONObject? {
        guard let attachmentId, !attachmentId.isEmpty else { return nil }
        var payload: JSONObject = [
            "attachmentId": attachmentId,
            "mediaType": mediaType,
            "bytes": bytes ?? data?.count ?? 0,
            "width": width ?? 0,
            "height": height ?? 0,
        ]
        if let name, !name.isEmpty { payload["name"] = name }
        return payload
    }

    static func local(data: Data, name: String? = nil, mediaType: String = "image/jpeg") -> ChatImageAttachment {
        ChatImageAttachment(id: UUID().uuidString,
                            attachmentId: nil,
                            mediaType: mediaType,
                            name: name,
                            width: nil,
                            height: nil,
                            bytes: data.count,
                            data: data,
                            failed: false)
    }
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
    var images: [ChatImageAttachment]
    var footer: TurnUsageFooter?
    /// 仅该轮收口后的最终助手回复为 true：复制与用量/耗时只在这一行显示。
    var isTurnTail: Bool = false
    var changedFiles: [TurnChangedFile]
    var presentedFiles: [TurnPresentedFile] = []
    /// 冻结历史事件对应的稳定来源 seq（本地乐观消息在官方回显后回填），用于重建时复用同一 UUID 锚点。
    var sourceSeq: Int? = nil
    /// 所属 wire 轮号（用于历史过程块挂载与远程 live-only 轮次定位；未知为 nil）。
    var turn: Int? = nil

    init(role: Role, text: String, images: [Data] = [], id: UUID = UUID(), sourceSeq: Int? = nil, turn: Int? = nil) {
        self.id = id; self.role = role; self.text = text
        self.toolName = nil; self.toolDetail = nil; self.toolStatus = nil; self.toolCallId = nil
        self.images = images.map { ChatImageAttachment.local(data: $0) }
        self.footer = nil
        self.changedFiles = []
        self.sourceSeq = sourceSeq
        self.turn = turn
    }

    init(role: Role, text: String, imageAttachments: [ChatImageAttachment], id: UUID = UUID(), sourceSeq: Int? = nil, turn: Int? = nil) {
        self.id = id; self.role = role; self.text = text
        self.toolName = nil; self.toolDetail = nil; self.toolStatus = nil; self.toolCallId = nil
        self.images = imageAttachments
        self.footer = nil
        self.changedFiles = []
        self.sourceSeq = sourceSeq
        self.turn = turn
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
    /// 远程审批卡：插件下发的审批身份（回答与结算帧按它比对）；本地构造默认 nil。
    var approvalId: String? = nil
    /// 远程审批卡的事实行（电脑从工具参数折出的一句人话）；本地构造默认 nil。
    var fact: String? = nil
    /// 事实行是否高亮（危险动作）；本地构造默认 false。
    var factHighlight: Bool = false
    /// 危险命令的原文（仅命令类工具有）；本地构造默认 nil。
    var command: String? = nil
    var id: String { requestId }
}

/// 远程提问卡的单个选项（`options[]` 项）。
struct UserQuestionOption: Equatable, Identifiable {
    let label: String
    let description: String?
    var id: String { label }
}

/// 远程提问卡的一道题；只保留插件转发的作答/展示字段，宿主内部句柄（如 callId）不外泄。
struct UserQuestionItem: Equatable, Identifiable {
    let id: String
    let question: String
    let header: String?
    let detail: String?
    /// `code` / `diff` 等详情格式，原样透传；无值时 nil。
    let detailFormat: String?
    let links: [String]
    let options: [UserQuestionOption]
    let multiSelect: Bool
    /// `intent.kind`（`plan-review` / `approval` / …）；无 intent 时 nil。
    let intentKind: String?
    /// `intent.approve` / `intent.reject` 标签（授权卡用）。
    let approveLabel: String?
    let rejectLabel: String?
    /// `intent.display.question` 按 zh-Hans 优先选出的题面；无则 nil。
    let displayQuestion: String?
    /// `intent.display.detail` 按 zh-Hans 优先选出的说明；无则 nil。
    let displayDetail: String?
}

/// 一条仍在等待手机作答的远程提问请求（同一 rpcId 一批题）。
struct PendingQuestionRequest: Equatable, Identifiable {
    let rpcId: String
    let sessionId: String
    let questions: [UserQuestionItem]
    var id: String { rpcId }
}

/// 提问提交时单题的答案；`custom` 非空才携带。
struct UserQuestionAnswerItem: Equatable {
    let id: String
    let selected: [String]
    let custom: String?

    init(id: String, selected: [String], custom: String? = nil) {
        self.id = id
        self.selected = selected
        self.custom = custom
    }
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
    // 明细弹层用（全部来自现有 session/projections 投影的增量解析，不改 RPC/刷新节奏）
    var llmMs: Double = 0
    var toolMs: Double = 0
    var ttftMs: Double = 0
    var ttftSteps: Int = 0
    var decodeMs: Double = 0
    var decodeTokens: Int = 0
    var uncachedInputTokens: Int = 0
    var cacheReadTokens: Int = 0
    var cacheWriteTokens: Int = 0
    var outputTokens: Int = 0
    var contextUsedTokens: Int = 0
    var contextWindow: Int = 0
    var systemTokens: Int = 0
    var toolsTokens: Int = 0
    var messageTokens: Int = 0

    /// 本机随 session/projections 快照一起发布；远程有独立 SSE reducer，不从统计副本读取。
    var localProjection: AIHubGoalProjectionState?

    var hasVisibleStats: Bool {
        turns > 0 || steps > 0 || totalTokens > 0 || tokensPerSecond != nil || cacheHitPercent != nil || contextPercent != nil
    }
}

struct SessionTodoItem: Identifiable, Equatable {
    let content: String
    let status: String
    var id: String { content }
}

/// 本机与远程共用同一份目标快照，避免动作回执与投影之间漏传轮次/时间字段。
typealias SessionGoal = AIHubGoalSummary

/// 官方 `agentPresets/list` 返回的预设条目（只展示官方名称/说明，不携带任何提示词或技能）。
struct AgentPresetOption: Identifiable, Equatable {
    let id: String
    let name: String
    let description: String?
    let isDefault: Bool
    let broken: String?
}

/// 官方 `commands/list` 返回的斜杠命令描述（按官方 name 排序）。
struct SlashCommandOption: Identifiable, Equatable {
    let name: String
    let description: String
    let hint: String?
    let allowsAttachments: Bool
    var id: String { name }

    /// 菜单里用的短说明（完整说明在 `/` 面板里显示）。
    var menuSummary: String {
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "斜杠命令" }
        return trimmed.count > 20 ? String(trimmed.prefix(20)) + "…" : trimmed
    }
}

/// 官方 `commands/execute` 的归一化结果，用于聊天页底部反馈条。
struct SlashCommandResult: Equatable {
    enum Kind: Equatable { case success, error, unknown }
    let kind: Kind
    let text: String?
}

/// 会话移入回收站的结果（官方插件 `workspace/session-trash`；插件返回的 trashEntryId 可用于彻底清除）。
struct SessionTrashOutcome: Equatable {
    let sessionID: String
    let trashEntryID: String
    let title: String?
    let sizeBytes: Int?
}

struct SessionPurgeOutcome: Equatable {
    let trashEntryID: String
    let removedCount: Int?
    let freedBytes: Int?
}

/// 彻底删除的结果：先移入回收站（可恢复态），再按回收站条目 id 永久清除。
/// 若移入成功但 purge 失败，`purged == false` 且 `purgeErrorMessage` 说明原因（不谎报永久删除成功）。
struct SessionDeleteOutcome: Equatable {
    let sessionID: String
    let trashEntryID: String
    let purged: Bool
    let freedBytes: Int?
    let removedCount: Int?
    let purgeErrorMessage: String?
}

/// 回收站条目（插件 GET /list；`id` 是 trashEntryId，restore/purge 都用它）。
struct TrashSessionRow: Identifiable, Equatable {
    let id: String
    let sessionID: String
    let projectDir: String
    let workspaceID: String?
    let wasArchived: Bool
    let deletedAt: Double?
    let title: String
    let sizeBytes: Int?
    let groupBytes: Int?
    let subagentCount: Int?
    let strandedSubagents: Int?
    let workspaceMissing: Bool

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名会话" : trimmed
    }
}

/// 归档会话行（插件 GET /archive-list 的 value.rows；子代理行由 `subagent` 标注）。
struct ArchivedSessionRow: Identifiable, Equatable {
    let sessionID: String
    let projectDir: String
    let title: String
    let label: String?
    let updatedAt: Double?
    let updatedAtSource: String?
    let sizeBytes: Int?
    let subagent: Bool
    let projectRank: Int?
    let cold: Bool

    var id: String { sessionID }
    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty { return label }
        return "未命名会话"
    }
}

struct ArchivedSessionsPayload: Equatable {
    let available: Bool
    let rows: [ArchivedSessionRow]
    let totalBytes: Int?
    let missingSizeCount: Int?

    func removing(sessionID: String) -> ArchivedSessionsPayload {
        ArchivedSessionsPayload(available: available,
                                rows: rows.filter { $0.sessionID != sessionID },
                                totalBytes: totalBytes,
                                missingSizeCount: missingSizeCount)
    }
}

struct SessionRestoreOutcome: Equatable {
    let trashEntryID: String
    let sessionID: String?
}

struct SessionUnarchiveOutcome: Equatable {
    let sessionID: String
    let restoredCount: Int?
}

/// 每个会话独立的输入草稿（文字 + 待发送图片 + 已复制进工作区 uploads/ 的待发送文件）。
/// 保存在 ConversationStore，ChatView 销毁重建后仍可恢复。
struct ChatDraft: Equatable {
    var text: String = ""
    var images: [PendingImageAttachment] = []
    var files: [PendingFileAttachment] = []

    var isEmpty: Bool { text.isEmpty && images.isEmpty && files.isEmpty }
}

/// 已复制到当前工作区 `uploads/` 的待发送文件：发送时在正文后附带相对路径说明，
/// 让 Agent 通过 read / 文件工具读取（不假称已接入官方通用文件附件协议）。
struct PendingFileAttachment: Identifiable, Equatable {
    let id = UUID()
    let relativePath: String
    let name: String
    let byteCount: Int64
    /// 远程附件发送前在手机本地的暂存副本；本机附件为 nil（已直接复制进工作区 uploads/）。
    var localFileURL: URL? = nil
}

/// 官方 `ui-conversation.busyEnter` 的两种真实取值，以及 `session/prompt` 的 `mode`。
enum BusyEnterMode: String, CaseIterable, Identifiable, Equatable {
    case queue
    case steer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .queue: return "排队发送"
        case .steer: return "立即插话"
        }
    }

    var shortTitle: String {
        switch self {
        case .queue: return "排队"
        case .steer: return "插话"
        }
    }

    var icon: String {
        switch self {
        case .queue: return "hourglass"
        case .steer: return "bolt.fill"
        }
    }

    var detail: String {
        switch self {
        case .queue: return "把消息排到当前回复之后发送，不打断正在生成的内容。"
        case .steer: return "请求官方引擎中断当前回复，把你的消息优先送进对话；由引擎执行中断语义。"
        }
    }

    var opposite: BusyEnterMode { self == .queue ? .steer : .queue }
}

/// 生成中已被官方 `session/prompt` 回执接受的发送（尚未在对话流中出现；等下一轮 turn/start 或 live user/message 时落位）。
struct PendingBusySend: Identifiable, Equatable {
    let id: String
    let sessionID: String
    let text: String
    let images: [ChatImageAttachment]
    let mode: BusyEnterMode
    let createdAt: Date

    var previewText: String {
        if !text.isEmpty {
            return text.count > 42 ? String(text.prefix(42)) + "…" : text
        }
        return images.isEmpty ? "消息" : "图片 ×\(images.count)"
    }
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
    var contextWindow: Int?
    var maxTokens: Int?
    var reasoningEnabled: Bool
    var efforts: [ReasoningEffortDraft]

    init(id: String, name: String? = nil, includeText: Bool = true, includeImage: Bool = false,
         contextWindow: Int? = nil, maxTokens: Int? = nil,
         reasoningEnabled: Bool = false, efforts: [ReasoningEffortDraft] = []) {
        self.id = id
        self.name = name ?? id
        self.includeText = includeText
        self.includeImage = includeImage
        self.contextWindow = contextWindow
        self.maxTokens = maxTokens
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


enum OfficialDeepSeekProvider {
    static let id = "deepseek-official"
    static let displayName = "DeepSeek API"
    static let keyRef = "DEEPSEEK_API_KEY"
}
