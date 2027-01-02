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
        let savedErrorText = errorText
        let savedPendingApproval = pendingApproval
        // 重放 historyEvents 里的旧轮 turn/end 会把 isSending 置 false，旧轮 turn/end 也会覆盖
        // 当前 turn 的结束态；重建前保存、重放后无条件恢复，保证生成中翻页不会让流式态"假结束"。
        let savedIsSending = isSending
        let savedTurnStartedAt = turnStartedAt
        let savedTurnEndedAt = turnEndedAt
        let savedLastTurnFailed = lastTurnFailed
        resetMessageDerivedStateForHistory()
        for event in historyEvents {
            applyEvent(event, fromSnapshot: true)
        }
        isSending = savedIsSending
        turnStartedAt = savedTurnStartedAt
        turnEndedAt = savedTurnEndedAt
        lastTurnFailed = savedLastTurnFailed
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


    /// 向更早翻一页官方 `session/page`（冷读安全、消息对齐）；成功后按 seq 升序去重 prepend 并重建派生时间线。
    /// 生成长回复期间也允许翻页（read-only 分页与流式互不阻塞；重建前暂存 live 流式态、重建后接回）；
    /// 有在途繁忙发送（pendingBusySends / busySendInFlight）时不翻页；新 snapshot、切换/新建会话或清空后
    /// 旧请求结果按 generation 丢弃；请求期间首条 seq 变化则不拼接（防并发 prepend 错位）。
    @discardableResult
    func loadOlderHistory() async -> Bool {
        guard pendingBusySends.isEmpty, !busySendInFlight else { return false }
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
                // DSH 按 append 的用户/助手消息计数，在满足双下限的 turn/start 截断。
                // 多条助手过程可能折叠到同一行，兼顾轮数与消息数，仍由 500 封顶。
                "maxMessages": 500,
                "turnWindow": ["minMessages": 80, "minTurns": 4],
            ]
            let reply = try await client.call("session/page", args: ["request": request]) as? JSONObject
            guard !Task.isCancelled, generation == historyGeneration, sessionId == sid else { return false }
            guard pendingBusySends.isEmpty, !busySendInFlight else { return false }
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
            // 生成中翻页：rebuildMessagesFromHistory() 会清空 messages 并只重放 historyEvents，而进行中的
            // 助手正文 / 推理 / 工具参数来自 assistant-stream 增量（不在 historyEvents 里）。先落定 75ms 缓冲、
            // 暂存 live 流式态，重建后接回——流式气泡与过程块不中断，最终 assistant/message 落定时仍按
            // liveAssistantId 原地替换正文，不产生重复气泡。
            let liveSnapshot: LocalLiveStreamSnapshot? = isSending ? captureLocalLiveStreamSnapshot() : nil
            // 更早页拼入后全量重建分桶并整表失效缓存（头部无 turn 事件的归属可能改变）。
            rebuildHistoryEventIndexes()
            hasMoreHistory = more
            olderHistoryError = nil
            rebuildMessagesFromHistory()
            if let liveSnapshot { restoreLocalLiveStreamSnapshot(liveSnapshot) }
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

    /// 生成中翻页重建时暂存的 live 流式状态（见 `loadOlderHistory`）。
    private struct LocalLiveStreamSnapshot {
        let liveMessage: ChatMessage?
        let wasSending: Bool
        let liveAssistantId: UUID?
        let activeProcessTurn: Int?
        let turnStartedAt: Date?
        let turnEndedAt: Date?
        let lastTurnFailed: Bool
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
            wasSending: isSending,
            liveAssistantId: liveAssistantId,
            activeProcessTurn: activeProcessTurn,
            turnStartedAt: turnStartedAt,
            turnEndedAt: turnEndedAt,
            lastTurnFailed: lastTurnFailed,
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
        // 进行中状态（isSending / turnEndedAt / lastTurnFailed / turnStartedAt）无条件按快照恢复：
        // 重建重放的旧页旧轮 turn/end 不得覆盖当前活动轮的运行态。
        isSending = snapshot.wasSending
        turnEndedAt = snapshot.turnEndedAt
        lastTurnFailed = snapshot.lastTurnFailed
        if let started = snapshot.turnStartedAt { turnStartedAt = started }
        if let liveMessage = snapshot.liveMessage, !messages.contains(where: { $0.id == liveMessage.id }) {
            messages.append(liveMessage)
        }
        if let liveID = snapshot.liveAssistantId,
           messages.contains(where: { $0.id == liveID }),
           liveAssistantId == nil {
            liveAssistantId = liveID
        }
        if let turn = snapshot.activeProcessTurn {
            activeProcessTurn = turn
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
