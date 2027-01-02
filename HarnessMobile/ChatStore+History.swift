import Foundation
import Combine
import SwiftUI
import UIKit

@MainActor
extension ConversationStore {

    // MARK: - 官方会话历史分页（session/follow snapshot + session/page 向更早翻页）

    nonisolated static func eventSeq(_ event: JSONObject) -> Int? {
        (event["seq"] as? NSNumber)?.intValue
    }

    /// activeProcessTurn 供过程视图使用，重放工具结果也会改变它，不能用作轮次所有权。
    struct LocalRun {
        var turn: Int?
        var startSeq: Int?
        var step: Int?
        var stepStartSeq: Int?
        var attemptID: String?
        var closedThrough = 0
        var closedSeq = -1
        var inactiveThrough = 0
        var stateRunning = false
        var latestTurn: Int { max(closedThrough, inactiveThrough, turn ?? 0) }
        var running: Bool { turn != nil || stateRunning }
    }

    internal var localCursor: Int { max(historyLastAppendedSeq ?? -1, historyCursor ?? -1) }

    internal func refreshLocalSending() {
        let waiting = ordinaryRequestID.flatMap { promptLedger[$0] }.map { !$0.ended } ?? false
        let sending = waiting || localRun.running || streamAttempt != nil || !localApprovals.isEmpty
            || busySendInFlight || !pendingBusySends.isEmpty
        if sending != isSending { isSending = sending }
    }

    /// user/message 未带 turn 时按 seq 所在的 turn/start..turn/end 区间归属，不按时间或当前猜测绑定。
    internal func turnIntervalOwner(forSeq seq: Int?, explicit: Int? = nil) -> Int? {
        if let explicit { return explicit }
        guard let seq else { return nil }
        var openTurn: Int?
        for event in historyEvents {
            guard let eventSeq = Self.eventSeq(event), eventSeq <= seq,
                  let type = event["type"] as? String,
                  type == "turn/start" || type == "turn/end" else { continue }
            let data = event["data"] as? JSONObject ?? [:]
            guard let turn = ConversationActivitySupport.intValue(data["turn"]) else { continue }
            if type == "turn/start" { openTurn = turn } else if openTurn == turn { openTurn = nil }
        }
        return openTurn
    }

    /// 先前在 turn 外提前到达的已回显消息，在边界事件到齐后按 seq 区间补齐已证实的 turn。
    private func refreshUnboundEchoTurns() {
        for (id, entry) in promptLedger where entry.echoed && entry.turn == nil && !entry.ended {
            if let owner = turnIntervalOwner(forSeq: entry.message.sourceSeq) {
                observePromptEcho(id, seq: entry.message.sourceSeq, turn: owner)
            }
        }
    }

    private func endPrompt(_ id: String) {
        guard var entry = promptLedger[id], !entry.ended else { return }
        entry.ended = true
        acceptLocalPrompt(&entry)
        promptLedger[id] = entry
        if ordinaryRequestID == id { ordinaryRequestID = nil }
    }

    /// 仅接收单调的轮次边界。DSH 的 turn/end 通常只有 turn 和 reason；
    /// 若携带 attemptId，还必须匹配该轮最近一次已验证的流。
    @discardableResult
    internal func observeLocalBoundary(_ event: JSONObject, replay: Bool) -> Bool {
        guard let data = event["data"] as? JSONObject, let seq = Self.eventSeq(event),
              let turn = ConversationActivitySupport.intValue(data["turn"]),
              turn > localRun.closedThrough, turn >= localRun.latestTurn else { return false }
        switch event["type"] as? String {
        case "turn/start":
            guard turn > localRun.inactiveThrough else { return false }
            if localRun.turn == turn, let start = localRun.startSeq, seq <= start { return false }
            if !replay, let old = localRun.turn { finishStreamAtTurnEnd(old) }
            localRun.turn = turn
            localRun.startSeq = seq
            localRun.step = nil
            localRun.stepStartSeq = nil
            localRun.attemptID = data["attemptId"] as? String
            localRun.stateRunning = false
            // 不凭 turn 号/seq/时间把未回显普通请求绑进本 turn；只认本请求 rpcId 的 user/message/inbox。
            idleStateSamples = 0
            lastIdleStateCursor = nil
            if !replay { refreshUnboundEchoTurns() }
        case "step/start":
            guard localRun.turn == turn, let step = ConversationActivitySupport.intValue(data["step"]),
                  step >= (localRun.step ?? 0) else { return false }
            localRun.step = step
            localRun.stepStartSeq = seq
        case "turn/end":
            let attemptID = data["attemptId"] as? String
            if let attemptID, let current = localRun.attemptID, current != attemptID { return false }
            if let step = ConversationActivitySupport.intValue(data["step"]), let current = localRun.step,
               step != current { return false }
            if let start = localRun.startSeq, seq <= start { return false }
            if !replay, let open = localRun.turn, open != turn { return false }
            if !replay { refreshUnboundEchoTurns() }
            for (id, entry) in promptLedger where !entry.ended && entry.turn == turn {
                if let attemptID, let owned = entry.streamAttemptID, owned != attemptID { continue }
                endPrompt(id)
            }
            localRun = LocalRun(closedThrough: turn, closedSeq: seq)
            if !replay {
                finishStreamAtTurnEnd(turn)
                checkLocalState(after: 1)
            }
        default:
            return false
        }
        if !replay {
            if event["type"] as? String == "turn/start" {
                checkLocalState(after: !pendingBusySends.isEmpty ? 1 : 15)
            }
            refreshLocalSending()
        }
        return true
    }

    internal func observeLocalInbox(_ data: JSONObject, seq: Int) {
        for message in data["inserted"] as? [JSONObject] ?? [] {
            guard let source = message["source"] as? JSONObject, source["kind"] as? String == "user",
                  let id = source["rpcId"] as? String, var entry = promptLedger[id],
                  !entry.ended, !entry.echoed, entry.inboxSeq == nil else { continue }
            entry.inboxSeq = seq
            acceptLocalPrompt(&entry)
            promptLedger[id] = entry
            if entry.busyMode == nil && ordinaryRequestID == nil { ordinaryRequestID = id }
        }
    }

    /// user/message 本身可不带 turn，按同一日志里前置的 turn/start 补齐。分页不推进运行状态。
    private func reconcileHistoryEchoes() {
        guard promptLedger.values.contains(where: { !$0.echoed }) else { return }
        var turn: Int?
        var unbound: [(id: String, seq: Int)] = []
        for event in historyEvents {
            let data = event["data"] as? JSONObject ?? [:]
            switch event["type"] as? String {
            case "turn/start":
                for item in unbound { observePromptEcho(item.id, seq: item.seq, turn: nil) }
                unbound.removeAll()
                turn = ConversationActivitySupport.intValue(data["turn"])
            case "turn/end":
                let endedTurn = ConversationActivitySupport.intValue(data["turn"])
                for item in unbound { observePromptEcho(item.id, seq: item.seq, turn: endedTurn) }
                unbound.removeAll()
                turn = nil
            case "user/message":
                guard let source = data["source"] as? JSONObject, source["kind"] as? String == "user",
                      let id = source["rpcId"] as? String, let seq = Self.eventSeq(event),
                      let entry = promptLedger[id], !entry.echoed else { continue }
                if let owner = ConversationActivitySupport.intValue(data["turn"]) ?? turn ?? entry.turn {
                    observePromptEcho(id, seq: seq, turn: owner)
                } else {
                    unbound.append((id, seq))
                }
            default: break
            }
        }
        for item in unbound { observePromptEcho(item.id, seq: item.seq, turn: nil) }
        refreshUnboundEchoTurns()
    }

    /// 一次 MainActor 事务。先重建持久化视图，再折叠边界，最后只发布一次当前发送态。
    internal func replayFollowSnapshot(_ baseline: JSONObject?) {
        cancelStateCheck()
        promptLookupTask?.cancel()
        promptLookupTask = nil
        let wasSending = isSending
        let previousAttempt = streamAttempt
        let previousRevision = assistantRevision
        var latestStart: Date?
        var latestEnd: JSONObject?
        resetStreamAttempt()
        resetMessageDerivedStateForHistory()
        for event in historyEvents { applyEvent(event, fromSnapshot: true) }
        reconcileHistoryEchoes()
        for event in historyEvents {
            switch event["type"] as? String {
            case "turn/start":
                if observeLocalBoundary(event, replay: true) {
                    latestStart = eventDate(event)
                    latestEnd = nil
                }
            case "turn/end":
                if observeLocalBoundary(event, replay: true) { latestEnd = event }
            case "step/start": observeLocalBoundary(event, replay: true)
            case "agent/inbox/spliced":
                if let data = event["data"] as? JSONObject, let seq = Self.eventSeq(event) {
                    observeLocalInbox(data, seq: seq)
                }
            default: break
            }
        }
        idleStateSamples = 0
        lastIdleStateCursor = nil
        restoreAssistantBaseline(baseline, previous: previousAttempt, previousRevision: previousRevision)
        // 快照折叠后的活动轮也不凭 turn 猜测认领未回显普通请求；归属只由 rpcId 回显或分页反查证明。
        restoreLocalUserMessages()
        if let latestStart { turnStartedAt = latestStart }
        if let turn = localRun.turn {
            activeProcessTurn = turn
            turnEndedAt = nil
            lastTurnFailed = false
        } else if let id = ordinaryRequestID, let prompt = promptLedger[id], !prompt.ended {
            prepareProcessForNewSend()
            resetActivity(at: prompt.startedAt)
        } else if let latestEnd {
            let data = latestEnd["data"] as? JSONObject
            let reason = data?["reason"] as? JSONObject
            turnEndedAt = eventDate(latestEnd)
            lastTurnFailed = reason?["kind"] as? String != "completed"
        } else if wasSending {
            // 没有新的边界时保留运行态，直到带水位的 state 核对完成。
            localRun.stateRunning = true
        }
        refreshLocalSending()
        resolveTruncatedPrompt()
        checkLocalState(after: 0)
    }

    internal func cancelStateCheck() {
        stateCheckTask?.cancel()
        stateCheckTask = nil
        stateCheckID = nil
    }

    /// 整轮都在断线期间发生时，窗口可能只含结尾。只向前查本请求的 rpcId，
    /// 以已经见过的 turn/end 水位结算。不修改分页窗口，也不根据正文或工具事件推测运行态。
    private func resolveTruncatedPrompt() {
        guard let id = ordinaryRequestID, let prompt = promptLedger[id], prompt.turn == nil,
              !prompt.echoed, !prompt.ended, prompt.hadBaseline, let client,
              let first = historyEvents.first.flatMap(Self.eventSeq), first > prompt.afterSeq + 1,
              localRun.closedSeq >= first, let cursor = historyCursor else { return }
        let generation = historyGeneration
        let scope = prompt.scope
        let closedSeq = localRun.closedSeq
        promptLookupTask = Task { [weak self] in
            var before = first
            var pagesRead = 0
            while !Task.isCancelled, before > prompt.afterSeq + 1, pagesRead < 12 {
                pagesRead += 1
                let request: JSONObject = [
                    "address": ["kind": "session", "sessionId": scope.sessionID],
                    "throughSeq": cursor, "beforeSeq": before, "maxMessages": 500,
                ]
                let page = try? await client.call("session/page", args: ["request": request]) as? JSONObject
                guard let self, !Task.isCancelled, self.historyGeneration == generation,
                      self.sessionId == scope.sessionID, self.localNavigationGeneration == scope.navigationGeneration,
                      let current = self.promptLedger[id], current.scope == scope, !current.echoed,
                      let records = page?["records"] as? [JSONObject] else { return }
                let previous = before
                var pageTurn: Int?
                for record in records {
                    guard let event = record["event"] as? JSONObject, let seq = Self.eventSeq(event),
                          seq < previous, let data = event["data"] as? JSONObject else { continue }
                    before = min(before, seq)
                    if event["type"] as? String == "turn/start" {
                        pageTurn = ConversationActivitySupport.intValue(data["turn"])
                    }
                    guard seq > prompt.afterSeq, seq < closedSeq, event["type"] as? String == "user/message",
                          let source = data["source"] as? JSONObject, source["kind"] as? String == "user",
                          source["rpcId"] as? String == id else { continue }
                    let turn = ConversationActivitySupport.intValue(data["turn"]) ?? pageTurn
                    self.observePromptEcho(id, seq: seq, turn: turn)
                    self.historyMessageIDs[seq] = current.localMessageID
                    if let message = self.promptLedger[id]?.message {
                        self.messages.removeAll { $0.id == message.id }
                        self.insertLocalUserMessage(message)
                    }
                    self.refreshLocalSending()
                    return
                }
                if before >= previous || page?["hasMore"] as? Bool != true { return }
            }
        }
    }

    /// 所有状态采样均受导航、连接、订阅及日志水位保护。网络失败或字段缺失不等于空闲。
    internal func checkLocalState(after delay: Int) {
        scheduleStateCheck(after: delay, failures: 0)
    }

    private func scheduleStateCheck(after delay: Int, failures: Int) {
        cancelStateCheck()
        guard let client, let sid = sessionId else { return }
        let ticket = UUID()
        let navigation = localNavigationGeneration
        let connection = connectionGeneration
        let subscription = followSubscription
        stateCheckID = ticket
        stateCheckTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard let self, !Task.isCancelled, self.stateCheckID == ticket else { return }
            let state = try? await client.call("session/state", args: ["request": ["sessionId": sid]],
                                               timeout: 8) as? JSONObject
            guard !Task.isCancelled, self.stateCheckID == ticket, self.sessionId == sid,
                  self.localNavigationGeneration == navigation, self.connectionGeneration == connection,
                  self.followSubscription == subscription else { return }
            self.stateCheckTask = nil
            self.stateCheckID = nil
            // cursor/running 必须真实存在；queue 缺失按空数组兼容（协议允许 null）；pendingInput 缺失/不可解析保持 nil，不当作无审批。
            if let state, let cursor = ConversationActivitySupport.intValue(state["cursor"]),
               let running = state["running"] as? Bool, cursor >= self.localCursor {
                let queue = state["queue"] as? [JSONObject] ?? []
                let inputs = state["pendingInput"] as? [String]
                self.reconcileLocalState(cursor: cursor, running: running, queue: queue, pendingInput: inputs)
            } else {
                self.handleStateCheckFailure(afterFailures: failures + 1)
            }
        }
    }

    /// 有界退避（2/4/8/16/30s），最多 5 次重试；超限保留现有运行态并报真实诊断，不制造无限 2s 轮询/重连。
    private func handleStateCheckFailure(afterFailures failures: Int) {
        let delays = [2, 4, 8, 16, 30]
        guard failures <= delays.count else {
            LocalConnectionDiagnostics.record("session/state 核对连续 \(failures - 1) 次失败或水位/字段不符，已暂停轮询并保留当前状态")
            if isSending || ordinaryRequestID != nil {
                errorText = errorText ?? "会话状态核对连续失败，已保留当前状态；请稍后重试或重新进入会话。"
            }
            return
        }
        scheduleStateCheck(after: delays[failures - 1], failures: failures)
    }

    private func reconcileLocalState(cursor: Int, running: Bool, queue: [JSONObject], pendingInput: [String]?) {
        let queued = Set(queue.compactMap { $0["rpcId"] as? String })
        for id in queued {
            guard var entry = promptLedger[id], !entry.ended, !entry.echoed else { continue }
            entry.inboxSeq = entry.inboxSeq ?? cursor
            acceptLocalPrompt(&entry)
            promptLedger[id] = entry
        }
        if running {
            idleStateSamples = 0
            lastIdleStateCursor = nil
            localRun.stateRunning = true
            turnEndedAt = nil
            lastTurnFailed = false
            refreshLocalSending()
            // running 期间始终保留低频 watchdog，直到 turn/end、流结束或显式 idle。
            checkLocalState(after: 15)
            return
        }
        let openOrdinary = ordinaryRequestID.flatMap { promptLedger[$0] }.map { !$0.ended } ?? false
        let unresolved = openOrdinary || !pendingBusySends.isEmpty || localRun.turn != nil || streamAttempt != nil || isSending
        if unresolved {
            if lastIdleStateCursor.map({ cursor >= $0 }) == true { idleStateSamples += 1 } else { idleStateSamples = 1 }
            lastIdleStateCursor = cursor
            // 第一次稳定空闲只登记水位并安排一次短延迟核对，不提前清掉跨提交请求。
            if idleStateSamples < 2 {
                checkLocalState(after: 1)
                return
            }
        } else {
            idleStateSamples = 0
            lastIdleStateCursor = nil
        }
        // 仅 pendingInput 明确提供且不含 approval 时才清审批卡；缺失/不可解析（nil）时保留现有本地审批。
        if let pendingInput, !pendingInput.contains("approval"), !localApprovals.isEmpty { clearLocalApprovals() }
        if let id = ordinaryRequestID, let entry = promptLedger[id], !entry.ended, !queued.contains(id) {
            if entry.receipt == .accepted || entry.hasEvidence {
                endPrompt(id)
            } else {
                // 第二次稳定空闲且 queue 无该 id：waiting 无证据 ordinary 显式结算回滚；迟到 echo/HTTP 幂等处理。
                rollbackUnprovenOrdinaryPrompt(id, reason: "发送未获会话确认，已恢复原稿，可重试")
            }
        }
        for item in pendingBusySends where !queued.contains(item.id) { endPrompt(item.id) }
        restoreLocalUserMessages()
        if let turn = localRun.turn { finishStreamAtTurnEnd(turn) }
        let missedEvents = cursor > localCursor && (localRun.running || isSending)
        // state 确认空闲只释放运行态。迟到的真实 turn/end 仍须生成 footer、用量与失败原因。
        localRun = LocalRun(closedThrough: localRun.closedThrough, closedSeq: localRun.closedSeq,
                            inactiveThrough: localRun.latestTurn)
        refreshLocalSending()
        if missedEvents { scheduleReconnect() }
        // pendingBusy 残余只做有限次补充核对；isSending 若仅因审批卡存在则不空转轮询。
        if !pendingBusySends.isEmpty && idleStateSamples < 6 { checkLocalState(after: 4) }
    }

    /// 仅清理由持久化历史事件重放得到的消息/活动/工具/用量/文件改动状态；不动草稿、发送队列、投影统计与待审批。
    internal func resetMessageDerivedStateForHistory() {
        // 重建/快照会清空 messages 与 live id：丢弃未落定的流式缓冲，避免把旧缓冲写进重建后的新数组。
        discardLocalStreamBuffers()
        messages = []
        liveAssistantId = nil
        resetProcessEventState()
        toolCalls = [:]
        activityItems = []
        activityIndexByCallId = [:]
        reasoningIndex = nil
        turnUsage.removeAll()
        lastAssistantByTurn.removeAll()
        turnEndDates.removeAll()
        pendingFileCalls.removeAll()
        turnFiles.removeAll()
        turnPresentedFiles.removeAll()
    }

    /// 完整清理当前会话的历史缓存与在途翻页归属（切换/新建/清空时调用，下一次 snapshot 再填充）。
    internal func resetHistoryState() {
        discardLocalStreamBuffers()
        lastSnapshotAppliedSessionID = nil
        historyGeneration &+= 1
        historyLoadToken = nil
        isLoadingOlderHistory = false
        resetProcessEventState()
        historyEvents = []
        historyEventsByTurn.removeAll()
        historyRetryStepEvents.removeAll()
        historyFlowTurnRevision.removeAll()
        historyBucketCurrentTurn = nil
        historyLastAppendedSeq = nil
        officialFlowCache.removeAll()
        historyCursor = nil
        hasMoreHistory = false
        olderHistoryError = nil
        historyMessageIDs.removeAll()
        historySnapshotVersion &+= 1
        turnPresentedFiles.removeAll()
        turnEndDates.removeAll()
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
    internal func appendLiveHistoryEvent(_ event: JSONObject) {
        if let seq = Self.eventSeq(event),
           let lastSeq = historyLastAppendedSeq,
           seq <= lastSeq {
            return
        }
        historyEvents.append(event)
        indexLiveHistoryEvent(event)
    }

    /// 增量维护按 turn 分桶与 retry/step 小表（P0-3/P0-4）：有效 turn = 显式 data.turn ?? 运行中 turn/start，
    /// 与 buildOfficialFlowFromHistory 的 currentTurn 语义逐事件一致；只递增受影响 turn 的证据版本。
    internal func indexLiveHistoryEvent(_ event: JSONObject) {
        let type = event["type"] as? String ?? ""
        let data = event["data"] as? JSONObject ?? [:]
        let eventTurn = (data["turn"] as? NSNumber)?.intValue
        if type == "turn/start", let eventTurn { historyBucketCurrentTurn = eventTurn }
        if let effectiveTurn = eventTurn ?? historyBucketCurrentTurn {
            historyEventsByTurn[effectiveTurn, default: []].append(event)
            historyFlowTurnRevision[effectiveTurn, default: 0] &+= 1
        }
        if type == "llm/retry" || type == "llm/retry-started" || type == "step/start" || type == "step/end" {
            historyRetryStepEvents.append(event)
        }
        if let seq = Self.eventSeq(event) { historyLastAppendedSeq = seq }
    }

    /// snapshot/prepend 等全局变化：按当前 historyEvents 全量重建分桶/小表/版本，并整表失效 flow 缓存。
    /// prepend 可能改变窗口头部无 turn 事件的有效归属，必须从头重算（与 build 的全量扫描语义一致）。
    internal func rebuildHistoryEventIndexes() {
        historyEventsByTurn.removeAll(keepingCapacity: true)
        historyRetryStepEvents.removeAll(keepingCapacity: true)
        historyFlowTurnRevision.removeAll(keepingCapacity: true)
        historyBucketCurrentTurn = nil
        historyLastAppendedSeq = nil
        officialFlowCache.removeAll()
        for event in historyEvents { indexLiveHistoryEvent(event) }
    }

    /// 同一事件 seq 永远映射到同一消息 UUID；snapshot 初次分配后，翻页重建复用，保护 SwiftUI 滚动锚点。
    internal func stableHistoryMessageID(for seq: Int) -> UUID {
        if let existing = historyMessageIDs[seq] { return existing }
        let id = UUID()
        historyMessageIDs[seq] = id
        return id
    }

    /// 用完整原始历史事件（已拉到的更早页 + 当前 snapshot + live events）重建消息、思考/工具活动、用量 footer 与文件改动。
    /// 不调用 `resetSessionStats`：投影统计、todos、goal 来自官方 projections，不由事件重放重算；当前错误与待审批保持。
    private func rebuildMessagesFromHistory() {
        // 分页只重建展示，既不重放生命周期，也不提前发布尚在等待流式 end 的落盘记录。
        resetMessageDerivedStateForHistory()
        for event in historyEvents where !isStagedSettlement(event) {
            applyEvent(event, fromSnapshot: true)
        }
        reconcileHistoryEchoes()
        restoreLocalUserMessages()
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


    /// follow 只返回最新尾窗；同会话重连若跨过了旧水位，先用同一 throughSeq 补回缺口。
    /// 等待期间仍可提交已在途的前翻，最终拼接时读取最新前缀；切会话/换连接后不能发布旧窗口。
    internal func prepareFollowWindow(_ frame: JSONObject, subscription: FollowSubscription) async throws
        -> (events: [JSONObject], cursor: Int?, more: Bool, olderError: String?) {
        guard let records = frame["records"] as? [JSONObject] else {
            throw WebEngineError(message: "会话快照缺少历史记录。")
        }
        let snapshot = records.compactMap { $0["event"] as? JSONObject }
        let cursor = (frame["cursor"] as? NSNumber)?.intValue ?? snapshot.last.flatMap(Self.eventSeq)
        let more = frame["hasMore"] as? Bool ?? false
        let first = snapshot.first.flatMap(Self.eventSeq)
        let prior = localCursor
        let cold = historyEvents.isEmpty
        guard cold || (first != nil && (cursor ?? -1) >= prior) else {
            throw WebEngineError(message: "会话快照的水位异常，已保留原历史。")
        }
        if !more && cold { return (snapshot, cursor, false, nil) }
        guard let first, let cursor, first >= 0 else {
            throw WebEngineError(message: "会话快照缺少可继续翻页的历史位置。")
        }
        var batch = LocalHistoryBatch(before: first, more: more)
        if cold { batch.countContent(snapshot) }
        var fillError: String?
        let generation = historyGeneration
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: HistoryPageLimits.sparseInterval)
        var bridge = HistoryBridgeBudget(start: clock.now)
        while batch.more {
            if cold {
                // 500 条上限切断超长单轮时才需额外补页；日常 50/2 入口不增加请求。
                guard batch.wantsMoreContent, batch.pages.isEmpty || clock.now < deadline else { break }
            } else {
                if batch.before - 1 <= prior { break }
                try bridge.beginRequest(at: clock.now)
            }
            guard let client, followSubscription == subscription, historyGeneration == generation,
                  !Task.isCancelled else { throw CancellationError() }
            let request: JSONObject = [
                "address": ["kind": "session", "sessionId": subscription.sessionID],
                "throughSeq": cursor, "beforeSeq": batch.before, "maxMessages": 500,
                "turnWindow": ["minMessages": 80, "minTurns": 4],
            ]
            do {
                let reply = try await client.call("session/page", args: ["request": request], timeout: 5) as? JSONObject
                guard !Task.isCancelled, followSubscription == subscription, historyGeneration == generation else {
                    throw CancellationError()
                }
                try batch.append(reply)
                if !cold { try bridge.checkTime(at: clock.now) }
            } catch {
                guard cold, !Task.isCancelled else { throw error }
                fillError = "加载更早的消息失败：\(error.localizedDescription)"
                break
            }
        }
        guard !Task.isCancelled, followSubscription == subscription, historyGeneration == generation else {
            throw CancellationError()
        }
        guard cold || batch.before - 1 <= prior else {
            throw WebEngineError(message: "重连时历史记录不连续，已保留原历史。")
        }
        let tail = batch.pages.reversed().flatMap { $0 } + snapshot
        if let previousFirst = historyEvents.first.flatMap(Self.eventSeq),
           previousFirst < batch.before || (previousFirst == batch.before && batch.more) {
            // 已经加载到更早（含真正到头和空页错误）时，尾部的 hasMore 不能重置前翻状态。
            let prefix = historyEvents.prefix { (Self.eventSeq($0) ?? Int.max) < batch.before }
            return (Array(prefix) + tail, cursor, hasMoreHistory, olderHistoryError)
        }
        return (tail, cursor, batch.more, fillError)
    }

    /// 冷入首批已发布，额外补齐不阻塞 follow 帧；普通前翻、新快照、切页或忙发均优先。
    internal func scheduleSparseOpeningFill(subscription: FollowSubscription) {
        guard hasMoreHistory, olderHistoryError == nil else { return }
        let generation = historyGeneration
        let first = historyEvents.first.flatMap(Self.eventSeq)
        Task { @MainActor [weak self] in
            guard let self, self.historyEvents.first.flatMap(Self.eventSeq) == first else { return }
            for step in 0...HistoryPageLimits.openingFollowUps {
                guard !Task.isCancelled, self.followSubscription == subscription, self.historyGeneration == generation,
                      self.hasMoreHistory, self.olderHistoryError == nil, !self.isOlderHistoryStoreBusy else { return }
                var window = LocalHistoryBatch(before: 0)
                window.countContent(self.historyEvents)
                guard window.readability.isSparse else { return }
                guard step < HistoryPageLimits.openingFollowUps else {
                    self.olderHistoryError = HistoryPageLimits.openingRetry
                    return
                }
                guard await self.loadOlderHistory() else { return }
            }
        }
    }

    private func acceptsOlderHistory(_ request: LocalHistoryRequest) -> Bool {
        request.accepts(token: historyLoadToken, session: sessionId, generation: historyGeneration,
                        first: historyEvents.first.flatMap(Self.eventSeq), subscription: followSubscription?.id,
                        cancelled: Task.isCancelled,
                        busy: !pendingBusySends.isEmpty || busySendInFlight)
    }

    private func finishOlderHistory(_ request: LocalHistoryRequest) {
        guard request.releaseIfCurrent(&historyLoadToken) else { return }
        isLoadingOlderHistory = false
    }

    /// 向更早翻一批官方 `session/page`（冷读安全、消息对齐）；成功后按 seq 升序去重 prepend 并只重建一次。
    /// true 表示取得有效页（包括纯过程页、确认到头），不保证有新增可见行；到头只看 hasMoreHistory。
    /// 生成长回复期间也允许翻页（read-only 分页与流式互不阻塞；重建前暂存 live 流式态、重建后接回）；
    /// 有在途繁忙发送（pendingBusySends / busySendInFlight）时不翻页；新 snapshot、切换/新建会话或清空后
    /// 旧请求结果按 generation 丢弃；请求期间首条 seq 变化则不拼接（防并发 prepend 错位）。
    @discardableResult
    func loadOlderHistory() async -> Bool {
        guard !Task.isCancelled, !isOlderHistoryStoreBusy else { return HistoryLoadContext.deferRequest() }
        guard hasMoreHistory else { return false }
        guard let client, let sid = sessionId else {
            olderHistoryError = "当前没有可加载历史的会话。"
            return false
        }
        guard let cursor = historyCursor else {
            olderHistoryError = "官方快照未提供历史游标（cursor），暂时无法加载更早的消息。"
            return false
        }
        guard let beforeSeq = historyEvents.first.flatMap(Self.eventSeq) else {
            olderHistoryError = "未找到可继续向前加载的历史位置（缺少事件 seq）。"
            return false
        }

        let owner = LocalHistoryRequest(sessionID: sid, generation: historyGeneration, before: beforeSeq,
                                        subscription: followSubscription?.id)
        historyLoadToken = owner.id
        isLoadingOlderHistory = true
        olderHistoryError = nil
        defer { finishOlderHistory(owner) }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: HistoryPageLimits.sparseInterval)
        var batch = LocalHistoryBatch(before: beforeSeq, excludingAssistantTurn: messages.first?.turn)
        var fillError: String?
        while batch.wantsMoreContent, batch.pages.isEmpty || clock.now < deadline {
            guard acceptsOlderHistory(owner) else { return HistoryLoadContext.deferRequest() }
            let request: JSONObject = [
                "address": ["kind": "session", "sessionId": sid],
                "throughSeq": cursor,
                "beforeSeq": batch.before,
                // DSH 按 append 的用户/助手消息计数，在满足双下限的 turn/start 截断。
                // 多条助手过程可能折叠到同一行，兼顾轮数与消息数，仍由 500 封顶。
                "maxMessages": 500,
                "turnWindow": ["minMessages": 80, "minTurns": 4],
            ]
            do {
                // call 在当前 Task 内执行，取消直接传给 URLSession；即使 transport 忽略取消，下一 main 拍
                // 也释放本请求的锁，迟到响应通过 owner 及取消标志丢弃，不会提交已暂存的半批。
                let reply = try await withTaskCancellationHandler(operation: {
                    try Task.checkCancellation()
                    return try await client.call("session/page", args: ["request": request], timeout: 5) as? JSONObject
                }, onCancel: { [weak self] in
                    Task { @MainActor [weak self] in self?.finishOlderHistory(owner) }
                })
                guard acceptsOlderHistory(owner) else { return HistoryLoadContext.deferRequest() }
                try batch.append(reply)
            } catch is CancellationError {
                return HistoryLoadContext.deferRequest()
            } catch {
                guard acceptsOlderHistory(owner) else { return HistoryLoadContext.deferRequest() }
                fillError = "加载更早的消息失败：\(error.localizedDescription)"
                break
            }
        }
        guard acceptsOlderHistory(owner) else { return HistoryLoadContext.deferRequest() }
        olderHistoryError = fillError
        hasMoreHistory = batch.more
        guard !batch.pages.isEmpty else { return batch.progressed }
        historyEvents.insert(contentsOf: batch.pages.reversed().flatMap { $0 }, at: 0)
        // 未落盘的 assistant-stream 不在历史事件里。刷新 75ms 缓冲、暂存 live，重建后按原 UUID 接回。
        let liveSnapshot: LocalLiveStreamSnapshot? = isSending ? captureLocalLiveStreamSnapshot() : nil
        rebuildHistoryEventIndexes()
        rebuildMessagesFromHistory()
        if let liveSnapshot { restoreLocalLiveStreamSnapshot(liveSnapshot) }
        loadMissingAttachments(sessionID: sid)
        return true
    }

    /// 生成中翻页重建时暂存的 live 流式状态（见 `loadOlderHistory`）。
    private struct LocalLiveStreamSnapshot {
        let liveMessage: ChatMessage?
        let liveAssistantId: UUID?
        let activeProcessTurn: Int?
        let liveThinkStepIDsByBlockIndex: [Int: String]
        let liveThinkRawByID: [String: String]
        let liveChunkToolCallIDByIndex: [Int: String]
        let liveChunkActiveToolCallID: String?
        let officialLiveOrderByStepID: [String: Int]
        let officialLiveOrderByReplyID: [String: Int]
        let officialLiveOrderCounter: Int
        let liveProcessGroup: ConversationActivityGroup?
        let activityItems: [ActivityItem]
        let activityIndexByCallId: [String: Int]
        let toolCalls: [String: (name: String, detail: String)]
        let reasoningIndex: Int?
    }

    private func captureLocalLiveStreamSnapshot() -> LocalLiveStreamSnapshot {
        // 先把 75ms 合并缓冲落定进 live 气泡，避免重建丢掉最后一批增量。
        flushLocalStreamBuffers()
        let liveMessage = liveAssistantId.flatMap { id in messages.first(where: { $0.id == id }) }
        return LocalLiveStreamSnapshot(
            liveMessage: liveMessage,
            liveAssistantId: liveAssistantId,
            activeProcessTurn: activeProcessTurn,
            liveThinkStepIDsByBlockIndex: liveThinkStepIDsByBlockIndex,
            liveThinkRawByID: liveThinkRawByID,
            liveChunkToolCallIDByIndex: liveChunkToolCallIDByIndex,
            liveChunkActiveToolCallID: liveChunkActiveToolCallID,
            officialLiveOrderByStepID: officialLiveOrderByStepID,
            officialLiveOrderByReplyID: officialLiveOrderByReplyID,
            officialLiveOrderCounter: officialLiveOrderCounter,
            liveProcessGroup: activeProcessTurn.flatMap { processGroupsByTurn[$0] },
            activityItems: activityItems,
            activityIndexByCallId: activityIndexByCallId,
            toolCalls: toolCalls,
            reasoningIndex: reasoningIndex
        )
    }

    private func restoreLocalLiveStreamSnapshot(_ snapshot: LocalLiveStreamSnapshot) {
        // 重建已按历史事件恢复既有轮次与消息；live 轮次的正文 / 过程态以快照为准接回。
        // 若最终 assistant/message 已落定并在重建中复用了同一 live ID，则不重复追加。
        if let liveMessage = snapshot.liveMessage, !messages.contains(where: { $0.id == liveMessage.id }) {
            messages.append(liveMessage)
        }
        if let liveID = snapshot.liveAssistantId,
           messages.contains(where: { $0.id == liveID }),
           liveAssistantId == nil {
            liveAssistantId = liveID
        }
        activeProcessTurn = snapshot.activeProcessTurn
        if let turn = snapshot.activeProcessTurn {
            if let group = snapshot.liveProcessGroup { processGroupsByTurn[turn] = group }
        }
        liveThinkStepIDsByBlockIndex = snapshot.liveThinkStepIDsByBlockIndex
        liveThinkRawByID = snapshot.liveThinkRawByID
        liveChunkToolCallIDByIndex = snapshot.liveChunkToolCallIDByIndex
        liveChunkActiveToolCallID = snapshot.liveChunkActiveToolCallID
        officialLiveOrderByStepID = snapshot.officialLiveOrderByStepID
        officialLiveOrderByReplyID = snapshot.officialLiveOrderByReplyID
        officialLiveOrderCounter = snapshot.officialLiveOrderCounter
        activityItems = snapshot.activityItems
        activityIndexByCallId = snapshot.activityIndexByCallId
        toolCalls = snapshot.toolCalls
        reasoningIndex = snapshot.reasoningIndex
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


}
