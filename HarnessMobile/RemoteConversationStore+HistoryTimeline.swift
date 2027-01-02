import Foundation
import Combine
import SwiftUI
import UIKit

/// 远程 messages 快照的进程内单调版本（P0-B）：`RemoteConversationStore.swift` 不在本席位改动范围，
/// 无法在类内新增存储属性，故用进程级计数器实现 `messagesRevision`。
/// 任一远程 store 重建 messages 快照都会推进版本 → 只会更保守地让快照缓存失效，绝不返回陈旧消息；
/// 同一时刻只挂载一个远程聊天页，实际等价于按 store 版本。
@MainActor
internal enum RemoteTimelineRevision {
    static var counter = 0
}

@MainActor
extension RemoteConversationStore {

    /// 协议要求 `messagesRevision`（P0-B 快照缓存失效）：见 `RemoteTimelineRevision` 说明。
    var messagesRevision: Int { RemoteTimelineRevision.counter }

    // MARK: - 时间线派生缓存维护（仅在真实输入变更时调用）

    private static func isHistoryImageRole(_ item: RemoteHistoryItem) -> Bool {
        item.role == "user" || item.role == "assistant"
    }

    private static func flowTurnKeys(for item: RemoteHistoryItem) -> [Int] {
        var keys: [Int] = []
        if let turn = item.turn { keys.append(turn) }
        if item.id.hasPrefix("turn-"),
           let turn = Int(item.id.dropFirst("turn-".count)),
           "turn-\(turn)" == item.id,
           !keys.contains(turn) {
            keys.append(turn)
        }
        return keys
    }

    /// 一个 turn 内最后一条带正文的助手行（同 seq 取较小 id，与原 metadataRowIDs 口径一致）。
    private static func latestAssistantTextRowID(in bucket: [RemoteHistoryItem], turn: Int) -> String? {
        var best: (id: String, seq: Int)?
        for item in bucket where item.turn == turn && item.role == "assistant" && !item.text.isEmpty {
            if let existing = best, existing.seq >= item.seq { continue }
            best = (item.id, item.seq)
        }
        return best?.id
    }

    internal func historyItemsDidChange(_ items: [RemoteHistoryItem]) {
        let delta = history.lastItemsDelta
        if delta.isReset {
            rebuildTimelineFromScratch(items)
            startMissingRemoteAttachmentLoads(for: items)
        } else if deltaFlipsTimelineVisibility(delta) {
            // 既有行因更新而进出时间线（极少见：command 文本形态变化）：回退全量重建保持语义。
            rebuildTimelineFromScratch(items)
            startMissingRemoteAttachmentLoads(for: items)
        } else {
            applyTimelineDelta(delta)
            startMissingRemoteAttachmentLoads(for: delta.changedItems)
        }
        reconcileUnsequencedUsersWithHistory()
        reconcileReplyWindows()
        rebuildMessagesSnapshot()
        reconcilePendingBusySendsWithHistory(items)
    }

    private func deltaFlipsTimelineVisibility(_ delta: RemoteHistoryStore.ItemsDelta) -> Bool {
        guard !delta.updated.isEmpty else { return false }
        let insertedIDs = Set(delta.insertedFront.map(\.id)).union(delta.insertedBack.map(\.id))
        for item in delta.updated where !insertedIDs.contains(item.id) {
            let visible = !Self.isInternalPermissionCommand(item)
            let wasVisible = timelineMessageIndexByItemID[item.id] != nil
            if visible != wasVisible { return true }
        }
        return false
    }

    private func rebuildTimelineFromScratch(_ items: [RemoteHistoryItem]) {
        historyItemsByFlowTurn.removeAll(keepingCapacity: true)
        for item in items {
            for key in Self.flowTurnKeys(for: item) {
                historyItemsByFlowTurn[key, default: []].append(item)
            }
        }
        officialHistoryFlowCache.removeAll()
        turnFlowHistoryRevision.removeAll()

        var visible: [RemoteHistoryItem] = []
        var mappedMessages: [ChatMessage] = []
        var indexByItemID: [String: Int] = [:]
        var messageIDs: Set<UUID> = []
        var itemByMessageID: [UUID: RemoteHistoryItem] = [:]
        var baselineSeqs: Set<Int> = []
        var baselineClientIDs: Set<String> = []
        var attachmentIndex: [String: Set<String>] = [:]
        var byTurn: [Int: [RemoteHistoryItem]] = [:]
        for item in items {
            // /permission 与 /permission <value> 是权限桥接的内部命令，不进聊天时间线；
            // 其他 command/compaction 行与媒体快照不受影响。
            if Self.isInternalPermissionCommand(item) { continue }
            visible.append(item)
            // 全部历史项（普通正文、工具/思考/图片、结构化系统行、未知项兜底）都进入统一时间线；
            // 渲染时再由 conversationRow(for:) 决定走共享富行还是现有 MessageBubble。
            let mapped = mapTimelineMessage(item)
            indexByItemID[item.id] = mappedMessages.count
            mappedMessages.append(mapped)
            messageIDs.insert(mapped.id)
            itemByMessageID[mapped.id] = item
            baselineSeqs.insert(item.seq)
            if item.role == "user", let cid = normalizedClientMessageID(item.clientMessageId) {
                baselineClientIDs.insert(cid)
            }
            if let turn = item.turn { byTurn[turn, default: []].append(item) }
            if Self.isHistoryImageRole(item) {
                for image in item.images + item.unavailableImages {
                    let attachmentID = image.attachmentId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !attachmentID.isEmpty {
                        attachmentIndex[attachmentID, default: []].insert(item.id)
                    }
                }
            }
        }
        var rowByTurn: [Int: String] = [:]
        for (turn, bucket) in byTurn {
            if let rowID = Self.latestAssistantTextRowID(in: bucket, turn: turn) {
                rowByTurn[turn] = rowID
            }
        }
        var untagged: Set<String> = []
        for item in visible where item.turn == nil && item.role == "assistant" && !item.text.isEmpty {
            untagged.insert(item.id)
        }
        timelineHistory = visible
        timelineHistoryMessages = mappedMessages
        timelineMessageIndexByItemID = indexByItemID
        timelineMessageIDs = messageIDs
        historyItemByMessageID = itemByMessageID
        timelineBaselineSeqs = baselineSeqs
        timelineBaselineClientIDs = baselineClientIDs
        timelineItemsByAttachmentID = attachmentIndex
        metadataRowIDByTurn = rowByTurn
        metadataUntaggedTextRowIDs = untagged
        metadataRowIDsCache = Set(rowByTurn.values).union(untagged)
        // 用量/耗时 footer 与复制入口只挂在每轮最终助手正文（metadata 行）上，中间步骤/中间回复不重复挂载。
        for index in timelineHistoryMessages.indices {
            guard timelineHistoryMessages[index].role == .assistant,
                  let item = historyItemByMessageID[timelineHistoryMessages[index].id],
                  metadataRowIDsCache.contains(item.id) else { continue }
            timelineHistoryMessages[index].isTurnTail = true
            if let time = normalizedDate(item.time) {
                timelineHistoryMessages[index].footer = TurnUsageFooter(totalTokens: totalTokens(item.usage), time: time)
            }
        }
    }

    /// 增量应用：只在新增/更新的历史项上做映射与 metadata 局部重算，不重扫全量历史。
    private func applyTimelineDelta(_ delta: RemoteHistoryStore.ItemsDelta) {
        var affectedTurns: Set<Int> = []

        // 1) 官方过程分桶 + 受影响 turn 的 flow 版本
        if !delta.insertedFront.isEmpty {
            var byKey: [Int: [RemoteHistoryItem]] = [:]
            for item in delta.insertedFront {
                for key in Self.flowTurnKeys(for: item) { byKey[key, default: []].append(item) }
            }
            for (key, list) in byKey {
                historyItemsByFlowTurn[key] = list + (historyItemsByFlowTurn[key] ?? [])
                affectedTurns.insert(key)
            }
        }
        if !delta.insertedBack.isEmpty {
            var byKey: [Int: [RemoteHistoryItem]] = [:]
            for item in delta.insertedBack {
                for key in Self.flowTurnKeys(for: item) { byKey[key, default: []].append(item) }
            }
            for (key, list) in byKey {
                historyItemsByFlowTurn[key] = (historyItemsByFlowTurn[key] ?? []) + list
                affectedTurns.insert(key)
            }
        }
        for item in delta.updated {
            for key in Self.flowTurnKeys(for: item) {
                var bucket = historyItemsByFlowTurn[key] ?? []
                if let index = bucket.firstIndex(where: { $0.id == item.id }) {
                    bucket[index] = item
                } else {
                    bucket.append(item)
                    bucket.sort { $0.seq == $1.seq ? $0.id < $1.id : $0.seq < $1.seq }
                }
                historyItemsByFlowTurn[key] = bucket
                affectedTurns.insert(key)
            }
        }
        // 同 seq 多行（消息/结构化行）时保证桶内按 (seq,id) 全局稳定序，metadata 取行与 flow 顺序一致。
        for key in affectedTurns {
            historyItemsByFlowTurn[key]?.sort { $0.seq == $1.seq ? $0.id < $1.id : $0.seq < $1.seq }
        }
        for turn in affectedTurns {
            turnFlowHistoryRevision[turn, default: 0] &+= 1
        }

        // 2) 可见历史项/消息增量（内部 permission 命令不进入时间线）
        let frontVisible = delta.insertedFront.filter { !Self.isInternalPermissionCommand($0) }
        let backVisible = delta.insertedBack.filter { !Self.isInternalPermissionCommand($0) }
        let updatedVisible = delta.updated.filter { !Self.isInternalPermissionCommand($0) }
        if !frontVisible.isEmpty {
            let mapped = frontVisible.map { mapTimelineMessage($0) }
            let count = mapped.count
            if !timelineMessageIndexByItemID.isEmpty {
                for (id, index) in timelineMessageIndexByItemID {
                    timelineMessageIndexByItemID[id] = index + count
                }
            }
            timelineHistoryMessages.insert(contentsOf: mapped, at: 0)
            timelineHistory.insert(contentsOf: frontVisible, at: 0)
            for index in 0..<count {
                let item = frontVisible[index]
                let message = mapped[index]
                timelineMessageIndexByItemID[item.id] = index
                timelineMessageIDs.insert(message.id)
                historyItemByMessageID[message.id] = item
                timelineBaselineSeqs.insert(item.seq)
                if item.role == "user", let cid = normalizedClientMessageID(item.clientMessageId) {
                    timelineBaselineClientIDs.insert(cid)
                }
            }
        }
        if !backVisible.isEmpty {
            let mapped = backVisible.map { mapTimelineMessage($0) }
            let start = timelineHistoryMessages.count
            timelineHistoryMessages.append(contentsOf: mapped)
            timelineHistory.append(contentsOf: backVisible)
            for index in 0..<mapped.count {
                let item = backVisible[index]
                let message = mapped[index]
                timelineMessageIndexByItemID[item.id] = start + index
                timelineMessageIDs.insert(message.id)
                historyItemByMessageID[message.id] = item
                timelineBaselineSeqs.insert(item.seq)
                if item.role == "user", let cid = normalizedClientMessageID(item.clientMessageId) {
                    timelineBaselineClientIDs.insert(cid)
                }
            }
        }
        for item in updatedVisible {
            guard let index = timelineMessageIndexByItemID[item.id],
                  timelineHistory.indices.contains(index),
                  timelineHistoryMessages.indices.contains(index) else { continue }
            timelineHistory[index] = item
            remapHistoryMessage(itemID: item.id)
            timelineBaselineSeqs.insert(item.seq)
            if item.role == "user", let cid = normalizedClientMessageID(item.clientMessageId) {
                timelineBaselineClientIDs.insert(cid)
            }
        }
        for item in frontVisible + backVisible + updatedVisible where Self.isHistoryImageRole(item) {
            for image in item.images + item.unavailableImages {
                let attachmentID = image.attachmentId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !attachmentID.isEmpty {
                    timelineItemsByAttachmentID[attachmentID, default: []].insert(item.id)
                }
            }
        }

        // 3) metadata 行：只重算受新项影响的 turn；无 turn 的助手正文行单独维护
        for turn in affectedTurns {
            let oldID = metadataRowIDByTurn[turn]
            let newID = Self.latestAssistantTextRowID(in: historyItemsByFlowTurn[turn] ?? [], turn: turn)
            if oldID != newID {
                if let oldID { applyMetadataFlag(itemID: oldID, enabled: false) }
                if let newID { metadataRowIDByTurn[turn] = newID } else { metadataRowIDByTurn.removeValue(forKey: turn) }
            }
            if let newID { applyMetadataFlag(itemID: newID, enabled: true) }
        }
        for item in delta.insertedFront + delta.insertedBack + delta.updated where item.turn == nil && item.role == "assistant" {
            if !item.text.isEmpty && !Self.isInternalPermissionCommand(item) {
                // 新插入或内容更新的无 turn 助手正文行都需重新挂上 metadata 标记（更新时已重映射为新消息）。
                metadataUntaggedTextRowIDs.insert(item.id)
                applyMetadataFlag(itemID: item.id, enabled: true)
            } else if metadataUntaggedTextRowIDs.remove(item.id) != nil {
                applyMetadataFlag(itemID: item.id, enabled: false)
            }
        }
        metadataRowIDsCache = Set(metadataRowIDByTurn.values).union(metadataUntaggedTextRowIDs)
    }

    private func applyMetadataFlag(itemID: String, enabled: Bool) {
        guard let index = timelineMessageIndexByItemID[itemID],
              timelineHistory.indices.contains(index),
              timelineHistoryMessages.indices.contains(index) else { return }
        if enabled, timelineHistoryMessages[index].role == .assistant {
            timelineHistoryMessages[index].isTurnTail = true
            let item = timelineHistory[index]
            if let time = normalizedDate(item.time) {
                timelineHistoryMessages[index].footer = TurnUsageFooter(totalTokens: totalTokens(item.usage), time: time)
            }
        } else {
            timelineHistoryMessages[index].isTurnTail = false
            timelineHistoryMessages[index].footer = nil
        }
    }

    // MARK: - 尚未被权威正文替换的流式回复

    internal func beginStreamingReply(seq: Int?) {
        guard streamingReply == nil, let id = streamingDraftMessageID else { return }
        let earlier = liveMessages.lazy.filter { $0.sourceSeq == nil && self.sealedReplies[$0.id] == nil }
        var window = ReplyWindow(id: id, firstSeq: seq, afterSeq: replyBoundarySeq ?? streamCursor,
                                 precedingIDs: Set(earlier.map(\.id)).union(optimisticSends.map(\.message.id)))
        streamingReply = window
        if let seq { noteReplyBoundary(seq) }
    }

    /// 旧宿主可能缺轮号。下一轮的首个明确事件封住上一个区间，后来的同文不能跨轮认领。
    internal func noteReplyBoundary(_ seq: Int?) {
        guard let seq else { return }
        if let replyBoundarySeq, seq < replyBoundarySeq { return }
        replyBoundarySeq = seq
        boundSealedWindows(before: seq)
    }

    /// 用新边界 seq 收紧旧 sealed 窗口的 nextSeq（不越过各自 position，不改已更紧的上界）。
    internal func boundSealedWindows(before seq: Int?) {
        guard let seq else { return }
        for id in Array(sealedReplies.keys) {
            guard let window = sealedReplies[id], seq > window.position else { continue }
            if window.nextSeq == nil || seq < (window.nextSeq ?? seq) { sealedReplies[id]?.nextSeq = seq }
        }
    }

    /// 最终事件使用 streamingReply.historyReplyID 前的身份复核：必须就是本次最终 seq/正文，且非空步骤残留。
    internal func validatedHistoryReplyID(_ window: ReplyWindow?, seq: Int?, text: String) -> UUID? {
        guard let window, !window.sawEmptyMessage, let bound = window.historyReplyID,
              window.finalSeq == nil || window.finalSeq == seq else { return nil }
        guard let index = timelineHistoryMessages.indices.first(where: { timelineHistoryMessages[$0].id == bound }) else {
            return nil
        }
        let item = timelineHistory[index]
        guard item.role == "assistant", !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if let seq, item.seq != seq { return nil }
        if item.text != text, item.text.trimmingCharacters(in: .whitespacesAndNewlines) != text.trimmingCharacters(in: .whitespacesAndNewlines) {
            return nil
        }
        return bound
    }

    /// 记录本轮最终 assistant ID 并挂 tail/footer（若历史已有本轮尾行则不重复挂到 live 上一步）。
    internal func markFinalAssistantTail(forTurn turn: Int?, at time: Date?) {
        if let turn, metadataRowIDByTurn[turn] != nil { return }
        guard let id = currentTurnFinalAssistantID ?? lastLiveAssistantID,
              let index = liveMessages.firstIndex(where: { $0.id == id && $0.role == .assistant }) else { return }
        if let seq = liveMessages[index].sourceSeq, timelineBaselineSeqs.contains(seq) { return }
        if let turn, let rowTurn = liveMessages[index].turn, rowTurn != turn { return }
        liveMessages[index].isTurnTail = true
        if liveMessages[index].footer == nil, let time {
            liveMessages[index].footer = TurnUsageFooter(totalTokens: 0, time: time)
        }
    }

    /// 窗口对应的权威最终 assistant：
    /// ① assistant/message 已落定身份（message id / 事件 seq）时按历史项精确对应，未落盘前不拿别的行顶替；
    /// ② 否则只在窗口边界 [lower, nextSeq/endSeq] 内取同 turn 的最后一条 assistant（空文本/纯工具同样是最终项）；
    /// ③ 没有结束边界时不认同轮中间 assistant，避免隐藏仍在流式的最终草稿。
    private func authoritativeReplyID(_ window: ReplyWindow, turn: Int?, text: String? = nil) -> UUID? {
        if let wireID = window.finalWireID, !wireID.isEmpty {
            for index in timelineHistory.indices where timelineHistory[index].id == wireID {
                if let id = finalReplyMessageID(at: index, window: window, turn: turn) { return id }
            }
            if window.finalSeq == nil { return nil }
        }
        if let finalSeq = window.finalSeq {
            // P2-3：遍历所有同 seq 的 assistant 候选，取满足轮次/边界者，不因第一条不符直接放弃。
            for index in timelineHistory.indices where timelineHistory[index].seq == finalSeq
                && timelineHistory[index].role == "assistant" {
                if let id = finalReplyMessageID(at: index, window: window, turn: turn) { return id }
            }
            // 已知最终项身份但尚未落盘：不能用同轮其它 assistant 顶替。
            return nil
        }
        let lower = window.firstSeq ?? window.afterSeq
        var index = insertionIndex(after: lower, in: timelineHistoryMessages)
        if window.firstSeq != nil {
            while index > 0, timelineHistory[index - 1].seq == lower { index -= 1 }
        }
        // 缺轮号且没有结束边界时，下一条用户消息就是本轮上界。
        var nextSeq = window.nextSeq
        let endSeq = window.endSeq
        if turn == nil, nextSeq == nil, endSeq == nil,
           let nextUser = timelineHistory.first(where: { $0.seq > lower && $0.role == "user" })?.seq {
            nextSeq = nextUser
        }
        var best: (id: UUID, text: String)?
        while index < timelineHistory.count {
            let item = timelineHistory[index]
            // 无论 turn 是否已知，先检查窗口边界；时间线按 (seq,id) 有序，越界即可停止。
            if let nextSeq, item.seq >= nextSeq { break }
            if let endSeq, item.seq > endSeq { break }
            if item.role == "assistant", turn == nil || item.turn == nil || item.turn == turn {
                best = (timelineHistoryMessages[index].id, item.text)
            }
            index += 1
        }
        guard let best else { return nil }
        // 正文兜底只认非空窗口正文（防止空窗口/空步骤误绑历史中间或空行）。
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        // 没有 assistant/message 的精确身份时，必须证明历史已追平窗口边界：
        // 终态轮的 lifecycle 行已入历史，或历史水位已越过 endSeq/nextSeq。
        // 否则窗口里的 assistant 可能只是落盘滞后的中间行，不能拿它替换 sealed 残文。
        if window.finalSeq == nil {
            let caughtUp: Bool
            if let turn {
                caughtUp = historyHasTerminalTurn(turn)
                    || (nextSeq.map { historyReached($0) } ?? false)
                    || (endSeq.map { historyReached($0) } ?? false)
            } else if let nextSeq {
                caughtUp = historyReached(nextSeq)
            } else {
                caughtUp = (endSeq.map { historyReached($0) } ?? false) || best.text == text
            }
            guard caughtUp else { return nil }
        }
        // 历史项必须至少覆盖窗口已流出的非空正文；空行或更短的中间行不能替换窗口/残文。
        if best.text.isEmpty || !best.text.hasPrefix(text) { return nil }
        return best.id
    }

    /// 精确身份对应的历史最终项必须仍在该窗口边界与轮次内。
    private func finalReplyMessageID(at index: Int, window: ReplyWindow, turn: Int?) -> UUID? {
        guard timelineHistory.indices.contains(index),
              timelineHistoryMessages.indices.contains(index) else { return nil }
        let item = timelineHistory[index]
        guard item.role == "assistant" else { return nil }
        if let turn, let other = item.turn, other != turn { return nil }
        if item.seq < (window.firstSeq ?? window.afterSeq) { return nil }
        if let next = window.nextSeq, item.seq >= next { return nil }
        if let end = window.endSeq, item.seq > end { return nil }
        return timelineHistoryMessages[index].id
    }

    /// 只认权威历史证据（不用 SSE 的 turn/end）：该轮的终态 lifecycle 行是否已落盘。
    private func historyHasTerminalTurn(_ turn: Int) -> Bool {
        if historyTerminalTurns.contains(turn) { return true }
        return history.items.contains { $0.turn == turn && canonicalTerminalKind($0.turnLifecycleState) != nil }
    }

    /// 历史快照的最后一个 seq 是否已越过给定边界（历史已追平该事件）。
    private func historyReached(_ seq: Int?) -> Bool {
        guard let seq else { return false }
        return (history.items.last?.seq ?? Int.min) >= seq
    }

    /// 新快照的起点已经越过窗口边界：旧临时行在已加载窗口里再也找不到自己的位置。
    private func historyStartsAfterReplyWindow(_ window: ReplyWindow) -> Bool {
        // P2-1：已知最终身份但当前窗口找不到对应行时保留唯一 live 残文，不能历史/残文都无。
        if window.finalSeq != nil || !(window.finalWireID ?? "").isEmpty { return false }
        guard let first = timelineHistory.first?.seq else { return false }
        if let next = window.nextSeq, first >= next { return true }
        if let end = window.endSeq, first > end { return true }
        return false
    }

    /// history.$items 的发布发生在赋值前，始终查询已经更新的 timelineHistory。
    private func reconcileReplyWindows() {
        if var current = streamingReply {
            let liveText = streamingDraftText + pendingStreamingText
            current.historyReplyID = authoritativeReplyID(current, turn: streamingDraftTurn, text: liveText)
            streamingReply = current
            if current.historyReplyID != nil { removeOfficialReplies([current.id]) }
        }
        guard !sealedReplies.isEmpty else { return }
        var replaced = Set<UUID>()
        for row in liveMessages {
            guard let window = sealedReplies[row.id] else { continue }
            // 只按该窗口自己的最终 assistant 或“新窗口首 seq 已越过窗口边界”移除；
            // 旧分页被截断、落盘滞后、空文本最终行未到都不能连带清掉当前残文。
            if authoritativeReplyID(window, turn: row.turn, text: row.text) != nil
                || historyStartsAfterReplyWindow(window) {
                replaced.insert(row.id)
            }
        }
        if !replaced.isEmpty { liveMessages.removeAll { replaced.contains($0.id) } }
    }

    /// 官方过程也按 messageID 合并。只撤对应的临时 reply，保留工具、思考和待收口区间。
    internal func removeOfficialReplies(_ ids: Set<UUID>) {
        guard !ids.isEmpty, var timeline = officialLiveTimeline else { return }
        let keys = Set(ids.map(\.uuidString))
        let oldCount = timeline.entries.count
        var pending = officialLivePendingStartIndex
        for index in timeline.entries.indices.reversed() {
            guard case .reply(let reply) = timeline.entries[index], keys.contains(reply.messageID) else { continue }
            timeline.entries.remove(at: index)
            if let start = pending, index < start { pending = start - 1 }
        }
        guard oldCount != timeline.entries.count else { return }
        officialLivePendingStartIndex = pending
        officialLiveTimeline = timeline
        bumpActivityRevision()
    }

    /// SSE 结束、权威历史先结束、插话换轮共用此出口。先取走未刷新的最后一批字，再清缓冲。
    @discardableResult
    internal func sealStreamingReply(turn: Int?, endSeq: Int?, at time: Date?) -> Bool {
        guard var window = streamingReply, window.id == streamingDraftMessageID else { return false }
        let text = streamingDraftText + pendingStreamingText
        streamingReply = nil
        resetStreamingDraftText()
        window.endSeq = endSeq
        let owner = streamingDraftTurn ?? turn
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              authoritativeReplyID(window, turn: owner, text: text) == nil else {
            removeOfficialReplies([window.id])
            return false
        }
        var row = ChatMessage(role: .assistant, text: text, id: window.id, sourceSeq: nil, turn: owner)
        row.isTurnTail = true
        if let time { row.footer = TurnUsageFooter(totalTokens: 0, time: time) }
        sealedReplies[row.id] = window
        upsertLiveMessage(row, seq: nil)
        return true
    }

    /// 历史始终按 (seq,id) 有序。二分查插槽，不把 chunk/end 的序号写入消息或 UUID 映射。
    private func insertionIndex(after seq: Int, in rows: [ChatMessage]) -> Int {
        var low = 0
        var high = rows.count
        while low < high {
            let mid = low + (high - low) / 2
            if let value = rows[mid].sourceSeq, value <= seq { low = mid + 1 }
            else { high = mid }
        }
        return low
    }

    /// 无 seq 行按各自锚点落位：sealed 回复按窗口区间；live/乐观用户按 turn、发送边界 seq、clientMessageId；
    /// 其余保持接收顺序。历史行先固定，再按槽位一次性插入。
    private func appendUnsequenced(_ rows: [ChatMessage], to result: inout [ChatMessage]) {
        guard !rows.isEmpty else { return }
        let realRows = result
        var boundaries = unsequencedUserBoundarySeq
        for optimistic in optimisticSends {
            boundaries[optimistic.message.id] = optimistic.boundarySeq
        }
        var sealedSlots: [UUID: Int] = [:]
        var precedingAnchors: [UUID: Int] = [:]
        for row in rows {
            guard let window = sealedReplies[row.id] else { continue }
            var slot = insertionIndex(after: window.position, in: realRows)
            if let turn = row.turn {
                while slot > 0, let prior = realRows[slot - 1].turn, prior > turn { slot -= 1 }
                while slot < realRows.count, let next = realRows[slot].turn, next < turn { slot += 1 }
            }
            sealedSlots[row.id] = slot
            for id in window.precedingIDs {
                precedingAnchors[id] = min(precedingAnchors[id] ?? slot, slot)
            }
        }
        var placements: [(slot: Int, priority: Int, order: Int, row: ChatMessage)] = []
        for (order, row) in rows.enumerated() {
            let slot: Int
            var priority = 0
            if let sealed = sealedSlots[row.id] {
                slot = sealed
                priority = 1
            } else if row.role == .user {
                var userSlot = unsequencedUserSlot(row, in: realRows, boundaries: boundaries)
                // 更早的无 seq 用户行曾排在某个 sealed 回复之前：没有更准锚点时仍贴着该回复。
                if userSlot == realRows.count, let anchor = precedingAnchors[row.id] { userSlot = anchor }
                slot = userSlot
            } else {
                slot = realRows.count
                priority = 1
            }
            placements.append((slot: slot, priority: priority, order: order, row: row))
        }
        placements.sort { lhs, rhs in
            if lhs.slot != rhs.slot { return lhs.slot < rhs.slot }
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return lhs.order < rhs.order
        }
        var inserted = 0
        for placement in placements {
            result.insert(placement.row, at: min(placement.slot + inserted, result.count))
            inserted += 1
        }
    }

    /// 无 seq 用户行的落位：同 turn 的历史 user → 该 turn 首个 assistant → 发送边界 seq → 历史最后一条 user 之后的 assistant。
    private func unsequencedUserSlot(_ row: ChatMessage,
                                     in realRows: [ChatMessage],
                                     boundaries: [UUID: Int]) -> Int {
        if let turn = row.turn {
            // P2-2：放在该 turn 最后一条 user 之后、第一条 assistant 之前；同槽位由 order 保持到达顺序。
            if let lastUser = realRows.lastIndex(where: { $0.role == .user && $0.turn == turn }) { return lastUser + 1 }
            if let index = realRows.firstIndex(where: { $0.role == .assistant && $0.turn == turn }) { return index }
        }
        if let boundary = boundaries[row.id] {
            return insertionIndex(after: boundary, in: realRows)
        }
        // 没有 turn/边界：至少落在历史最后一条用户消息之后的下一轮 assistant 之前。
        if let lastUser = realRows.lastIndex(where: { $0.role == .user }),
           let assistant = realRows[(lastUser + 1)...].firstIndex(where: { $0.role == .assistant }) {
            return assistant
        }
        return realRows.count
    }

    /// 记录无 seq 用户行的定位/对账身份；带 seq 的行由 seq 直接对账。
    internal func noteLiveUserIdentity(_ message: ChatMessage, clientMessageID: String?, boundary: Int?) {
        if let cid = normalizedClientMessageID(clientMessageID) {
            liveUserClientMessageIDs[message.id] = cid
        }
        if message.sourceSeq == nil, let boundary {
            unsequencedUserBoundarySeq[message.id] = boundary
        }
    }

    /// 历史确认后删除无 seq 的乐观/live 用户行。
    /// R3：在途普通提交只认自己的 cid/UUID 精确命中结算；boundary+同文只做已落位展示去重，
    /// 绝不清除在途 activeSendClientMessageID / activeRestoreSnapshot / pendingRetry / sendTask。
    internal func reconcileUnsequencedUsersWithHistory() {
        let historyUsers = timelineHistory.filter { $0.role == "user" }
        let confirmedCIDs = timelineBaselineClientIDs
        if !optimisticSends.isEmpty {
            var exactConfirmed = Set<String>()
            var displayOnlyConfirmed = Set<String>()
            for optimistic in optimisticSends {
                let cid = optimistic.clientMessageId
                if confirmedCIDs.contains(cid) || timelineMessageIDs.contains(optimistic.message.id) {
                    exactConfirmed.insert(cid)
                    continue
                }
                // 在途 submission（activeSend / activeRestoreSnapshot / pendingRetry）绝不走文本兜底。
                let inFlight = activeSendClientMessageID == cid
                    || activeRestoreSnapshot?.clientMessageId == cid
                    || pendingRetry?.clientMessageId == cid
                if !inFlight, let boundary = optimistic.boundarySeq,
                   historyUsers.contains(where: { $0.seq > boundary && Self.busySendTextMatches(optimistic.text, $0.text) }) {
                    displayOnlyConfirmed.insert(cid)
                }
            }
            let removedCIDs = exactConfirmed.union(displayOnlyConfirmed)
            if !removedCIDs.isEmpty { optimisticSends.removeAll { removedCIDs.contains($0.clientMessageId) } }
            // 只有自己的 cid/UUID 精确确认才结算在途运行态；文本兜底连 activeSend 都不碰。
            if let active = activeSendClientMessageID, exactConfirmed.contains(active),
               !optimisticSends.contains(where: { $0.clientMessageId == active }) {
                if let snapshot = activeRestoreSnapshot, exactConfirmed.contains(snapshot.clientMessageId) {
                    draftStore.finish(snapshot, accepted: true)
                    cleanupStagedFiles(snapshot.content.files)
                }
                activeSendClientMessageID = nil
                didHandOffActiveSend = false
                activeRestoreSnapshot = nil
                activeRestoreFiles = []
                sendTask = nil
            }
            if let retry = pendingRetry, exactConfirmed.contains(retry.clientMessageId) { clearPendingRetry() }
        }
        guard liveMessages.contains(where: { $0.role == .user && $0.sourceSeq == nil }) else { return }
        var removed = Set<UUID>()
        for row in liveMessages where row.role == .user && row.sourceSeq == nil {
            if timelineMessageIDs.contains(row.id) { removed.insert(row.id); continue }
            if let cid = liveUserClientMessageIDs[row.id], confirmedCIDs.contains(cid) {
                removed.insert(row.id)
                continue
            }
            if let boundary = unsequencedUserBoundarySeq[row.id],
               historyUsers.contains(where: { $0.seq > boundary && Self.busySendTextMatches(row.text, $0.text) }) {
                removed.insert(row.id)
            }
        }
        if !removed.isEmpty { liveMessages.removeAll { removed.contains($0.id) } }
    }

    /// 组合 history 基线与 live/乐观/流式草稿，写入完整消息快照（只在输入变化时调用）。
    internal func rebuildMessagesSnapshot() {
        var result = timelineHistoryMessages
        var seenSeqs = timelineBaselineSeqs
        var seenIDs = timelineMessageIDs
        // upsertLiveMessage 已对带 seq 的 live 排序，nil 部分保留接收顺序。
        var loose: [ChatMessage] = []
        for live in liveMessages {
            if let seq = live.sourceSeq, seenSeqs.contains(seq) { continue }
            guard seenIDs.insert(live.id).inserted else { continue }
            guard let seq = live.sourceSeq else { loose.append(live); continue }
            seenSeqs.insert(seq)
            if let last = result.last?.sourceSeq, last > seq {
                result.insert(live, at: insertionIndex(after: seq, in: result))
            } else {
                result.append(live)
            }
        }
        for optimistic in optimisticSends where !timelineBaselineClientIDs.contains(optimistic.clientMessageId) {
            loose.append(optimistic.message)
        }
        appendUnsequenced(loose, to: &result)
        if isSending, !hasFinalAssistantForCurrentTurn, streamingReply?.historyReplyID == nil,
           !streamingDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let draftID: UUID
            if let existing = streamingDraftMessageID {
                draftID = existing
            } else {
                // 不在 getter 里写 @Published 状态；用本 store 内稳定回退。
                draftID = stableMessageID(for: "remote-draft-\(history.sessionID)")
            }
            result.append(ChatMessage(role: .assistant,
                                      text: streamingDraftText,
                                      id: draftID,
                                      sourceSeq: nil,
                                      turn: streamingDraftTurn ?? rawLiveActivityGroup?.turn))
        }
        messagesSnapshot = result
        RemoteTimelineRevision.counter &+= 1
    }

    private func remapHistoryMessage(itemID: String) {
        guard let index = timelineMessageIndexByItemID[itemID],
              timelineHistory.indices.contains(index),
              timelineHistoryMessages.indices.contains(index) else { return }
        let item = timelineHistory[index]
        let mapped = mapTimelineMessage(item)
        let old = timelineHistoryMessages[index]
        timelineHistoryMessages[index] = mapped
        if old.id != mapped.id {
            historyItemByMessageID.removeValue(forKey: old.id)
            timelineMessageIDs.remove(old.id)
            historyItemByMessageID[mapped.id] = item
            timelineMessageIDs.insert(mapped.id)
        } else {
            historyItemByMessageID[mapped.id] = item
        }
    }

    internal func remapHistoryItems(withAttachmentID attachmentID: String) {
        guard let itemIDs = timelineItemsByAttachmentID[attachmentID], !itemIDs.isEmpty else { return }
        for itemID in itemIDs { remapHistoryMessage(itemID: itemID) }
        rebuildMessagesSnapshot()
    }

    /// 清失败标记后只重映射受影响行（下一轮预取再按需重试），替代全量清空后等待整表重算。
    internal func clearRemoteAttachmentFailuresAndRemap() {
        guard !remoteAttachmentFailed.isEmpty else { return }
        let failed = remoteAttachmentFailed
        remoteAttachmentFailed.removeAll()
        var changed = false
        for attachmentID in failed {
            guard let itemIDs = timelineItemsByAttachmentID[attachmentID] else { continue }
            for itemID in itemIDs {
                remapHistoryMessage(itemID: itemID)
                changed = true
            }
        }
        if changed { rebuildMessagesSnapshot() }
    }

    /// 本地刚发图片/回声更新后，已映射的历史用户行需重映射以注入真实像素。
    internal func remapHistoryUserItems(seq: Int? = nil, clientMessageID: String? = nil, all: Bool = false) {
        let normCID = normalizedClientMessageID(clientMessageID)
        var changed = false
        for index in timelineHistory.indices where timelineHistory[index].role == "user" {
            let item = timelineHistory[index]
            if !all {
                let matchSeq = seq.map { item.seq == $0 } ?? false
                let matchCID = normCID.map { normalizedClientMessageID(item.clientMessageId) == $0 } ?? false
                guard matchSeq || matchCID else { continue }
            }
            remapHistoryMessage(itemID: item.id)
            changed = true
        }
        if changed { rebuildMessagesSnapshot() }
    }

    /// 插件 `/permission` 桥接产生的命令行：name 为 permission，或 done 行无 name 但文本是已知输出形状。
    private static func isInternalPermissionCommand(_ item: RemoteHistoryItem) -> Bool {
        guard item.kind == "command", item.role == nil else { return false }
        let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name == "permission" { return true }
        let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.hasPrefix("current preset ") || text.hasPrefix("preset ") || text.hasPrefix("unknown preset")
    }

    /// 远程会话信息/媒体 Sheet：来自真实已加载历史项与已取回的图片字节。
    var remoteMediaSnapshot: SessionMediaSnapshot {
        SessionMediaSnapshot(remoteHistoryItems: history.items, attachmentData: remoteAttachmentCache)
    }


    // MARK: - 远程历史基线映射（保留 task-22 口径）

    internal func stableMessageID(for rawID: String) -> UUID {
        if let uuid = UUID(uuidString: rawID) { return uuid }
        if let existing = fallbackMessageIDs[rawID] { return existing }
        let generated = UUID()
        fallbackMessageIDs[rawID] = generated
        return generated
    }

    internal func normalizedDate(_ raw: Double?) -> Date? {
        guard let raw, raw.isFinite, raw > 0 else { return nil }
        // 与既有 RemoteSessionRowView 的时间戳口径一致：大于 1e11 视为毫秒，否则视为秒。
        let seconds = raw > 100_000_000_000 ? raw / 1000 : raw
        guard seconds.isFinite, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    internal func totalTokens(_ usage: RemoteTokenUsage?) -> Int {
        guard let usage else { return 0 }
        return usage.uncachedInputTokens + usage.outputTokens + usage.cacheReadTokens + usage.cacheWriteTokens
    }

    internal func baselineMessageID(for item: RemoteHistoryItem) -> UUID {
        if let owner = seqMessageIDOwners[item.seq] {
            if owner == item.id, let existing = seqMessageIDs[item.seq] { return existing }
            // 同一 seq 出现多条历史项（如消息与结构化行）时，后续项按 item.id 单独派生稳定 UUID，避免 ForEach 重复 id。
            return stableMessageID(for: "item:\(item.id)")
        }
        if let existing = seqMessageIDs[item.seq] {
            // live 事件先占用了该 seq 的 UUID：首个历史项接管它，保证刷新后与 live/乐观行同一身份。
            seqMessageIDOwners[item.seq] = item.id
            return existing
        }
        let id = stableMessageID(for: item.id)
        seqMessageIDs[item.seq] = id
        seqMessageIDOwners[item.seq] = item.id
        return id
    }

    /// 历史项 → 时间线 ChatMessage：保留稳定 UUID、seq、角色与真实图片；尾标记/footer 在元数据行确定后统一挂载，富行内容由 conversationRow 提供。
    private func mapTimelineMessage(_ item: RemoteHistoryItem) -> ChatMessage {
        let role: ChatMessage.Role
        switch item.role {
        case "user": role = .user
        case "assistant": role = .assistant
        default: role = .tool // 系统/结构化/未知原始行：不参与 lastAssistant/copy 判定，只走富行映射
        }
        let text = (role == .user || role == .assistant) ? item.text : ""
        var message = ChatMessage(role: role,
                                  text: text,
                                  id: baselineMessageID(for: item),
                                  sourceSeq: item.seq,
                                  turn: item.turn)
        if role == .user || role == .assistant {
            if !item.fileChanges.isEmpty {
                message.changedFiles = item.fileChanges.map { change in
                    TurnChangedFile(path: change.path, added: change.added, removed: change.removed)
                }
            }
            if !item.presentedFiles.isEmpty {
                message.presentedFiles = item.presentedFiles.map { file in
                    TurnPresentedFile(path: file.path, description: file.description)
                }
            }
        }
        if role == .user || role == .assistant {
            if role == .user,
               let localImages = localSentImagesForUserItem(item),
               !localImages.isEmpty {
                message.images = localImages
                localSentImagesBySeq[item.seq] = localImages
            } else {
                let images = historyImages(for: item)
                if !images.isEmpty { message.images = images }
            }
        }
        return message
    }

    /// 本次 store 生命周期内发出的图片按 clientMessageId 或 seq 命中历史/回声用户项时才注入真实像素。
    private func localSentImagesForUserItem(_ item: RemoteHistoryItem) -> [ChatImageAttachment]? {
        if let cid = normalizedClientMessageID(item.clientMessageId),
           let images = localSentImagesByClientID[cid], !images.isEmpty {
            return images
        }
        return localSentImagesBySeq[item.seq]
    }

    // MARK: - 统一富行映射（复用 RemoteHistoryUIMapper / ConversationRowView）

    func conversationRow(for message: ChatMessage) -> ConversationRow? {
        // 命中本地真实图片的 user 项：让 ChatView 走 MessageBubble/LocalChatUIMapper，可点开预览。
        if message.role == .user, !message.images.isEmpty {
            return nil
        }
        guard let item = historyItemByMessageID[message.id] else { return nil }
        let showMetadata = metadataRowIDsCache.contains(item.id)
        var row = RemoteHistoryUIMapper.row(for: item, showMetadata: showMetadata)
        if case .message(var messageRow) = row {
            if !message.images.isEmpty {
                messageRow.images = LocalChatUIMapper.conversationImages(from: message.images)
            }
            if let activity = messageRow.activity {
                let turn = item.turn ?? activity.turn
                if let liveTurn = rawLiveActivityGroup?.turn, let turn, turn == liveTurn {
                    // 当前实时轮优先由 ChatView 的 live ActivityBlock（backend=.remote）展示；历史行同轮不再重复。
                    messageRow.activity = nil
                } else {
                    messageRow.activity = decoratedActivityGroup(activity, fallbackTurn: item.turn)
                }
            }
            row = .message(messageRow)
        }
        switch row {
        case .system:
            return row
        case .message(let messageRow):
            // 工具调用/思考步骤/图片/未知块/无正文占位：走共享 ConversationRowView。
            if messageRow.activity != nil
                || !messageRow.images.isEmpty
                || !messageRow.unsupportedBlocks.isEmpty
                || messageRow.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return row
            }
            // 纯正文 user/assistant 继续走现有 MessageBubble，保留复制与用量/时间 footer。
            return nil
        }
    }

    var activityDisplayBackend: ActivityDisplayBackend { .remote }

    var liveActivityGroup: ConversationActivityGroup? {
        guard let raw = rawLiveActivityGroup else { return nil }
        return decoratedActivityGroup(raw, fallbackTurn: raw.turn, isLive: true)
    }

    func activityGroup(for message: ChatMessage) -> ConversationActivityGroup? { nil }


    // MARK: - 轮次 / 审批 / 活动过程 / 历史分页 / 本机专属默认

    var hasMoreHistory: Bool { history.hasMore }
    var isLoadingOlderHistory: Bool { history.isLoadingOlder || olderLoadInFlight }
    // 远程 refresh/首次加载/轮询/翻页任一在途时，loadOlderHistory 会直接返回 false；不可当成空页。
    var isOlderHistoryStoreBusy: Bool {
        olderLoadInFlight || history.isLoadingOlder || history.isLoading || history.isRefreshing
    }
    var olderHistoryError: String? { history.olderErrorMessage }
    var usesExplicitOlderHistoryLoading: Bool { true }
    var showsLiveActivityBlock: Bool {
        guard let group = rawLiveActivityGroup else { return false }
        return !group.isEmpty
    }

    /// 显式翻页：一次调用只请求一页，页大小、游标与 hasMore 语义由 RemoteHistoryStore 维护。
    /// 返回 true 仅表示有新的历史项进入时间线（可恢复阅读锚点）；返回 false 不表示已到最早——是否到头只看 `hasMoreHistory`。
    func loadOlderHistory() async -> Bool {
        guard !olderLoadInFlight,
              history.hasMore,
              !history.isLoadingOlder,
              !history.isLoading,
              !history.isRefreshing else { return false }
        let beforeFirstID = history.items.first?.id
        let versionBefore = history.itemsVersion
        olderLoadInFlight = true
        defer {
            olderLoadInFlight = false
            if pendingAuthoritativeRefreshAfterOlderLoad {
                pendingAuthoritativeRefreshAfterOlderLoad = false
                diagnosticFlag("refreshAfterOlderLoad")
                Task { @MainActor [weak self] in
                    await self?.refreshRemote()
                }
            }
        }
        await history.loadOlder()
        guard !Task.isCancelled else { return false }
        let publishedDelta = history.itemsVersion != versionBefore
        if publishedDelta {
            // 只预取本页新增/更新的历史项，不再每页全量扫描 history.items。
            startMissingRemoteAttachmentLoads(for: history.lastItemsDelta.changedItems)
        }
        if history.olderErrorMessage == nil { clearRemoteAttachmentFailuresAndRemap() }
        reconcileRuntimeStateWithAuthoritativeHistory("olderLoad")
        // reset 回退（同 seq 跨页边界）时不能只看增量列表，mergeOlder 只增不减，按有新增行处理。
        let addedRows = publishedDelta
            && (history.lastItemsDelta.isReset || history.lastItemsDelta.hasInsertions)
        return addedRows || history.items.first?.id != beforeFirstID
    }


    private func remoteHistoryTarget(forTurn entry: TurnOutlineEntry, nextSeq: Int?) -> RemoteHistoryItem? {
        let upper = nextSeq ?? Int.max
        let items = history.jumpVisibleItems
        let matches = items.filter { item in
            if item.turn == entry.turn { return true }
            return item.seq >= entry.seq && item.seq < upper
        }
        guard !matches.isEmpty else { return nil }
        let ordered = matches.sorted { lhs, rhs in
            lhs.seq == rhs.seq ? lhs.id < rhs.id : lhs.seq < rhs.seq
        }
        guard let target = ordered.first(where: { $0.role == "user" || $0.role == "assistant" }) ?? ordered.first,
              !Self.isInternalPermissionCommand(target) else { return nil }
        return target
    }

    /// 读取已映射时间线的稳定 UUID：只查索引，不调用 baselineMessageID，无副作用。
    private func mappedMessageID(forHistoryItemID itemID: String) -> UUID? {
        guard let index = timelineMessageIndexByItemID[itemID],
              timelineHistoryMessages.indices.contains(index) else { return nil }
        return timelineHistoryMessages[index].id
    }

    /// live-only / 乐观 / 草稿兜底：从统一 messages 快照按 turn 字段或 seq 区间定位（纯读）。
    private func remoteLiveMessageID(forTurn entry: TurnOutlineEntry, nextSeq: Int?) -> UUID? {
        let upper = nextSeq ?? Int.max
        let snapshot = messages
        let candidates = snapshot.filter { message in
            guard message.role == .user || message.role == .assistant else { return false }
            if let turn = message.turn, turn == entry.turn { return true }
            if let seq = message.sourceSeq { return seq >= entry.seq && seq < upper }
            return false
        }
        guard !candidates.isEmpty else { return nil }
        let ordered = candidates.sorted { lhs, rhs in
            let leftSeq = lhs.sourceSeq ?? Int.max
            let rightSeq = rhs.sourceSeq ?? Int.max
            if leftSeq != rightSeq { return leftSeq < rightSeq }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        guard let target = ordered.first(where: { $0.role == .user }) ?? ordered.first else { return nil }
        // live-only 命中后回读统一 messages，确认该稳定 UUID 仍在（未被完成/重连清掉）；不强制刷新、不丢 live。
        let current = messages
        return current.contains(where: { $0.id == target.id }) ? target.id : nil
    }

    /// 在本机已加载/暂存的远程历史项中定位目标轮（turn == wire 轮号，或 seq 落在该轮事件区间内），返回稳定 ChatMessage UUID。
    /// 命中暂存页时先合并发布（映射在 @Published items 的同步回调里完成），再从已映射时间线读 UUID；
    /// 不在 commit 之前调用 baselineMessageID，避免提前写 seqMessageIDOwners 等缓存。
    private func remoteMessageID(forTurn entry: TurnOutlineEntry, nextSeq: Int?) -> UUID? {
        if let target = remoteHistoryTarget(forTurn: entry, nextSeq: nextSeq) {
            if jumpBatchActive { finishOlderJumpBatch(publish: true) }
            if let id = mappedMessageID(forHistoryItemID: target.id) { return id }
        }
        return remoteLiveMessageID(forTurn: entry, nextSeq: nextSeq)
    }

    /// 结束跳转批量：publish=true 合并发布暂存页（items/游标/hasMore/错误/anchor 一次写入），false 丢弃。
    /// 附件增量预取、失败重试与运行态对账在批量结束时只做一次，避免每页全量重算。
    private func finishOlderJumpBatch(publish: Bool) {
        guard jumpBatchActive else { return }
        if publish {
            let published = history.commitOlderJumpBatch()
            jumpBatchActive = false
            if published {
                startMissingRemoteAttachmentLoads(for: history.lastItemsDelta.changedItems)
            }
            if history.olderErrorMessage == nil { clearRemoteAttachmentFailuresAndRemap() }
            reconcileRuntimeStateWithAuthoritativeHistory("jumpOlderLoad")
        } else {
            history.cancelOlderJumpBatch()
            jumpBatchActive = false
        }
        olderLoadInFlight = false
        if pendingAuthoritativeRefreshAfterOlderLoad {
            pendingAuthoritativeRefreshAfterOlderLoad = false
            diagnosticFlag("refreshAfterOlderLoad")
            Task { @MainActor [weak self] in
                await self?.refreshRemote()
            }
        }
    }

    /// 轮次导航跳转（远程）：不用 beforeSeq=entry.seq+1 拿孤页、不拼窗口、不动 streamCursor；
    /// 跨页跳转在 RemoteHistoryStore 暂存多页，结束时一次性发布（items/游标/hasMore/错误），
    /// 每页消费之间仍检查取消、切会话、authorityGeneration；流式生成可与暂存翻页并存。
    func jumpToTurn(_ entry: TurnOutlineEntry, nextSeq: Int? = nil) async throws -> UUID {
        try Task.checkCancellation()
        let sid = sessionID
        guard isReady else {
            throw WebEngineError(message: "远程会话尚未加载完成，请稍后重试。")
        }
        let historyEpoch = history.authoritativeGeneration
        defer {
            // 取消/切会话/authority 变化离开时丢弃未发布暂存页，不把旧代次数据写回。
            if jumpBatchActive { finishOlderJumpBatch(publish: false) }
        }
        while true {
            try Task.checkCancellation()
            guard sessionID == sid else {
                throw WebEngineError(message: "会话已切换，已取消轮次跳转。")
            }
            guard history.authoritativeGeneration == historyEpoch else {
                throw WebEngineError(message: "远程历史已刷新，已取消轮次跳转，请重试。")
            }
            if let id = remoteMessageID(forTurn: entry, nextSeq: nextSeq) {
                if jumpBatchActive { finishOlderJumpBatch(publish: true) }
                return id
            }

            let items = history.jumpVisibleItems
            if let firstSeq = items.first?.seq, firstSeq <= entry.seq {
                if jumpBatchActive { finishOlderJumpBatch(publish: true) }
                throw WebEngineError(message: "该轮没有可定位的消息")
            }
            if let lastSeq = items.last?.seq, entry.seq > lastSeq {
                if jumpBatchActive { finishOlderJumpBatch(publish: true) }
                throw WebEngineError(message: "该轮尚无已加载的消息，请先刷新到最新后重试。")
            }
            guard history.jumpBatchHasMoreValue else {
                if jumpBatchActive { finishOlderJumpBatch(publish: true) }
                throw WebEngineError(message: "该轮没有可定位的消息")
            }
            if !jumpBatchActive,
               olderLoadInFlight || history.isLoadingOlder || history.isLoading || history.isRefreshing {
                throw WebEngineError(message: "正在加载远程历史，请稍后重试跳转。")
            }
            if !jumpBatchActive {
                history.beginOlderJumpBatch()
                jumpBatchActive = true
                olderLoadInFlight = true
                diagnosticFlag("jumpOlderBatch")
            }

            let beforeCount = items.count
            let beforeFirstSeq = items.first?.seq
            let beforeCursor = history.jumpBatchOlderPagingCursor
            let beforeOldestSeq = history.jumpBatchOldestSeqValue
            let beforeHasMore = history.jumpBatchHasMoreValue
            let loaded = await history.stageOlderJumpPage()
            try Task.checkCancellation()
            guard sessionID == sid else {
                throw WebEngineError(message: "会话已切换，已取消轮次跳转。")
            }
            guard history.authoritativeGeneration == historyEpoch else {
                throw WebEngineError(message: "远程历史已刷新，已取消轮次跳转，请重试。")
            }
            if let id = remoteMessageID(forTurn: entry, nextSeq: nextSeq) {
                // 历史命中时 remoteMessageID 已内部 commit；仅 live/草稿兜底命中时还需提交暂存页。
                if jumpBatchActive { finishOlderJumpBatch(publish: true) }
                return id
            }

            let afterItems = history.jumpVisibleItems
            let afterCount = afterItems.count
            let afterFirstSeq = afterItems.first?.seq
            let afterCursor = history.jumpBatchOlderPagingCursor
            let progressed = afterCount != beforeCount
                || afterFirstSeq != beforeFirstSeq
                || afterCursor != beforeCursor
                || history.jumpBatchOldestSeqValue != beforeOldestSeq
                || history.jumpBatchHasMoreValue != beforeHasMore
            if progressed { continue }
            if loaded {
                finishOlderJumpBatch(publish: true)
                throw WebEngineError(message: "加载更早的远程历史没有进展，无法定位该轮。")
            }
            if let error = history.jumpBatchErrorMessage, !error.isEmpty {
                finishOlderJumpBatch(publish: true)
                throw WebEngineError(message: error)
            }
            if !jumpBatchActive,
               olderLoadInFlight || history.isLoadingOlder || history.isLoading || history.isRefreshing {
                throw WebEngineError(message: "正在加载远程历史，请稍后重试跳转。")
            }
            if !history.jumpBatchHasMoreValue {
                finishOlderJumpBatch(publish: true)
                throw WebEngineError(message: "该轮没有可定位的消息")
            }
            finishOlderJumpBatch(publish: true)
            throw WebEngineError(message: "加载更早的远程历史没有进展，无法定位该轮。")
        }
    }


}
