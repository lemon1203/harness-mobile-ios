import Foundation

extension AIHubDirectClient {

    /// POST `/api/mobile/v1/session/goal`（插件 `session-goal.js`；权限档 input，与 session/send 同档）。
    /// body `{sessionId, action, ref:{id,revision}, objective?}`；action 仅 pause/resume/edit/clear（**无 complete**），
    /// edit 需要非空 objective（去空白）；ref 来自最新投影 `values.goal.goal`，宿主以它做 CAS。
    /// 成功：pause/resume/edit 回 GoalView 平铺字段（`ok:true` 合并），clear 回 `{id, revision}` 墓碑。
    /// 失败：业务错误统一 HTTP 400 + `error.code`（GOAL_STALE_REVISION / GOAL_NOT_FOUND /
    /// GOAL_INVALID_TRANSITION / GOAL_AGENT_NOT_LIVE / GOAL_INVALID_OBJECTIVE / GOAL_INVALID_EDIT 等），
    /// 403 为权限不足；由 `send` 原样抛 `AIHubDirectError`，调用方按 code 分类，不静默成功。
    func goalAction(sessionId: String,
                    action: AIHubGoalAction,
                    ref: AIHubGoalRef,
                    objective: String? = nil) async throws -> JSONObject {
        let body = try AIHubGoalRules.actionBody(sessionId: sessionId,
                                                 action: action,
                                                 ref: ref,
                                                 objective: objective)
        try Task.checkCancellation()
        return try await send(method: "POST", path: "session/goal", jsonBody: body)
    }
}
