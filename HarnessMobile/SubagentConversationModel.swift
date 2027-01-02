import Combine
import Foundation

/// 子页只接收父客户端的不可变连接配置。每次读取独立建 client，不把父页可变的时钟偏移、
/// 非 Sendable 客户端或原始 JSONObject 在主 actor 与网络执行器之间来回传递。
private struct SubagentReadRequest: Sendable {
    let target: SubagentConversationTarget
    let baseURL: URL
    let paired: AIHubPairedCredentials
    let session: URLSession
    let clockOffset: Double?

    private func client() -> AIHubDirectClient {
        let client = AIHubDirectClient(baseURL: baseURL, credentials: paired, session: session)
        if let clockOffset { client.clockOffsetMs = clockOffset }
        return client
    }

    func page(before: Int?, after: Int?) async throws -> (RemoteHistoryPage, Double) {
        try Task.checkCancellation()
        let reader = client()
        let reply = try await reader.sessionMessages(sessionId: target.childSessionID,
                                                     limit: after == nil ? 100 : 200,
                                                     beforeSeq: before,
                                                     afterSeq: after,
                                                     thin: false,
                                                     parentSessionId: target.parentSessionID,
                                                     mode: target.modeParameter)
        try Task.checkCancellation()
        return (try SubagentConversationRules.historyPage(reply, target: target), reader.clockOffsetMs)
    }

    func stream(lastSeq: Int) -> AsyncThrowingStream<AIHubSSEEvent, Error> {
        client().sessionStream(sessionId: target.childSessionID,
                               lastSeq: lastSeq,
                               parentSessionId: target.parentSessionID,
                               mode: target.modeParameter)
    }
}

/// build 152 只读子会话。首屏、SSE 缺口、afterSeq 缺口、手动重试只有一个权威窗口入口。
/// 每次权威替换/离页都先同步作废整个代次；旧任务（包括其 defer）绝不能修改新代次的状态。
@MainActor
final class SubagentConversationModel: ObservableObject {
    enum HistoryPhase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    enum LiveStatus: Equatable {
        case idle
        case connecting
        case live
        case reconnecting
        case disconnected(String)
    }

    let target: SubagentConversationTarget
    private let makeClient: @MainActor () throws -> AIHubDirectClient
    private var clockOffset: Double?

    @Published private(set) var phase: HistoryPhase = .idle
    @Published private(set) var rows: [ConversationRow] = []
    @Published private(set) var hasMore = false
    @Published private(set) var isLoadingOlder = false
    @Published private(set) var isReloading = false
    @Published private(set) var olderErrorMessage: String?
    @Published private(set) var refreshErrorMessage: String?
    @Published private(set) var liveStatus: LiveStatus = .idle
    @Published private(set) var initialScrollToken = 0

    private static let maxStreamReconnectAttempts = 5
    private var historyItems: [RemoteHistoryItem] = []
    /// 只由已提交的历史推进；流上先到的高序号绝不能用作 afterSeq。
    private var historyLastSeq = 0
    private var streamCursor = 0
    private var refreshThrough = 0
    private var catchUpAttempts = 0
    private var olderCursor: Int?
    private var started = false
    private var epoch = 0
    private var needsAuthority = false
    private var authorityTask: Task<Void, Never>?
    private var olderTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var coalescedRefreshTask: Task<Void, Never>?
    private var streamTask: Task<Void, Never>?
    private var refreshPending = false
    private var consecutiveStreamFailures = 0

    init(target: SubagentConversationTarget,
         makeClient: @escaping @MainActor () throws -> AIHubDirectClient) {
        self.target = target
        self.makeClient = makeClient
    }

    func start() {
        guard !started else { return }
        started = true
        consecutiveStreamFailures = 0
        loadAuthority()
    }

    func stop() {
        guard started else { return }
        started = false
        invalidateReads()
    }

    private func invalidateReads() {
        epoch &+= 1
        authorityTask?.cancel(); authorityTask = nil
        olderTask?.cancel(); olderTask = nil
        refreshTask?.cancel(); refreshTask = nil
        coalescedRefreshTask?.cancel(); coalescedRefreshTask = nil
        streamTask?.cancel(); streamTask = nil
        refreshPending = false
        catchUpAttempts = 0
        isLoadingOlder = false
        isReloading = false
        liveStatus = .idle
    }

    private func isCurrent(_ serial: Int) -> Bool {
        started && epoch == serial && !Task.isCancelled
    }

    private func request(_ serial: Int) throws -> SubagentReadRequest {
        guard isCurrent(serial) else { throw CancellationError() }
        let source = try makeClient()
        return SubagentReadRequest(target: target, baseURL: source.baseURL, paired: source.paired,
                                   session: source.session, clockOffset: clockOffset)
    }

    private func readPage(_ serial: Int, before: Int? = nil, after: Int? = nil) async throws -> RemoteHistoryPage {
        let reader = try request(serial)
        let (page, offset) = try await reader.page(before: before, after: after)
        guard isCurrent(serial) else { throw CancellationError() }
        clockOffset = offset
        return page
    }

    // MARK: - 唯一权威入口（初始、缺口、手动重试）

    func retryInitial() {
        guard started, case .failed = phase else { return }
        loadAuthority()
    }

    private func loadAuthority(delayMilliseconds: Int = 0) {
        guard started, authorityTask == nil else { return }
        // 即使调用者就是即将取消的流/增量任务，也要先换代，再由独立 Task 发出唯一的新请求。
        invalidateReads()
        let serial = epoch
        let replacing = phase == .loaded
        needsAuthority = true
        refreshErrorMessage = nil
        if replacing {
            isReloading = true
            liveStatus = .reconnecting
        } else {
            phase = .loading
        }
        authorityTask = Task { @MainActor [weak self] in
            guard let self, self.isCurrent(serial) else { return }
            do {
                if delayMilliseconds > 0 { try await Task.sleep(for: .milliseconds(delayMilliseconds)) }
                let window = try await self.authoritativeWindow(serial, replacing: replacing)
                guard self.isCurrent(serial) else { return }
                self.authorityTask = nil
                self.isReloading = false
                self.applyAuthority(window, serial: serial)
            } catch {
                guard self.isCurrent(serial) else { return }
                self.authorityTask = nil
                self.isReloading = false
                self.liveStatus = .idle
                // 缺口仍未闭合：保留原页与游标，重试必须再取权威快照，不能绕回 afterSeq。
                if replacing {
                    self.refreshErrorMessage = Self.friendlyMessage(error)
                } else {
                    self.phase = .failed(Self.friendlyMessage(error))
                }
            }
        }
    }

    /// 与远程父页共用原子追缺口规则。旧页读到一半时遇到重同步，不能只拿最新 100 条覆盖整个窗口。
    /// 若新尾页不与已提交水位相接，桥页只在本次请求内暂存；超预算/失败一律不提交半个窗口。
    private func authoritativeWindow(_ serial: Int, replacing: Bool) async throws -> RemoteHistoryWindow {
        let page = try await readPage(serial)
        guard isCurrent(serial), SubagentConversationRules.acceptsAuthority(page, replacing: replacing ? historyLastSeq : nil) else {
            throw AIHubDirectError.invalidResponse
        }
        let cursor = SubagentConversationRules.initialCursor(for: page)
        let cold = !replacing || (historyLastSeq == 0 && historyItems.isEmpty)
        if cold {
            var items = RemoteHistoryMerge.merge(existing: [], incoming: page.items, preferIncoming: true)
            RemoteHistoryMerge.applyToolPatches(page.toolResults, to: &items)
            let boundary = RemoteHistoryBoundary(oldestSeq: page.oldestSeq, nextBefore: cursor, hasMore: page.hasMore)
            return RemoteHistoryWindow(items: items, lastSeq: SubagentConversationRules.initialLastSeq(page),
                                       boundary: boundary, olderError: nil)
        }
        var batch = RemoteHistoryBatch(before: page.oldestSeq ?? cursor ?? 0, seed: page.items)
        let clock = ContinuousClock()
        var budget = HistoryBridgeBudget(start: clock.now)
        while batch.hasGap(after: historyLastSeq) {
            guard page.hasMore, batch.hasMore, !batch.stalled else { throw AIHubDirectError.invalidResponse }
            try budget.beginRequest(at: clock.now)
            let bridge = try await readPage(serial, before: batch.before)
            guard isCurrent(serial), !bridge.resyncRequired else { throw AIHubDirectError.invalidResponse }
            batch.append(bridge)
            try budget.checkTime(at: clock.now)
        }
        let boundary = RemoteHistoryBoundary(oldestSeq: olderCursor, nextBefore: olderCursor, hasMore: hasMore)
        let old = RemoteHistoryWindow(items: historyItems, lastSeq: historyLastSeq, boundary: boundary,
                                      olderError: olderErrorMessage)
        return try old.replacingTail(page, batch: batch, cold: false, fillError: nil)
    }

    private func applyAuthority(_ window: RemoteHistoryWindow, serial: Int) {
        let observedBeforeReset = streamCursor
        historyItems = window.items
        historyLastSeq = window.lastSeq
        // 旧连接在替换前已取消。新连接必须从新快照起步，不能沿用未入库的旧流高水位跳过中间帧。
        streamCursor = historyLastSeq
        hasMore = window.boundary.hasMore
        olderCursor = window.boundary.before(firstSeq: historyItems.first?.seq)
        olderErrorMessage = hasMore && olderCursor == nil ? SubagentConversationRules.missingCursorMessage : window.olderError
        needsAuthority = false
        rebuildRows()
        phase = .loaded
        initialScrollToken &+= 1
        startStream(serial)
        if observedBeforeReset > historyLastSeq { requestRefresh(serial) }
    }

    private func resync(_ serial: Int) {
        guard isCurrent(serial), !needsAuthority else { return }
        // 宿主持续返回缺口时也要有退避和上限，不能在“成功快照 → 立即缺口”之间空转。
        consecutiveStreamFailures += 1
        guard consecutiveStreamFailures <= Self.maxStreamReconnectAttempts else {
            invalidateReads()
            needsAuthority = true
            refreshErrorMessage = "实时历史多次不连续，已保留原内容。请稍后重试。"
            return
        }
        let delay = consecutiveStreamFailures == 1 ? 0 : SubagentConversationRules.reconnectDelayMilliseconds(
            consecutiveFailures: consecutiveStreamFailures - 2, serverRetryMs: nil)
        loadAuthority(delayMilliseconds: delay)
    }

    // MARK: - beforeSeq 翻页（与增量按顺序合并，避免老页工具补丁覆盖刚到的实时终态）

    func retryOlder() {
        guard started, phase == .loaded, hasMore, olderTask == nil, authorityTask == nil else { return }
        guard let before = olderCursor, before >= 0 else {
            consecutiveStreamFailures = 0
            loadAuthority()
            return
        }
        let serial = epoch
        let previousRefresh = refreshTask
        isLoadingOlder = true
        olderErrorMessage = nil
        olderTask = Task { @MainActor [weak self] in
            await previousRefresh?.value
            guard let self, self.isCurrent(serial) else { return }
            defer {
                if self.isCurrent(serial) {
                    self.olderTask = nil
                    self.isLoadingOlder = false
                    self.flushPendingRefresh(serial)
                }
            }
            do {
                let page = try await self.readPage(serial, before: before)
                guard self.isCurrent(serial) else { return }
                if page.resyncRequired { self.resync(serial); return }
                let step = SubagentConversationRules.olderStep(existing: self.historyItems,
                                                               page: page, requestedBefore: before)
                self.hasMore = step.hasMore
                self.olderCursor = step.hasMore ? (step.nextCursor ?? before) : nil
                self.olderErrorMessage = step.errorMessage
                if step.items != self.historyItems {
                    self.historyItems = step.items
                    self.rebuildRows()
                }
            } catch {
                guard self.isCurrent(serial) else { return }
                self.olderErrorMessage = Self.friendlyMessage(error)
            }
        }
    }

    // MARK: - afterSeq 单飞（落定事件立即拉，chunk 合并，忙时记一次 pending）

    func retryRefresh() {
        guard started, phase == .loaded, authorityTask == nil else { return }
        catchUpAttempts = 0
        if needsAuthority {
            consecutiveStreamFailures = 0
            loadAuthority()
        } else {
            requestRefresh(epoch)
        }
    }

    private func scheduleRefresh(_ serial: Int, delay: Int) {
        guard isCurrent(serial), !needsAuthority, coalescedRefreshTask == nil else { return }
        coalescedRefreshTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard let self, self.isCurrent(serial) else { return }
            self.coalescedRefreshTask = nil
            self.requestRefresh(serial)
        }
    }

    private func flushPendingRefresh(_ serial: Int) {
        if refreshPending, olderTask == nil, refreshTask == nil { requestRefresh(serial) }
    }

    private func catchUpIfNeeded(_ serial: Int) {
        guard refreshThrough > historyLastSeq, !refreshPending, coalescedRefreshTask == nil else { return }
        guard let delay = SubagentConversationRules.catchUpDelayMilliseconds(attempt: catchUpAttempts) else {
            refreshErrorMessage = "最新事件尚未同步到历史，请稍后重试。"
            return
        }
        catchUpAttempts += 1
        scheduleRefresh(serial, delay: delay)
    }

    private func requestRefresh(_ serial: Int) {
        guard isCurrent(serial), phase == .loaded, !needsAuthority else { return }
        coalescedRefreshTask?.cancel()
        coalescedRefreshTask = nil
        guard refreshTask == nil, olderTask == nil else {
            refreshPending = true
            return
        }
        refreshPending = false
        let after = historyLastSeq
        refreshTask = Task { @MainActor [weak self] in
            guard let self, self.isCurrent(serial) else { return }
            defer {
                if self.isCurrent(serial) {
                    self.refreshTask = nil
                    self.flushPendingRefresh(serial)
                }
            }
            do {
                let page = try await self.readPage(serial, after: after)
                guard self.isCurrent(serial), self.historyLastSeq == after else { return }
                if page.resyncRequired { self.resync(serial); return }
                guard SubagentConversationRules.acceptsIncremental(page, after: after) else {
                    throw AIHubDirectError.invalidResponse
                }
                let merged = SubagentConversationRules.incrementalMerge(existing: self.historyItems,
                                                                        page: page, currentLastSeq: after)
                self.refreshErrorMessage = nil
                self.historyLastSeq = merged.lastSeq
                // 流式 chunk 可能只推水位、不改行；不为无可见变化的增量重做全部富文本映射。
                if merged.changed, merged.items != self.historyItems {
                    self.historyItems = merged.items
                    self.rebuildRows()
                }
                self.catchUpIfNeeded(serial)
            } catch {
                guard self.isCurrent(serial) else { return }
                self.refreshErrorMessage = Self.friendlyMessage(error)
            }
        }
    }

    // MARK: - SSE（每代至多一个流循环；缺口先停流再重建，final 只重连）

    private func startStream(_ serial: Int) {
        guard isCurrent(serial), !needsAuthority, streamTask == nil else { return }
        streamTask = Task { @MainActor [weak self] in
            guard let self, self.isCurrent(serial) else { return }
            await self.runStreamLoop(serial)
            if self.isCurrent(serial) { self.streamTask = nil }
        }
    }

    func retryLive() {
        guard started, case .disconnected = liveStatus, streamTask == nil else { return }
        consecutiveStreamFailures = 0
        startStream(epoch)
    }

    private func runStreamLoop(_ serial: Int) async {
        let clock = ContinuousClock()
        while isCurrent(serial) {
            liveStatus = consecutiveStreamFailures == 0 ? .connecting : .reconnecting
            if streamCursor > historyLastSeq { requestRefresh(serial) }
            let attemptStart = clock.now
            var receivedAny = false
            var serverRetryMs: Int?
            var failureText = "实时连接已结束。"
            do {
                let stream = try request(serial).stream(lastSeq: streamCursor)
                events: for try await event in stream {
                    guard isCurrent(serial) else { return }
                    guard SubagentConversationRules.matchesSession(event.payload, childID: target.childSessionID) else {
                        throw AIHubDirectError.invalidResponse
                    }
                    receivedAny = true
                    if attemptStart.duration(to: clock.now) > .seconds(10) { consecutiveStreamFailures = 0 }
                    if let retry = event.retryMs, retry > 0 { serverRetryMs = retry }
                    if liveStatus != .live { liveStatus = .live }
                    let seq = SubagentConversationRules.cursorAdvancingSeq(type: event.type, payloadSeq: event.seq)
                    if let seq { streamCursor = max(streamCursor, seq) }
                    let action = SubagentConversationRules.streamAction(
                        type: event.type, resyncIsFinal: SubagentConversationRules.isFinalResync(payload: event.payload),
                        eventSeq: seq, committedThrough: historyLastSeq)
                    switch action {
                    case .ignore: continue
                    case .refreshNow:
                        if let seq, seq > refreshThrough {
                            refreshThrough = seq
                            catchUpAttempts = 0
                        }
                        requestRefresh(serial)
                    case .refreshCoalesced(let delay): scheduleRefresh(serial, delay: delay)
                    case .resync:
                        resync(serial)
                        return
                    case .reconnect: break events
                    }
                }
            } catch {
                guard isCurrent(serial) else { return }
                failureText = Self.friendlyMessage(error)
            }
            guard isCurrent(serial) else { return }
            if receivedAny, attemptStart.duration(to: clock.now) > .seconds(10) { consecutiveStreamFailures = 0 }
            consecutiveStreamFailures += 1
            guard consecutiveStreamFailures <= Self.maxStreamReconnectAttempts else {
                liveStatus = .disconnected(failureText)
                return
            }
            liveStatus = .reconnecting
            let delay = SubagentConversationRules.reconnectDelayMilliseconds(
                consecutiveFailures: consecutiveStreamFailures - 1, serverRetryMs: serverRetryMs)
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
        }
    }

    private func rebuildRows() {
        let visible = SubagentConversationRules.visibleItems(historyItems)
        let metadataIDs = SubagentConversationRules.metadataRowIDs(in: visible)
        rows = visible.map { item -> ConversationRow in
            let row = RemoteHistoryUIMapper.row(for: item, showMetadata: metadataIDs.contains(item.id))
            // 共享 mapper 允许父页另行请求步骤详情。本页没有该回调，不能留下点开后仍提示加载的假按钮。
            // 保留 detailAvailable：历史里已有的内联参数/输出仍能正常展开。
            guard case .message(var message) = row, var activity = message.activity else { return row }
            for index in activity.steps.indices { activity.steps[index].canLoadDetail = false }
            message.activity = activity
            return .message(message)
        }
    }

    /// 只显示固定提示，不向 UI 透传未知错误、HTTP 响应正文、URL 或远端提供的错误字符串。
    private static func friendlyMessage(_ error: Error) -> String {
        guard let hub = error as? AIHubDirectError else { return "无法读取子会话，请稍后重试。" }
        switch hub {
        case .invalidResponse, .decryptionFailed, .unsupportedCompression:
            return "子会话响应无法解析，请重试；若持续出现请检查电脑端插件版本。"
        case .http(let status, let code, _, _):
            if status == 404 || code == "subagent-not-found" || code == "session-not-found" {
                return "子会话不存在或已在电脑端删除。"
            }
            if status == 403 || code == "subagent-unauthorized" { return "没有权限读取该子会话。" }
            return "读取子会话失败（HTTP \(status)）。"
        case .permissionDenied:
            return "没有权限读取该子会话，请在电脑端检查本设备的读取权限。"
        case .unauthorized, .invalidCredentials:
            return "设备授权已失效，请检查配对状态。"
        case .network:
            return "无法连接电脑，请检查网络后重试。"
        default:
            return "无法读取子会话，请稍后重试。"
        }
    }
}
