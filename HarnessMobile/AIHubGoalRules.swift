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

/// `values.goal` 和动作回执共用的目标快照。时间保留宿主毫秒值，不以设备收包时间补齐。
struct AIHubGoalSummary: Equatable {
    let id: String
    let revision: Int
    let objective: String
    let phase: String
    let blockedMessage: String?
    var roundsStarted: Int? = nil
    var maxGoalRounds: Int? = nil
    var createdAt: Int? = nil
    var updatedAt: Int? = nil

    var roundText: String? {
        guard let roundsStarted else { return nil }
        let progress = maxGoalRounds.map { "\(roundsStarted)/\($0)" } ?? String(roundsStarted)
        return roundsStarted == 0 ? "已启动 \(progress) 轮" : "第 \(progress) 轮"
    }
}

/// 缺键、旧宿主或坏值不等同于清除；complete 也是一个可观察的快照，但不进可操作的目标条。
enum GoalObservationInput: Equatable {
    case unavailable
    case cleared
    case snapshot(AIHubGoalSummary)

    var visibleGoal: AIHubGoalSummary? {
        if case .snapshot(let goal) = self, goal.phase != "complete" { return goal }
        return nil
    }
}

struct GoalObservation: Identifiable, Equatable {
    /// 清除项关联上一份实际快照，不把上一版的时间或修订号当作清除发生的时间或版本。
    let goal: AIHubGoalSummary
    let isClear: Bool
    var id: String { "\(goal.id):\(goal.revision):\(isClear)" }
}

/// 单会话内存观察记录，最新在前。只消费通过会话/seq 守卫的快照，拒绝旧版本。
/// clear 记录保留为历史，只拦截同/更低 revision 的迟到快照；清除后同 id 以更高 revision
/// 重建的目标视为新目标，追加到 clear 记录之前，仍受去重与 50 条上限约束。
struct GoalObservationHistory: Equatable {
    static let limit = 50
    private(set) var entries: [GoalObservation] = []

    /// false 表示目标部分倒退；同帧的其他投影仍可独立更新。
    mutating func accept(_ input: GoalObservationInput) -> Bool {
        switch input {
        case .unavailable:
            return true
        case .cleared:
            guard let last = entries.first, !last.isClear, last.goal.phase != "complete" else { return true }
            entries.insert(GoalObservation(goal: last.goal, isClear: true), at: 0)
        case .snapshot(let goal):
            let observation = GoalObservation(goal: goal, isClear: false)
            if let index = entries.firstIndex(where: { $0.goal.id == goal.id }) {
                let last = entries[index]
                if last.isClear {
                    // clear 保留为历史；更高 revision 是清除后重建的新目标，同/更低 revision 仍是迟到副本。
                    // 即使清除后已有别的目标（clear 不在 index 0），也按该 id 最新的一条 clear 判断。
                    guard goal.revision > last.goal.revision else { return false }
                } else {
                    guard index == 0, goal.revision >= last.goal.revision else { return false }
                    if goal.revision == last.goal.revision {
                        if let old = last.goal.updatedAt, let new = goal.updatedAt, new < old { return false }
                        // 同版的轮次等附加信息也会变化；就地更新而不增加记录。
                        if last != observation { entries[0] = observation }
                        return true
                    }
                }
            }
            entries.insert(observation, at: 0)
        }
        if entries.count > Self.limit { entries.removeLast() }
        return true
    }
}

/// 只读任务板，独立于 input / 团队开关写权限；旧版 members + tasks 没有开关值。
struct AgentTeamProjection: Equatable {
    let enabled: Bool?
    let board: SharedTaskBoard?
}

struct SharedTaskBoard: Equatable {
    let tasks: [SharedTeamTask]
    let failure: String?
}

struct SharedTeamTask: Identifiable, Equatable {
    enum Status: String, Equatable {
        case pending
        case inProgress = "in_progress"
        case done = "completed"
        case unknown

        var title: String {
            switch self {
            case .pending: return "待处理"
            case .inProgress: return "进行中"
            case .done: return "已完成"
            case .unknown: return "状态未知"
            }
        }
    }

    let id: String
    let revision: Int?
    let subject: String
    let description: String?
    let status: Status
    let blockedBy: [String]
    let writeScopes: [String]
    let ownerID: String?
    let ownerName: String?
    let ready: Bool?
    let writeScopeWarnings: [String]

    var ownerLabel: String { ownerName ?? ownerID ?? "未分配" }

    var readinessLabel: String? {
        guard status == .pending || status == .inProgress, let ready else { return nil }
        if !ready { return blockedBy.isEmpty ? "已阻塞" : "被依赖阻塞" }
        return status == .pending ? "可开始" : nil
    }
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
    let observedGoal: GoalObservationInput
    var goal: AIHubGoalSummary? { observedGoal.visibleGoal }
    let todos: [AIHubGoalTodo]
    let agentTeam: AgentTeamProjection?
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
    private(set) var observations = GoalObservationHistory()
    private(set) var agentTeam: AgentTeamProjection?
    /// 仅供请求竞态校验：同 seq 或无 seq 的整帧也会换代，绝非会话续传游标。
    private(set) var projectionVersion: UInt64 = 0
    private(set) var todos: [AIHubGoalTodo] = []
    private(set) var actionToken: UUID?

    init(sessionID: String? = nil) {
        self.sessionID = sessionID.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// 同一会话重连可保留已观察的记录，永不跨会话继承；投影和在途令牌仍全部清空。
    mutating func reset(sessionID: String? = nil, preservingObservations: Bool = false) {
        if !preservingObservations || sessionID == nil || self.sessionID != sessionID {
            observations = GoalObservationHistory()
        }
        self.sessionID = sessionID.flatMap { $0.isEmpty ? nil : $0 }
        lastSeq = nil
        goal = nil
        agentTeam = nil
        projectionVersion &+= 1
        todos = []
        actionToken = nil
    }

    /// 断流不等于关闭团队：丢弃旧任务板及动态开关来源，保留其他投影的水位。
    mutating func invalidateTeam() {
        agentTeam = nil
        projectionVersion &+= 1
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
        let result = overwrite(observation: AIHubGoalRules.goalObservation(values),
                               todos: AIHubGoalRules.parseTodos(values), team: AIHubGoalRules.parseAgentTeam(values))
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
        projectionVersion &+= 1
        let result = overwrite(observation: frame.observedGoal, todos: frame.todos, team: frame.agentTeam)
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
        let input = newGoal.map(GoalObservationInput.snapshot) ?? .cleared
        if observations.accept(input) { goal = input.visibleGoal }
        projectionVersion &+= 1
        if switched {
            return .applied(goalChanged: previousGoal != goal, todosChanged: previousTodos != todos)
        }
        return .applied(goalChanged: previousGoal != goal, todosChanged: false)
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

    private mutating func overwrite(observation: GoalObservationInput, todos newTodos: [AIHubGoalTodo],
                                    team: AgentTeamProjection?) -> AIHubGoalProjectionApplyResult {
        let previousGoal = goal
        let todosChanged = todos != newTodos
        if observations.accept(observation) { goal = observation.visibleGoal }
        todos = newTodos
        agentTeam = team
        return .applied(goalChanged: previousGoal != goal, todosChanged: todosChanged)
    }
}

/// 纯规则入口（无 UI / 无网络 / 无 SwiftUI 依赖）。
enum AIHubGoalRules {

    // MARK: - 投影 values 解析（口径对齐本机 ConversationStore.parseGoal / parseTodos）

    /// 投影缺失或损坏时可见目标为空，但不冒充服务端清除。
    static func goalObservation(_ values: JSONObject) -> GoalObservationInput {
        if values["goal"] is NSNull { return .cleared }
        guard let raw = values["goal"] as? JSONObject else { return .unavailable }
        if raw["goal"] is NSNull { return .cleared }
        guard let summary = parseGoalSummary(raw, includingFinished: true) else { return .unavailable }
        return .snapshot(summary)
    }

    static func parseGoal(_ values: JSONObject) -> AIHubGoalSummary? {
        goalObservation(values).visibleGoal
    }

    /// 解析一个目标对象（兼容 `{goal:{...}}` 包装与 GoalView 扁平形状；`ok` 等额外键忽略）。
    static func parseGoalSummary(_ raw: JSONObject, includingFinished: Bool = false) -> AIHubGoalSummary? {
        var obj = raw
        if let nested = raw["goal"] as? JSONObject { obj = nested }
        guard let id = obj["id"] as? String, !id.isEmpty,
              let objective = obj["objective"] as? String, !objective.isEmpty,
              let phase = obj["phase"] as? String, !phase.isEmpty,
              includingFinished || phase != "complete" else { return nil }
        let revision = intValue(obj["revision"]) ?? 0
        let blocked = (obj["blockedReason"] as? JSONObject)?["message"] as? String
        return AIHubGoalSummary(id: id, revision: revision, objective: objective, phase: phase, blockedMessage: blocked,
                                roundsStarted: nonnegativeInteger(raw["roundsStarted"] ?? obj["roundsStarted"]),
                                maxGoalRounds: nonnegativeInteger(obj["maxGoalRounds"] ?? raw["maxGoalRounds"]).flatMap { $0 > 0 ? $0 : nil },
                                createdAt: nonnegativeInteger(raw["createdAt"] ?? obj["createdAt"]),
                                updatedAt: nonnegativeInteger(raw["updatedAt"] ?? obj["updatedAt"]))
    }

    // MARK: - 智能体团队投影（只读任务板与可写开关分开判断）

    static func parseAgentTeam(_ values: JSONObject) -> AgentTeamProjection? {
        guard let team = values["agentTeam"] as? JSONObject else { return nil }
        let enabled = boolean(team["enabled"])
        let rows = team["tasks"] as? [Any]
        let legacy = team["enabled"] == nil && team["members"] is [Any] && rows != nil
        guard enabled != nil || legacy else { return nil }
        let noBoard = AgentTeamProjection(enabled: enabled, board: nil)
        guard enabled != false else { return noBoard }
        let failure = text(team["failure"])
        guard rows != nil || failure != nil else { return noBoard }

        // 先按 id 收口同帧修订，再过滤删除墓碑，避免 SwiftUI 重复身份或旧版残留。
        var order: [String] = []
        var latest: [String: JSONObject] = [:]
        for case let row as JSONObject in rows ?? [] {
            guard let id = identifier(row["id"]) else { continue }
            if let old = latest[id] {
                if (nonnegativeInteger(row["revision"]) ?? 0) < (nonnegativeInteger(old["revision"]) ?? 0) { continue }
            } else {
                order.append(id)
            }
            latest[id] = row
        }
        var tasks: [SharedTeamTask] = []
        var sawDeleted = false
        for id in order {
            guard let item = latest[id] else { continue }
            let status = text(item["status"]) ?? ""
            if status == "deleted" { sawDeleted = true; continue }
            guard let subject = text(item["subject"]) else { continue }
            let dependencies = (item["blockedBy"] as? [Any] ?? []).compactMap { identifier($0) }
            let scopes = (item["writeScopes"] as? [Any] ?? []).compactMap { text($0) }
            let warnings = (item["writeScopeWarnings"] as? [Any] ?? []).compactMap { warning in
                text(warning) ?? text((warning as? JSONObject)?["message"])
            }
            tasks.append(SharedTeamTask(id: id, revision: nonnegativeInteger(item["revision"]), subject: subject,
                                        description: text(item["description"]), status: SharedTeamTask.Status(rawValue: status) ?? .unknown,
                                        blockedBy: dependencies, writeScopes: scopes, ownerID: identifier(item["ownerId"]),
                                        ownerName: text(item["ownerName"]), ready: boolean(item["ready"]),
                                        writeScopeWarnings: warnings))
        }
        // 旧 schema 没有 enabled，只有真实任务/失败才足以显示。整组坏值也不能宣称“暂无任务”。
        if tasks.isEmpty, failure == nil, legacy || (rows?.isEmpty == false && !sawDeleted) { return noBoard }
        return AgentTeamProjection(enabled: enabled, board: SharedTaskBoard(tasks: tasks, failure: failure))
    }

    private static func text(_ raw: Any?) -> String? {
        guard let value = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func identifier(_ raw: Any?) -> String? {
        text(raw) ?? nonnegativeInteger(raw).map(String.init)
    }

    /// JSONSerialization 将布尔和数字都桥接为 NSNumber；不能把 enabled:1 或 ready:0 当作真实布尔值。
    private static func boolean(_ raw: Any?) -> Bool? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value.boolValue
    }

    private static func nonnegativeInteger(_ raw: Any?) -> Int? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              let integer = Int(exactly: value), integer >= 0 else { return nil }
        return integer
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
        guard let goal = parseGoalSummary(reply, includingFinished: true) else { return .invalid }
        return goal.phase == "complete" ? .cleared : .goal(goal)
    }

    /// 解析一帧 `session/projection`：type / 非空 sessionId / values 对象缺失 → nil；seq 非负整数才保留。
    static func parseProjectionFrame(_ payload: JSONObject) -> AIHubGoalProjectionFrame? {
        guard (payload["type"] as? String) == "session/projection" else { return nil }
        guard let sid = payload["sessionId"] as? String, !sid.isEmpty else { return nil }
        guard let values = payload["values"] as? JSONObject else { return nil }
        let seq = nonnegativeInteger(payload["seq"])
        return AIHubGoalProjectionFrame(sessionID: sid,
                                        seq: seq,
                                        observedGoal: goalObservation(values),
                                        todos: parseTodos(values),
                                        agentTeam: parseAgentTeam(values))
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
