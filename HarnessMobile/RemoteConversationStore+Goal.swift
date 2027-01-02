import Foundation

@MainActor
extension RemoteConversationStore {

    // MARK: - 远程 Goal/Todo/团队投影（stats 基线 + SSE 整帧 + 状态机同步）

    /// 面板打开/团队开关回执时补一次 stats 基线（ModelPanelView 与协作面板 onAppear 共用）。
    /// 复用既有 scheduleStatsRefresh：取消旧任务单飞、按 sessionID + 代次丢弃迟到响应；
    /// 不轮询、不重拉历史/权限，只请求一次 session/stats 并走与 SSE 相同的整帧/projectionVersion 守卫。
    func refreshTeamProjection() {
        guard !sessionID.isEmpty else { return }
        scheduleStatsRefresh()
    }

    /// stats 基线：把 `/session/stats` 的 projections 交给纯状态机；请求期间已被 SSE 推进则丢弃（不倒退）。
    internal func applyGoalStatsBaseline(_ projections: JSONObject,
                                         sessionID sid: String,
                                         seqAtRequestStart: Int?) {
        let result = goalProjection.applyStatsBaseline(sessionID: sid,
                                                       values: projections,
                                                       seqAtRequestStart: seqAtRequestStart)
        syncGoalProjectionResult(result, source: "stats")
    }

    /// SSE `session/projection` 整帧：只认本会话；seq 单调（旧 seq 丢弃）；null 覆盖为 nil/空。
    internal func applyGoalProjectionFrame(_ payload: JSONObject) {
        guard let sid = stringValue(payload["sessionId"]), sid == sessionID else { return }
        let result = goalProjection.applyStreamFrame(payload, expectedSessionID: sid)
        syncGoalProjectionResult(result, source: "stream")
    }

    /// 切会话/停流/resync：清空投影与在途目标动作令牌，避免旧会话目标/待发状态串到新状态。
    internal func resetGoalProjection(reason: String) {
        // 不能让重置前发出的无 seq 基线在重置后又复活旧任务板。
        statsTask?.cancel()
        statsTask = nil
        statsGeneration = UUID()
        let reconnect = reason == "resync" || reason == "stopStreaming"
        goalProjection.reset(sessionID: reconnect ? sessionID : nil, preservingObservations: reconnect)
        applyTeamProjection(nil)
        syncGoalObservations()
        if goal != nil { goal = nil }
        if !todos.isEmpty { todos = [] }
        appendDiagnostic("goal projection reset \(reason)")
    }

    private func syncGoalObservations() {
        if goalObservations != goalProjection.observations.entries {
            goalObservations = goalProjection.observations.entries
        }
    }

    private func syncGoalProjectionResult(_ result: AIHubGoalProjectionApplyResult, source: String, wholeFrame: Bool = true) {
        switch result {
        case .applied(let goalChanged, let todosChanged):
            if wholeFrame { applyTeamProjection(goalProjection.agentTeam) }
            syncGoalObservations()
            if goalChanged {
                goal = goalProjection.goal
            }
            if todosChanged {
                todos = goalProjection.todos.map { SessionTodoItem(content: $0.content, status: $0.status) }
            }
            if goalChanged || todosChanged {
                let hasGoal = goalProjection.goal == nil ? 0 : 1
                let seqText = goalProjection.lastSeq.map(String.init) ?? "-"
                appendDiagnostic("goal projection \(source) goal=\(hasGoal) todos=\(todos.count) seq=\(seqText)")
            }
        case .ignored(let why):
            appendDiagnostic("goal projection \(source) ignored=\(why)")
        }
    }

    // MARK: - 目标动作（pause / resume / edit / clear）

    func pauseGoal() async throws {
        try await performRemoteGoalAction(.pause, objective: nil)
    }

    func resumeGoal() async throws {
        try await performRemoteGoalAction(.resume, objective: nil)
    }

    func editGoal(objective: String) async throws {
        try await performRemoteGoalAction(.edit, objective: objective)
    }

    func clearGoal() async throws {
        try await performRemoteGoalAction(.clear, objective: nil)
    }

    /// 统一动作流程：ref 取自最新投影（不乐观改写 goal）；在途令牌防串（resync/停流/切会话作废）；
    /// 成功以服务端响应或下一帧投影为准；失败按 `error.code` 分类，stale/not-found/transition 刷新最新投影。
    private func performRemoteGoalAction(_ action: AIHubGoalAction, objective: String?) async throws {
        guard capabilities.canEditGoal else {
            throw AIHubGoalActionError(kind: .badRequest, message: "当前连接不支持修改目标，仅可查看。")
        }
        let sid = sessionID
        guard !sid.isEmpty else {
            throw AIHubGoalActionError(kind: .badRequest, message: "远程会话尚未就绪，无法\(action.displayName)。")
        }
        guard let current = goalProjection.goal, current.phase != "complete" else {
            throw AIHubGoalActionError(kind: .goalNotFound, message: "\(action.displayName)失败：当前会话没有可操作的目标。")
        }
        guard let token = goalProjection.beginAction() else {
            throw AIHubGoalActionError(kind: .badRequest, message: "已有目标操作正在进行，请稍候。")
        }
        let ref = AIHubGoalRef(id: current.id, revision: current.revision)
        let seqAtRequestStart = goalProjection.lastSeq
        defer {
            if goalProjection.isCurrentAction(token) { goalProjection.finishAction(token) }
        }
        do {
            let client = try makeClient()
            let reply = try await client.goalAction(sessionId: sid, action: action, ref: ref, objective: objective)
            try Task.checkCancellation()
            guard goalProjection.isCurrentAction(token), sessionID == sid else {
                throw AIHubGoalActionError(kind: .notConfirmed,
                                           message: "\(action.displayName)结果尚未确认（连接已重同步或会话已切换）；请以最新目标状态为准。")
            }
            guard (reply["ok"] as? Bool) != false else { throw AIHubDirectError.invalidResponse }
            let newGoal: AIHubGoalSummary?
            switch AIHubGoalRules.parseActionGoalResponse(reply, action: action) {
            case .goal(let parsed):
                newGoal = parsed
            case .cleared:
                if action == .clear {
                    newGoal = nil
                } else {
                    // complete 与 clear 都隐藏目标条，但前者是完成快照，而非清除操作。
                    newGoal = AIHubGoalRules.parseGoalSummary(reply, includingFinished: true)
                }
            case .invalid:
                scheduleStatsRefresh()
                throw AIHubDirectError.invalidResponse
            }
            // 期间若有更新的 SSE 投影帧到达（lastSeq 前进），applyActionResponse 会忽略本次响应，以投影为准。
            let applied = goalProjection.applyActionResponse(sessionID: sid,
                                                             goal: newGoal,
                                                             seqAtRequestStart: seqAtRequestStart)
            syncGoalProjectionResult(applied, source: "action:\(action.rawValue)", wholeFrame: false)
            appendDiagnostic("goal action \(action.rawValue) ok")
            scheduleStatsRefresh()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard goalProjection.isCurrentAction(token), sessionID == sid else {
                throw AIHubGoalActionError(kind: .notConfirmed,
                                           message: "\(action.displayName)结果尚未确认（连接已重同步或会话已切换）；请以最新目标状态为准。")
            }
            let mapped = AIHubGoalRules.actionError(for: error, action: action)
            appendDiagnostic("goal action \(action.rawValue) failed \(diagnosticErrorSummary(error))")
            if mapped.kind == .permissionDenied {
                // 与发送/停止/排队的 403 口径一致：降级为只读（保留真实错误，不静默成功）。
                downgradeToReadOnly()
            }
            if AIHubGoalRules.shouldRefreshProjection(after: mapped.kind) {
                scheduleStatsRefresh()
            }
            throw mapped
        }
    }
}
