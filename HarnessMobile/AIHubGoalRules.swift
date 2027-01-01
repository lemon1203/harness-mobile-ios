import Foundation

// build 135：远程 Goal/Todo 投影与 `/session/goal` 动作的 Foundation-only 纯规则 + reducer。
// 契约（插件 dsh-mobile-plugin）：`session/projection` 帧 `{type, sessionId, seq, values}`（seq 是投影 asOfSeq，
// 不是会话事件交付水位）；`values.goal` = null 或 `{goal:{id,revision,objective,phase,blockedReason?,maxGoalRounds},...}`；
// `values.todos` = null 或 `[{content,status}]`；`POST /api/mobile/v1/session/goal`（input 档）只接受
// pause / resume / edit / clear（无 complete），ref={id,revision} 做 CAS；业务错误统一 HTTP 400 + error.code。

/// 目标引用（CAS）：来自最新投影 `values.goal.goal`（id + revision）。
struct AIHubGoalRef: Equatable {
    let id: String
    let revision: Int
}

/// 投影 `values.goal` 归一化结果（SessionGoal 的纯逻辑镜像；store 再映射为 SessionGoal）。
struct AIHubGoalSummary: Equatable {
    let id: String
    let revision: Int
    let objective: String
    let phase: String
    let blockedMessage: String?
}

/// 投影 `values.todos` 单项（SessionTodoItem 的纯逻辑镜像）。
struct AIHubGoalTodo: Equatable {
    let content: String
    let status: String
}

/// `/api/mobile/v1/session/goal` 支持的四个动作（插件 session-goal.js：无 complete）。
enum AIHubGoalAction: String, Equatable {
    case pause
    case resume
    case edit
    case clear

    var displayName: String {
        switch self {
        case .pause: return "暂停目标"
        case .resume: return "恢复目标"
        case .edit: return "编辑目标"
        case .clear: return "清除目标"
        }
    }
}

/// 本地动作体校验失败（发请求前拒绝，不触碰投影）。
enum AIHubGoalValidationError: Error, LocalizedError, Equatable {
    case emptySessionID
    case emptyGoalID
    case invalidRevision(Int)
    case emptyObjective

    var errorDescription: String? {
        switch self {
        case .emptySessionID:
            return "缺少 sessionId。"
        case .emptyGoalID:
            return "目标引用缺少 id。"
        case .invalidRevision(let value):
            return "目标引用 revision 无效（\(value)）。"
        case .emptyObjective:
            return "目标内容不能为空。"
        }
    }
}

/// 目标动作失败分类：按插件/宿主 `error.code`（dsh-goal：GOAL_STALE_REVISION / GOAL_NOT_FOUND /
/// GOAL_INVALID_TRANSITION / GOAL_AGENT_NOT_LIVE / GOAL_INVALID_OBJECTIVE 等）归类，不靠文案猜。
enum AIHubGoalFailureKind: Equatable {
    /// GOAL_STALE_REVISION：ref 版本落后（其它端已更新）；刷新最新投影后重试。
    case staleRevision
    /// GOAL_NOT_FOUND：目标不存在或已被清除。
    case goalNotFound
    /// GOAL_INVALID_TRANSITION：当前阶段不支持该操作（如 active 暂停以外的非法转换）。
    case invalidTransition
    /// GOAL_AGENT_NOT_LIVE：电脑端该会话没有活动 Agent。
    case agentNotLive
    /// GOAL_INVALID_OBJECTIVE / GOAL_INVALID_EDIT / GOAL_INVALID_MAX_ROUNDS。
    case invalidObjective
    /// GOAL_ALREADY_EXISTS。
    case alreadyExists
    /// GOAL_STATE_CORRUPT。
    case stateCorrupt
    /// 会话不存在或已删除（session-not-found / 404）。
    case sessionNotFound
    /// 403 permission-denied 或其它 403：当前设备权限不足。
    case permissionDenied
    /// 400 bad-request / 其它 4xx 业务拒绝。
    case badRequest
    /// 网络 / 5xx / 408 / 响应不可解码：结果不明，不猜成功。
    case notConfirmed
    /// 其它（429 / 未知）。
    case other
}

/// 目标动作真实错误（GoalActionSheet 显示 `localizedDescription`）。
struct AIHubGoalActionError: Error, LocalizedError, Equatable {
    let kind: AIHubGoalFailureKind
    let message: String

    var errorDescription: String? { message }
}

/// `/session/goal` 成功回执归一化：GoalView（pause/resume/edit）/ 清除墓碑（clear）/ 缺字段。
/// pause/resume/edit 返回 `phase == complete` 时按投影口径视为无可见目标（不当作无效响应）。
enum AIHubGoalActionResponse: Equatable {
    case goal(AIHubGoalSummary)
    case cleared
    case invalid
}

/// 一帧 `session/projection` 的解析结果（整帧覆盖语义）。
struct AIHubGoalProjectionFrame: Equatable {
    let sessionID: String
    let seq: Int?
    let goal: AIHubGoalSummary?
    let todos: [AIHubGoalTodo]
}

/// reducer 应用结果（仅真实变化才改 @Published 投影）。
enum AIHubGoalProjectionApplyResult: Equatable {
    case applied(goalChanged: Bool, todosChanged: Bool)
    case ignored(AIHubGoalProjectionIgnoreReason)
}

enum AIHubGoalProjectionIgnoreReason: Equatable {
    case emptySession
    case sessionMismatch
    case malformed
    case staleSeq
    case supersededByStream
}

/// 远程 Goal/Todo 投影状态机（纯 Foundation，可 XCTest）：
/// - 基线：`/session/stats` 的 `projections`（无 seq）；若请求期间 SSE 已推进投影 seq，则迟到基线丢弃（不倒退、不来回闪）。
/// - 实时：SSE `session/projection` 整帧覆盖（null 覆盖成 nil/空），按 `sessionId` 守卫、`seq` 单调（旧 seq 丢弃）。
/// - 成功响应：动作 HTTP 回执里的 GoalView/墓碑仅在期间无新投影帧时生效；有新帧则以投影为准。
/// - 动作令牌：同一时间一个动作；resync/取消/切会话通过 `reset` 作废在途令牌。
struct AIHubGoalProjectionState: Equatable {
    private(set) var sessionID: String?
    private(set) var lastSeq: Int?
    private(set) var goal: AIHubGoalSummary?
    private(set) var todos: [AIHubGoalTodo] = []
    private(set) var actionToken: UUID?

    init(sessionID: String? = nil) {
        self.sessionID = sessionID.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// 清空投影与在途动作令牌（resync / 取消 / 切会话）；`sessionID` 为空时解绑。
    mutating func reset(sessionID: String? = nil) {
        self.sessionID = sessionID.flatMap { $0.isEmpty ? nil : $0 }
        lastSeq = nil
        goal = nil
        todos = []
        actionToken = nil
    }

    /// 应用 stats 基线：仅当 `lastSeq == seqAtRequestStart`（请求期间没有更新的 SSE 投影帧）才覆盖。
    @discardableResult
    mutating func applyStatsBaseline(sessionID: String,
                                     values: JSONObject,
                                     seqAtRequestStart: Int?) -> AIHubGoalProjectionApplyResult {
        guard !sessionID.isEmpty else { return .ignored(.emptySession) }
        let previousGoal = goal
        let previousTodos = todos
        let switched = ensureSession(sessionID)
        if !switched {
            guard lastSeq == seqAtRequestStart else { return .ignored(.supersededByStream) }
        }
        let result = overwrite(goal: AIHubGoalRules.parseGoal(values), todos: AIHubGoalRules.parseTodos(values))
        if switched {
            // 切会话：reset 已清掉旧值；即使新基线也是空，也必须报告变化让 @Published 同步清除旧会话投影。
            return .applied(goalChanged: previousGoal != goal, todosChanged: previousTodos != todos)
        }
        return result
    }

    /// 应用 SSE `session/projection` 整帧：sid 不匹配忽略；旧 seq 丢弃（相等允许，幂等）；null 覆盖成 nil/空。
    @discardableResult
    mutating func applyStreamFrame(_ payload: JSONObject,
                                   expectedSessionID: String) -> AIHubGoalProjectionApplyResult {
        guard !expectedSessionID.isEmpty else { return .ignored(.emptySession) }
        guard let rawSID = payload["sessionId"] as? String, !rawSID.isEmpty else { return .ignored(.malformed) }
        guard rawSID == expectedSessionID else { return .ignored(.sessionMismatch) }
        guard let frame = AIHubGoalRules.parseProjectionFrame(payload) else { return .ignored(.malformed) }
        let previousGoal = goal
        let previousTodos = todos
        let switched = ensureSession(expectedSessionID)
        if let seq = frame.seq, let last = lastSeq, seq < last { return .ignored(.staleSeq) }
        let result = overwrite(goal: frame.goal, todos: frame.todos)
        if let seq = frame.seq { lastSeq = max(lastSeq ?? seq, seq) }
        if switched {
            return .applied(goalChanged: previousGoal != goal, todosChanged: previousTodos != todos)
        }
        return result
    }

    /// 应用动作成功响应里的服务端目标（clear 传 nil）：仅当期间没有更新的 SSE 投影帧时生效，否则以投影为准。
    @discardableResult
    mutating func applyActionResponse(sessionID: String,
                                      goal newGoal: AIHubGoalSummary?,
                                      seqAtRequestStart: Int?) -> AIHubGoalProjectionApplyResult {
        guard !sessionID.isEmpty else { return .ignored(.emptySession) }
        let previousGoal = goal
        let previousTodos = todos
        let switched = ensureSession(sessionID)
        if !switched {
            guard lastSeq == seqAtRequestStart else { return .ignored(.supersededByStream) }
        }
        goal = newGoal
        if switched {
            return .applied(goalChanged: previousGoal != goal, todosChanged: previousTodos != todos)
        }
        return .applied(goalChanged: previousGoal != newGoal, todosChanged: false)
    }

    /// 占用动作令牌：已有在途动作时返回 nil（同一时间一个）。
    mutating func beginAction() -> UUID? {
        guard actionToken == nil else { return nil }
        let token = UUID()
        actionToken = token
        return token
    }

    func isCurrentAction(_ token: UUID) -> Bool { actionToken == token }

    mutating func finishAction(_ token: UUID) {
        if actionToken == token { actionToken = nil }
    }

    mutating func invalidateAction() {
        actionToken = nil
    }

    /// 会话变化时重置旧投影/令牌；返回是否发生了切换（调用方据此报告清除旧值的变化）。
    private mutating func ensureSession(_ expected: String) -> Bool {
        guard sessionID != expected else { return false }
        reset(sessionID: expected)
        return true
    }

    private mutating func overwrite(goal newGoal: AIHubGoalSummary?, todos newTodos: [AIHubGoalTodo]) -> AIHubGoalProjectionApplyResult {
        let goalChanged = goal != newGoal
        let todosChanged = todos != newTodos
        goal = newGoal
        todos = newTodos
        return .applied(goalChanged: goalChanged, todosChanged: todosChanged)
    }
}

/// 纯规则入口（无 UI / 无网络 / 无 SwiftUI 依赖）。
enum AIHubGoalRules {

    // MARK: - 投影 values 解析（口径对齐本机 ConversationStore.parseGoal / parseTodos）

    /// 解析 `values.goal`：null/缺失/phase==complete/缺字段 → nil；`blockedReason.message` → blockedMessage。
    static func parseGoal(_ values: JSONObject) -> AIHubGoalSummary? {
        guard let raw = values["goal"] as? JSONObject else { return nil }
        return parseGoalSummary(raw)
    }

    /// 解析一个目标对象（兼容 `{goal:{...}}` 包装与 GoalView 扁平形状；`ok` 等额外键忽略）。
    static func parseGoalSummary(_ raw: JSONObject) -> AIHubGoalSummary? {
        var obj = raw
        if let nested = raw["goal"] as? JSONObject { obj = nested }
        guard let id = obj["id"] as? String, !id.isEmpty,
              let objective = obj["objective"] as? String, !objective.isEmpty,
              let phase = obj["phase"] as? String, !phase.isEmpty, phase != "complete" else { return nil }
        let revision = intValue(obj["revision"]) ?? 0
        let blocked = (obj["blockedReason"] as? JSONObject)?["message"] as? String
        return AIHubGoalSummary(id: id, revision: revision, objective: objective, phase: phase, blockedMessage: blocked)
    }

    /// 解析 `values.todos`：null/缺失/非数组 → []；坏项跳过（content 非空、status ∈ pending/in_progress/completed）。
    static func parseTodos(_ values: JSONObject) -> [AIHubGoalTodo] {
        guard let raw = values["todos"] as? [JSONObject] else { return [] }
        return raw.compactMap { item in
            guard let content = item["content"] as? String, !content.isEmpty,
                  let status = item["status"] as? String,
                  ["pending", "in_progress", "completed"].contains(status) else { return nil }
            return AIHubGoalTodo(content: content, status: status)
        }
    }

    /// 归一化 `/session/goal` 成功回执：clear → cleared；其余按 GoalView 解析，complete 视为 cleared（投影隐藏）。
    static func parseActionGoalResponse(_ reply: JSONObject, action: AIHubGoalAction) -> AIHubGoalActionResponse {
        if action == .clear { return .cleared }
        var obj = reply
        if let nested = reply["goal"] as? JSONObject { obj = nested }
        guard let id = obj["id"] as? String, !id.isEmpty,
              let objective = obj["objective"] as? String, !objective.isEmpty,
              let phase = obj["phase"] as? String, !phase.isEmpty else { return .invalid }
        if phase == "complete" { return .cleared }
        let revision = intValue(obj["revision"]) ?? 0
        let blocked = (obj["blockedReason"] as? JSONObject)?["message"] as? String
        return .goal(AIHubGoalSummary(id: id, revision: revision, objective: objective, phase: phase, blockedMessage: blocked))
    }

    /// 解析一帧 `session/projection`：type / 非空 sessionId / values 对象缺失 → nil；seq 非负整数才保留。
    static func parseProjectionFrame(_ payload: JSONObject) -> AIHubGoalProjectionFrame? {
        guard (payload["type"] as? String) == "session/projection" else { return nil }
        guard let sid = payload["sessionId"] as? String, !sid.isEmpty else { return nil }
        guard let values = payload["values"] as? JSONObject else { return nil }
        let seq = intValue(payload["seq"]).flatMap { $0 >= 0 ? $0 : nil }
        return AIHubGoalProjectionFrame(sessionID: sid,
                                        seq: seq,
                                        goal: parseGoal(values),
                                        todos: parseTodos(values))
    }

    // MARK: - `/session/goal` 动作体与本地校验

    /// 构造 POST `session/goal` 请求体：`{sessionId, action, ref:{id,revision}, objective?}`。
    /// edit 需要非空 objective（去空白后发送，与插件 trim 同口径）；pause/resume/clear 不带 objective。
    static func actionBody(sessionId: String,
                           action: AIHubGoalAction,
                           ref: AIHubGoalRef,
                           objective: String?) throws -> JSONObject {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { throw AIHubGoalValidationError.emptySessionID }
        let gid = ref.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !gid.isEmpty else { throw AIHubGoalValidationError.emptyGoalID }
        guard ref.revision >= 1 else { throw AIHubGoalValidationError.invalidRevision(ref.revision) }
        let refBody: JSONObject = ["id": gid, "revision": ref.revision]
        var body: JSONObject = ["sessionId": sid, "action": action.rawValue, "ref": refBody]
        if action == .edit {
            let trimmed = (objective ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw AIHubGoalValidationError.emptyObjective }
            body["objective"] = trimmed
        }
        return body
    }

    // MARK: - 失败分类 / 文案 / 是否刷新投影

    /// 按 HTTP 状态 + `error.code` 归类（code 优先于状态码）。
    static func failureKind(statusCode: Int?, code: String?) -> AIHubGoalFailureKind {
        let normalized = (code ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch normalized {
        case "GOAL_STALE_REVISION": return .staleRevision
        case "GOAL_NOT_FOUND": return .goalNotFound
        case "GOAL_INVALID_TRANSITION": return .invalidTransition
        case "GOAL_AGENT_NOT_LIVE": return .agentNotLive
        case "GOAL_INVALID_OBJECTIVE", "GOAL_INVALID_EDIT", "GOAL_INVALID_MAX_ROUNDS": return .invalidObjective
        case "GOAL_ALREADY_EXISTS": return .alreadyExists
        case "GOAL_STATE_CORRUPT": return .stateCorrupt
        case "SESSION-NOT-FOUND": return .sessionNotFound
        case "PERMISSION-DENIED": return .permissionDenied
        default: break
        }
        switch statusCode {
        case 403: return .permissionDenied
        case 404: return .sessionNotFound
        case 408: return .notConfirmed
        case let status? where status >= 500: return .notConfirmed
        case 400, 409, 422: return .badRequest
        default: return .other
        }
    }

    /// 错误对象 → 失败分类（含权限 / 网络 / 响应解码 / 本地校验）。
    static func failureKind(for error: Error) -> AIHubGoalFailureKind {
        if let validation = error as? AIHubGoalValidationError {
            return validation == .emptyObjective ? .invalidObjective : .badRequest
        }
        if error is CancellationError { return .notConfirmed }
        guard let hub = error as? AIHubDirectError else { return .other }
        switch hub {
        case .permissionDenied:
            return .permissionDenied
        case .http(let status, let code, _, _):
            return failureKind(statusCode: status, code: code)
        case .network, .invalidResponse, .decryptionFailed, .unsupportedCompression, .invalidTicket:
            return .notConfirmed
        default:
            return .other
        }
    }

    /// 动作失败 → 用户可见真实错误（按分类给中文说明；permission/badRequest 保留服务端原文）。
    static func actionError(for error: Error, action: AIHubGoalAction) -> AIHubGoalActionError {
        let kind = failureKind(for: error)
        let raw = rawFailureMessage(error)
        return AIHubGoalActionError(kind: kind, message: actionErrorMessage(action: action, kind: kind, raw: raw))
    }

    static func actionErrorMessage(action: AIHubGoalAction, kind: AIHubGoalFailureKind, raw: String) -> String {
        let verb = action.displayName
        let detail = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .staleRevision:
            return "\(verb)失败：目标版本已变化（可能已在其它端更新），已刷新状态，请确认最新目标后重试。"
        case .goalNotFound:
            return "\(verb)失败：目标不存在或已被清除，已刷新状态。"
        case .invalidTransition:
            return "\(verb)失败：当前目标阶段不支持该操作（无效的状态转换），已按最新投影刷新。"
        case .agentNotLive:
            return "\(verb)失败：电脑端该会话当前没有活动 Agent，无法修改目标。"
        case .invalidObjective:
            return "\(verb)失败：目标内容无效（不能为空或格式不合法）。"
        case .alreadyExists:
            return "\(verb)失败：当前会话已有进行中的目标。"
        case .stateCorrupt:
            return "\(verb)失败：电脑端目标状态异常，无法完成操作。"
        case .sessionNotFound:
            return "\(verb)失败：远程会话不存在或已在电脑端删除。"
        case .permissionDenied:
            return "\(verb)失败：\(detail.isEmpty ? "当前配对权限不足（需要 input 权限）。" : detail)"
        case .badRequest:
            return "\(verb)失败：\(detail.isEmpty ? "电脑端拒绝了该请求。" : detail)"
        case .notConfirmed:
            return "\(verb)结果尚未确认（\(detail.isEmpty ? "网络或响应异常" : detail)）；请以最新目标状态为准。"
        case .other:
            return "\(verb)失败：\(detail.isEmpty ? "未知错误" : detail)"
        }
    }

    /// 哪些失败需要按最新投影刷新（stale / not found / invalid transition）；其它失败保留当前展示。
    static func shouldRefreshProjection(after kind: AIHubGoalFailureKind) -> Bool {
        switch kind {
        case .staleRevision, .goalNotFound, .invalidTransition:
            return true
        default:
            return false
        }
    }

    // MARK: - SSE 续传游标排除

    /// 可推进会话续传游标（`lastSeq`）的帧 seq。
    /// `session/projection` 顶层带 seq，但那是投影 `asOfSeq`（控制流与正文 follow 流彼此独立），
    /// 不是本连接已交付的会话事件水位：若拿它推进游标，重连会跳过之间尚未交付的真实事件。
    static func cursorAdvancingSeq(type: String?, payloadSeq: Int?) -> Int? {
        guard let type, !type.isEmpty else { return nil }
        guard type != "session/projection" else { return nil }
        guard let seq = payloadSeq, seq > 0 else { return nil }
        return seq
    }

    // MARK: - 辅助

    static func intValue(_ raw: Any?) -> Int? {
        if let number = raw as? NSNumber, number.doubleValue.isFinite { return number.intValue }
        if let value = raw as? Int { return value }
        return nil
    }

    static func rawFailureMessage(_ error: Error) -> String {
        if let hub = error as? AIHubDirectError { return hub.localizedDescription }
        return error.localizedDescription
    }
}
