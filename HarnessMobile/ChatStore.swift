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
    let approvalId: String? = nil
    /// 远程审批卡的事实行（电脑从工具参数折出的一句人话）；本地构造默认 nil。
    let fact: String? = nil
    /// 事实行是否高亮（危险动作）；本地构造默认 false。
    let factHighlight: Bool = false
    /// 危险命令的原文（仅命令类工具有）；本地构造默认 nil。
    let command: String? = nil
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

private struct SessionDeleteReceipt {
    let id: String
    let action: String
    let ok: Bool
    let value: JSONObject?
    let rawValue: Any?
    let errorCode: String?
    let errorMessage: String?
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

private struct ProviderSettingsSnapshot {
    let providers: JSONObject
    let revision: Int?
    let schema: Any?
}

enum OfficialDeepSeekProvider {
    static let id = "deepseek-official"
    static let displayName = "DeepSeek API"
    static let keyRef = "DEEPSEEK_API_KEY"
}

@MainActor
final class ConversationStore: ObservableObject {
    /// 统一后端入口的身份与能力；本批本机路径固定为 localDSH，命令面保持原有 DSH 逻辑不变。
    let backend: any AgentBackend = LocalDSHBackend()
    var backendKind: BackendKind { backend.kind }
    var capabilities: AgentCapabilities { backend.capabilities }

    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var isSending = false
    @Published private(set) var errorText: String?
    @Published private(set) var hasOfficialDeepSeekKey: Bool
    /// 官方 `settings/describe` → `llm-pi-ai` schema 解析出的推理档位枚举；schema 不可得时为完整 canonical 兜底。
    @Published private(set) var providerReasoningLevels: [String] = ProviderModelSchema.fallbackReasoningLevels
    @Published private(set) var pendingApproval: ApprovalInfo?
    @Published private(set) var isRespondingApproval = false
    @Published private(set) var isReady = false
    /// 当前 follow snapshot 是否还有更早的持久化历史；对应官方 `session/follow` opening frame 的 hasMore。
    @Published private(set) var hasMoreHistory = false
    @Published private(set) var isLoadingOlderHistory = false
    @Published private(set) var olderHistoryError: String?
    /// 每次 follow snapshot 重置历史窗口时递增，供界面在新会话快照后重新启动后台顺序预取。
    @Published private(set) var historySnapshotVersion = 0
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
    /// 按 wire turn 汇总的过程步骤组（历史重建/实时增量共用；旧 `activityItems` 仅保留兼容，不再直接显示）。
    @Published private(set) var processGroupsByTurn: [Int: ConversationActivityGroup] = [:]
    private var officialFlowCache: [Int: OfficialTurnFlow] = [:]
    private var officialFlowCacheKey = ""
    @Published private(set) var turnStartedAt: Date?
    @Published private(set) var turnEndedAt: Date?
    @Published private(set) var lastTurnFailed = false
    @Published private(set) var permissionOptions: [PermissionOption] = []
    @Published private(set) var currentPermission = "workspace-write"
    /// 新会话默认权限（官方 settings 命名空间 `permission` 的 `defaultPreset`，对之后新建的会话生效）。
    @Published private(set) var defaultPermission = "workspace-write"
    /// 可作为新会话默认值的权限选项（官方 `permissionPresets/catalog` 的 `defaultOptions`）。
    @Published private(set) var defaultPermissionOptions: [PermissionOption] = []
    @Published private(set) var sessionStats = SessionStatsSummary()
    @Published private(set) var todos: [SessionTodoItem] = []
    @Published private(set) var goal: SessionGoal?
    /// 当前会话的轮次大纲（来自官方 `session/projections` 的 values.turnOutline；切会话时清空）。
    @Published private(set) var turnOutline: [TurnOutlineEntry] = []
    @Published private(set) var agentPresets: [AgentPresetOption] = []
    @Published private(set) var agentPresetError: String?
    @Published private(set) var slashCommands: [SlashCommandOption] = []
    /// 按会话 id 保存的草稿；未创建会话 id 时使用 pendingDraftKey。
    @Published private(set) var drafts: [String: ChatDraft] = [:]
    /// 官方 `ui-conversation.busyEnter`（queue | steer，默认 queue）。
    @Published private(set) var busyEnterMode: BusyEnterMode = .queue
    @Published private(set) var busyEnterSaving = false
    @Published private(set) var busyEnterError: String?
    /// 已被官方接受、等待下一轮开始落位的繁忙发送（queue / steer）。
    @Published private(set) var pendingBusySends: [PendingBusySend] = []
    /// 繁忙发送的 session/prompt 请求在途（等待官方回执；期间保留草稿）。
    @Published private(set) var busySendInFlight = false

    private var client: ChatTransport?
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
    private var activeProcessTurn: Int?
    private var liveThinkStepIDsByBlockIndex: [Int: String] = [:]
    private var liveThinkRawByID: [String: String] = [:]
    private var liveChunkToolCallIDByIndex: [Int: String] = [:]
    private var liveChunkActiveToolCallID: String?
    /// 本机实时：只给尚未取得 seq 的流式步骤/正文记录到达顺序；落定后一律以原始事件 seq 为准。
    private var officialLiveOrderByStepID: [String: Int] = [:]
    private var officialLiveOrderByReplyID: [String: Int] = [:]
    private var officialLiveOrderCounter = 0
    private var toolCalls: [String: (name: String, detail: String)] = [:]
    private var activityIndexByCallId: [String: Int] = [:]
    private var reasoningIndex: Int?
    private var turnUsage: [Int: TurnUsageTotals] = [:]
    private var lastAssistantByTurn: [Int: UUID] = [:]
    /// 当前快照窗口 + 已向更早翻页得到的完整原始事件（按 seq 升序）；只用于重建消息/活动等派生状态。
    private var historyEvents: [JSONObject] = []
    /// follow snapshot 的 cursor（throughSeq 截断点）；翻页请求只以它为上限，不随 live event 改写。
    private var historyCursor: Int?
    /// 翻页版本：snapshot / 切换会话 / 新建 / 清空时递增；在途分页结果版本不符直接丢弃。
    private var historyGeneration = 0
    private var historyLoadToken: UUID?
    /// 会话内 event seq → ChatMessage UUID；重建时复用，保证滚动锚点、复制状态不漂移。
    private var historyMessageIDs: [Int: UUID] = [:]
    private var pendingFileCalls: [String: PendingFileCall] = [:]
    private var turnFiles: [Int: TurnFileAccumulator] = [:]
    private var turnPresentedFiles: [Int: [TurnPresentedFile]] = [:]
    private var didConfigure = false
    private var configureTask: Task<Void, Never>?
    private var defaultWorkspaceId: String?
    private var didRunBlankCleanup = false
    /// 已移入回收站/彻底删除的会话 id：在本进程内禁止 task-8 helper 再把它们当作可复用 blank。
    private var excludedBlankSessionIDs: Set<String> = []
    private var draftFocusKey: String?
    static let pendingDraftKey = "__hm_pending_new_session_draft__"
    /// 历史图片缓存（attachmentId → 原始 JPEG/PNG 数据）与在途/失败标记，避免重复读取。
    private var attachmentCache: [String: Data] = [:]
    private var attachmentLoading: Set<String> = []
    private var attachmentFailed: Set<String> = []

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

    init() { hasOfficialDeepSeekKey = ConversationStore.storedOfficialDeepSeekKeyExists() }

    var currentSessionID: String? { sessionId }
    var workspaceForNewSession: String? { defaultWorkspaceId ?? workspaces.first?.id }
    var officialDeepSeekModels: [ModelChoice] {
        models.filter { $0.provider == OfficialDeepSeekProvider.id }
    }
    var currentPermissionDisplayName: String {
        if let match = permissionOptions.first(where: { $0.value == currentPermission }) { return match.name }
        return ConversationStore.permissionDisplayName(value: currentPermission, fallback: currentPermission)
    }

    func refreshOfficialDeepSeekKeyState() {
        hasOfficialDeepSeekKey = ConversationStore.storedOfficialDeepSeekKeyExists()
    }

    // MARK: - 会话草稿（按 sessionId 隔离；未创建 id 时用 pendingDraftKey）

    var currentDraftKey: String { sessionId ?? Self.pendingDraftKey }

    func draftText(for key: String) -> String { drafts[key]?.text ?? "" }

    func draftImages(for key: String) -> [PendingImageAttachment] { drafts[key]?.images ?? [] }

    func draftFiles(for key: String) -> [PendingFileAttachment] { drafts[key]?.files ?? [] }

    func setDraftText(_ text: String, for key: String? = nil) {
        let target = key ?? currentDraftKey
        var draft = drafts[target] ?? ChatDraft()
        draft.text = text
        if draft.isEmpty { drafts.removeValue(forKey: target) } else { drafts[target] = draft }
    }

    func appendDraftImages(_ images: [PendingImageAttachment], for key: String? = nil) {
        guard !images.isEmpty else { return }
        let target = key ?? currentDraftKey
        var draft = drafts[target] ?? ChatDraft()
        draft.images.append(contentsOf: images)
        drafts[target] = draft
    }

    func removeDraftImage(id: UUID, for key: String? = nil) {
        let target = key ?? currentDraftKey
        guard var draft = drafts[target] else { return }
        draft.images.removeAll { $0.id == id }
        if draft.isEmpty { drafts.removeValue(forKey: target) } else { drafts[target] = draft }
    }

    func appendDraftFiles(_ files: [PendingFileAttachment], for key: String? = nil) {
        guard !files.isEmpty else { return }
        let target = key ?? currentDraftKey
        var draft = drafts[target] ?? ChatDraft()
        draft.files.append(contentsOf: files)
        drafts[target] = draft
    }

    func removeDraftFile(id: UUID, for key: String? = nil) {
        let target = key ?? currentDraftKey
        guard var draft = drafts[target] else { return }
        draft.files.removeAll { $0.id == id }
        if draft.isEmpty { drafts.removeValue(forKey: target) } else { drafts[target] = draft }
    }

    func clearDraft(for key: String? = nil) {
        let target = key ?? currentDraftKey
        drafts.removeValue(forKey: target)
        if draftFocusKey == target { draftFocusKey = nil }
    }

    /// 关闭本机实时错误横幅；不影响历史失败轮的 lastTurnFailed / 消息 footer。
    func dismissError() { errorText = nil }

    /// 记录离开聊天页时输入框是否仍有焦点（按草稿 key），回到同一会话时用于尽量恢复光标。
    func noteDraftFocus(for key: String) {
        draftFocusKey = key
    }

    func consumeDraftFocus(for key: String) -> Bool {
        guard draftFocusKey == key else { return false }
        draftFocusKey = nil
        return true
    }

    /// 发送失败：把快照还原到原会话草稿 key；若用户已重新输入，则保留新内容并把失败原文放回前面，不覆盖新输入。
    private func restoreFailedDraft(_ snapshot: ChatDraft, for key: String) {
        guard !snapshot.isEmpty else { return }
        var current = drafts[key] ?? ChatDraft()
        if !snapshot.text.isEmpty {
            if current.text.isEmpty {
                current.text = snapshot.text
            } else if !current.text.hasPrefix(snapshot.text) {
                current.text = snapshot.text + (snapshot.text.hasSuffix("\n") ? "" : "\n") + current.text
            }
        }
        for image in snapshot.images where !current.images.contains(where: { $0.id == image.id }) {
            current.images.append(image)
        }
        for file in snapshot.files where !current.files.contains(where: { $0.id == file.id }) {
            current.files.append(file)
        }
        if !current.isEmpty { drafts[key] = current }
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

    private func parseCatalog(_ catalog: JSONObject) {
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

    private func ensureDefaultWorkspace(_ client: ChatTransport, path: String) async -> WorkspaceRow? {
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
            let snapshotEvents = (frame["records"] as? [JSONObject] ?? []).compactMap { $0["event"] as? JSONObject }
            historyGeneration &+= 1
            historyLoadToken = nil
            isLoadingOlderHistory = false
            olderHistoryError = nil
            historyEvents = snapshotEvents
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

    // MARK: - 官方会话历史分页（session/follow snapshot + session/page 向更早翻页）

    nonisolated private static func eventSeq(_ event: JSONObject) -> Int? {
        (event["seq"] as? NSNumber)?.intValue
    }

    /// 仅清理由持久化历史事件重放得到的消息/活动/工具/用量/文件改动状态；不动草稿、发送队列、投影统计与待审批。
    private func resetMessageDerivedStateForHistory() {
        messages = []
        liveAssistantId = nil
        resetProcessEventState()
        toolCalls = [:]
        activityItems = []
        activityIndexByCallId = [:]
        reasoningIndex = nil
        turnStartedAt = nil
        turnEndedAt = nil
        lastTurnFailed = false
        turnUsage.removeAll()
        lastAssistantByTurn.removeAll()
        pendingFileCalls.removeAll()
        turnFiles.removeAll()
        turnPresentedFiles.removeAll()
    }

    /// 完整清理当前会话的历史缓存与在途翻页归属（切换/新建/清空时调用，下一次 snapshot 再填充）。
    private func resetHistoryState() {
        historyGeneration &+= 1
        historyLoadToken = nil
        isLoadingOlderHistory = false
        resetProcessEventState()
        historyEvents = []
        historyCursor = nil
        hasMoreHistory = false
        olderHistoryError = nil
        historyMessageIDs.removeAll()
        historySnapshotVersion &+= 1
        turnPresentedFiles.removeAll()
    }

    private func resetProcessEventState() {
        processGroupsByTurn = [:]
        officialLiveOrderByStepID.removeAll()
        officialLiveOrderByReplyID.removeAll()
        officialLiveOrderCounter = 0
        activeProcessTurn = nil
        liveThinkStepIDsByBlockIndex.removeAll()
        liveThinkRawByID.removeAll()
        liveChunkToolCallIDByIndex.removeAll()
        liveChunkActiveToolCallID = nil
    }

    /// live event 也进入原始历史，之后向前翻页重建时不会丢失已发生的消息、工具与 turn/end 用量/文件改动。
    private func appendLiveHistoryEvent(_ event: JSONObject) {
        if let seq = Self.eventSeq(event),
           let lastSeq = historyEvents.compactMap(Self.eventSeq).last,
           seq <= lastSeq {
            return
        }
        historyEvents.append(event)
    }

    /// 同一事件 seq 永远映射到同一消息 UUID；snapshot 初次分配后，翻页重建复用，保护 SwiftUI 滚动锚点。
    private func stableHistoryMessageID(for seq: Int) -> UUID {
        if let existing = historyMessageIDs[seq] { return existing }
        let id = UUID()
        historyMessageIDs[seq] = id
        return id
    }

    /// 用完整原始历史事件（已拉到的更早页 + 当前 snapshot + live events）重建消息、思考/工具活动、用量 footer 与文件改动。
    /// 不调用 `resetSessionStats`：投影统计、todos、goal 来自官方 projections，不由事件重放重算；当前错误与待审批保持。
    private func rebuildMessagesFromHistory() {
        let savedErrorText = errorText
        let savedPendingApproval = pendingApproval
        resetMessageDerivedStateForHistory()
        for event in historyEvents {
            applyEvent(event, fromSnapshot: true)
        }
        errorText = savedErrorText
        pendingApproval = savedPendingApproval
    }

    // MARK: - 统一过程块（本机历史/实时折出，按 turn 保留）

    var activityDisplayBackend: ActivityDisplayBackend { .local }

    var liveActivityGroup: ConversationActivityGroup? {
        if let active = activeProcessTurn, let group = processGroupsByTurn[active], !group.isEmpty {
            return group
        }
        if isSending || turnStartedAt != nil {
            return ConversationActivityGroup(lifecycleState: lastTurnFailed ? "error" : (isSending ? "running" : "completed"),
                                             stayOpen: isSending || lastTurnFailed,
                                             turn: activeProcessTurn)
        }
        return nil
    }

    /// 完成/历史轮：优先只挂在 turn 的最后一条助手文字消息上（一次）；若该轮没有任何助手文字消息
    /// （失败/仅工具调用），则挂到最后一条用户消息下，避免过程丢失。当前运行轮由实时 ActivityBlock 显示。
    func activityGroup(for message: ChatMessage) -> ConversationActivityGroup? {
        guard let turn = message.turn,
              let group = processGroupsByTurn[turn],
              !group.isEmpty else { return nil }
        guard !(isSending && activeProcessTurn == turn) else { return nil }
        if let lastAssistant = messages.last(where: { $0.role == .assistant && $0.turn == turn }) {
            return lastAssistant.id == message.id ? group : nil
        }
        guard message.role == .user else { return nil }
        let lastUser = messages.last(where: { $0.role == .user && $0.turn == turn })
        return lastUser?.id == message.id ? group : nil
    }

    // MARK: - 官方过程时间线（本机 raw 事件严格按原 content 顺序）

    private func officialEventDate(_ event: JSONObject) -> Date? {
        guard let number = event["time"] as? NSNumber, number.doubleValue.isFinite else { return nil }
        let value = number.doubleValue
        return Date(timeIntervalSince1970: value > 100_000_000_000 ? value / 1000 : value)
    }

    private func officialRawArguments(_ raw: Any?) -> String? {
        if let text = raw as? String { return text.isEmpty ? nil : text }
        guard let raw, JSONSerialization.isValidJSONObject(raw),
              let data = try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    private func officialToolResultText(_ raw: Any?) -> String? {
        if let text = raw as? String { return text.isEmpty ? nil : text }
        guard let blocks = raw as? [JSONObject] else { return nil }
        let text = blocks.filter { ($0["type"] as? String) == "text" }
            .compactMap { $0["text"] as? String }.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }

    private func buildOfficialFlowFromHistory(turn targetTurn: Int) -> OfficialTurnFlow? {
        let events = historyEvents.sorted {
            (Self.eventSeq($0) ?? Int.max) < (Self.eventSeq($1) ?? Int.max)
        }
        var timeline = OfficialTurnTimeline(turn: targetTurn, startedAt: nil, endedAt: nil,
                                            terminalKind: nil, isOpen: false, entries: [],
                                            hasInterleavedInput: false, degradationNotes: [])
        var discovered = false
        var currentTurn: Int?
        var toolIndexByCallID: [String: Int] = [:]
        var retryIndexByID: [String: Int] = [:]
        var replyMeta: [(messageID: String, hasToolCall: Bool, index: Int)] = []
        var lastStep: Int?
        var terminalKind: String?
        var terminalErrorCode: String?
        var terminalErrorMessage: String?

        func appendTool(_ step: ConversationActivityStep, startedAt: Date?) {
            let callKey = step.callID?.isEmpty == false ? step.callID! : step.id
            if let existing = toolIndexByCallID[callKey],
               case .tool(var record) = timeline.entries[existing] {
                record.step.name = step.name ?? record.step.name
                record.step.argsRaw = step.argsRaw ?? record.step.argsRaw
                record.step.output = step.output ?? record.step.output
                record.step.errorText = step.errorText ?? record.step.errorText
                record.step.state = step.state ?? record.step.state
                record.step.resultSeq = step.resultSeq ?? record.step.resultSeq
                record.step.diffs = step.diffs.isEmpty ? record.step.diffs : step.diffs
                record.step.summary = OfficialToolDetail.summary(toolName: record.step.name, rawArgs: record.step.argsRaw)
                    ?? record.step.summary
                record.step.detailAvailable = record.step.argsRaw != nil || record.step.output != nil
                record.startedAt = record.startedAt ?? startedAt
                timeline.entries[existing] = .tool(record)
            } else {
                toolIndexByCallID[callKey] = timeline.entries.count
                timeline.entries.append(.tool(OfficialToolRecord(step: step, startedAt: startedAt,
                                                                 order: timeline.entries.count)))
            }
        }

        for event in events {
            let type = event["type"] as? String ?? ""
            let data = event["data"] as? JSONObject ?? [:]
            let seq = Self.eventSeq(event)
            let eventTurn = (data["turn"] as? NSNumber)?.intValue
            if type == "turn/start", let eventTurn { currentTurn = eventTurn }

            switch type {
            case "turn/start":
                guard eventTurn == targetTurn else { continue }
                discovered = true
                timeline.turn = targetTurn
                timeline.startedAt = timeline.startedAt ?? officialEventDate(event)
                timeline.isOpen = true
            case "turn/end":
                guard (eventTurn ?? currentTurn) == targetTurn else { continue }
                discovered = true
                timeline.turn = targetTurn
                timeline.endedAt = officialEventDate(event)
                let reason = data["reason"] as? JSONObject
                let kind = reason?["kind"] as? String ?? "completed"
                terminalKind = kind
                timeline.terminalKind = kind
                timeline.isOpen = false
                let error = reason?["error"] as? JSONObject
                terminalErrorCode = error?["code"] as? String
                terminalErrorMessage = error?["message"] as? String
            case "step/start", "step/end":
                guard (eventTurn ?? currentTurn) == targetTurn else { continue }
                if let step = (data["step"] as? NSNumber)?.intValue { lastStep = max(lastStep ?? step, step) }
                if type == "step/end", let step = (data["step"] as? NSNumber)?.intValue {
                    for index in timeline.entries.indices {
                        guard case .retry(var chain) = timeline.entries[index],
                              chain.phase == .scheduled, chain.step == step else { continue }
                        chain.phase = .cancelled
                        chain.updatedAt = officialEventDate(event)
                        timeline.entries[index] = .retry(chain)
                    }
                }
            case "llm/retry", "llm/retry-started":
                guard (eventTurn ?? currentTurn) == targetTurn else { continue }
                let retryData = (data["retry"] as? JSONObject) ?? data
                guard let retryId = (data["retryId"] as? String) ?? (retryData["retryId"] as? String),
                      !retryId.isEmpty else { continue }
                let retryNumber = (data["retry"] as? NSNumber)?.intValue ?? (retryData["retry"] as? NSNumber)?.intValue ?? 1
                let failure = data["failure"] as? JSONObject
                if let index = retryIndexByID[retryId], case .retry(var chain) = timeline.entries[index] {
                    chain.retry = retryNumber
                    chain.turn = (data["turn"] as? NSNumber)?.intValue ?? chain.turn
                    chain.step = (data["step"] as? NSNumber)?.intValue ?? chain.step
                    if let max = (data["maxRetries"] as? NSNumber)?.intValue { chain.maxRetries = max }
                    if let mode = data["mode"] as? String { chain.mode = mode }
                    if let delay = (data["delayMs"] as? NSNumber)?.doubleValue { chain.delayMs = delay }
                    if type == "llm/retry-started" {
                        chain.phase = .started
                        chain.failureCode = nil
                        chain.failureMessage = nil
                    } else {
                        chain.phase = .scheduled
                        chain.scheduledAt = officialEventDate(event)
                        chain.failureCode = failure?["code"] as? String
                        chain.failureMessage = failure?["message"] as? String
                    }
                    chain.updatedAt = officialEventDate(event)
                    timeline.entries[index] = .retry(chain)
                } else {
                    let chain = OfficialRetryChain(
                        retryId: retryId,
                        turn: (data["turn"] as? NSNumber)?.intValue ?? targetTurn,
                        step: (data["step"] as? NSNumber)?.intValue,
                        retry: retryNumber,
                        maxRetries: (data["maxRetries"] as? NSNumber)?.intValue,
                        mode: data["mode"] as? String,
                        delayMs: (data["delayMs"] as? NSNumber)?.doubleValue,
                        phase: type == "llm/retry-started" ? .started : .scheduled,
                        failureCode: type == "llm/retry" ? failure?["code"] as? String : nil,
                        failureMessage: type == "llm/retry" ? failure?["message"] as? String : nil,
                        scheduledAt: type == "llm/retry" ? officialEventDate(event) : nil,
                        updatedAt: officialEventDate(event)
                    )
                    retryIndexByID[retryId] = timeline.entries.count
                    timeline.entries.append(.retry(chain))
                }
            case "user/message":
                guard (eventTurn ?? currentTurn) == targetTurn else { continue }
                let source = data["source"] as? JSONObject
                let kind = source?["kind"] as? String
                if !timeline.entries.isEmpty, kind == "user" { timeline.hasInterleavedInput = true }
            default:
                guard (eventTurn ?? currentTurn) == targetTurn else { continue }
            }

            let eventTurnForContent = eventTurn ?? currentTurn
            guard eventTurnForContent == targetTurn else { continue }
            if type == "assistant/message" {
                discovered = true
                let message = data["message"] as? JSONObject ?? [:]
                let blocks = message["content"] as? [JSONObject] ?? []
                let messageUUID: String = {
                    if let seq, let existing = historyMessageIDs[seq] { return existing.uuidString }
                    if let seq { return stableHistoryMessageID(for: seq).uuidString }
                    return UUID().uuidString
                }()
                let hasToolCall = blocks.contains { ($0["type"] as? String) == "tool-call" }
                var insertedReply = false
                for (blockIndex, block) in blocks.enumerated() {
                    let blockType = block["type"] as? String ?? ""
                    if blockType == "reasoning" || blockType == "thinking" {
                        let text = (block["text"] as? String) ?? ""
                        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                        let step = ConversationActivityStep(kind: "think",
                                                            summary: ConversationActivitySupport.reasoningSummary(text),
                                                            state: "ok", turn: targetTurn,
                                                            index: blockIndex, seq: seq,
                                                            detailAvailable: true,
                                                            reasoningText: text)
                        timeline.entries.append(.reasoning(step))
                    } else if blockType == "tool-call" {
                        let callID = (block["id"] as? String) ?? (block["callId"] as? String) ?? ""
                        let name = block["name"] as? String
                        let argsRaw = officialRawArguments(block["arguments"])
                        let resultState = (block["state"] as? String)
                        let output = (block["output"] as? String)
                        let step = ConversationActivityStep(kind: "tool",
                                                            name: name,
                                                            summary: OfficialToolDetail.summary(toolName: name, rawArgs: argsRaw),
                                                            state: resultState ?? "running",
                                                            callID: callID.isEmpty ? nil : callID,
                                                            turn: targetTurn,
                                                            seq: seq,
                                                            resultSeq: nil,
                                                            detailAvailable: argsRaw != nil || output != nil,
                                                            argsRaw: argsRaw, output: output)
                        appendTool(step, startedAt: officialEventDate(event))
                    } else if blockType == "text" {
                        let text = (block["text"] as? String) ?? ""
                        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !insertedReply else { continue }
                        insertedReply = true
                        let reply = OfficialReplyRecord(id: messageUUID, messageID: messageUUID,
                                                        text: text, isFinal: false)
                        replyMeta.append((messageID: messageUUID, hasToolCall: hasToolCall,
                                          index: timeline.entries.count))
                        timeline.entries.append(.reply(reply))
                    }
                }
            } else if type == "tool/call" {
                discovered = true
                let callID = (data["callId"] as? String) ?? (data["id"] as? String) ?? ""
                let name = data["name"] as? String
                let argsRaw = officialRawArguments(data["arguments"])
                let step = ConversationActivityStep(kind: "tool",
                                                    name: name,
                                                    summary: OfficialToolDetail.summary(toolName: name, rawArgs: argsRaw),
                                                    state: "running",
                                                    callID: callID.isEmpty ? nil : callID,
                                                    turn: targetTurn, seq: seq,
                                                    detailAvailable: argsRaw != nil,
                                                    argsRaw: argsRaw)
                appendTool(step, startedAt: officialEventDate(event))
            } else if type == "tool/result" {
                discovered = true
                let message = data["message"] as? JSONObject ?? [:]
                let source = message["source"] as? JSONObject
                let callID = (data["callId"] as? String) ?? (message["toolCallId"] as? String)
                    ?? (source?["callId"] as? String) ?? ""
                guard !callID.isEmpty else { continue }
                let isError = ((message["isError"] as? Bool) == true)
                    || (data["error"] != nil && !(data["error"] is NSNull))
                let errorText = ConversationActivitySupport.errorText(data["error"])
                    ?? ConversationActivitySupport.errorText(message["error"])
                let output = officialToolResultText(message["content"])
                    ?? (data["output"] as? String)
                let step = ConversationActivityStep(kind: "tool", name: nil,
                                                    state: isError ? "error" : "ok",
                                                    callID: callID, turn: targetTurn,
                                                    seq: seq, resultSeq: seq,
                                                    detailAvailable: output != nil || errorText != nil,
                                                    output: output, errorText: errorText)
                appendTool(step, startedAt: nil)
            }
        }

        // 最终答案：最后一个含可见正文且没有工具调用块的 assistant 回复。
        if let finalID = replyMeta.last(where: { !$0.hasToolCall })?.messageID {
            for index in timeline.entries.indices {
                guard case .reply(var reply) = timeline.entries[index], reply.messageID == finalID else { continue }
                reply = OfficialReplyRecord(id: reply.id, messageID: reply.messageID,
                                            text: reply.text, isFinal: true)
                timeline.entries[index] = .reply(reply)
            }
        }

        if terminalKind == nil, discovered {
            // 历史窗口缺少 turn/end：按已完成展示且绝不拿工具/正文时间冒充起止时间；当前实时轮走 live flow。
            terminalKind = "completed"
            timeline.terminalKind = "completed"
            timeline.isOpen = false
            timeline.degradationNotes.append("本机历史窗口缺少完整 turn 边界：按已完成展示，不显示耗时")
        }

        // 关闭轮：未返回结果的运行工具→stopped；重试按 turn/step 归属收口/判失败。
        if terminalKind != nil {
            for index in timeline.entries.indices {
                switch timeline.entries[index] {
                case .tool(var record):
                    if OfficialToolPresentation.phase(record.step.state) == .running
                        || OfficialToolPresentation.phase(record.step.state) == .preparing {
                        record.step.state = "stopped"
                        record.step.detailAvailable = record.step.argsRaw != nil || record.step.output != nil
                        timeline.entries[index] = .tool(record)
                    }
                case .retry(var chain):
                    if chain.phase == .scheduled { chain.phase = .cancelled }
                    if chain.phase == .started {
                        if let step = chain.step, let lastStep {
                            chain.confirmedFailed = terminalKind == "error" && step == lastStep
                        } else {
                            chain.confirmedFailed = nil
                        }
                    }
                    timeline.entries[index] = .retry(chain)
                default:
                    break
                }
            }
            if let kind = terminalKind {
                if kind == "error" {
                    let localized = OfficialRetryPresentation.localizedFailure(code: terminalErrorCode,
                                                                                message: terminalErrorMessage)
                    let title = (terminalErrorCode == "ACCOUNT_SIGNED_OUT" || terminalErrorCode == "INTERRUPTED")
                        ? OfficialCopy.taskStopped : OfficialCopy.turnError
                    timeline.entries.append(.notice(OfficialTurnNotice(
                        id: "notice-error-\(targetTurn)", kind: .error, title: title,
                        detail: localized ?? "本轮执行出错（error）。", code: terminalErrorCode)))
                } else if kind == "max-tokens" {
                    timeline.entries.append(.notice(OfficialTurnNotice(
                        id: "notice-max-\(targetTurn)", kind: .maxTokens,
                        title: OfficialCopy.maxTokens, detail: OfficialCopy.maxTokensHint, code: nil)))
                } else if kind == "aborted" || kind == "interrupted" {
                    timeline.entries.append(.notice(OfficialTurnNotice(
                        id: "notice-stop-\(targetTurn)", kind: .stopped,
                        title: OfficialCopy.stoppedLabel, detail: nil, code: nil)))
                }
            }
        }
        guard discovered else { return nil }
        return OfficialTurnFlow(timeline: timeline)
    }

    func officialTurnFlow(forTurn turn: Int) -> OfficialTurnFlow? {
        let key = "\(sessionId ?? "")|\(historyEvents.count)|\(historyEvents.last.flatMap(Self.eventSeq) ?? -1)|\(processGroupsByTurn.count)"
        if officialFlowCacheKey != key {
            officialFlowCache.removeAll()
            officialFlowCacheKey = key
        }
        if isSending && (activeProcessTurn == nil || activeProcessTurn == turn),
           let live = officialLiveTurnFlow {
            return live
        }
        if let cached = officialFlowCache[turn] { return cached }
        guard let flow = buildOfficialFlowFromHistory(turn: turn) else { return nil }
        officialFlowCache[turn] = flow
        return flow
    }

    private func nextOfficialLiveOrder() -> Int {
        officialLiveOrderCounter += 1
        return officialLiveOrderCounter
    }

    private func recordOfficialLiveStepOrder(_ id: String) {
        if officialLiveOrderByStepID[id] == nil {
            officialLiveOrderByStepID[id] = nextOfficialLiveOrder()
        }
    }

    private func recordOfficialLiveReplyOrder(_ id: UUID) {
        let key = id.uuidString
        if officialLiveOrderByReplyID[key] == nil {
            officialLiveOrderByReplyID[key] = nextOfficialLiveOrder()
        }
    }

    private func recordOfficialLiveReasoningOrder(blockIndex: Int) {
        guard let turn = activeProcessTurn ?? processGroupsByTurn.keys.max(),
              let group = processGroupsByTurn[turn] else { return }
        if let step = group.steps.last(where: { $0.isThink && $0.index == blockIndex }) {
            recordOfficialLiveStepOrder(step.id)
        }
    }

    private func recordOfficialLiveToolOrder(chunk: JSONObject) {
        let chunkIndex = ConversationActivitySupport.intValue(chunk["index"])
        let explicit = ConversationActivitySupport.stringValue(chunk["id"])
        let mapped = chunkIndex.flatMap { liveChunkToolCallIDByIndex[$0] }
        let callID = explicit ?? mapped ?? liveChunkActiveToolCallID
        guard let turn = activeProcessTurn ?? processGroupsByTurn.keys.max(),
              let group = processGroupsByTurn[turn] else { return }
        if let callID, !callID.isEmpty,
           let step = group.steps.last(where: { !$0.isThink && $0.callID == callID }) {
            recordOfficialLiveStepOrder(step.id)
        } else if let step = group.steps.last(where: { !$0.isThink }) {
            recordOfficialLiveStepOrder(step.id)
        }
    }

    private func officialLiveRetryChains(turn: Int) -> [(seq: Int, chain: OfficialRetryChain)] {
        let events = historyEvents.sorted {
            (Self.eventSeq($0) ?? Int.max) < (Self.eventSeq($1) ?? Int.max)
        }
        var byID: [String: (seq: Int, chain: OfficialRetryChain)] = [:]
        var order: [String] = []
        for event in events {
            let type = event["type"] as? String ?? ""
            guard type == "llm/retry" || type == "llm/retry-started" || type == "step/start" || type == "step/end" else { continue }
            let data = event["data"] as? JSONObject ?? [:]
            let eventTurn = (data["turn"] as? NSNumber)?.intValue
            guard eventTurn == nil || eventTurn == turn else { continue }
            let seq = Self.eventSeq(event) ?? 0
            let date = officialEventDate(event)
            if type == "step/start" || type == "step/end" {
                guard let step = (data["step"] as? NSNumber)?.intValue else { continue }
                for id in order {
                    guard var item = byID[id], item.chain.step == step else { continue }
                    item.chain.inFlight = type == "step/end" ? false : item.chain.inFlight
                    if type == "step/end", item.chain.phase == .scheduled {
                        item.chain.phase = .cancelled
                        item.chain.inFlight = false
                    }
                    byID[id] = item
                }
                continue
            }
            guard let retryId = data["retryId"] as? String, !retryId.isEmpty else { continue }
            let retryNumber = (data["retry"] as? NSNumber)?.intValue ?? 1
            let started = type == "llm/retry-started"
            let failure = data["failure"] as? JSONObject
            if var existing = byID[retryId] {
                var chain = existing.chain
                chain.retry = retryNumber
                chain.turn = eventTurn ?? chain.turn
                chain.step = (data["step"] as? NSNumber)?.intValue ?? chain.step
                if let max = (data["maxRetries"] as? NSNumber)?.intValue { chain.maxRetries = max }
                if let mode = data["mode"] as? String { chain.mode = mode }
                if let delay = (data["delayMs"] as? NSNumber)?.doubleValue { chain.delayMs = delay }
                chain.phase = started ? .started : .scheduled
                chain.inFlight = started
                chain.failureCode = started ? nil : failure?["code"] as? String
                chain.failureMessage = started ? nil : failure?["message"] as? String
                chain.scheduledAt = started ? chain.scheduledAt : date
                chain.updatedAt = date
                existing.chain = chain
                byID[retryId] = existing
            } else {
                let chain = OfficialRetryChain(
                    retryId: retryId, turn: eventTurn ?? turn,
                    step: (data["step"] as? NSNumber)?.intValue, retry: retryNumber,
                    maxRetries: (data["maxRetries"] as? NSNumber)?.intValue,
                    mode: data["mode"] as? String,
                    delayMs: (data["delayMs"] as? NSNumber)?.doubleValue,
                    phase: started ? .started : .scheduled,
                    failureCode: started ? nil : failure?["code"] as? String,
                    failureMessage: started ? nil : failure?["message"] as? String,
                    scheduledAt: started ? nil : date, updatedAt: date,
                    confirmedFailed: nil, inFlight: started)
                byID[retryId] = (seq, chain)
                order.append(retryId)
            }
        }
        return order.compactMap { byID[$0] }.map { (seq: $0.seq, chain: $0.chain) }
    }

    /// 本机实时展示：现有 live reducer 保留内容/终态；尚未取得 seq 的步骤/正文按到达顺序排序。
    var officialLiveTurnFlow: OfficialTurnFlow? {
        guard isSending || turnStartedAt != nil else { return nil }
        let turn = activeProcessTurn ?? processGroupsByTurn.keys.max()
        var timeline = OfficialTurnTimeline(turn: turn, startedAt: turnStartedAt, endedAt: turnEndedAt,
                                            terminalKind: isSending ? nil : (lastTurnFailed ? "error" : "completed"),
                                            isOpen: isSending, entries: [],
                                            hasInterleavedInput: false, degradationNotes: [])
        var staged: [(rank: Int, tie: Int, entry: OfficialTurnEntry)] = []
        if let group = liveActivityGroup {
            for (index, step) in group.steps.enumerated() {
                var copy = step
                copy.live = isSending && OfficialToolPresentation.phase(copy.state) == .running
                let rank: Int
                if let seq = copy.seq {
                    rank = seq * 1000 + index
                } else if let liveOrder = officialLiveOrderByStepID[copy.id] {
                    rank = 1_000_000_000 + liveOrder * 10
                } else {
                    rank = 1_000_000_000 + 900_000 + index * 10
                }
                if copy.isThink {
                    staged.append((rank, index, .reasoning(copy)))
                } else {
                    staged.append((rank, index, .tool(OfficialToolRecord(step: copy,
                                                                         startedAt: nil, order: index))))
                }
            }
        }
        let assistantMessages = messages.filter { message in
            message.role == .assistant && !message.text.isEmpty
                && (turn == nil || message.turn == nil || message.turn == turn || message.id == liveAssistantId)
        }
        for message in assistantMessages {
            let id = message.id.uuidString
            let rank: Int
            if let seq = message.sourceSeq {
                rank = seq * 1000 + 500
            } else if let liveOrder = officialLiveOrderByReplyID[id] {
                rank = 1_000_000_000 + liveOrder * 10 + 5
            } else {
                rank = 2_000_000_000 + staged.count
            }
            staged.append((rank, 10_000 + staged.count,
                           .reply(OfficialReplyRecord(id: id, messageID: id,
                                                      text: message.text, isFinal: true))))
        }
        for item in officialLiveRetryChains(turn: turn ?? activeProcessTurn ?? -1) {
            staged.append((item.seq * 1000 + 700, 20_000 + staged.count, .retry(item.chain)))
        }
        staged.sort { lhs, rhs in
            lhs.rank == rhs.rank ? lhs.tie < rhs.tie : lhs.rank < rhs.rank
        }
        timeline.entries = staged.map { $0.entry }
        if !isSending, timeline.endedAt == nil { timeline.endedAt = turnEndedAt }
        return OfficialTurnFlow(timeline: timeline)
    }

    func loadMoreActivitySteps(for group: ConversationActivityGroup) async {
        // 本机历史事件窗口已折出完整步骤与详情，无远程补页端点。
    }

    func loadActivityStepDetail(_ step: ConversationActivityStep, turn: Int?) async {
        // 本机详情随事件内联，无需远程懒加载。
    }

    private func saveProcessGroup(_ group: ConversationActivityGroup, turn: Int) {
        var updated = processGroupsByTurn
        updated[turn] = group
        processGroupsByTurn = updated
    }

    private func ingestProcessEvent(_ event: JSONObject) {
        let type = event["type"] as? String ?? ""
        let data = event["data"] as? JSONObject ?? [:]
        switch type {
        case "turn/start":
            ingestProcessTurnStart(data)
        case "assistant/message":
            ingestProcessAssistantMessage(data, seq: Self.eventSeq(event))
        case "tool/call":
            ingestProcessToolCall(data, seq: Self.eventSeq(event))
        case "tool/result":
            ingestProcessToolResult(data, seq: Self.eventSeq(event))
        case "turn/end":
            ingestProcessTurnEnd(data)
        default:
            break
        }
    }

    private func ingestProcessTurnStart(_ data: JSONObject) {
        guard let turn = ConversationActivitySupport.intValue(data["turn"]) else { return }
        activeProcessTurn = turn
        officialLiveOrderByStepID.removeAll()
        officialLiveOrderByReplyID.removeAll()
        officialLiveOrderCounter = 0
        liveThinkStepIDsByBlockIndex.removeAll()
        liveThinkRawByID.removeAll()
        liveChunkToolCallIDByIndex.removeAll()
        liveChunkActiveToolCallID = nil
        saveProcessGroup(ConversationActivityGroup(lifecycleState: "running", stayOpen: true, turn: turn),
                         turn: turn)
    }

    private func ingestProcessAssistantMessage(_ data: JSONObject, seq: Int?) {
        let turn = ConversationActivitySupport.intValue(data["turn"]) ?? activeProcessTurn
        guard let turn else { return }
        activeProcessTurn = turn
        let message = data["message"] as? JSONObject ?? [:]
        let rawBlocks = message["content"] as? [Any] ?? []
        var group = processGroupsByTurn[turn]
            ?? ConversationActivityGroup(lifecycleState: isSending ? "running" : nil,
                                         stayOpen: isSending,
                                         turn: turn)
        group.turn = turn
        var handledThinkIndices = Set<Int>()

        for (blockOffset, rawBlock) in rawBlocks.enumerated() {
            guard let block = rawBlock as? JSONObject else { continue }
            let blockType = block["type"] as? String ?? ""
            if blockType == "reasoning" || blockType == "thinking" {
                let blockIndex = ConversationActivitySupport.intValue(block["index"]) ?? blockOffset
                handledThinkIndices.insert(blockIndex)
                let rawText = block["text"] as? String ?? ""
                let cleaned = ConversationActivitySupport.reasoningText(rawText)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let liveID = liveThinkStepIDsByBlockIndex[blockIndex]
                if cleaned.isEmpty {
                    if let liveID, let index = group.steps.firstIndex(where: { $0.id == liveID }) {
                        group.steps.remove(at: index)
                    }
                    if let liveID {
                        liveThinkStepIDsByBlockIndex.removeValue(forKey: blockIndex)
                        liveThinkRawByID.removeValue(forKey: liveID)
                    }
                    continue
                }
                let finalID = ConversationActivityStep.stableID(kind: "think",
                                                                 callId: nil,
                                                                 turn: turn,
                                                                 seq: seq,
                                                                 index: blockIndex)
                let step = ConversationActivityStep(id: finalID,
                                                    kind: "think",
                                                    summary: ConversationActivitySupport.reasoningSummary(cleaned),
                                                    state: "ok",
                                                    turn: turn,
                                                    index: blockIndex,
                                                    seq: seq,
                                                    detailAvailable: true,
                                                    reasoningText: cleaned)
                if let liveID, let index = group.steps.firstIndex(where: { $0.id == liveID }) {
                    group.steps[index] = step
                    liveThinkStepIDsByBlockIndex.removeValue(forKey: blockIndex)
                    liveThinkRawByID.removeValue(forKey: liveID)
                } else if let index = group.steps.firstIndex(where: { $0.id == finalID }) {
                    group.steps[index] = step
                } else {
                    group.steps.append(step)
                }
            } else if blockType == "tool-call" {
                let name = ConversationActivitySupport.stringValue(block["name"])
                if name?.lowercased() == "ask_user_question" { continue }
                let rawCallID = ConversationActivitySupport.stringValue(block["id"])
                    ?? ConversationActivitySupport.stringValue(block["callId"])
                    ?? ""
                let rawArgs = ConversationActivitySupport.rawArgumentsString(block["arguments"]) ?? ""
                upsertLocalToolStep(group: &group,
                                    turn: turn,
                                    seq: seq,
                                    index: blockOffset,
                                    callId: rawCallID,
                                    name: name,
                                    argsRaw: rawArgs,
                                    stateHint: nil)
            }
        }

        // 已流式收到但最终 content 未列出的思考块：用累积正文落定，避免孤儿占位。
        let leftovers = liveThinkStepIDsByBlockIndex.filter { !handledThinkIndices.contains($0.key) }
        for (blockIndex, liveID) in leftovers {
            let raw = liveThinkRawByID[liveID] ?? ""
            let cleaned = ConversationActivitySupport.reasoningText(raw)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.isEmpty {
                if let index = group.steps.firstIndex(where: { $0.id == liveID }) {
                    group.steps.remove(at: index)
                }
            } else {
                let finalID = ConversationActivityStep.stableID(kind: "think",
                                                                 callId: nil,
                                                                 turn: turn,
                                                                 seq: seq,
                                                                 index: blockIndex)
                let step = ConversationActivityStep(id: finalID,
                                                    kind: "think",
                                                    summary: ConversationActivitySupport.reasoningSummary(cleaned),
                                                    state: "ok",
                                                    turn: turn,
                                                    index: blockIndex,
                                                    seq: seq,
                                                    detailAvailable: true,
                                                    reasoningText: cleaned)
                if let index = group.steps.firstIndex(where: { $0.id == liveID }) {
                    group.steps[index] = step
                } else {
                    group.steps.append(step)
                }
            }
            liveThinkStepIDsByBlockIndex.removeValue(forKey: blockIndex)
            liveThinkRawByID.removeValue(forKey: liveID)
        }
        liveChunkToolCallIDByIndex.removeAll()
        liveChunkActiveToolCallID = nil
        group.stepCount = group.steps.count
        if isSending, activeProcessTurn == turn, group.lifecycleState == nil {
            group.lifecycleState = "running"
            group.stayOpen = true
        }
        saveProcessGroup(group, turn: turn)
        applyPresentedFiles(turn: turn)
    }

    private func ingestProcessToolCall(_ data: JSONObject, seq: Int?) {
        let turn = ConversationActivitySupport.intValue(data["turn"]) ?? activeProcessTurn
        guard let turn else { return }
        activeProcessTurn = turn
        let callID = ConversationActivitySupport.stringValue(data["callId"]) ?? ""
        let name = ConversationActivitySupport.stringValue(data["name"])
        if name?.lowercased() == "ask_user_question" { return }
        let rawArgs = ConversationActivitySupport.rawArgumentsString(data["arguments"])
            ?? (data["arguments"] as? String)
            ?? ""
        let stepNumber = ConversationActivitySupport.intValue(data["step"])
        var group = processGroupsByTurn[turn]
            ?? ConversationActivityGroup(lifecycleState: isSending ? "running" : nil,
                                         stayOpen: isSending,
                                         turn: turn)
        upsertLocalToolStep(group: &group,
                            turn: turn,
                            seq: seq,
                            index: stepNumber,
                            callId: callID,
                            name: name,
                            argsRaw: rawArgs,
                            stateHint: nil)
        group.stepCount = group.steps.count
        saveProcessGroup(group, turn: turn)
    }

    private func ingestProcessToolResult(_ data: JSONObject, seq: Int?) {
        let message = data["message"] as? JSONObject ?? [:]
        let source = message["source"] as? JSONObject ?? data["source"] as? JSONObject
        let rawCallID = ConversationActivitySupport.stringValue(data["callId"])
            ?? ConversationActivitySupport.stringValue(data["toolCallId"])
            ?? ConversationActivitySupport.stringValue(message["toolCallId"])
            ?? ConversationActivitySupport.stringValue(source?["callId"])
            ?? ""
        guard !rawCallID.isEmpty else { return }
        let turn = ConversationActivitySupport.intValue(data["turn"]) ?? activeProcessTurn
        guard let turn else { return }
        activeProcessTurn = turn
        let knownName = toolCalls[rawCallID]?.name
        if knownName?.lowercased() == "ask_user_question" { return }
        let rawName = ConversationActivitySupport.stringValue(data["name"]) ?? knownName
        if rawName?.lowercased() == "ask_user_question" { return }

        var group = processGroupsByTurn[turn]
            ?? ConversationActivityGroup(lifecycleState: isSending ? "running" : nil,
                                         stayOpen: isSending,
                                         turn: turn)
        let id = "tool:\(rawCallID)"
        let stepIndex = group.steps.firstIndex(where: { $0.id == id })
            ?? group.steps.firstIndex(where: { $0.kind.lowercased() != "think" && $0.callID == rawCallID })
        let errorRaw = data["error"]
        let errorText = ConversationActivitySupport.errorText(errorRaw)
        let errorCode = (errorRaw as? JSONObject)?["code"] as? String
        let isError = (ConversationActivitySupport.boolValue(message["isError"]) ?? false)
            || (errorRaw != nil && !(errorRaw is NSNull))
        let state: String
        if isError {
            let normalizedCode = (errorCode ?? "").lowercased()
            state = ["stopped", "aborted", "cancelled", "canceled"].contains(normalizedCode) ? "stopped" : "error"
        } else {
            state = "ok"
        }
        let outputRaw = toolResultOutput(message["content"])
        let meta = data["meta"] as? JSONObject
        let diffs = ConversationFileDiff.parseList(meta?["diffs"], idPrefix: "local-\(rawCallID)-")

        if let stepIndex {
            var step = group.steps[stepIndex]
            if let rawName, !rawName.isEmpty {
                step.name = rawName
                let computed = ConversationActivitySupport.toolStepSummary(name: rawName, rawArgs: step.argsRaw)
                if !computed.isEmpty { step.summary = computed }
            }
            step.state = state
            step.resultSeq = seq
            step.detailAvailable = true
            step.canLoadDetail = false
            if let outputRaw { step.output = outputRaw }
            if let errorText { step.errorText = errorText }
            if !diffs.isEmpty { step.diffs = diffs }
            group.steps[stepIndex] = step
        } else {
            let summary = ConversationActivitySupport.toolStepSummary(name: rawName, rawArgs: nil)
            let step = ConversationActivityStep(id: id,
                                                kind: "tool",
                                                name: rawName,
                                                summary: summary.isEmpty ? nil : summary,
                                                state: state,
                                                callID: rawCallID,
                                                turn: turn,
                                                seq: nil,
                                                resultSeq: seq,
                                                detailAvailable: true,
                                                output: outputRaw,
                                                errorText: errorText,
                                                diffs: diffs)
            group.steps.append(step)
        }
        group.stepCount = group.steps.count
        saveProcessGroup(group, turn: turn)
    }

    private func ingestProcessTurnEnd(_ data: JSONObject) {
        let turn = ConversationActivitySupport.intValue(data["turn"]) ?? activeProcessTurn
        guard let turn else { return }
        activeProcessTurn = turn
        guard var group = processGroupsByTurn[turn] else { return }
        let reason = data["reason"] as? JSONObject
        let kind = ConversationActivitySupport.stringValue(reason?["kind"]) ?? "completed"
        let completed = kind == "completed"
        for index in group.steps.indices {
            let state = ConversationActivitySupport.normalizedState(group.steps[index].state)
            if state == "running" || state == nil {
                group.steps[index].state = completed ? "ok" : "stopped"
            }
        }
        group.lifecycleState = completed ? "completed"
            : (ConversationActivitySupport.isFailureState(kind) ? kind : "error")
        group.stayOpen = !completed
        group.stepCount = group.steps.count
        liveThinkStepIDsByBlockIndex.removeAll()
        liveThinkRawByID.removeAll()
        liveChunkToolCallIDByIndex.removeAll()
        liveChunkActiveToolCallID = nil
        saveProcessGroup(group, turn: turn)
        applyPresentedFiles(turn: turn)
    }

    private func upsertLocalToolStep(group: inout ConversationActivityGroup,
                                     turn: Int,
                                     seq: Int?,
                                     index: Int?,
                                     callId: String,
                                     name: String?,
                                     argsRaw: String?,
                                     stateHint: String?) {
        let normalizedCallID = callId.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = ConversationActivityStep.stableID(kind: "tool",
                                                    callId: normalizedCallID.isEmpty ? nil : normalizedCallID,
                                                    turn: turn,
                                                    seq: seq,
                                                    index: index)
        let existingIndex = group.steps.firstIndex(where: { $0.id == id })
            ?? (normalizedCallID.isEmpty ? nil : group.steps.firstIndex(where: { $0.callID == normalizedCallID }))
        if let existingIndex {
            var step = group.steps[existingIndex]
            var summaryNeedsUpdate = false
            if let name, !name.isEmpty, step.name != name {
                step.name = name
                summaryNeedsUpdate = true
            }
            if let argsRaw, !argsRaw.isEmpty, step.argsRaw != argsRaw {
                step.argsRaw = argsRaw
                summaryNeedsUpdate = true
            }
            if step.summary?.isEmpty ?? true { summaryNeedsUpdate = true }
            if summaryNeedsUpdate, let currentName = step.name, !currentName.isEmpty {
                let computed = ConversationActivitySupport.toolStepSummary(name: currentName, rawArgs: step.argsRaw)
                if !computed.isEmpty { step.summary = computed }
            }
            if step.callID == nil, !normalizedCallID.isEmpty { step.callID = normalizedCallID }
            if step.index == nil, let index { step.index = index }
            if step.seq == nil, let seq { step.seq = seq }
            step.detailAvailable = true
            step.canLoadDetail = false
            let currentState = ConversationActivitySupport.normalizedState(step.state)
            if let stateHint {
                if currentState == nil || currentState == "running" { step.state = stateHint }
            } else if step.state == nil {
                step.state = "running"
            }
            group.steps[existingIndex] = step
        } else {
            let computed = ConversationActivitySupport.toolStepSummary(name: name, rawArgs: argsRaw)
            let step = ConversationActivityStep(id: id,
                                                kind: "tool",
                                                name: name?.isEmpty == true ? nil : name,
                                                summary: computed.isEmpty ? nil : computed,
                                                state: stateHint ?? "running",
                                                callID: normalizedCallID.isEmpty ? nil : normalizedCallID,
                                                turn: turn,
                                                index: index,
                                                seq: seq,
                                                detailAvailable: true,
                                                argsRaw: argsRaw?.isEmpty == true ? nil : argsRaw)
            group.steps.append(step)
        }
    }

    private func toolResultOutput(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if let text = value as? String {
            return text.isEmpty ? nil : text
        }
        guard let blocks = value as? [JSONObject] else { return nil }
        var pieces: [String] = []
        for block in blocks {
            if let text = block["text"] as? String, !text.isEmpty {
                pieces.append(text)
            } else if let nested = block["content"] as? [JSONObject] {
                let text = nested.compactMap { $0["text"] as? String }.joined()
                if !text.isEmpty { pieces.append(text) }
            }
        }
        return pieces.isEmpty ? nil : pieces.joined()
    }

    private func ingestLiveReasoningDelta(_ delta: String, blockIndex: Int) {
        let turn = activeProcessTurn ?? processGroupsByTurn.keys.max() ?? 0
        if activeProcessTurn == nil { activeProcessTurn = turn }
        let id: String
        if let existing = liveThinkStepIDsByBlockIndex[blockIndex] {
            id = existing
        } else {
            id = ConversationActivityStep.stableID(kind: "think",
                                                    callId: nil,
                                                    turn: turn,
                                                    seq: nil,
                                                    index: blockIndex)
            liveThinkStepIDsByBlockIndex[blockIndex] = id
        }
        let raw = (liveThinkRawByID[id] ?? "") + delta
        liveThinkRawByID[id] = raw
        let cleaned = ConversationActivitySupport.reasoningText(raw)
        let summary = ConversationActivitySupport.reasoningSummary(raw)
        var group = processGroupsByTurn[turn]
            ?? ConversationActivityGroup(lifecycleState: "running", stayOpen: true, turn: turn)
        if let index = group.steps.firstIndex(where: { $0.id == id }) {
            group.steps[index].reasoningText = cleaned
            group.steps[index].summary = summary.isEmpty ? nil : summary
            group.steps[index].state = "running"
            group.steps[index].detailAvailable = true
            group.steps[index].index = blockIndex
        } else {
            group.steps.append(ConversationActivityStep(id: id,
                                                        kind: "think",
                                                        summary: summary.isEmpty ? nil : summary,
                                                        state: "running",
                                                        turn: turn,
                                                        index: blockIndex,
                                                        detailAvailable: true,
                                                        reasoningText: cleaned,
                                                        live: true))
        }
        group.stepCount = group.steps.count
        group.lifecycleState = "running"
        group.stayOpen = true
        saveProcessGroup(group, turn: turn)
    }

    private func ingestLiveToolCallDelta(_ chunk: JSONObject) {
        let chunkIndex = ConversationActivitySupport.intValue(chunk["index"])
        let explicitID = ConversationActivitySupport.stringValue(chunk["id"])
        if let explicitID, !explicitID.isEmpty {
            liveChunkActiveToolCallID = explicitID
            if let chunkIndex { liveChunkToolCallIDByIndex[chunkIndex] = explicitID }
        }
        let mappedID = chunkIndex.flatMap { liveChunkToolCallIDByIndex[$0] }
        let callID: String?
        if let explicitID, !explicitID.isEmpty {
            callID = explicitID
        } else if let mappedID, !mappedID.isEmpty {
            callID = mappedID
        } else if let active = liveChunkActiveToolCallID, !active.isEmpty {
            callID = active
        } else {
            callID = nil
        }
        guard let callID else { return }
        let turn = activeProcessTurn ?? processGroupsByTurn.keys.max() ?? 0
        if activeProcessTurn == nil { activeProcessTurn = turn }
        let name = ConversationActivitySupport.stringValue(chunk["name"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let argsDelta = ConversationActivitySupport.stringValue(chunk["argumentsDelta"])
            ?? ConversationActivitySupport.stringValue(chunk["arguments"])
        var group = processGroupsByTurn[turn]
            ?? ConversationActivityGroup(lifecycleState: "running", stayOpen: true, turn: turn)
        let id = "tool:\(callID)"
        if let index = group.steps.firstIndex(where: { $0.id == id }) {
            var step = group.steps[index]
            var summaryNeedsUpdate = false
            if let name, !name.isEmpty, step.name != name {
                step.name = name
                summaryNeedsUpdate = true
            }
            if let argsDelta, !argsDelta.isEmpty {
                step.argsRaw = (step.argsRaw ?? "") + argsDelta
                summaryNeedsUpdate = true
            }
            if summaryNeedsUpdate, let currentName = step.name, !currentName.isEmpty {
                let computed = ConversationActivitySupport.toolStepSummary(name: currentName, rawArgs: step.argsRaw)
                if !computed.isEmpty { step.summary = computed }
            }
            let currentState = ConversationActivitySupport.normalizedState(step.state)
            if currentState != "ok", !ConversationActivitySupport.isFailureState(currentState) {
                step.state = "running"
            }
            step.detailAvailable = true
            step.canLoadDetail = false
            group.steps[index] = step
        } else {
            let computed = ConversationActivitySupport.toolStepSummary(name: name, rawArgs: argsDelta)
            group.steps.append(ConversationActivityStep(id: id,
                                                        kind: "tool",
                                                        name: name?.isEmpty == true ? nil : name,
                                                        summary: computed.isEmpty ? nil : computed,
                                                        state: "running",
                                                        callID: callID,
                                                        turn: turn,
                                                        detailAvailable: true,
                                                        argsRaw: argsDelta?.isEmpty == true ? nil : argsDelta))
        }
        group.stepCount = group.steps.count
        group.lifecycleState = "running"
        group.stayOpen = true
        saveProcessGroup(group, turn: turn)
    }

    /// 向更早翻一页官方 `session/page`（冷读安全、消息对齐）；成功后按 seq 升序去重 prepend 并重建派生时间线。
    /// 生成中 / 有在途繁忙发送时不翻页；新 snapshot、切换/新建会话或清空后旧请求结果按 generation 丢弃。
    @discardableResult
    func loadOlderHistory() async -> Bool {
        guard !isSending, pendingBusySends.isEmpty, !busySendInFlight else { return false }
        guard hasMoreHistory, !isLoadingOlderHistory else { return false }
        guard let client, let sid = sessionId else {
            olderHistoryError = "当前没有可加载历史的会话。"
            return false
        }
        guard let cursor = historyCursor else {
            olderHistoryError = "官方快照未提供历史游标（cursor），暂时无法加载更早的消息。"
            return false
        }
        let seqs = historyEvents.compactMap(Self.eventSeq)
        guard let beforeSeq = seqs.min() else {
            olderHistoryError = "未找到可继续向前加载的历史位置（缺少事件 seq）。"
            return false
        }

        let generation = historyGeneration
        let token = UUID()
        historyLoadToken = token
        isLoadingOlderHistory = true
        olderHistoryError = nil
        defer {
            if historyLoadToken == token {
                historyLoadToken = nil
                isLoadingOlderHistory = false
            }
        }

        do {
            let request: JSONObject = [
                "address": ["kind": "session", "sessionId": sid],
                "throughSeq": cursor,
                "beforeSeq": beforeSeq,
                "maxMessages": 500,
                "turnWindow": ["minMessages": 50, "minTurns": 2],
            ]
            let reply = try await client.call("session/page", args: ["request": request]) as? JSONObject
            guard !Task.isCancelled, generation == historyGeneration, sessionId == sid else { return false }
            guard !isSending, pendingBusySends.isEmpty, !busySendInFlight else { return false }
            guard let reply,
                  let records = reply["records"] as? [JSONObject],
                  let more = reply["hasMore"] as? Bool else {
                olderHistoryError = "加载更早的消息失败：分页响应缺少 records 或 hasMore。"
                return false
            }
            // 请求期间首次加载位置不应改变（正常只由本方法 prepend；若已变则此页不能安全拼接）。
            guard historyEvents.compactMap(Self.eventSeq).min() == beforeSeq else { return false }

            var existing = Set(historyEvents.compactMap(Self.eventSeq))
            var added: [(seq: Int, event: JSONObject)] = []
            for record in records {
                guard let event = record["event"] as? JSONObject, let seq = Self.eventSeq(event) else { continue }
                guard seq < beforeSeq, !existing.contains(seq) else { continue }
                existing.insert(seq)
                added.append((seq, event))
            }
            if added.isEmpty {
                if !more {
                    hasMoreHistory = false
                    olderHistoryError = nil
                } else {
                    // 服务端称还有但未给出任何更早的新事件：停止自动循环并允许手动重试，不能反复请求同一页。
                    olderHistoryError = "未获取到更早的历史消息，请稍后重试。"
                }
                return false
            }
            added.sort { $0.seq < $1.seq }
            historyEvents.insert(contentsOf: added.map { $0.event }, at: 0)
            hasMoreHistory = more
            olderHistoryError = nil
            rebuildMessagesFromHistory()
            loadMissingAttachments(sessionID: sid)
            return true
        } catch is CancellationError {
            return false
        } catch {
            guard !Task.isCancelled, generation == historyGeneration, sessionId == sid else { return false }
            olderHistoryError = "加载更早的消息失败：\(error.localizedDescription)"
            return false
        }
    }

    /// 在当前已加载的可见消息中定位该轮第一条用户/助手消息（按 `turnOutline` 的 seq 区间上界与稳定 sourceSeq/UUID）。
    private func loadedMessageID(forTurn entry: TurnOutlineEntry) -> UUID? {
        let upper = turnOutline.compactMap { $0.seq > entry.seq ? $0.seq : nil }.min() ?? Int.max
        var best: (seq: Int, id: UUID)?
        for message in messages {
            guard message.role == .user || message.role == .assistant,
                  let seq = message.sourceSeq,
                  seq >= entry.seq, seq < upper else { continue }
            if message.role == .assistant,
               message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            if let current = best, seq >= current.seq { continue }
            best = (seq, message.id)
        }
        return best?.id
    }

    /// 轮次导航跳转（本机）：目标已加载则直接返回稳定 UUID；否则用官方 `session/page` 逐页向前翻，
    /// 直到当前事件窗口覆盖目标轮或没有更早历史。不重置草稿/发送状态、不改发送/流状态；忙碌/失败时抛明确错误。
    func jumpToTurn(_ entry: TurnOutlineEntry) async throws -> UUID {
        try Task.checkCancellation()
        guard let sid = sessionId else {
            throw WebEngineError(message: "当前没有可跳转的会话。")
        }
        let startedGeneration = historyGeneration
        while true {
            try Task.checkCancellation()
            guard sessionId == sid, historyGeneration == startedGeneration else {
                throw WebEngineError(message: "会话已切换或历史已刷新，已取消轮次跳转。")
            }
            if let id = loadedMessageID(forTurn: entry) { return id }
            let seqs = historyEvents.compactMap(Self.eventSeq)
            guard let minSeq = seqs.min() else {
                throw WebEngineError(message: "该轮没有可定位的消息")
            }
            if minSeq <= entry.seq {
                throw WebEngineError(message: "该轮没有可定位的消息")
            }
            guard hasMoreHistory else {
                throw WebEngineError(message: "该轮没有可定位的消息")
            }
            if isSending || !pendingBusySends.isEmpty || busySendInFlight {
                throw WebEngineError(message: "正在生成回复，请稍后跳转轮次")
            }
            if isLoadingOlderHistory {
                throw WebEngineError(message: "正在加载更早的消息，请稍后重试跳转。")
            }

            let beforeCount = historyEvents.count
            let beforeMin = minSeq
            let loaded = await loadOlderHistory()
            try Task.checkCancellation()
            guard sessionId == sid, historyGeneration == startedGeneration else {
                throw WebEngineError(message: "会话已切换或历史已刷新，已取消轮次跳转。")
            }
            if let id = loadedMessageID(forTurn: entry) { return id }

            let afterSeqs = historyEvents.compactMap(Self.eventSeq)
            let afterMin = afterSeqs.min()
            let progressed = afterSeqs.count != beforeCount || afterMin != beforeMin
            if loaded && progressed { continue }
            if !progressed {
                if !hasMoreHistory {
                    throw WebEngineError(message: "该轮没有可定位的消息")
                }
                if let error = olderHistoryError, !error.isEmpty {
                    throw WebEngineError(message: error)
                }
                if isSending || !pendingBusySends.isEmpty || busySendInFlight {
                    throw WebEngineError(message: "正在生成回复，请稍后跳转轮次")
                }
                if isLoadingOlderHistory {
                    throw WebEngineError(message: "正在加载更早的消息，请稍后重试跳转。")
                }
                throw WebEngineError(message: "加载更早的历史消息没有进展，无法定位该轮。")
            }
            // 极端情况下事件窗口有变化但 loaded 未返回 true：继续下一轮重新定位/校验，有进展上限由历史本身约束。
        }
    }

    private func applyStream(_ frame: JSONObject) {
        let type = frame["type"] as? String ?? ""
        if type == "start" { liveAssistantId = nil; return }
        guard type == "chunk" else { return }
        let chunk = frame["chunk"] as? JSONObject ?? [:]
        let chunkType = chunk["type"] as? String ?? ""
        if chunkType == "reasoning-delta" {
            if let delta = chunk["text"] as? String, !delta.isEmpty {
                appendReasoning(delta)
                let blockIndex = ConversationActivitySupport.intValue(chunk["index"])
                    ?? ConversationActivitySupport.intValue(chunk["blockIndex"])
                    ?? 0
                ingestLiveReasoningDelta(delta, blockIndex: blockIndex)
                recordOfficialLiveReasoningOrder(blockIndex: blockIndex)
            }
            return
        }
        if chunkType == "tool-call-delta" {
            finishLocalStreamingReasoning()
            ingestLiveToolCallDelta(chunk)
            recordOfficialLiveToolOrder(chunk: chunk)
            return
        }
        guard chunkType == "text-delta", let delta = chunk["text"] as? String, !delta.isEmpty else { return }
        let turn = ConversationActivitySupport.intValue(frame["turn"]) ?? activeProcessTurn
        finishLocalStreamingReasoning()
        if let live = liveAssistantId, let index = messages.firstIndex(where: { $0.id == live }) {
            messages[index].text += delta
            if messages[index].turn == nil { messages[index].turn = turn }
        } else {
            let message = ChatMessage(role: .assistant, text: delta, turn: turn)
            liveAssistantId = message.id
            messages.append(message)
        }
        if let live = liveAssistantId { recordOfficialLiveReplyOrder(live) }
    }

    private func finishLocalStreamingReasoning() {
        guard let turn = activeProcessTurn ?? processGroupsByTurn.keys.max(),
              var group = processGroupsByTurn[turn] else { return }
        var changed = false
        for index in group.steps.indices where group.steps[index].isThink {
            let state = ConversationActivitySupport.normalizedState(group.steps[index].state)
            if state == "running" {
                group.steps[index].state = "ok"
                group.steps[index].live = false
                changed = true
            }
        }
        if changed { saveProcessGroup(group, turn: turn) }
    }

    private func applyEvent(_ event: JSONObject, fromSnapshot: Bool) {
        let type = event["type"] as? String ?? ""
        let data = event["data"] as? JSONObject ?? [:]
        switch type {
        case "turn/start":
            if let turnNumber = data["turn"] as? NSNumber {
                fileAccumulator(for: turnNumber.intValue).complete = true
            }
            if fromSnapshot {
                resetActivity(at: eventDate(event))
            } else {
                // 排队/插话被接受后，官方开始下一轮时恢复“生成中”并把最早一条待落位消息放进对话。
                isSending = true
                liveAssistantId = nil
                let materialized = sessionId.map {
                    materializePendingBusySend(for: $0, turn: (data["turn"] as? NSNumber)?.intValue)
                } ?? false
                if turnStartedAt == nil || materialized { resetActivity() }
            }
        case "user/message":
            guard let source = data["source"] as? JSONObject, source["kind"] as? String == "user" else { break }
            if fromSnapshot {
                let seq = Self.eventSeq(event)
                let stableID = seq.map { stableHistoryMessageID(for: $0) } ?? UUID()
                let turn = (data["turn"] as? NSNumber)?.intValue
                if let message = parseUserMessageEvent(data, messageID: stableID, sourceSeq: seq, turn: turn) {
                    messages.append(message)
                    if let seq { historyMessageIDs[seq] = message.id }
                }
            } else if let sid = sessionId, pendingBusySends.contains(where: { $0.sessionID == sid }) {
                // 繁忙发送已接受：用本地内容落位（保留本地图片数据），不依赖事件里的附件读取。
                _ = materializePendingBusySend(for: sid,
                                               sourceSeq: Self.eventSeq(event),
                                               turn: (data["turn"] as? NSNumber)?.intValue)
            } else if let seq = Self.eventSeq(event) {
                // 普通发送的本地乐观气泡已在 messages 中：把官方回显的 seq 绑定到它，重建时复用该 UUID。
                let echoedText = textBlocks(data["content"])
                if let index = messages.lastIndex(where: { $0.role == .user && $0.sourceSeq == nil && $0.text == echoedText }) {
                    messages[index].sourceSeq = seq
                    messages[index].turn = (data["turn"] as? NSNumber)?.intValue ?? activeProcessTurn
                    historyMessageIDs[seq] = messages[index].id
                }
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
            let assistantTurn = (data["turn"] as? NSNumber)?.intValue
            if !text.isEmpty {
                if let live = liveAssistantId, let index = messages.firstIndex(where: { $0.id == live }) {
                    messages[index].text = text
                    if messages[index].turn == nil { messages[index].turn = assistantTurn ?? activeProcessTurn }
                    if let seq = Self.eventSeq(event) {
                        messages[index].sourceSeq = seq
                        historyMessageIDs[seq] = live
                    }
                    assistantMessageID = live
                } else {
                    let seq = Self.eventSeq(event)
                    let stableID = seq.map { stableHistoryMessageID(for: $0) } ?? UUID()
                    let appended = ChatMessage(role: .assistant,
                                               text: text,
                                               id: stableID,
                                               sourceSeq: seq,
                                               turn: assistantTurn ?? activeProcessTurn)
                    messages.append(appended)
                    if let seq { historyMessageIDs[seq] = appended.id }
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
            if kind != "completed", !fromSnapshot {
                let error = reason?["error"] as? JSONObject
                errorText = error?["message"] as? String ?? "本轮未正常完成（\(kind)）"
            }
            if let turnNumber = data["turn"] as? NSNumber {
                let turn = turnNumber.intValue
                if let messageID = lastAssistantByTurn[turn],
                   let index = messages.firstIndex(where: { $0.id == messageID }) {
                    let total = turnUsage[turn]?.total ?? 0
                    messages[index].footer = TurnUsageFooter(totalTokens: total, time: eventDate(event))
                    messages[index].isTurnTail = true
                    messages[index].changedFiles = finalizedChangedFiles(for: turn)
                }
            } else if let index = messages.lastIndex(where: { $0.role == .assistant && !$0.text.isEmpty }) {
                // 旧快照缺失 turn 号时仍按 turn/end 收口最后一条助手回复，避免复制/时间入口消失。
                messages[index].isTurnTail = true
                if messages[index].footer == nil {
                    messages[index].footer = TurnUsageFooter(totalTokens: 0, time: eventDate(event))
                }
            }
            if !fromSnapshot { scheduleStatsRefresh() }
            if !fromSnapshot, let sid = sessionId, pendingBusySends.contains(where: { $0.sessionID == sid }) {
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(1.0))
                    await self?.reconcilePendingBusySends(sessionID: sid)
                }
            }
        case "permission/preset":
            if let preset = data["preset"] as? String, !preset.isEmpty { currentPermission = preset }
        case "sandbox/mode", "approval/policy":
            break
        case "deliverables/presented":
            recordPresentedFiles(data)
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
        ingestProcessEvent(event)
    }

    /// 解析 user/message 事件正文中的文本与图片块：图片块是 `{type:"image", attachment:{attachmentId,...}}`，
    /// 历史图片按 attachmentId 调官方 `session/attachment` 读取；读取前/失败保持占位，不归到 Agent 侧。
    private func parseUserMessageEvent(_ data: JSONObject,
                                       messageID: UUID = UUID(),
                                       sourceSeq: Int? = nil,
                                       turn: Int? = nil) -> ChatMessage? {
        let text = textBlocks(data["content"])
        let blocks = data["content"] as? [JSONObject] ?? []
        var images: [ChatImageAttachment] = []
        for block in blocks where (block["type"] as? String) == "image" {
            if let attachment = block["attachment"] as? JSONObject,
               let attachmentId = attachment["attachmentId"] as? String,
               !attachmentId.isEmpty {
                let mediaType = attachment["mediaType"] as? String ?? "image/jpeg"
                let rawName = (attachment["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                images.append(ChatImageAttachment(
                    id: UUID().uuidString,
                    attachmentId: attachmentId,
                    mediaType: mediaType,
                    name: rawName.isEmpty ? nil : rawName,
                    width: (attachment["width"] as? NSNumber)?.intValue,
                    height: (attachment["height"] as? NSNumber)?.intValue,
                    bytes: (attachment["bytes"] as? NSNumber)?.intValue,
                    data: attachmentCache[attachmentId],
                    failed: attachmentFailed.contains(attachmentId)
                ))
            } else if let base64 = block["data"] as? String, let decoded = Data(base64Encoded: base64) {
                let mediaType = block["mediaType"] as? String ?? "image/jpeg"
                let rawName = (block["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                images.append(ChatImageAttachment.local(data: decoded,
                                                        name: rawName.isEmpty ? nil : rawName,
                                                        mediaType: mediaType))
            }
        }
        guard !text.isEmpty || !images.isEmpty else { return nil }
        return ChatMessage(role: .user,
                           text: text,
                           imageAttachments: images,
                           id: messageID,
                           sourceSeq: sourceSeq,
                           turn: turn)
    }

    /// 一轮结束后若仍有已接受的繁忙发送待落位，稍后读官方 `session/state`：
    /// 若既非 running 且 queue 为空（事件缺失但回执已接受），把待落位条目落位到对话流；否则继续等待 live turn/start。
    private func reconcilePendingBusySends(sessionID: String) async {
        guard let client, pendingBusySends.contains(where: { $0.sessionID == sessionID }) else { return }
        do {
            let value = try await client.call("session/state", args: ["request": ["sessionId": sessionID]]) as? JSONObject
            let running = (value?["running"] as? Bool) ?? false
            let queue = value?["queue"] as? [JSONObject] ?? []
            if !running, queue.isEmpty {
                while materializePendingBusySend(for: sessionID) {}
            }
        } catch {
            // 保留待落位条目，等待官方事件或下一次结束再核对。
        }
    }

    /// 为当前会话消息里尚未读取的历史图片逐个调官方 `session/attachment`；结果进缓存并回填消息。
    private func loadMissingAttachments(sessionID: String) {
        guard let client else { return }
        for messageIndex in messages.indices where messages[messageIndex].role == .user {
            for attachment in messages[messageIndex].images {
                guard let attachmentId = attachment.attachmentId, !attachmentId.isEmpty,
                      attachmentCache[attachmentId] == nil,
                      !attachmentFailed.contains(attachmentId),
                      !attachmentLoading.contains(attachmentId),
                      let payload = attachment.refPayload else { continue }
                attachmentLoading.insert(attachmentId)
                Task { [weak self] in
                    guard let self else { return }
                    do {
                        let value = try await client.call("session/attachment", args: [
                            "request": ["sessionId": sessionID, "attachment": payload],
                        ]) as? JSONObject
                        guard let base64 = value?["data"] as? String,
                              let data = Data(base64Encoded: base64), !data.isEmpty else {
                            throw WebEngineError(message: "图片数据为空")
                        }
                        self.attachmentLoading.remove(attachmentId)
                        self.attachmentCache[attachmentId] = data
                        self.attachmentFailed.remove(attachmentId)
                        self.applyLoadedAttachment(attachmentId: attachmentId, data: data, sessionID: sessionID)
                    } catch {
                        self.attachmentLoading.remove(attachmentId)
                        self.attachmentFailed.insert(attachmentId)
                        self.applyFailedAttachment(attachmentId: attachmentId, sessionID: sessionID)
                    }
                }
            }
        }
    }

    private func applyLoadedAttachment(attachmentId: String, data: Data, sessionID: String) {
        guard sessionId == sessionID else { return }
        for messageIndex in messages.indices where messages[messageIndex].role == .user {
            var images = messages[messageIndex].images
            var changed = false
            for imageIndex in images.indices where images[imageIndex].attachmentId == attachmentId {
                images[imageIndex].data = data
                images[imageIndex].failed = false
                changed = true
            }
            if changed { messages[messageIndex].images = images }
        }
    }

    private func applyFailedAttachment(attachmentId: String, sessionID: String) {
        guard sessionId == sessionID else { return }
        for messageIndex in messages.indices where messages[messageIndex].role == .user {
            var images = messages[messageIndex].images
            var changed = false
            for imageIndex in images.indices where images[imageIndex].attachmentId == attachmentId {
                images[imageIndex].failed = true
                changed = true
            }
            if changed { messages[messageIndex].images = images }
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

    /// `deliverables/presented.data = {turn, files:[{path,description?}]}`：同一轮同路径后声明覆盖先声明。
    private func recordPresentedFiles(_ data: JSONObject) {
        guard let turn = ConversationActivitySupport.intValue(data["turn"]),
              let rawFiles = data["files"] as? [JSONObject] else { return }
        var bucket = turnPresentedFiles[turn] ?? []
        for raw in rawFiles {
            guard let rawPath = raw["path"] as? String else { continue }
            let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { continue }
            let rawDescription = (raw["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let file = TurnPresentedFile(path: path, description: rawDescription.isEmpty ? nil : rawDescription)
            if let index = bucket.firstIndex(where: { $0.path == path }) {
                bucket[index] = file
            } else {
                bucket.append(file)
            }
        }
        guard !bucket.isEmpty else { return }
        turnPresentedFiles[turn] = bucket
        applyPresentedFiles(turn: turn)
    }

    /// 交付文件挂在本轮最后一条助手消息（失败/无文字时回退到最后一条用户消息），同轮旧挂载清除避免重复。
    private func applyPresentedFiles(turn: Int) {
        guard let files = turnPresentedFiles[turn], !files.isEmpty else { return }
        let targetIndex = messages.lastIndex(where: { $0.role == .assistant && $0.turn == turn })
            ?? messages.lastIndex(where: { $0.role == .user && $0.turn == turn })
        guard let targetIndex else { return }
        for index in messages.indices where messages[index].turn == turn {
            let next = index == targetIndex ? files : []
            if messages[index].presentedFiles != next {
                messages[index].presentedFiles = next
            }
        }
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

    nonisolated static func parseTodos(_ values: JSONObject) -> [SessionTodoItem] {
        guard let raw = values["todos"] as? [JSONObject] else { return [] }
        return raw.compactMap { item in
            guard let content = item["content"] as? String, !content.isEmpty,
                  let status = item["status"] as? String,
                  ["pending", "in_progress", "completed"].contains(status) else { return nil }
            return SessionTodoItem(content: content, status: status)
        }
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
                    self.sessionStats = ConversationStore.parseSessionStats(values)
                    self.todos = ConversationStore.parseTodos(values)
                    self.goal = ConversationStore.parseGoal(values)
                    self.turnOutline = ConversationStore.parseTurnOutline(values)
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
        turnOutline = []
        turnUsage.removeAll()
        lastAssistantByTurn.removeAll()
        pendingFileCalls.removeAll()
        turnFiles.removeAll()
        turnPresentedFiles.removeAll()
    }

    private func loadPermissionCatalog(_ client: ChatTransport) async {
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
        do {
            let args: JSONObject = ["request": ["sessionId": sessionId, "preset": value]]
            let result = try await client.call("permissionPresets/set", args: args) as? JSONObject
            currentPermission = result?["currentValue"] as? String ?? value
            errorText = nil
        } catch { errorText = error.localizedDescription }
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
            agentPresets = rows
            agentPresetError = nil
        } catch {
            agentPresetError = "读取预设列表失败：\(error.localizedDescription)"
        }
    }

    /// 读取当前会话可用的官方命令（agent-scoped）。失败时保持静默（保留旧列表或空列表），不打扰聊天错误条。
    func refreshSlashCommands() async {
        guard let client, let sid = sessionId else {
            slashCommands = []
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
            slashCommands = parsed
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
        var args = target.args
        if let request { args["request"] = request }
        do {
            _ = try await target.client.call("goals/\(action)", args: args)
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

    private func resetActivity(at date: Date? = nil) {
        activityItems = []
        activityIndexByCallId = [:]
        reasoningIndex = nil
        turnStartedAt = date ?? Date()
        turnEndedAt = nil
        lastTurnFailed = false
    }

    /// 新发送等待 turn/start 期间：旧轮过程组保留为历史，但当前实时块先不指向旧轮；
    /// turn/start 到达后 ingest 会按新 turn 建组，实时 delta/tool 事件持续累积。
    private func prepareProcessForNewSend() {
        activeProcessTurn = nil
        liveThinkStepIDsByBlockIndex.removeAll()
        liveThinkRawByID.removeAll()
        liveChunkToolCallIDByIndex.removeAll()
        liveChunkActiveToolCallID = nil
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

    private func promptContent(text: String, images: [Data]) -> [[String: Any]] {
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
        return content
    }

    /// 空闲发送：发送后先清空草稿并保留快照（失败恢复）。生成中走 sendWhileBusy。
    func send(_ rawText: String, images: [Data] = [], busyMode: BusyEnterMode? = nil) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        // 无模型时不发送、不写入假用户消息（UI 发送按钮也会 disabled；这里再做数据层保护）。
        guard (!text.isEmpty || !images.isEmpty), isReady, selectedModel != nil, let client, let sid = sessionId else { return }
        if isSending {
            sendWhileBusy(text: text, images: images, mode: busyMode ?? busyEnterMode, client: client, sid: sid)
            return
        }
        let draftKey = currentDraftKey
        let draftSnapshot = drafts[draftKey] ?? ChatDraft()
        if !draftSnapshot.isEmpty { clearDraft(for: draftKey) }
        messages.append(ChatMessage(role: .user, text: text, images: images))
        prepareProcessForNewSend()
        resetActivity()
        isSending = true; errorText = nil; pendingApproval = nil; liveAssistantId = nil
        let requestId = UUID().uuidString.lowercased()
        let content = promptContent(text: text, images: images)
        Task { [weak self] in
            guard let self else { return }
            do {
                let request: JSONObject = [
                    "requestId": requestId,
                    "sessionId": sid,
                    "mode": BusyEnterMode.queue.rawValue,
                    "content": content,
                    "clientTimeZone": TimeZone.current.identifier,
                ]
                let value = try await client.call("session/prompt", args: ["request": request]) as? JSONObject
                guard (value?["accepted"] as? Bool) == true else {
                    throw WebEngineError(message: "官方未确认接受本次发送")
                }
            } catch {
                self.isSending = false
                self.turnEndedAt = Date()
                self.lastTurnFailed = true
                self.errorText = error.localizedDescription
                self.restoreFailedDraft(draftSnapshot, for: draftKey)
            }
        }
    }

    /// 生成中发送：在官方回执 accepted=true 前保留草稿；不改变当前 isSending / 当前回复流 / 活动状态。
    /// 接受后进入待落位队列，等下一轮 turn/start 或 live user/message 才作为用户消息落位。
    private func sendWhileBusy(text: String, images: [Data], mode: BusyEnterMode, client: ChatTransport, sid: String) {
        guard !busySendInFlight else { return }
        busySendInFlight = true
        let draftKey = currentDraftKey
        let draftSnapshot = drafts[draftKey] ?? ChatDraft()
        let localImages: [ChatImageAttachment] = images.enumerated().map { index, data in
            let name = draftSnapshot.images.indices.contains(index) ? draftSnapshot.images[index].name : "photo-\(index + 1).jpg"
            return ChatImageAttachment.local(data: data, name: name)
        }
        let requestId = UUID().uuidString.lowercased()
        let content = promptContent(text: text, images: images)
        Task { [weak self] in
            guard let self else { return }
            defer { self.busySendInFlight = false }
            do {
                let request: JSONObject = [
                    "requestId": requestId,
                    "sessionId": sid,
                    "mode": mode.rawValue,
                    "content": content,
                    "clientTimeZone": TimeZone.current.identifier,
                ]
                let value = try await client.call("session/prompt", args: ["request": request]) as? JSONObject
                guard (value?["accepted"] as? Bool) == true else {
                    throw WebEngineError(message: "官方未确认接受本次发送")
                }
                self.consumeAcceptedDraft(draftSnapshot, for: draftKey)
                self.pendingBusySends.append(PendingBusySend(id: requestId,
                                                             sessionID: sid,
                                                             text: text,
                                                             images: localImages,
                                                             mode: mode,
                                                             createdAt: Date()))
                self.errorText = nil
            } catch {
                self.errorText = "发送失败：\(error.localizedDescription)"
                self.restoreFailedDraft(draftSnapshot, for: draftKey)
            }
        }
    }

    /// 接受回执后仅移除被确认发送的部分；保留等待回执期间用户新输入的文字/图片。
    private func consumeAcceptedDraft(_ snapshot: ChatDraft, for key: String) {
        guard var current = drafts[key] else { return }
        if current.text == snapshot.text {
            current.text = ""
        } else if !snapshot.text.isEmpty, current.text.hasPrefix(snapshot.text) {
            current.text = String(current.text.dropFirst(snapshot.text.count))
        }
        let sentImageIDs = Set(snapshot.images.map(\.id))
        current.images.removeAll { sentImageIDs.contains($0.id) }
        let sentFileIDs = Set(snapshot.files.map(\.id))
        current.files.removeAll { sentFileIDs.contains($0.id) }
        if current.isEmpty { drafts.removeValue(forKey: key) } else { drafts[key] = current }
    }

    /// 下一轮开始时把最早一条已接受的繁忙发送落位为用户消息（带本地图片数据）。
    @discardableResult
    private func materializePendingBusySend(for sid: String, sourceSeq: Int? = nil, turn: Int? = nil) -> Bool {
        guard let index = pendingBusySends.firstIndex(where: { $0.sessionID == sid }) else { return false }
        let item = pendingBusySends.remove(at: index)
        let message = ChatMessage(role: .user,
                                  text: item.text,
                                  imageAttachments: item.images,
                                  sourceSeq: sourceSeq,
                                  turn: turn ?? activeProcessTurn)
        messages.append(message)
        if let sourceSeq { historyMessageIDs[sourceSeq] = message.id }
        return true
    }

    // MARK: - 官方模型提供商管理（settings/update + credentials/set）

    /// 新增供应商时生成一次性的稳定身份；与显示名称无关，避免重名/大小写/空格/非 ASCII 归一化撞到已有 id 或 Keychain 引用。
    nonisolated static func newProviderIdentity() -> (id: String, keyRef: String) {
        let token = UUID().uuidString.lowercased()
        let compact = token.replacingOccurrences(of: "-", with: "").uppercased()
        return ("provider-\(token)", "PROVIDER_\(compact)_API_KEY")
    }

    /// 旧配置缺少 apiKeyEnv 时的回退引用：按 provider id 的 Unicode 标量编码，稳定且不会因显示名相同而共用 Key。
    nonisolated static func providerIdentity(from providerID: String) -> (id: String, keyRef: String) {
        let encoded = providerID.unicodeScalars.map { String(format: "%04X", $0.value) }.joined(separator: "_")
        let suffix = encoded.isEmpty ? "UNKNOWN" : encoded
        return (providerID, "PROVIDER_\(suffix)_API_KEY")
    }

    private static func providerKeyRef(of provider: JSONObject, id: String) -> String {
        if let raw = provider["apiKeyEnv"] as? String, !raw.isEmpty { return raw }
        return ConversationStore.providerIdentity(from: id).keyRef
    }

    nonisolated private static func storedOfficialDeepSeekKeyExists() -> Bool {
        let saved = KeychainStore.readProviderKey(ref: OfficialDeepSeekProvider.keyRef) ?? ""
        return !saved.isEmpty
    }

    /// DSH 官方内置 DeepSeek 不属于 llm-pi-ai 配置；只写官方凭据并刷新目录，不触碰任何自定义供应商。
    func saveOfficialDeepSeekKey(_ value: String) async throws {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw WebEngineError(message: "请输入 DeepSeek API Key")
        }
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        do {
            _ = try await client.call("credentials/set", args: [
                "ref": OfficialDeepSeekProvider.keyRef,
                "value": key,
            ])
        } catch {
            throw WebEngineError(message: "保存 DeepSeek API Key 到引擎失败：\(error.localizedDescription)")
        }

        do {
            try KeychainStore.saveProviderKey(key, ref: OfficialDeepSeekProvider.keyRef)
            hasOfficialDeepSeekKey = true
        } catch {
            refreshOfficialDeepSeekKeyState()
            // 官方凭据已经写入引擎，仍刷新目录；本机记忆失败只通过 hasOfficialDeepSeekKey 和错误提示表达。
            await refreshAfterProviderChange()
            throw WebEngineError(message: "引擎已保存但本机未记住 DeepSeek API Key（Keychain 保存失败：\(error.localizedDescription)）。请重新打开输入。")
        }

        await refreshAfterProviderChange()
    }

    private func providerSettingsSnapshot(_ client: ChatTransport) async throws -> ProviderSettingsSnapshot {
        let raw = try await client.call("settings/describe")
        guard let described = raw as? JSONObject,
              let namespaces = described["namespaces"] as? [JSONObject],
              let ns = namespaces.first(where: { $0["ns"] as? String == "llm-pi-ai" }),
              let value = ns["value"] as? JSONObject else {
            throw WebEngineError(message: "读取供应商设置失败：未找到模型供应商配置")
        }
        let providers: JSONObject
        if let rawProviders = value["providers"] {
            guard let dict = rawProviders as? JSONObject else {
                throw WebEngineError(message: "读取供应商设置失败：供应商列表格式异常")
            }
            providers = dict
        } else {
            providers = [:]
        }
        return ProviderSettingsSnapshot(providers: providers, revision: ns["revision"] as? Int, schema: ns["schema"])
    }

    func loadProviderConfigs() async -> [ProviderConfigDraft] {
        guard let client else { return [] }
        do {
            let snapshot = try await providerSettingsSnapshot(client)
            providerReasoningLevels = ProviderModelSchema.reasoningLevels(from: snapshot.schema)
            let providers = snapshot.providers
            var rows: [ProviderConfigDraft] = []
            for (id, raw) in providers {
                guard let p = raw as? JSONObject else { continue }
                let display = p["displayName"] as? String ?? id
                let api = p["api"] as? String ?? "openai-completions"
                let baseURL = p["baseURL"] as? String ?? ""
                let keyRef = ConversationStore.providerKeyRef(of: p, id: id)
                var models: [ModelConfigDraft] = []
                for m in p["models"] as? [JSONObject] ?? [] {
                    guard let mid = m["id"] as? String else { continue }
                    let rawName = (m["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let name = rawName.isEmpty ? mid : rawName
                    let input = m["input"] as? [String] ?? ["text"]
                    var reasoningEnabled = false
                    var efforts: [ReasoningEffortDraft] = []
                    if let map = m["reasoningEfforts"] as? JSONObject {
                        reasoningEnabled = true
                        let orderedKeys = ProviderModelSchema.orderedEffortKeys(Array(map.keys))
                        efforts = orderedKeys.map { level in
                            let rawWire = map[level]
                            let wire: String?
                            if level == "off" || rawWire is NSNull {
                                wire = nil
                            } else if let text = rawWire as? String {
                                wire = text
                            } else {
                                wire = nil
                            }
                            return ReasoningEffortDraft(level: level, apiValue: wire)
                        }
                    }
                    models.append(ModelConfigDraft(
                        id: mid, name: name,
                        includeText: input.contains("text"),
                        includeImage: input.contains("image"),
                        contextWindow: ModelCapacity.positiveInt(from: m["contextWindow"]),
                        maxTokens: ModelCapacity.positiveInt(from: m["maxTokens"]),
                        reasoningEnabled: reasoningEnabled,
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

    /// 通过官方 RPC `llm/discoverModels` 用当前表单草稿探测可用模型（不再走裸 GET /models）。
    /// `provider` 仅在编辑已有供应商时传入；新供应商用当前 baseURL/api/apiKey 探测。
    func discoverModels(provider: String? = nil,
                        baseURL: String,
                        api: String,
                        apiKey: String) async throws -> [DiscoveredModel] {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let trimmedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBaseURL.isEmpty else {
            throw WebEngineError(message: "请先填写 API 地址，再获取。")
        }
        let trimmedAPI = api.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        var request: JSONObject = [
            "baseURL": trimmedBaseURL,
            "api": trimmedAPI.isEmpty ? "openai-completions" : trimmedAPI,
        ]
        // 留空时不发空串：编辑已有供应商时让引擎按 provider 回退到电脑/引擎已存 Key（pi-ai: apiKey ?? stored.resolveApiKey()）。
        if !trimmedKey.isEmpty {
            request["apiKey"] = trimmedKey
        }
        if let trimmedProvider = provider?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedProvider.isEmpty {
            request["provider"] = trimmedProvider
        }
        let raw = try await client.call("llm/discoverModels",
                                        args: ["settingsNs": "llm-pi-ai", "request": request])
        guard let rows = raw as? [JSONObject] else {
            throw WebEngineError(message: "获取模型失败：服务端返回的模型列表格式异常。")
        }
        var seen = Set<String>()
        var models: [DiscoveredModel] = []
        for row in rows {
            guard let id = (row["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty, seen.insert(id).inserted else { continue }
            let rawName = (row["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (rawName?.isEmpty ?? true) ? nil : rawName
            let modalities: [String]?
            if let rawModalities = row["inputModalities"] as? [Any] {
                modalities = rawModalities
                    .compactMap { $0 as? String }
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    .filter { !$0.isEmpty }
            } else {
                modalities = nil
            }
            models.append(DiscoveredModel(id: id,
                                          name: name,
                                          contextWindow: ModelCapacity.positiveInt(from: row["contextWindow"]),
                                          maxTokens: ModelCapacity.positiveInt(from: row["maxTokens"]),
                                          inputModalities: modalities))
        }
        return models
    }

    func saveProviderConfig(_ draft: ProviderConfigDraft, apiKey: String?, isNew: Bool) async throws {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let id = draft.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyRef = draft.keyRef
        let displayName = draft.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseURL = draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !keyRef.isEmpty else {
            throw WebEngineError(message: "供应商标识无效，请关闭编辑页后重试")
        }
        guard !displayName.isEmpty, !baseURL.isEmpty else {
            throw WebEngineError(message: "请填写供应商名称与 Base URL")
        }
        guard !draft.models.isEmpty else { throw WebEngineError(message: "请先获取并勾选至少一个模型") }
        let submittedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if isNew && submittedKey.isEmpty {
            throw WebEngineError(message: "请输入 API Key（仅首次需要；保存后会记住）")
        }

        // 以最新服务端配置为基线，只合并当前这一项；绝不把编辑页打开时的旧列表整体写回。
        let before = try await providerSettingsSnapshot(client)
        let oldProvider: JSONObject
        if isNew {
            guard before.providers[id] == nil else {
                throw WebEngineError(message: "添加失败：供应商标识“\(id)”已存在，未覆盖任何已有配置。请关闭并刷新列表后重试。")
            }
            var keyRefInUse = false
            for (otherID, raw) in before.providers where otherID != id {
                guard let other = raw as? JSONObject else { continue }
                if ConversationStore.providerKeyRef(of: other, id: otherID) == keyRef {
                    keyRefInUse = true
                    break
                }
            }
            guard !keyRefInUse else {
                throw WebEngineError(message: "添加失败：API Key 标识与已有供应商冲突，未写入任何配置。请关闭后重试。")
            }
            oldProvider = [:]
        } else {
            guard let stored = before.providers[id] as? JSONObject else {
                throw WebEngineError(message: "保存失败：要编辑的供应商已不存在，未写入任何更改。请关闭并刷新列表后重试。")
            }
            guard ConversationStore.providerKeyRef(of: stored, id: id) == keyRef else {
                throw WebEngineError(message: "保存失败：该供应商的 API Key 标识已被其他操作修改，未覆盖服务端配置。请关闭并刷新列表后重试。")
            }
            oldProvider = stored
        }

        providerReasoningLevels = ProviderModelSchema.reasoningLevels(from: before.schema)
        let api = draft.api.trimmingCharacters(in: .whitespacesAndNewlines)
        let providerAPI = api.isEmpty ? "openai-completions" : api
        var oldModels: [String: JSONObject] = [:]
        for rawModel in oldProvider["models"] as? [JSONObject] ?? [] {
            if let mid = rawModel["id"] as? String { oldModels[mid] = rawModel }
        }
        var modelRows: [JSONObject] = []
        for (modelIndex, model) in draft.models.enumerated() {
            let mid = model.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !mid.isEmpty else { continue }
            let trimmedName = model.name.trimmingCharacters(in: .whitespacesAndNewlines)
            var input: [String] = []
            if model.includeText { input.append("text") }
            if model.includeImage { input.append("image") }
            if input.isEmpty { input = ["text"] }
            var row = oldModels[mid] ?? [:]
            row["id"] = mid
            row["name"] = trimmedName.isEmpty ? mid : trimmedName
            row["input"] = input
            if let contextWindow = model.contextWindow {
                guard contextWindow > 0 else {
                    throw WebEngineError(message: "模型 \(modelIndex + 1)（\(mid)）：上下文窗口必须是正数，例如 131072、256K 或 1M。")
                }
                row["contextWindow"] = contextWindow
            } else {
                row.removeValue(forKey: "contextWindow")
            }
            if let maxTokens = model.maxTokens {
                guard maxTokens > 0 else {
                    throw WebEngineError(message: "模型 \(modelIndex + 1)（\(mid)）：最大输出 token 数必须是正数，例如 8192、64K 或 1M。")
                }
                row["maxTokens"] = maxTokens
            } else {
                row.removeValue(forKey: "maxTokens")
            }
            if model.reasoningEnabled {
                if let validation = ModelProviderSupport.reasoningError(api: providerAPI,
                                                                         efforts: model.efforts,
                                                                         enabled: true) {
                    throw WebEngineError(message: "模型 \(modelIndex + 1)（\(mid)）：\(validation)")
                }
                var map: JSONObject = [:]
                for entry in model.efforts {
                    let level = entry.level.trimmingCharacters(in: .whitespacesAndNewlines)
                    if level == "off" {
                        map[level] = NSNull()
                    } else {
                        map[level] = (entry.apiValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                row["reasoningEfforts"] = map
            } else {
                // 显式 false 才能对内置 catalog 模型强制关闭推理（缺省会继承 catalog），并覆盖旧 map。
                row["reasoningEfforts"] = false
            }
            modelRows.append(row)
        }
        guard !modelRows.isEmpty else { throw WebEngineError(message: "请先获取并勾选至少一个模型") }
        var provider = oldProvider
        provider["displayName"] = displayName
        provider["apiKeyEnv"] = keyRef
        provider["api"] = providerAPI
        provider["baseURL"] = baseURL
        provider["models"] = modelRows

        var providersPatch: JSONObject = [:]
        providersPatch[id] = provider
        var updateArgs: JSONObject = ["ns": "llm-pi-ai", "patch": ["providers": providersPatch]]
        if let revision = before.revision { updateArgs["expectedRevision"] = revision }
        do {
            _ = try await client.call("settings/update", args: updateArgs)
        } catch {
            let detail = error.localizedDescription
            if detail.contains("changed since it was read") || detail.contains("settings/conflict") {
                throw WebEngineError(message: "保存失败：模型供应商设置已被其他操作修改，未覆盖服务端配置。请关闭并刷新列表后重试。")
            }
            throw WebEngineError(message: "保存模型供应商失败：\(detail)")
        }

        // 官方顺序：settings 写入成功后再写凭据；settings 失败不触碰旧 Key。
        if !submittedKey.isEmpty {
            do {
                _ = try await client.call("credentials/set", args: ["ref": keyRef, "value": submittedKey])
            } catch {
                let retryHint = isNew
                    ? "请关闭本页，从列表重新打开该供应商并输入 API Key 保存（服务端配置已保留）。"
                    : "请再次点保存重试写入 API Key。"
                throw WebEngineError(message: "设置已保存但 API Key 写入失败：\(error.localizedDescription)。\(retryHint)")
            }
        }

        let after: ProviderSettingsSnapshot
        do {
            after = try await providerSettingsSnapshot(client)
        } catch {
            throw WebEngineError(message: "保存请求已发送，但回读验证失败：\(error.localizedDescription)。请关闭并刷新列表确认后再操作，避免重复添加。")
        }
        guard let saved = after.providers[id] as? JSONObject,
              ConversationStore.providerKeyRef(of: saved, id: id) == keyRef,
              (saved["displayName"] as? String) == displayName,
              (saved["baseURL"] as? String) == baseURL else {
            throw WebEngineError(message: "保存后回读验证失败：服务端未返回与本次提交一致的供应商配置。请刷新列表核对后再重试。")
        }
        let missingOthers = before.providers.keys.filter { otherID in
            otherID != id && after.providers[otherID] == nil
        }
        guard missingOthers.isEmpty else {
            throw WebEngineError(message: "保存后回读验证失败：检测到原有供应商可能丢失，本次保存未确认成功。请刷新列表核对。")
        }
        await refreshAfterProviderChange()
    }

    /// 删除自定义供应商：先通过 settings/mutate 精确 unset 配置并回读确认，再清理未被其它供应商引用的凭据。
    /// 返回可选 warning（配置已删除但电脑端凭据清理失败）；官方 DeepSeek 禁止在此删除。
    @discardableResult
    func deleteProviderConfig(_ draft: ProviderConfigDraft) async throws -> String? {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let id = draft.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyRef = draft.keyRef.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !keyRef.isEmpty else {
            throw WebEngineError(message: "供应商标识无效，请刷新列表后重试")
        }
        guard id != OfficialDeepSeekProvider.id, keyRef != OfficialDeepSeekProvider.keyRef else {
            throw WebEngineError(message: "DeepSeek 官方供应商不可删除，请在官方卡片内管理 API Key。")
        }

        let before = try await providerSettingsSnapshot(client)
        guard let stored = before.providers[id] as? JSONObject else {
            throw WebEngineError(message: "要删除的供应商已不存在，请刷新后重试。")
        }
        guard ConversationStore.providerKeyRef(of: stored, id: id) == keyRef else {
            throw WebEngineError(message: "要删除的供应商标识已变化，请刷新后重试。")
        }

        var unsetOp: JSONObject = ["op": "unset", "path": ["providers", id]]
        var mutateArgs: JSONObject = [
            "ns": "llm-pi-ai",
            "ops": [unsetOp],
        ]
        if let revision = before.revision { mutateArgs["expectedRevision"] = revision }
        do {
            _ = try await client.call("settings/mutate", args: mutateArgs)
        } catch {
            let detail = error.localizedDescription
            if detail.contains("changed since it was read") || detail.contains("settings/conflict") {
                throw WebEngineError(message: "供应商设置已被其他操作修改，请刷新后重试。")
            }
            throw WebEngineError(message: "删除供应商失败：\(detail)")
        }

        let after: ProviderSettingsSnapshot
        do {
            after = try await providerSettingsSnapshot(client)
        } catch {
            throw WebEngineError(message: "删除请求已发送，但回读验证失败：\(error.localizedDescription)。请刷新列表确认后再操作。")
        }
        guard after.providers[id] == nil else {
            throw WebEngineError(message: "删除后回读验证失败：服务端仍存在该供应商，请刷新列表核对。")
        }
        let missingOthers = before.providers.keys.filter { otherID in
            otherID != id && after.providers[otherID] == nil
        }
        guard missingOthers.isEmpty else {
            throw WebEngineError(message: "删除后回读验证失败：检测到其他供应商意外丢失，请刷新列表核对。")
        }

        var warning: String?
        var keyRefStillUsed = false
        for (otherID, raw) in after.providers where otherID != id {
            guard let other = raw as? JSONObject else { continue }
            if ConversationStore.providerKeyRef(of: other, id: otherID) == keyRef {
                keyRefStillUsed = true
                break
            }
        }
        if !keyRefStillUsed {
            do {
                _ = try await client.call("credentials/unset", args: ["ref": keyRef])
            } catch {
                warning = "供应商配置已删除，但清理电脑上的 API Key 失败：\(error.localizedDescription)"
            }
            // 无论引擎凭据清理是否成功，本机 Keychain 副本都随已删供应商一起清理。
            KeychainStore.deleteProviderKey(ref: keyRef)
        }

        await refreshAfterProviderChange()
        return warning
    }

    // MARK: - 本机扩展：网页搜索与获取（仅影响本机 DSH）

    struct WebSearchSettings: Equatable {
        var webValues: JSONObject = [:]
        var pluginValues: JSONObject? = nil
        var pluginAvailable: Bool = false
        static let supportedEngineIDs: [String] = WebSearchEngineSpecs.defaultOrder
        static let engineKeyFields: [String: String] = WebSearchEngineSpecs.keyFieldsByEngine()

        var searchProvider: String? { stringValue(webValues["searchProvider"]) }
        var fetchProvider: String? { stringValue(webValues["fetchProvider"]) }
        var searxngURLs: String {
            guard let raw = stringValue(pluginValues?["searxngApiKey"]) else { return "" }
            return raw.split(whereSeparator: { $0.isNewline })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
        }
        var hasSearxngURLs: Bool { !searxngURLs.isEmpty }
        func isEngineConfigured(engine: String) -> Bool {
            guard Self.supportedEngineIDs.contains(engine) else { return false }
            if engine == "searxng" { return hasSearxngURLs }
            guard let field = Self.engineKeyFields[engine] else { return false }
            return stringValue(pluginValues?[field]) != nil
        }
        func hasKey(for engine: String) -> Bool { isEngineConfigured(engine: engine) }
        var configuredEngineIDs: [String] {
            return Self.supportedEngineIDs.filter { isEngineConfigured(engine: $0) }
        }
        var configuredEngineCount: Int { configuredEngineIDs.count }
        var providerOrder: [String] {
            guard let raw = pluginValues?["providerOrder"] as? [String] else {
                return WebSearchEngineSpecs.normalizedOrder(nil)
            }
            return WebSearchEngineSpecs.normalizedOrder(raw)
        }
        var enableFetch: Bool {
            guard let value = pluginValues?["enableFetch"] else { return true }
            if let bool = value as? Bool { return bool }
            if let number = value as? NSNumber { return number.boolValue }
            return true
        }

        private func stringValue(_ value: Any?) -> String? {
            guard let value else { return nil }
            if let text = value as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            return nil
        }

        static func == (lhs: WebSearchSettings, rhs: WebSearchSettings) -> Bool {
            return lhs.pluginAvailable == rhs.pluginAvailable
                && lhs.searchProvider == rhs.searchProvider
                && lhs.fetchProvider == rhs.fetchProvider
                && lhs.searxngURLs == rhs.searxngURLs
                && lhs.configuredEngineIDs == rhs.configuredEngineIDs
                && lhs.providerOrder == rhs.providerOrder
                && lhs.enableFetch == rhs.enableFetch
        }
    }

    struct WebSearchKeyTestResult: Identifiable, Equatable {
        let id = UUID()
        let key: String
        let ok: Bool
        let ms: Int?
        let results: Int?
        let error: String?
    }

    struct WebSearchKeyTestReport: Equatable {
        let engine: String
        let results: [WebSearchKeyTestResult]
    }

    private static let webSearchWebNamespace = "web"
    private static let webSearchFreeNamespace = "web-search-free"
    private static let webSearchTestRoute = "/api/web-search-free/test-keys"

    private struct WebSettingsSnapshot {
        let web: JSONObject
        let webRevision: Int?
        let free: JSONObject?
        let freeRevision: Int?
    }

    private func webSettingsSnapshot(_ client: ChatTransport) async throws -> WebSettingsSnapshot {
        let raw = try await client.call("settings/describe")
        guard let described = raw as? JSONObject,
              let namespaces = described["namespaces"] as? [JSONObject] else {
            throw WebEngineError(message: "读取网页搜索设置失败：响应格式异常")
        }
        var web: JSONObject = [:]
        var free: JSONObject? = nil
        var freeRevision: Int? = nil
        var webRevision: Int? = nil
        for ns in namespaces {
            guard let name = ns["ns"] as? String else { continue }
            let revision = (ns["revision"] as? NSNumber)?.intValue
            if name == Self.webSearchWebNamespace {
                if let value = ns["value"] as? JSONObject { web = value }
                webRevision = revision
            } else if name == Self.webSearchFreeNamespace {
                if let value = ns["value"] as? JSONObject {
                    free = value
                    freeRevision = revision
                } else {
                    free = [:]
                    freeRevision = revision
                }
            }
        }
        return WebSettingsSnapshot(web: web, webRevision: webRevision, free: free, freeRevision: freeRevision)
    }

    @discardableResult
    private func mutateWebSettings(_ client: ChatTransport,
                                   namespace: String,
                                   ops: [JSONObject],
                                   expectedRevision: Int?,
                                   label: String) async throws -> Int? {
        guard !ops.isEmpty else { return expectedRevision }
        var args: JSONObject = ["ns": namespace, "ops": ops]
        if let expectedRevision { args["expectedRevision"] = expectedRevision }
        do {
            _ = try await client.call("settings/mutate", args: args)
        } catch {
            let detail = error.localizedDescription
            if detail.contains("changed since it was read") || detail.contains("settings/conflict") {
                throw WebEngineError(message: "\(label)失败：设置已被其他操作修改，请刷新后重试。")
            }
            throw WebEngineError(message: "\(label)失败：\(detail)")
        }
        return expectedRevision
    }

    func loadWebSearchSettings() async -> WebSearchSettings {
        guard let client else { return WebSearchSettings() }
        do {
            let snapshot = try await webSettingsSnapshot(client)
            return WebSearchSettings(webValues: snapshot.web,
                                     pluginValues: snapshot.free,
                                     pluginAvailable: snapshot.free != nil)
        } catch {
            errorText = error.localizedDescription
            return WebSearchSettings()
        }
    }

    func saveWebProviders(searchProvider: String?, fetchProvider: String?) async throws {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let snapshot = try await webSettingsSnapshot(client)
        var ops: [JSONObject] = []
        if let searchProvider, snapshot.web["searchProvider"] as? String != searchProvider {
            ops.append(["op": "set", "path": ["searchProvider"], "value": searchProvider])
        }
        if let fetchProvider, snapshot.web["fetchProvider"] as? String != fetchProvider {
            ops.append(["op": "set", "path": ["fetchProvider"], "value": fetchProvider])
        }
        guard !ops.isEmpty else { return }
        try await mutateWebSettings(client,
                                    namespace: Self.webSearchWebNamespace,
                                    ops: ops,
                                    expectedRevision: snapshot.webRevision,
                                    label: "保存搜索与抓取通道")
    }

    func saveWebSearchFreeConfig(searxngURLs: String,
                                 apiKeys: [String: String],
                                 providerOrder: [String],
                                 enableFetch: Bool) async throws {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let snapshot = try await webSettingsSnapshot(client)
        guard snapshot.free != nil else {
            throw WebEngineError(message: "内置搜索插件未加载，请更新 App 后重试。")
        }
        let normalizedURLs = searxngURLs.split(whereSeparator: { $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let normalizedOrder = WebSearchEngineSpecs.normalizedOrder(providerOrder)
        var ops: [JSONObject] = [
            ["op": "set", "path": ["searxngApiKey"], "value": normalizedURLs],
            ["op": "set", "path": ["providerOrder"], "value": normalizedOrder],
            ["op": "set", "path": ["enableFetch"], "value": enableFetch],
        ]
        for engine in WebSearchEngineSpecs.defaultOrder where engine != "searxng" {
            guard let field = WebSearchEngineSpecs.keyField(for: engine),
                  let key = apiKeys[engine]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !key.isEmpty else { continue }
            ops.append(["op": "set", "path": [field], "value": key])
        }
        try await mutateWebSettings(client,
                                    namespace: Self.webSearchFreeNamespace,
                                    ops: ops,
                                    expectedRevision: snapshot.freeRevision,
                                    label: "保存自建搜索配置")
    }

    func clearWebSearchEngineKey(engine: String) async throws {
        guard engine != "searxng", let field = WebSearchEngineSpecs.keyField(for: engine) else {
            throw WebEngineError(message: "该引擎不支持清除 Key。")
        }
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let snapshot = try await webSettingsSnapshot(client)
        guard snapshot.free != nil else {
            throw WebEngineError(message: "内置搜索插件未加载，请更新 App 后重试。")
        }
        try await mutateWebSettings(client,
                                    namespace: Self.webSearchFreeNamespace,
                                    ops: [["op": "set", "path": [field], "value": ""]],
                                    expectedRevision: snapshot.freeRevision,
                                    label: "清除 \(WebSearchEngineSpecs.title(for: engine)) Key")
    }

    func testWebSearchKeys(engine: String, keys: [String]?) async throws -> WebSearchKeyTestReport {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        var body: JSONObject = ["engine": engine]
        if let keys { body["keys"] = keys }
        let raw: Any
        do {
            raw = try await client.rawRouteJSONObjectBare(path: Self.webSearchTestRoute,
                                                          method: "POST",
                                                          body: body,
                                                          timeout: 30)
        } catch let error as WebEngineError where error.statusCode == 404 {
            throw WebEngineError(message: "内置搜索插件未加载，请更新 App。")
        } catch {
            throw WebEngineError(message: "测试 \(WebSearchEngineSpecs.title(for: engine)) 失败：\(error.localizedDescription)")
        }
        guard let payload = raw as? JSONObject else {
            throw WebEngineError(message: "测试响应格式异常，请稍后重试。")
        }
        guard let rows = payload["results"] as? [JSONObject] else {
            throw WebEngineError(message: "测试响应缺少结果列表，请稍后重试。")
        }
        let results: [WebSearchKeyTestResult] = rows.map { row in
            WebSearchKeyTestResult(key: row["key"] as? String ?? "",
                                   ok: (row["ok"] as? Bool) ?? false,
                                   ms: (row["ms"] as? NSNumber)?.intValue,
                                   results: (row["results"] as? NSNumber)?.intValue,
                                   error: row["error"] as? String)
        }
        return WebSearchKeyTestReport(engine: (payload["engine"] as? String) ?? engine,
                                      results: results)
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
        guard let client, mux != nil else { return }
        errorText = nil
        do {
            let catalog = try await client.call("models/catalog") as? JSONObject ?? [:]
            parseCatalog(catalog)
            // 引擎连接仍然有效：无模型/无 Key 的配置变化不是连接失败，不得把 isReady 关掉。
            isReady = true
            if let choice = selectedModel {
                if sessionId != nil {
                    // 新配置出现模型且当前有会话：沿用原逻辑应用模型；绑定失败保留真实错误，但不影响引擎就绪态。
                    do {
                        try await applyModel(choice, effort: selectedEffort)
                    } catch {
                        errorText = error.localizedDescription
                    }
                } else if defaultWorkspaceId == nil {
                    // 无会话时仅刷新模型目录与默认工作区，不自动创建/复用空白会话或打开 follow。
                    let workdir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("harness-mobile/workspace", isDirectory: true).path
                    let workspace = await ensureDefaultWorkspace(client, path: workdir)
                    defaultWorkspaceId = workspace?.id
                }
            } else {
                // 仍无可用模型：保持已连接就绪并清空错误；不调用 applyModel、不伪造模型。
                errorText = nil
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    // MARK: - 空白会话复用与遗留重复 blank 清理（只增量；不改 send / 事件解析 / 已有 RPC 语义）

    /// 路径比较用的规范化：standardize + 解析符号链接（iOS 上 /var 与 /private/var 等别名统一），再去掉末尾斜杠。
    nonisolated static func normalizedSessionPath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var value = (trimmed as NSString).standardizingPath
        let resolved = URL(fileURLWithPath: value).resolvingSymlinksInPath().path
        if !resolved.isEmpty { value = resolved }
        while value.count > 1, value.hasSuffix("/") { value.removeLast() }
        return value
    }

    /// 重新读取工作区视图（官方 workspace/create 对同一路径幂等，返回最新 sessionIds）并合并进 workspaces。
    /// 用于在复用空白 / 清理前拿到准确的官方 workspace.sessionIds（session/list 项本身不带 workspaceId）。
    private func refreshWorkspaceView(_ client: ChatTransport, path: String) async -> WorkspaceRow? {
        guard !path.isEmpty else { return nil }
        guard let raw = try? await client.call("workspace/create", args: ["request": ["path": path]]),
              let value = raw as? JSONObject,
              let view = value["workspace"] as? JSONObject,
              let row = parseWorkspace(view) else { return nil }
        if let index = workspaces.firstIndex(where: { $0.id == row.id }) { workspaces[index] = row }
        else { workspaces.append(row) }
        return row
    }

    /// 会话是否属于目标工作区：优先官方 workspace.sessionIds，其次会话 cwd 与工作区路径一致。
    private func sessionBelongsToWorkspace(_ row: SessionRow, workspace: WorkspaceRow) -> Bool {
        if workspace.sessionIds.contains(row.id) { return true }
        let target = ConversationStore.normalizedSessionPath(workspace.path)
        guard !target.isEmpty, let cwd = row.cwd else { return false }
        return ConversationStore.normalizedSessionPath(cwd) == target
    }

    /// 新鲜读取官方 session/list 并同步到 sessions（创建前拿最新 blank 标记 / 清理前核对）。
    /// 失败返回 nil：不覆盖现有 sessions、不写 errorText，由调用方决定安全回退。
    private func fetchFreshSessionRows(_ client: ChatTransport) async -> [SessionRow]? {
        do {
            let args: JSONObject = ["_request": [:]]
            guard let value = try await client.call("session/list", args: args) as? JSONObject else { return nil }
            var rows: [SessionRow] = []
            for item in value["items"] as? [JSONObject] ?? [] {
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
            return rows
        } catch {
            return nil
        }
    }

    /// 创建或复用空白会话（setUp / startNewSession / refreshAfterProviderChange 共用）：
    /// 1. 先 fresh session/list 拿最新 blank 标记（已发过消息的会话不能靠陈旧数组判断）；
    /// 2. 目标工作区：显式 requestedWorkspace 优先；否则若当前会话仍为 blank，沿用它所属工作区（切预设 / 新建复用当前空白）；
    ///    否则回退默认工作区；
    /// 3. 候选 = blank、未归档、未运行、属于目标工作区（workspace.sessionIds 优先，其次 cwd 匹配）；
    ///    按「工作区成员优先 → 当前空白优先 → updatedAt 新优先」选择一个，把其 id 放入 request.sessionId；
    /// 4. 官方对可复用空白返回同一 id（允许同时更新 agentPreset），不可复用时返回新 id；返回最终 sid。
    /// 若 session/list 刷新失败，则本次不传 sessionId（安全回退为新铸一个），避免基于陈旧 blank 标记误复用。
    private func createOrReuseBlankSession(client: ChatTransport,
                                           requestedWorkspace: WorkspaceRow?,
                                           workdir: String,
                                           agentPreset: String) async throws -> String {
        let freshRows = await fetchFreshSessionRows(client)
        let rows = freshRows ?? []
        let currentRow = rows.first(where: { $0.id == sessionId })
        let currentBlankWorkspace: WorkspaceRow? = {
            guard let currentRow, currentRow.blank else { return nil }
            if let byMember = workspaces.first(where: { $0.sessionIds.contains(currentRow.id) }) { return byMember }
            let cwd = ConversationStore.normalizedSessionPath(currentRow.cwd ?? "")
            guard !cwd.isEmpty else { return nil }
            return workspaces.first(where: { ConversationStore.normalizedSessionPath($0.path) == cwd })
        }()
        let defaultWorkspace = workspaces.first(where: { $0.id == defaultWorkspaceId }) ?? workspaces.first
        var targetWorkspace = requestedWorkspace ?? currentBlankWorkspace ?? defaultWorkspace
        if let target = targetWorkspace, !target.path.isEmpty,
           let refreshed = await refreshWorkspaceView(client, path: target.path) {
            targetWorkspace = refreshed
        }

        var reusableID: String?
        if freshRows != nil {
            let archived = archivedSessionIDs
            let members = Set(targetWorkspace?.sessionIds ?? [])
            let candidates = rows.filter { row in
                guard row.blank, !row.running, !archived.contains(row.id), !excludedBlankSessionIDs.contains(row.id) else { return false }
                if let targetWorkspace { return sessionBelongsToWorkspace(row, workspace: targetWorkspace) }
                // 没有任何工作区记录（cwd fallback）：只复用 cwd 与本次 workdir 一致的空白。
                // 远程 transport 没有本地默认 workdir 时为空，避免误匹配空路径。
                guard !workdir.isEmpty, let cwd = row.cwd else { return false }
                return ConversationStore.normalizedSessionPath(cwd) == ConversationStore.normalizedSessionPath(workdir)
            }
            reusableID = candidates.sorted { a, b in
                let aMember = members.contains(a.id)
                let bMember = members.contains(b.id)
                if aMember != bMember { return aMember }
                let aCurrent = a.id == sessionId
                let bCurrent = b.id == sessionId
                if aCurrent != bCurrent { return aCurrent }
                return a.updatedAt > b.updatedAt
            }.first?.id
        }

        var request: JSONObject = ["agentPreset": agentPreset]
        if let targetWorkspace { request["workspaceId"] = targetWorkspace.id }
        else { request["cwd"] = workdir }
        if let reusableID { request["sessionId"] = reusableID }
        let created = try await client.call("session/create", args: ["request": request]) as? JSONObject
        guard let sid = created?["sessionId"] as? String, !sid.isEmpty else {
            throw WebEngineError(message: "官方会话创建失败")
        }
        return sid
    }

    /// 启动加载后的 best-effort 清理：只归档本 App 默认工作区内多余的历史 blank。
    /// 保留一个：优先当前 blank，否则 updatedAt 最新的；绝不归档非 blank / 运行中 / 其他工作区 / 当前会话。
    /// 读取或归档失败都静默跳过（不阻塞启动、不写 errorText），只有成功的会话才计入 archivedSessionIDs。
    private func cleanupDuplicateBlankSessions() async {
        guard !didRunBlankCleanup, let client else { return }
        didRunBlankCleanup = true
        guard var workspace = workspaces.first(where: { $0.id == defaultWorkspaceId })
            ?? workspaces.first(where: { $0.id == workspaceForNewSession }) else { return }
        if !workspace.path.isEmpty, let refreshed = await refreshWorkspaceView(client, path: workspace.path) {
            workspace = refreshed
        }
        guard let freshRows = await fetchFreshSessionRows(client) else { return }
        let archivedBefore = archivedSessionIDs
        let blanks = freshRows.filter { row in
            row.blank && !row.running && !archivedBefore.contains(row.id)
                && !excludedBlankSessionIDs.contains(row.id)
                && sessionBelongsToWorkspace(row, workspace: workspace)
        }
        guard blanks.count > 1 else { return }
        let keeper: SessionRow
        if let current = blanks.first(where: { $0.id == sessionId }) {
            keeper = current
        } else {
            keeper = blanks.max(by: { $0.updatedAt < $1.updatedAt }) ?? blanks[0]
        }
        let targets = blanks.filter { $0.id != keeper.id }
        var archivedNow = archivedBefore
        var archivedIDs: [String] = []
        for row in targets {
            // 任何时刻都不归档当前会话（清理等待期间用户可能已切到某个旧 blank）。
            if row.id == sessionId { continue }
            do {
                let value = try await client.call("workspace/archiveSession", args: ["request": ["sessionId": row.id]]) as? JSONObject
                if let archived = value?["archivedSessionIds"] as? [String] {
                    archivedNow = Set(archived)
                } else {
                    archivedNow.insert(row.id)
                }
                archivedIDs.append(row.id)
            } catch {
                // best-effort：单条归档失败忽略，不影响其余与聊天。
                continue
            }
        }
        guard !archivedIDs.isEmpty else { return }
        archivedSessionIDs = archivedNow
        for archivedID in archivedIDs { clearDraft(for: archivedID) }
        let removed = Set(archivedIDs)
        sessions.removeAll { removed.contains($0.id) }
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
        _ = await reloadSessionsForDrawer()
    }

    /// 抽屉刷新专用：只有 `session/list` 成功解析才返回 true，供缓存首帧提交判断。
    @discardableResult
    func reloadSessionsForDrawer() async -> Bool {
        guard let client else { return false }
        do {
            let args: JSONObject = ["_request": [:]]
            let value = try await client.call("session/list", args: args) as? JSONObject
            guard let items = value?["items"] as? [JSONObject] else { return false }
            var rows: [SessionRow] = []
            for item in items {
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
            return true
        } catch {
            errorText = error.localizedDescription
            return false
        }
    }

    func startNewSession(in workspace: WorkspaceRow? = nil) async {
        guard let client, let mux, let choice = selectedModel, !isSending else { return }
        errorText = nil
        do {
            followTask?.cancel()
            let workdir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("harness-mobile/workspace", isDirectory: true).path
            // 显式指定工作区时以它为目标；否则由 helper 优先复用当前空白会话（含切预设场景），
            // 当前不是空白时回退到默认工作区。已有空白会话时不会再多铸一行。
            let sid = try await createOrReuseBlankSession(client: client,
                                                          requestedWorkspace: workspace,
                                                          workdir: workdir,
                                                          agentPreset: selectedPreset)
            if let workspace {
                // 显式选择工作区后同步 defaultWorkspaceId，让空态胶囊标题与 ✓ 立即更新。
                defaultWorkspaceId = workspace.id
            }
            resetHistoryState()
            sessionId = sid; messages = []; toolCalls = [:]; liveAssistantId = nil; pendingApproval = nil; currentTitle = "新会话"
            pendingBusySends.removeAll()
            activityItems = []; activityIndexByCallId = [:]; reasoningIndex = nil; turnStartedAt = nil; turnEndedAt = nil; lastTurnFailed = false
            resetSessionStats()
            slashCommands = []
            try await applyModel(choice, effort: selectedEffort)
            try await openFollow(mux, sessionId: sid)
            isReady = true
            await loadSessions()
            await refreshSlashCommands()
        } catch { errorText = error.localizedDescription }
    }

    func switchSession(_ id: String) async {
        guard let client, let mux, id != sessionId, !isSending else { return }
        errorText = nil
        followTask?.cancel()
        resetHistoryState()
        sessionId = id; messages = []; toolCalls = [:]; liveAssistantId = nil; pendingApproval = nil
        pendingBusySends.removeAll()
        activityItems = []; activityIndexByCallId = [:]; reasoningIndex = nil; turnStartedAt = nil; turnEndedAt = nil; lastTurnFailed = false
        resetSessionStats()
        slashCommands = []
        currentTitle = sessions.first(where: { $0.id == id })?.title ?? "新会话"
        do {
            if let choice = selectedModel { try await applyModel(choice, effort: selectedEffort) }
            try await openFollow(mux, sessionId: id)
            isReady = true
            await refreshSlashCommands()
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
            // 归档会话（无论是否当前）对应草稿一并清理。
            clearDraft(for: id)
            pendingBusySends.removeAll { $0.sessionID == id }
            if sessionId == id {
                // 当前会话归档后回到空白新会话状态
                resetHistoryState()
                errorText = nil
                sessionId = nil; messages = []; currentTitle = "新会话"; isReady = false
                activityItems = []; activityIndexByCallId = [:]; reasoningIndex = nil; turnStartedAt = nil; turnEndedAt = nil; lastTurnFailed = false
                resetSessionStats()
                slashCommands = []
                followTask?.cancel()
            }
            await loadSessions()
        } catch { errorText = error.localizedDescription }
    }

    // MARK: - 会话删除（后端 session-delete 插件：普通 HTTP 路由，非 client-request envelope）

    private static let sessionDeletePingPath = "/api/dsh-session-delete-api/ping"
    private static let sessionDeleteApplyPath = "/api/dsh-session-delete-api/apply"
    private static let sessionDeleteListPath = "/api/dsh-session-delete-api/list"
    private static let sessionDeleteArchiveListPath = "/api/dsh-session-delete-api/archive-list"

    /// 探测删除插件：GET ping 必须返回 pong；404/异常均给出中文「删除插件暂不可用」，绝不继续调用 apply。
    private func ensureSessionDeleteAvailable(_ client: ChatTransport) async throws {
        guard client.supportsSessionDelete else {
            throw WebEngineError(message: "删除插件暂不可用（此连接不支持 session-delete）", statusCode: 404, code: "plugin-unavailable")
        }
        do {
            let value = try await client.rawRouteJSON(path: Self.sessionDeletePingPath, method: "GET", timeout: 8)
            guard let pong = value as? String, pong == "pong" else {
                throw WebEngineError(message: "删除插件暂不可用：ping 响应异常")
            }
        } catch let error as WebEngineError {
            if error.statusCode == 404 || error.code == "not-found" {
                throw WebEngineError(message: "删除插件暂不可用（后端未加载 session-delete）", statusCode: 404, code: "plugin-unavailable")
            }
            throw WebEngineError(message: "删除插件暂不可用：\(error.localizedDescription)", statusCode: error.statusCode, code: error.code)
        } catch {
            throw WebEngineError(message: "删除插件暂不可用：\(error.localizedDescription)")
        }
    }

    private func parseSessionDeleteReceipts(_ raw: Any) -> [SessionDeleteReceipt] {
        var items: [JSONObject] = []
        if let list = raw as? [JSONObject] { items = list }
        else if let single = raw as? JSONObject { items = [single] }
        return items.map { item in
            let rawValue = item["value"]
            let value = rawValue as? JSONObject
            let error = item["error"] as? JSONObject
            return SessionDeleteReceipt(id: item["id"] as? String ?? "",
                                        action: item["action"] as? String ?? "",
                                        ok: (item["ok"] as? Bool) ?? false,
                                        value: value,
                                        rawValue: rawValue,
                                        errorCode: (error?["code"] as? String) ?? (item["code"] as? String),
                                        errorMessage: (error?["message"] as? String) ?? (item["message"] as? String))
        }
    }

    /// 把插件/路由错误翻译为中文，保留关键信息（sessiondelete/live → 先停止；not-found 等）。
    private func friendlySessionDeleteError(code: String?, message: String?, action: String) -> String {
        let raw = (message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerCode = (code ?? "").lowercased()
        let lowerMessage = raw.lowercased()
        let isLive = lowerCode.contains("live") || lowerCode.contains("running") || lowerCode.contains("busy")
            || lowerMessage.contains("sessiondelete/live") || lowerMessage.contains("is running") || lowerMessage.contains("currently running")
        if isLive {
            let verb: String
            switch action {
            case "restore": verb = "恢复"
            case "unarchive": verb = "取消归档"
            default: verb = "删除"
            }
            return "该会话正在运行，请先停止后再\(verb)。\(raw.isEmpty ? "" : "（\(raw)）")"
        }
        let isMissing = lowerCode.contains("not-found") || lowerCode.contains("notfound") || lowerCode.contains("missing")
            || lowerMessage.contains("not found") || lowerMessage.contains("no such")
        if isMissing {
            return "会话不存在或已被移走（可能已被删除），请刷新会话列表。\(raw.isEmpty ? "" : "（\(raw)）")"
        }
        let actionName: String
        switch action {
        case "purge": actionName = "彻底删除失败"
        case "restore": actionName = "恢复失败"
        case "unarchive": actionName = "取消归档失败"
        case "delete": actionName = "移入回收站失败"
        default: actionName = "操作失败"
        }
        if !raw.isEmpty {
            if let code, !code.isEmpty { return "\(actionName)：\(raw)（\(code)）" }
            return "\(actionName)：\(raw)"
        }
        if let code, !code.isEmpty { return "\(actionName)：\(code)" }
        return "\(actionName)，请稍后重试"
    }

    private func mappedSessionDeleteEngineError(_ error: WebEngineError, action: String) -> WebEngineError {
        if error.statusCode == 404 || error.code == "not-found" || error.code == "plugin-unavailable" {
            return WebEngineError(message: "删除插件暂不可用（后端未加载 session-delete）", statusCode: 404, code: "plugin-unavailable")
        }
        let alreadyFriendly = error.message.hasPrefix("删除插件暂不可用")
            || error.message.hasPrefix("移入回收站失败")
            || error.message.hasPrefix("彻底删除失败")
            || error.message.hasPrefix("恢复失败")
            || error.message.hasPrefix("取消归档失败")
            || error.message.hasPrefix("该会话正在运行")
            || error.message.hasPrefix("会话不存在或已被移走")
        if alreadyFriendly { return error }
        return WebEngineError(message: friendlySessionDeleteError(code: error.code, message: error.localizedDescription, action: action),
                              statusCode: error.statusCode,
                              code: error.code)
    }

    /// 删除当前会话前先脱离活动状态（取消 follow、清 sessionId/messages 等），
    /// 防止 task-8 的 createOrReuseBlankSession 把即将被删除的 id 当作可复用 blank。
    private func detachActiveSessionForDelete() -> (id: String, title: String)? {
        guard let id = sessionId else { return nil }
        let previousTitle = currentTitle
        errorText = nil
        followTask?.cancel()
        followTask = nil
        resetHistoryState()
        pendingBusySends.removeAll { $0.sessionID == id }
        statsRefreshTask?.cancel()
        statsRefreshTask = nil
        sessionId = nil
        messages = []
        toolCalls = [:]
        liveAssistantId = nil
        pendingApproval = nil
        currentTitle = "新会话"
        isReady = false
        activityItems = []
        activityIndexByCallId = [:]
        reasoningIndex = nil
        turnStartedAt = nil
        turnEndedAt = nil
        lastTurnFailed = false
        resetSessionStats()
        slashCommands = []
        return (id, previousTitle)
    }

    /// 删除失败（如插件拒绝运行中的会话）时恢复被脱离的当前会话：重新打开 follow 拉回历史快照与投影。
    private func restoreActiveSessionAfterFailedDelete(id: String, title: String) async {
        guard let client, let mux else { return }
        errorText = nil
        followTask?.cancel()
        followTask = nil
        sessionId = id
        currentTitle = title
        messages = []
        toolCalls = [:]
        liveAssistantId = nil
        pendingApproval = nil
        activityItems = []
        activityIndexByCallId = [:]
        reasoningIndex = nil
        turnStartedAt = nil
        turnEndedAt = nil
        lastTurnFailed = false
        resetSessionStats()
        slashCommands = []
        do {
            if let choice = selectedModel { try await applyModel(choice, effort: selectedEffort) }
            try await openFollow(mux, sessionId: id)
            isReady = true
        } catch {
            errorText = error.localizedDescription
        }
        await loadSessions()
        await refreshSlashCommands()
    }

    /// 把会话（含其子会话组）移入本机回收站，可恢复。成功后从本地列表/工作区移除。
    /// 当前会话：先从活动状态脱离（失败会恢复原会话）；成功后只恢复引擎就绪态并刷新列表，不自动新建空白会话。
    /// 失败（插件不可用 / 运行中 sessiondelete/live / 回执失败）一律 throw 中文错误，不把失败当成功、不误删本地行。
    func moveSessionToTrash(id: String) async throws -> SessionTrashOutcome {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let isCurrent = id == sessionId
        if isCurrent, isSending {
            throw WebEngineError(message: "当前会话正在生成，请先停止后再删除。")
        }
        let fallbackTitle = sessions.first(where: { $0.id == id })?.title ?? (isCurrent ? currentTitle : "会话")
        try await ensureSessionDeleteAvailable(client)

        var detached: (id: String, title: String)?
        if isCurrent {
            detached = detachActiveSessionForDelete()
        }

        var parsedReceipt: SessionDeleteReceipt?
        do {
            let raw = try await client.rawRouteJSON(path: Self.sessionDeleteApplyPath,
                                                    method: "POST",
                                                    body: ["action": "delete", "ids": [id]],
                                                    timeout: 25)
            let receipts = parseSessionDeleteReceipts(raw)
            guard let receipt = receipts.first(where: { $0.id == id }) ?? receipts.first else {
                throw WebEngineError(message: "移入回收站失败：接口未返回操作回执", code: "empty-receipt")
            }
            guard receipt.ok, receipt.action == "delete",
                  let entryID = receipt.value?["id"] as? String, !entryID.isEmpty else {
                throw WebEngineError(message: friendlySessionDeleteError(code: receipt.errorCode, message: receipt.errorMessage, action: "delete"),
                                     code: receipt.errorCode)
            }
            parsedReceipt = receipt
        } catch {
            if let detached {
                await restoreActiveSessionAfterFailedDelete(id: detached.id, title: detached.title)
            }
            if let engineError = error as? WebEngineError {
                throw mappedSessionDeleteEngineError(engineError, action: "delete")
            }
            throw WebEngineError(message: "移入回收站失败：\(error.localizedDescription)")
        }

        guard let receipt = parsedReceipt, let trashEntryID = receipt.value?["id"] as? String, !trashEntryID.isEmpty else {
            if let detached {
                await restoreActiveSessionAfterFailedDelete(id: detached.id, title: detached.title)
            }
            throw WebEngineError(message: "移入回收站失败：接口未返回回收站条目 id", code: "empty-receipt")
        }

        // 只有确认回执 ok 后才更新本地状态；排除集防止 helper 在本进程内再次复用该 id。
        excludedBlankSessionIDs.insert(id)
        clearDraft(for: id)
        pendingBusySends.removeAll { $0.sessionID == id }
        sessions.removeAll { $0.id == id }
        pinnedSessionIDs.removeAll { $0 == id }
        archivedSessionIDs.remove(id)
        workspaces = workspaces.map { row in
            guard row.sessionIds.contains(id) else { return row }
            return WorkspaceRow(id: row.id,
                                title: row.title,
                                path: row.path,
                                sessionIds: row.sessionIds.filter { $0 != id })
        }

        var resolvedTitle = fallbackTitle
        if let rawTitle = receipt.value?["title"] as? String {
            let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { resolvedTitle = trimmed }
        }
        let sizeBytes = (receipt.value?["sizeBytes"] as? NSNumber)?.intValue

        if isCurrent {
            // 当前会话已成功移入回收站：客户端/Mux 仍在线，仅无活动会话；不擅自新建，由用户显式点「新会话」。
            isReady = true
            await loadSessions()
        } else {
            await loadSessions()
        }
        return SessionTrashOutcome(sessionID: id, trashEntryID: trashEntryID, title: resolvedTitle, sizeBytes: sizeBytes)
    }

    /// 彻底清除回收站条目（不可恢复，调用方必须先做二次确认）。成功后条目 id 对应的会话已永久移除。
    func purgeSession(trashEntryID: String) async throws -> SessionPurgeOutcome {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let entryID = trashEntryID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entryID.isEmpty else { throw WebEngineError(message: "回收站条目无效") }
        try await ensureSessionDeleteAvailable(client)
        do {
            let raw = try await client.rawRouteJSON(path: Self.sessionDeleteApplyPath,
                                                    method: "POST",
                                                    body: ["action": "purge", "ids": [entryID]],
                                                    timeout: 30)
            let receipts = parseSessionDeleteReceipts(raw)
            guard let receipt = receipts.first(where: { $0.id == entryID }) ?? receipts.first else {
                throw WebEngineError(message: "彻底删除失败：接口未返回操作回执", code: "empty-receipt")
            }
            guard receipt.ok, receipt.action == "purge" else {
                throw WebEngineError(message: friendlySessionDeleteError(code: receipt.errorCode, message: receipt.errorMessage, action: "purge"),
                                     code: receipt.errorCode)
            }
            let removed = (receipt.value?["removed"] as? NSNumber)?.intValue
            let freed = (receipt.value?["freedBytes"] as? NSNumber)?.intValue
            return SessionPurgeOutcome(trashEntryID: entryID, removedCount: removed, freedBytes: freed)
        } catch {
            if let engineError = error as? WebEngineError {
                throw mappedSessionDeleteEngineError(engineError, action: "purge")
            }
            throw WebEngineError(message: "彻底删除失败：\(error.localizedDescription)")
        }
    }

    /// 彻底删除会话：先移入回收站拿 trashEntryId，再 purge。仅 UI 完成二次确认后调用。
    /// 移入阶段失败 → throw（原会话保持/恢复）；移入成功但 purge 失败 → 返回 purged=false + purgeErrorMessage（不谎报成功）。
    func deleteSessionPermanently(id: String) async throws -> SessionDeleteOutcome {
        let trashed = try await moveSessionToTrash(id: id)
        do {
            let purged = try await purgeSession(trashEntryID: trashed.trashEntryID)
            return SessionDeleteOutcome(sessionID: id,
                                        trashEntryID: trashed.trashEntryID,
                                        purged: true,
                                        freedBytes: purged.freedBytes,
                                        removedCount: purged.removedCount,
                                        purgeErrorMessage: nil)
        } catch {
            let message = (error as? WebEngineError)?.message ?? error.localizedDescription
            return SessionDeleteOutcome(sessionID: id,
                                        trashEntryID: trashed.trashEntryID,
                                        purged: false,
                                        freedBytes: nil,
                                        removedCount: nil,
                                        purgeErrorMessage: message)
        }
    }

    // MARK: - 回收站与归档管理（GET /list、GET /archive-list、apply restore/unarchive）

    private func mappedListEngineError(_ error: WebEngineError, label: String) -> WebEngineError {
        if error.statusCode == 404 || error.code == "not-found" || error.code == "plugin-unavailable"
            || error.message.hasPrefix("删除插件暂不可用") {
            return mappedSessionDeleteEngineError(error, action: "list")
        }
        return WebEngineError(message: "\(label)：\(error.localizedDescription)", statusCode: error.statusCode, code: error.code)
    }

    private func parseTrashRow(_ item: JSONObject) -> TrashSessionRow? {
        let rawID = (item["id"] as? String) ?? (item["trashEntryId"] as? String) ?? ""
        let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return nil }
        let rawSession = (item["sessionId"] as? String) ?? ""
        let sessionID = rawSession.trimmingCharacters(in: .whitespacesAndNewlines)
        let workspaceRaw = (item["workspaceId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return TrashSessionRow(
            id: id,
            sessionID: sessionID.isEmpty ? id : sessionID,
            projectDir: (item["projectDir"] as? String) ?? "",
            workspaceID: workspaceRaw.isEmpty ? nil : workspaceRaw,
            wasArchived: (item["wasArchived"] as? Bool) ?? false,
            deletedAt: (item["deletedAt"] as? NSNumber)?.doubleValue,
            title: (item["title"] as? String) ?? "",
            sizeBytes: (item["sizeBytes"] as? NSNumber)?.intValue,
            groupBytes: (item["groupBytes"] as? NSNumber)?.intValue,
            subagentCount: (item["subagentCount"] as? NSNumber)?.intValue,
            strandedSubagents: (item["strandedSubagents"] as? NSNumber)?.intValue,
            workspaceMissing: (item["workspaceMissing"] as? Bool) ?? false
        )
    }

    private func parseArchivedRow(_ item: JSONObject) -> ArchivedSessionRow? {
        let sid = ((item["sessionId"] as? String) ?? (item["id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { return nil }
        let rawLabel = (item["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ArchivedSessionRow(
            sessionID: sid,
            projectDir: (item["projectDir"] as? String) ?? "",
            title: (item["title"] as? String) ?? "",
            label: rawLabel.isEmpty ? nil : rawLabel,
            updatedAt: (item["updatedAt"] as? NSNumber)?.doubleValue,
            updatedAtSource: item["updatedAtSource"] as? String,
            sizeBytes: (item["sizeBytes"] as? NSNumber)?.intValue,
            subagent: (item["subagent"] as? Bool) ?? false,
            projectRank: (item["projectRank"] as? NSNumber)?.intValue,
            cold: (item["cold"] as? Bool) ?? false
        )
    }

    /// GET /list → 回收站条目数组。`id` 即 trashEntryId。
    func listTrashedSessions() async throws -> [TrashSessionRow] {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        try await ensureSessionDeleteAvailable(client)
        do {
            let raw = try await client.rawRouteJSON(path: Self.sessionDeleteListPath, method: "GET", timeout: 15)
            var items: [JSONObject] = []
            if raw is NSNull {
                items = []
            } else if let list = raw as? [JSONObject] {
                items = list
            } else if let object = raw as? JSONObject {
                if let list = object["items"] as? [JSONObject] { items = list }
                else if let list = object["rows"] as? [JSONObject] { items = list }
                else { throw WebEngineError(message: "读取回收站失败：返回格式异常") }
            } else {
                throw WebEngineError(message: "读取回收站失败：返回格式异常")
            }
            return items.compactMap { parseTrashRow($0) }
        } catch let error as WebEngineError {
            if error.message.hasPrefix("读取回收站失败") { throw error }
            throw mappedListEngineError(error, label: "读取回收站失败")
        } catch {
            throw WebEngineError(message: "读取回收站失败：\(error.localizedDescription)")
        }
    }

    /// GET /archive-list → 规范为 `value:{available, rows, totalBytes, missingSizeCount}`；容错 value 直接为数组，
    /// 以及 available=false 的降级态（rows 为空）。
    func listArchivedSessions() async throws -> ArchivedSessionsPayload {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        try await ensureSessionDeleteAvailable(client)
        do {
            let raw = try await client.rawRouteJSON(path: Self.sessionDeleteArchiveListPath, method: "GET", timeout: 20)
            var payload: ArchivedSessionsPayload?
            if raw is NSNull {
                payload = ArchivedSessionsPayload(available: true, rows: [], totalBytes: nil, missingSizeCount: nil)
            } else if let list = raw as? [JSONObject] {
                // 容错：万一旧版/兼容层直接返回数组。
                payload = ArchivedSessionsPayload(available: true,
                                                   rows: list.compactMap { parseArchivedRow($0) },
                                                   totalBytes: nil,
                                                   missingSizeCount: nil)
            } else if let object = raw as? JSONObject {
                let available = (object["available"] as? Bool) ?? true
                let rowObjects = (object["rows"] as? [JSONObject]) ?? (object["items"] as? [JSONObject]) ?? []
                payload = ArchivedSessionsPayload(
                    available: available,
                    rows: available ? rowObjects.compactMap { parseArchivedRow($0) } : [],
                    totalBytes: (object["totalBytes"] as? NSNumber)?.intValue,
                    missingSizeCount: (object["missingSizeCount"] as? NSNumber)?.intValue
                )
            }
            guard let payload else { throw WebEngineError(message: "读取归档列表失败：返回格式异常") }
            return payload
        } catch let error as WebEngineError {
            if error.message.hasPrefix("读取归档列表失败") { throw error }
            throw mappedListEngineError(error, label: "读取归档列表失败")
        } catch {
            throw WebEngineError(message: "读取归档列表失败：\(error.localizedDescription)")
        }
    }

    /// 恢复/取消归档后刷新本地活动会话与对应工作区成员列表（不覆盖 errorText）。
    private func refreshLocalStateAfterRestore(sessionID: String?) async {
        guard let client else { return }
        _ = await fetchFreshSessionRows(client)
        guard let sid = sessionID, let row = sessions.first(where: { $0.id == sid }) else { return }
        let cwd = ConversationStore.normalizedSessionPath(row.cwd ?? "")
        guard !cwd.isEmpty,
              let workspace = workspaces.first(where: { ConversationStore.normalizedSessionPath($0.path) == cwd }) else { return }
        _ = await refreshWorkspaceView(client, path: workspace.path)
    }

    /// 从回收站恢复（POST apply restore，ids 用 trashEntryId）。逐条 receipt 必须 ok 才视为成功；
    /// 失败 throw 中文错误（如 sessiondelete/io「目标已存在」），不改本地 archived/sessions，由页面保留该行可重试。
    func restoreTrashedSession(trashEntryID: String, originalSessionID: String? = nil) async throws -> SessionRestoreOutcome {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let entryID = trashEntryID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entryID.isEmpty else { throw WebEngineError(message: "回收站条目无效") }
        try await ensureSessionDeleteAvailable(client)
        do {
            let raw = try await client.rawRouteJSON(path: Self.sessionDeleteApplyPath,
                                                    method: "POST",
                                                    body: ["action": "restore", "ids": [entryID]],
                                                    timeout: 30)
            let receipts = parseSessionDeleteReceipts(raw)
            guard let receipt = receipts.first(where: { $0.id == entryID }) ?? receipts.first else {
                throw WebEngineError(message: "恢复失败：接口未返回操作回执", code: "empty-receipt")
            }
            let actionOK = receipt.action.isEmpty || receipt.action == "restore"
            guard receipt.ok, actionOK else {
                throw WebEngineError(message: friendlySessionDeleteError(code: receipt.errorCode, message: receipt.errorMessage, action: "restore"),
                                     code: receipt.errorCode)
            }
            var restoredSessionID = originalSessionID
            if let value = receipt.value {
                if let sid = (value["sessionId"] as? String) ?? (value["restoredSessionId"] as? String), !sid.isEmpty {
                    restoredSessionID = sid
                }
            } else if let rawID = receipt.rawValue as? String, !rawID.isEmpty {
                restoredSessionID = rawID
            }
            if let sid = restoredSessionID { excludedBlankSessionIDs.remove(sid) }
            excludedBlankSessionIDs.remove(entryID)
            await refreshLocalStateAfterRestore(sessionID: restoredSessionID)
            return SessionRestoreOutcome(trashEntryID: entryID, sessionID: restoredSessionID)
        } catch let error as WebEngineError {
            throw mappedSessionDeleteEngineError(error, action: "restore")
        } catch {
            throw WebEngineError(message: "恢复失败：\(error.localizedDescription)")
        }
    }

    /// 取消归档（POST apply unarchive，ids 用 sessionId）。成功后移除 archivedSessionIDs 并刷新 sessions/工作区；
    /// 不重置 didRunBlankCleanup，恢复的旧 blank 不会被 task-8 清理再次归档。
    func unarchiveSession(sessionId: String) async throws -> SessionUnarchiveOutcome {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { throw WebEngineError(message: "归档会话无效") }
        try await ensureSessionDeleteAvailable(client)
        do {
            let raw = try await client.rawRouteJSON(path: Self.sessionDeleteApplyPath,
                                                    method: "POST",
                                                    body: ["action": "unarchive", "ids": [sid]],
                                                    timeout: 30)
            let receipts = parseSessionDeleteReceipts(raw)
            guard let receipt = receipts.first(where: { $0.id == sid }) ?? receipts.first else {
                throw WebEngineError(message: "取消归档失败：接口未返回操作回执", code: "empty-receipt")
            }
            let actionOK = receipt.action.isEmpty || receipt.action == "unarchive"
            guard receipt.ok, actionOK else {
                throw WebEngineError(message: friendlySessionDeleteError(code: receipt.errorCode, message: receipt.errorMessage, action: "unarchive"),
                                     code: receipt.errorCode)
            }
            var restoredCount: Int?
            if let number = receipt.rawValue as? NSNumber { restoredCount = number.intValue }
            if restoredCount == nil, let value = receipt.value {
                restoredCount = (value["count"] as? NSNumber)?.intValue ?? (value["restored"] as? NSNumber)?.intValue
            }
            archivedSessionIDs.remove(sid)
            excludedBlankSessionIDs.remove(sid)
            await refreshLocalStateAfterRestore(sessionID: sid)
            return SessionUnarchiveOutcome(sessionID: sid, restoredCount: restoredCount)
        } catch let error as WebEngineError {
            throw mappedSessionDeleteEngineError(error, action: "unarchive")
        } catch {
            throw WebEngineError(message: "取消归档失败：\(error.localizedDescription)")
        }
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

    /// 重命名本机工作区：官方 workspace/rename，仅改登记标题，成功后同步本地行。
    func renameWorkspace(id: String, title: String) async throws {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let workspaceID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !workspaceID.isEmpty else { throw WebEngineError(message: "缺少工作区 ID") }
        guard !trimmed.isEmpty else { throw WebEngineError(message: "工作区名称不能为空") }
        let args: JSONObject = ["request": ["workspaceId": workspaceID, "title": trimmed]]
        let raw = try await client.call("workspace/rename", args: args) as? JSONObject
        let updated: WorkspaceRow?
        if let view = raw?["workspace"] as? JSONObject, let row = parseWorkspace(view), row.id == workspaceID {
            updated = row
        } else {
            updated = nil
        }
        if let index = workspaces.firstIndex(where: { $0.id == workspaceID }) {
            if let updated {
                workspaces[index] = updated
            } else {
                let old = workspaces[index]
                workspaces[index] = WorkspaceRow(id: old.id,
                                                 title: trimmed,
                                                 path: old.path,
                                                 sessionIds: old.sessionIds)
            }
        } else if let updated {
            workspaces.append(updated)
        }
    }

    /// 删除本机工作区登记：官方 workspace/delete；保留目录和会话，只移除登记并刷新归属。
    func deleteWorkspace(id: String) async throws {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let workspaceID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !workspaceID.isEmpty else { throw WebEngineError(message: "缺少工作区 ID") }
        _ = try await client.call("workspace/delete", args: ["request": ["workspaceId": workspaceID]])
        workspaces.removeAll { $0.id == workspaceID }
        if defaultWorkspaceId == workspaceID {
            defaultWorkspaceId = workspaces.first?.id
        }
        await loadSessions()
    }

    /// 本机 DSH 0.3 工作区只支持单一主目录，没有多目录工作区 API；明确失败，不伪造成功。
    func addWorkspaceDirectory(id: String, path: String) async throws {
        let workspaceID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !workspaceID.isEmpty, !trimmedPath.isEmpty else {
            throw WebEngineError(message: "缺少工作区 ID 或目录路径")
        }
        throw WebEngineError(message: "当前本机引擎不支持多目录工作区")
    }

    /// 空白页 Agent / 聊天 模式切换：Agent = 官方原版 standard preset，聊天 = 官方 chat preset。
    /// 官方 preset 只在创建会话时确定；仅空态/空白会话（无消息且不在生成）可切换并新建/复用空白会话，
    /// 已有历史的消息禁止从任何入口换 preset，避免误改当前对话或另起空白会话丢失上下文。
    func switchPreset(_ preset: String) async {
        guard preset != selectedPreset, messages.isEmpty, !isSending else { return }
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
            turnOutline = ConversationStore.parseTurnOutline(values)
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

/// 兼容旧引用；新代码统一使用 `ConversationStore`。
typealias ChatStore = ConversationStore
