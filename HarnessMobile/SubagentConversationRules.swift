import Foundation

/// 只读子会话页打开时冻结的地址快照：父会话 ID 在打开瞬间确定，之后不跟随父 store 的 sessionID 变化。
struct SubagentConversationTarget: Identifiable, Equatable, Sendable {
    let parentSessionID: String
    let childSessionID: String
    let mode: AIHubSubagentMode
    let title: String

    // 只允许本文件的资格校验构造地址；不把可含分隔符的两个 ID 直接拼接成页面身份。
    fileprivate init(parentSessionID: String, childSessionID: String, mode: AIHubSubagentMode, title: String) {
        self.parentSessionID = parentSessionID
        self.childSessionID = childSessionID
        self.mode = mode
        self.title = title
    }

    var id: [String] { [parentSessionID, childSessionID, mode.rawValue] }

    /// 传给 `AIHubDirectClient.sessionMessages` / `sessionStream` 的 `mode` 参数（wire 值：one-shot / continuable）。
    var modeParameter: String { mode.rawValue }
}

/// build 152 只读子会话页的纯规则：地址/模式资格、可见行过滤、初始/增量/向前游标、SSE 事件→刷新策略与重连退避。
/// 只依赖 Foundation 与已在 unhosted 测试闭包内的模型（`AIHubDirectModels` / `RemoteHistoryModels` / `AIHubGoalRules`），
/// 不触碰网络、UI 或计时器；`SubagentConversationModel` 与 `SubagentConversationView` 真实调用这些规则。
enum SubagentConversationRules {

    // MARK: - 地址/模式资格

    /// 只有一次性（one-shot）与可继续（continuable）的远程子代理可打开只读页；external / unknown 绝不发请求。
    static func isOpenable(_ mode: AIHubSubagentMode) -> Bool {
        mode == .oneShot || mode == .continuable
    }

    /// 用当前父会话 ID 快照 + 目录 entry 构造打开目标：父/子 ID 均须非空、子不得等于父、mode 必须可打开。
    static func makeTarget(parentSessionID: String?, entry: AIHubSubagentEntry) -> SubagentConversationTarget? {
        guard let parent = parentSessionID?.trimmingCharacters(in: .whitespacesAndNewlines), !parent.isEmpty else {
            return nil
        }
        let child = entry.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !child.isEmpty, child != parent, isOpenable(entry.mode) else { return nil }
        let rawTitle = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return SubagentConversationTarget(parentSessionID: parent,
                                          childSessionID: child,
                                          mode: entry.mode,
                                          title: rawTitle.isEmpty ? child : rawTitle)
    }

    // MARK: - 可见行与元数据

    /// 与父会话时间线一致的内部命令可见性：`/permission` 桥接命令行（name=permission 或已知输出形态）不展示；
    /// 其它 command / compaction / 未知 kind 照常保留（由 `RemoteHistoryUIMapper` 走只读兜底）。
    static func isHiddenCommand(_ item: RemoteHistoryItem) -> Bool {
        guard item.kind == "command", item.role == nil else { return false }
        let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name == "permission" { return true }
        let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.hasPrefix("current preset ") || text.hasPrefix("preset ") || text.hasPrefix("unknown preset")
    }

    static func visibleItems(_ items: [RemoteHistoryItem]) -> [RemoteHistoryItem] {
        items.filter { !isHiddenCommand($0) }
    }

    /// 每轮最后一条带正文的助手行才显示用量/耗时元数据，与父会话 `metadataRowIDs` 同口径。
    static func metadataRowIDs(in items: [RemoteHistoryItem]) -> Set<String> {
        RemoteHistoryPresentation.metadataRowIDs(in: items)
    }

    // MARK: - 初始水位 / 初始更早游标

    /// 初始权威页的续流水位：服务端 `lastSeq` 优先；缺失时退回本轮真实最大 seq；空会话为 0。
    static func initialLastSeq(_ page: RemoteHistoryPage) -> Int {
        max(0, page.lastSeq ?? page.items.map(\.seq).max() ?? 0)
    }

    /// 初始页之后可用的更早游标：`oldestSeq` 与真实条目最小 seq 的较小非负值；没有任何可用位置时为 nil。
    /// 无游标不等于已到最早——调用方仍保留 `hasMore` 并给出可重试错误。
    static func initialCursor(for page: RemoteHistoryPage) -> Int? {
        var candidates: [Int] = []
        if let oldest = page.oldestSeq, oldest >= 0 { candidates.append(oldest) }
        if let first = page.items.map(\.seq).filter({ $0 >= 0 }).min() { candidates.append(first) }
        return candidates.min()
    }

    /// 显式失败、跨会话回包、缺失分页信息或畸形行，都不能拿来替换历史或推进游标。
    static func historyPage(_ reply: JSONObject, target: SubagentConversationTarget) throws -> RemoteHistoryPage {
        guard RemoteHistoryJSON.bool(reply["ok"]) != false,
              RemoteHistoryJSON.bool(reply["hasMore"]) != nil,
              matchesSession(reply, childID: target.childSessionID) else { throw AIHubDirectError.invalidResponse }
        let page = try RemoteHistoryPage.parse(reply, requireCompleteItems: true)
        guard page.items.allSatisfy({ $0.seq >= 0 }) else { throw AIHubDirectError.invalidResponse }
        return page
    }

    static func matchesSession(_ payload: JSONObject, childID: String) -> Bool {
        guard let session = payload["sessionId"] else { return true }
        return (session as? String) == childID
    }

    /// 初始允许真空会话；重载不能以旧水位、无覆盖证据的空响应或畸形区间清掉仍可读的历史。
    static func acceptsAuthority(_ page: RemoteHistoryPage, replacing committed: Int?) -> Bool {
        let high = initialLastSeq(page)
        guard !page.resyncRequired, (page.lastSeq ?? 0) >= 0,
              page.oldestSeq.map({ $0 >= 0 && $0 <= high }) ?? true,
              page.items.allSatisfy({ $0.seq >= 0 && $0.seq <= high }) else { return false }
        guard let committed else { return true }
        return high >= committed && (page.hasCoverage || (committed == 0 && high == 0 && !page.hasMore))
    }

    // MARK: - 向前翻页（beforeSeq 严格向前）

    static let noProgressMessage = "更早历史的分页位置没有向前推进，已停止继续加载；请稍后重试。"
    static let missingCursorMessage = "更早历史的分页位置不可用，请刷新后重试。"

    /// 一页更早历史应用后的完整结果：items 已按 id 合并并应用 toolResults 补丁。
    struct OlderStep: Equatable {
        let items: [RemoteHistoryItem]
        let nextCursor: Int?
        let hasMore: Bool
        let errorMessage: String?
    }

    /// 严格小于本次 beforeSeq 的服务端游标：优先 `oldestSeq`，否则退回真实更早条目的最小 seq。
    static func olderCursor(for page: RemoteHistoryPage, requestedBefore: Int) -> Int? {
        if let oldest = page.oldestSeq, oldest >= 0, oldest < requestedBefore { return oldest }
        return page.items.map(\.seq).filter { $0 >= 0 && $0 < requestedBefore }.min()
    }

    /// 应用一页 beforeSeq 结果：
    /// - 只有 `hasMore == false` 才是真正到最早；
    /// - `hasMore == true` 但没有严格向前的游标/更早条目时保留 `hasMore` 并给出可重试错误，绝不误判为到头；
    /// - 只合并 seq < requestedBefore 的条目（beforeSeq 为开区间）；同 id 保守保留已有更新/终态，随后应用 toolResults。
    static func olderStep(existing: [RemoteHistoryItem],
                          page: RemoteHistoryPage,
                          requestedBefore: Int) -> OlderStep {
        let cursor = olderCursor(for: page, requestedBefore: requestedBefore)
        guard !page.hasMore || cursor != nil else {
            // 卡页的补丁也不可信，不在“重试”时悄悄覆盖现有工具结果。
            return OlderStep(items: existing, nextCursor: nil, hasMore: true, errorMessage: noProgressMessage)
        }
        let incoming = page.items.filter { $0.seq >= 0 && $0.seq < requestedBefore }
        var merged = RemoteHistoryMerge.mergeOlder(existing: existing, incoming: incoming)
        if !page.toolResults.isEmpty {
            // 合并旧页本身会保留同 id 的新行；补丁也不能把已有终态工具回滚到 running。
            var settled = Set<String>()
            for item in existing {
                for call in item.toolCalls {
                    guard let state = call.state?.lowercased(), !state.isEmpty,
                          !["running", "pending", "scheduled", "queued"].contains(state) else { continue }
                    settled.insert(call.callId)
                }
            }
            RemoteHistoryMerge.applyToolPatches(page.toolResults.filter { !settled.contains($0.callId) }, to: &merged)
        }
        return OlderStep(items: merged, nextCursor: cursor, hasMore: page.hasMore, errorMessage: nil)
    }

    // MARK: - 增量刷新（afterSeq）

    /// 一次 afterSeq 增量页的合并结果。
    struct IncrementalMerge: Equatable {
        let items: [RemoteHistoryItem]
        let lastSeq: Int
        let changed: Bool
    }

    static func acceptsIncremental(_ page: RemoteHistoryPage, after: Int) -> Bool {
        guard !page.resyncRequired else { return false }
        let latest = page.items.map(\.seq).max()
        let high = page.lastSeq ?? latest ?? after
        return high >= after && (latest ?? 0) <= high
    }

    /// 按 id 合并增量页（同 id 以更新的服务端行为准）、应用 toolResults 补丁；水位只前进不后退。
    static func incrementalMerge(existing: [RemoteHistoryItem],
                                 page: RemoteHistoryPage,
                                 currentLastSeq: Int) -> IncrementalMerge {
        // 仅把水位取 max 并不足够：旧页会先用同 id 旧正文/工具补丁覆盖新内容。
        guard acceptsIncremental(page, after: currentLastSeq) else {
            return IncrementalMerge(items: existing, lastSeq: currentLastSeq, changed: false)
        }
        let newLastSeq = max(currentLastSeq, initialLastSeq(page))
        if page.items.isEmpty, page.toolResults.isEmpty {
            return IncrementalMerge(items: existing, lastSeq: newLastSeq, changed: newLastSeq != currentLastSeq)
        }
        var merged = RemoteHistoryMerge.merge(existing: existing, incoming: page.items, preferIncoming: true)
        RemoteHistoryMerge.applyToolPatches(page.toolResults, to: &merged)
        return IncrementalMerge(items: merged,
                                lastSeq: newLastSeq,
                                changed: merged != existing || newLastSeq != currentLastSeq)
    }

    // MARK: - SSE 事件 → 刷新策略

    static let coalescedRefreshDelayMilliseconds = 250
    static let maxStreamReconnectDelayMilliseconds = 15_000

    /// 落定信号可能先于历史投影。只追确认过的事件序号，最多额外 3 次；没有新信号时绝不轮询。
    static func catchUpDelayMilliseconds(attempt: Int) -> Int? {
        guard (0..<3).contains(attempt) else { return nil }
        return coalescedRefreshDelayMilliseconds << attempt
    }

    enum StreamAction: Equatable {
        case ignore
        case refreshNow
        case refreshCoalesced(delayMilliseconds: Int)
        case reconnect
        case resync
    }

    /// `session/resync-required` 的 `final` 标记：顶层或 `data.final`；只有 true/非零数字才视为正常收尾只重连。
    static func isFinalResync(payload: JSONObject) -> Bool {
        let data = payload["data"] as? JSONObject
        let raw: Any?
        // 与父会话 reducer 同口径：顶层存在 `final` 键（哪怕是 null）就只认它，缺失才看 data.final。
        if let top = payload["final"] {
            raw = top
        } else {
            raw = data?["final"]
        }
        guard let raw, !(raw is NSNull) else { return false }
        if let value = raw as? Bool { return value }
        if let number = raw as? NSNumber, number.doubleValue.isFinite { return number.doubleValue != 0 }
        if let text = raw as? String, let number = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)),
           number.isFinite {
            return number != 0
        }
        return false
    }

    /// 只有真实事件能推进 SSE 续传水位；`session/projection` 的顶层 seq 是投影 asOfSeq，不是事件水位。
    static func cursorAdvancingSeq(type: String?, payloadSeq: Int?) -> Int? {
        switch type {
        case "session/heartbeat", "session/resync-required", "session/live-steps", "session/queue", "session/turn-facts":
            return nil
        default:
            return AIHubGoalRules.cursorAdvancingSeq(type: type, payloadSeq: payloadSeq)
        }
    }

    /// 子会话只读页的刷新策略：
    /// - 已落定正文/用户消息/轮次结束/工具结果：立即 afterSeq 刷新；
    /// - 流式 chunk：250ms 合并节流刷新；
    /// - `session/resync-required`：final 才只重连，否则重拉权威初始页；
    /// - 心跳、投影、队列、过程旁白等无关帧忽略。
    static func streamAction(type: String?, resyncIsFinal: Bool = false,
                             eventSeq: Int? = nil, committedThrough: Int = 0) -> StreamAction {
        // 只跳过历史已提交的重复事件；若较大 seq 先到，较小 seq 仍可触发补拉，不能以流游标丢掉它。
        if let eventSeq, eventSeq <= committedThrough, type != "session/resync-required" { return .ignore }
        switch type {
        case "session/resync-required":
            return resyncIsFinal ? .reconnect : .resync
        case "assistant/message", "user/message", "turn/end", "tool/result", "deliverables/presented":
            return .refreshNow
        case "assistant/chunk":
            return .refreshCoalesced(delayMilliseconds: coalescedRefreshDelayMilliseconds)
        default:
            if let type, type.hasPrefix("command/") || type.hasPrefix("compaction/") || type.hasPrefix("llm/retry") {
                return .refreshCoalesced(delayMilliseconds: coalescedRefreshDelayMilliseconds)
            }
            return .ignore
        }
    }

    /// SSE 断开后的指数退避（毫秒）：base = 服务端 retry 或 1000，限制在 500...15000；每失败一次翻倍，封顶 15000。
    static func reconnectDelayMilliseconds(consecutiveFailures: Int, serverRetryMs: Int?) -> Int {
        let floor = 500
        let cap = maxStreamReconnectDelayMilliseconds
        let base = min(max(serverRetryMs ?? 1000, floor), cap)
        let doublings = min(max(consecutiveFailures, 0), 5)
        var delay = base
        for _ in 0..<doublings {
            delay = min(delay * 2, cap)
            if delay == cap { break }
        }
        return max(delay, floor)
    }
}
