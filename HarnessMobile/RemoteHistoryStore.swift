import Combine
import Foundation

/// 单台远程电脑、单个会话的只读历史状态。每个会话独立持有一份 store，
/// 所有异步请求带 UUID 代次校验，离开页面或切换会话后旧响应不会串写。
@MainActor
final class RemoteHistoryStore: ObservableObject {
    let profile: ConnectionProfile
    let sessionID: String
    @Published private(set) var title: String
    @Published private(set) var sessionDetail: RemoteSessionDetail?
    @Published private(set) var items: [RemoteHistoryItem] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingOlder = false
    @Published private(set) var isRefreshing = false
    @Published private(set) var hasMore = false
    @Published private(set) var lastSeq = 0
    @Published private(set) var oldestSeq: Int?
    @Published private(set) var errorMessage: String?
    @Published private(set) var olderErrorMessage: String?
    @Published private(set) var needsRepair = false
    /// 头部补页成功后递增，视图据此把滚动位置锚定到补页前的首条。
    @Published private(set) var prependRequestID = 0
    @Published private(set) var prependAnchorID: String?
    /// 权威快照或尾部追加新行后递增，视图据此决定是否贴底或提示「有新内容」。
    @Published private(set) var appendRequestID = 0

    // MARK: - items 增量发布（供上层派生缓存增量失效，不做全量重扫）

    /// 一次 items 发布的增量描述。订阅者在 `$items` 回调里同步读取 `lastItemsDelta`。
    struct ItemsDelta: Equatable {
        var isReset: Bool = false
        var insertedFront: [RemoteHistoryItem] = []
        var insertedBack: [RemoteHistoryItem] = []
        var updated: [RemoteHistoryItem] = []
        static let reset = ItemsDelta(isReset: true)
        var changedItems: [RemoteHistoryItem] { insertedFront + insertedBack + updated }
        var hasInsertions: Bool { !insertedFront.isEmpty || !insertedBack.isEmpty }
    }
    /// items 内容真正变化时递增；`lastItemsDelta` 先于 `items` 的 @Published 发布写入。
    private(set) var itemsVersion = 0
    private(set) var lastItemsDelta: ItemsDelta = .reset

    private var client: AIHubDirectClient?
    private var generation = UUID()
    private var activeTask: Task<Void, Never>?
    /// 权威快照 / 手动刷新代次：外部刷新或 resync 会递增，供跨页轮次跳转检测历史已重置。
    private(set) var authoritativeGeneration = 0
    /// 独立向前翻页游标：只在明确拿到服务端更早的 oldestSeq（严格小于本次 beforeSeq）后推进；
    /// 首轮 older 用当前 `items.first.seq`（不用 thin 初始页可能跳过被裁行的 oldestSeq）。
    private var nextOlderBeforeSeq: Int?
    /// 只记页数/水位，供远程诊断确认是冷入、追缺口还是稀疏前翻；不记录消息内容。
    private(set) var snapshotExtraPages = 0
    private(set) var olderBatchPages = 0
    /// 保留已无可见项、但已有有效前翻游标的窗口；不能再按首次 thin 读取从头开始。
    var isColdWindow: Bool { items.isEmpty && nextOlderBeforeSeq == nil }
    var canContinueSparseOpening: Bool {
        canLoadOlder && olderErrorMessage == nil && errorMessage == nil
            && RemoteHistoryBatch(before: 0, seed: items).readability.isSparse
    }
    func markOpeningLimit() {
        if canContinueSparseOpening { olderErrorMessage = HistoryPageLimits.openingRetry }
    }
    private var pagingBoundary: RemoteHistoryBoundary {
        RemoteHistoryBoundary(oldestSeq: oldestSeq, nextBefore: nextOlderBeforeSeq, hasMore: hasMore)
    }
    /// 轮次跳转批量翻页的暂存区：期间不改 @Published items/游标/错误，只在 commit 合并发布一次。
    private var jumpBatchActive = false
    private var jumpBatchItems: [RemoteHistoryItem] = []
    private var jumpBatchNextOlderBeforeSeq: Int?
    private var jumpBatchOldestSeq: Int?
    private var jumpBatchHasMore = false
    private var jumpBatchOlderErrorMessage: String?
    private var jumpBatchNeedsRepair = false
    private var jumpBatchInitialFirstID: String?
    private var jumpBatchHasNewRows = false
    private var jumpBatchPatchedIDs: Set<String> = []
    private static let pollIntervalNanoseconds: UInt64 = 2_800_000_000
    private var pollingEnabled = false
    private var isPolling = false
    private var pollTask: Task<Void, Never>?

    init(profile: ConnectionProfile, session: RemoteSessionRow) {
        self.profile = profile
        self.sessionID = session.id
        self.title = session.title
    }

    var subtitle: String? {
        guard let cwd = sessionDetail?.cwd, !cwd.isEmpty else { return nil }
        return cwd
    }

    var isEmpty: Bool { items.isEmpty && !isLoading }

    var canLoadOlder: Bool {
        hasMore && !isLoading && !isLoadingOlder && !isRefreshing
    }

    /// 当前独立向前翻页游标（给跨页跳转判断服务端游标是否真实推进；只读）。
    var olderPagingCursor: Int? { nextOlderBeforeSeq }

    private func resetFlags() {
        isLoading = false
        isLoadingOlder = false
        isRefreshing = false
        isPolling = false
    }

    /// 每次开始新操作前递增 generation、取消旧任务并复位全部并发标志，避免被取消的旧任务 defer 不执行而卡死。
    private func beginOperation() -> UUID {
        let token = UUID()
        generation = token
        activeTask?.cancel()
        activeTask = nil
        resetFlags()
        return token
    }

    func cancel() {
        authoritativeGeneration &+= 1
        generation = UUID()
        activeTask?.cancel()
        activeTask = nil
        discardJumpBatch()
        pollingEnabled = false
        pollTask?.cancel()
        pollTask = nil
        // 取消只停任务/换代次；保留翻页游标，切 Tab 回来后由增量 refresh 保留的老页继续翻更早，
        // 只有成功提交更老的边界才推进游标。
        resetFlags()
    }

    private func publishItems(_ newItems: [RemoteHistoryItem], delta: ItemsDelta) {
        lastItemsDelta = delta
        itemsVersion &+= 1
        items = newItems
    }

    /// 只允许纯前/后缀及原位内容更新走增量。重排、删除或归属变化需要重建索引。
    private static func diffDelta(from old: [RemoteHistoryItem], to new: [RemoteHistoryItem]) -> ItemsDelta {
        guard new.count >= old.count else { return .reset }
        var oldByID: [String: Int] = [:]
        oldByID.reserveCapacity(old.count)
        for index in old.indices { oldByID[old[index].id] = index }
        var delta = ItemsDelta()
        for item in new {
            if let index = oldByID[item.id] {
                let existing = old[index]
                guard existing.seq == item.seq, existing.turn == item.turn, existing.role == item.role,
                      existing.clientMessageId == item.clientMessageId else { return .reset }
                if existing != item { delta.updated.append(item) }
            } else if let first = old.first, item.seq < first.seq {
                delta.insertedFront.append(item)
            } else if old.last.map({ item.seq > $0.seq }) ?? true {
                delta.insertedBack.append(item)
            } else {
                // 新行与旧行交错（如同 seq 不同 id）：回退全量 reset，保证顺序与全量合并完全一致。
                return .reset
            }
        }
        guard old.count + delta.insertedFront.count + delta.insertedBack.count == new.count else { return .reset }
        return delta
    }

    /// 严格按 seq 判定纯前缀/纯后缀插入：同 seq 多行跨页时回退全量 reset，
    /// 保证「首个历史项接管 seq UUID」的分配顺序与全量重建完全一致。
    private static func isCleanFrontInsertion(_ inserted: [RemoteHistoryItem],
                                              before oldFirst: RemoteHistoryItem?) -> Bool {
        guard let oldFirst else { return true }
        return inserted.allSatisfy { lhs in lhs.seq < oldFirst.seq }
    }

    private func discardJumpBatch() {
        jumpBatchActive = false
        jumpBatchItems = []
        jumpBatchNextOlderBeforeSeq = nil
        jumpBatchOldestSeq = nil
        jumpBatchHasMore = false
        jumpBatchOlderErrorMessage = nil
        jumpBatchNeedsRepair = false
        jumpBatchInitialFirstID = nil
        jumpBatchHasNewRows = false
        jumpBatchPatchedIDs = []
    }

    // MARK: - 可见且前台时的准实时轮询（非 SSE）

    func startPolling() {
        guard !pollingEnabled else { return }
        pollingEnabled = true
        scheduleNextPoll()
    }

    func stopPolling() {
        pollingEnabled = false
        pollTask?.cancel()
        pollTask = nil
        isPolling = false
    }

    private func scheduleNextPoll() {
        guard pollingEnabled, pollTask == nil else { return }
        pollTask = Task { @MainActor in
            defer { pollTask = nil }
            while pollingEnabled, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.pollIntervalNanoseconds)
                guard pollingEnabled, !Task.isCancelled else { return }
                await self.pollOnce()
            }
        }
    }

    /// 只拉 afterSeq 增量，不重复读 /session；失败静默，不与首屏/翻页/手动刷新并发。
    private func pollOnce() async {
        guard pollingEnabled, !isPolling, !isLoading, !isLoadingOlder, !isRefreshing else { return }
        let token = generation
        isPolling = true
        defer { if generation == token { isPolling = false } }
        do {
            let client = try makeClient()
            // 空会话或尚无水位时不能走 afterSeq，否则电脑端首条消息永远不会自动出现。
            if items.isEmpty || lastSeq <= 0 {
                try await fetchAuthoritativeSnapshot(client: client, token: token)
                return
            }
            let reply = try await client.sessionMessages(sessionId: sessionID,
                                                         limit: 200,
                                                         afterSeq: lastSeq)
            guard generation == token, pollingEnabled, !Task.isCancelled,
                  !isLoading, !isLoadingOlder, !isRefreshing else { return }
            let page = try RemoteHistoryPage.parse(reply)
            if page.resyncRequired {
                try await fetchAuthoritativeSnapshot(client: client, token: token)
                return
            }
            let oldItems = items
            var merged = RemoteHistoryMerge.merge(existing: oldItems, incoming: page.items, preferIncoming: true)
            RemoteHistoryMerge.applyToolPatches(page.toolResults, to: &merged)
            let delta = Self.diffDelta(from: oldItems, to: merged)
            let changed = delta.isReset || delta.hasInsertions || !delta.updated.isEmpty
            if changed { publishItems(merged, delta: delta) }
            let newLastSeq = max(lastSeq, page.lastSeq ?? lastSeq)
            if newLastSeq != lastSeq { lastSeq = newLastSeq }
            if changed { appendRequestID += 1 }
        } catch {
            // 静默降级：轮询错误不刷横幅、不清空已有内容；下一次 tick 继续尝试。
        }
    }

    // MARK: - 权威快照 / 翻页 / 增量刷新

    /// 首屏 / SSE 强制追平。让已经发出的普通旧页先提交；跳转暂存仍由 authority 换代作废。
    func load() async {
        if isLoadingOlder, !jumpBatchActive, let olderTask = activeTask {
            let previous = generation
            isLoading = true
            await olderTask.value
            guard previous == generation else { return }
            if Task.isCancelled { isLoading = false; return }
        }
        authoritativeGeneration &+= 1
        discardJumpBatch()
        let token = beginOperation()
        isLoading = true
        errorMessage = nil
        needsRepair = false
        let task = Task<Void, Never> { @MainActor in
            defer { if self.isCurrent(token) { self.isLoading = false } }
            do {
                let client = try self.makeClient()
                await self.refreshMetadata(client: client, token: token)
                guard self.isCurrent(token) else { return }
                try await self.fetchAuthoritativeSnapshot(client: client, token: token)
            } catch {
                guard self.isCurrent(token) else { return }
                self.apply(error)
            }
        }
        activeTask = task
        await task.value
    }

    /// 普通前翻保留完整过程与工具结果。插件的 beforeSeq + 100 是 100 个原始事件，不是 100 行。
    /// - 首轮 beforeSeq 取当前 `items.first.seq`；之后取上一页 oldestSeq（必须严格小于本次 beforeSeq）；
    /// - 只有服务端 `hasMore == false` 才算真正到最早；即使本页没有新增可见行，只要游标前进且 hasMore=true 就保留可继续加载；
    /// - 服务端称还有更早但游标缺失/不前进时，保留未到头并给可重试错误，绝不误显示“已到最早记录”。
    /// - 不改 `lastSeq`（老页的 lastSeq 不是实时续传水位）；返回是否提交了有效页，与是否增行无关。
    func loadOlder() async -> Bool {
        guard canLoadOlder, !Task.isCancelled else { return HistoryLoadContext.deferRequest() }
        discardJumpBatch()
        guard let start = pagingBoundary.before(firstSeq: items.first?.seq) else {
            olderErrorMessage = "更早历史的分页位置不可用，请刷新后重试。"
            return false
        }
        let token = beginOperation()
        olderBatchPages = 0
        isLoadingOlder = true
        olderErrorMessage = nil
        let task = Task<Void, Never> { @MainActor in
            defer { if self.generation == token { self.isLoadingOlder = false } }
            var batch = RemoteHistoryBatch(before: start, excludingAssistantTurn: self.items.first?.turn)
            do {
                let client = try self.makeClient()
                try await self.collectPages(into: &batch, token: token) { before in
                    try await client.sessionMessages(sessionId: self.sessionID, limit: 100,
                                                     beforeSeq: before, thin: false)
                }
            } catch is CancellationError {
                _ = HistoryLoadContext.deferRequest()
                return
            } catch {
                guard self.isCurrent(token) else { return }
                // 补页遇错仍原子提交此前成功的页，重试从最后一个有效游标继续。
                let friendly = Self.friendlyError(error)
                self.olderErrorMessage = friendly.message
                self.needsRepair = friendly.needsRepair
            }
            guard self.isCurrent(token) else { return }
            self.olderBatchPages = batch.pages.count
            guard batch.progressed else { return }
            let anchor = self.items.first?.id
            let merged = batch.merged(into: self.items)
            let added = merged.count > self.items.count
            if let cursor = batch.nextCursor {
                self.nextOlderBeforeSeq = cursor
                self.oldestSeq = min(self.oldestSeq ?? cursor, cursor)
                if self.olderErrorMessage == nil { self.needsRepair = false }
            }
            self.hasMore = batch.hasMore
            if merged != self.items {
                self.publishItems(merged, delta: Self.diffDelta(from: self.items, to: merged))
            }
            if added, let anchor {
                self.prependAnchorID = anchor
                self.prependRequestID += 1
            }
        }
        activeTask = task
        await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
        guard isCurrent(token), !task.isCancelled else { return HistoryLoadContext.deferRequest() }
        return olderBatchPages > 0
    }

    /// 手动刷新：用 afterSeq=lastSeq 增量合并；resyncRequired 时按完整尾窗追平，不重置旧页。
    func refresh() async {
        guard !isLoading, !isLoadingOlder, !isRefreshing else { return }
        discardJumpBatch()
        authoritativeGeneration &+= 1
        let token = beginOperation()
        isRefreshing = true
        errorMessage = nil
        let task = Task<Void, Never> { @MainActor in
            defer { if self.isCurrent(token) { self.isRefreshing = false } }
            do {
                let client = try self.makeClient()
                await self.refreshMetadata(client: client, token: token)
                guard self.isCurrent(token) else { return }
                if self.lastSeq > 0, !self.items.isEmpty {
                    let reply = try await client.sessionMessages(sessionId: self.sessionID,
                                                                 limit: 200,
                                                                 afterSeq: self.lastSeq)
                    guard self.isCurrent(token) else { return }
                    let page = try RemoteHistoryPage.parse(reply)
                    if page.resyncRequired {
                        try await self.fetchAuthoritativeSnapshot(client: client, token: token)
                        return
                    }
                    let oldItems = self.items
                    var merged = RemoteHistoryMerge.merge(existing: oldItems,
                                                          incoming: page.items,
                                                          preferIncoming: true)
                    RemoteHistoryMerge.applyToolPatches(page.toolResults, to: &merged)
                    let delta = Self.diffDelta(from: oldItems, to: merged)
                    let changed = delta.isReset || delta.hasInsertions || !delta.updated.isEmpty
                    if changed { self.publishItems(merged, delta: delta) }
                    let newLastSeq = max(self.lastSeq, page.lastSeq ?? self.lastSeq)
                    if newLastSeq != self.lastSeq { self.lastSeq = newLastSeq }
                    if changed { self.appendRequestID += 1 }
                    self.errorMessage = nil
                } else {
                    try await self.fetchAuthoritativeSnapshot(client: client, token: token)
                }
            } catch {
                guard self.isCurrent(token) else { return }
                self.apply(error)
            }
        }
        activeTask = task
        await task.value
    }

    // MARK: - 内部请求

    // MARK: - 轮次跳转：多页暂存合并发布

    /// 跳转期间用于定位/边界判断的历史（暂存优先）。
    var jumpVisibleItems: [RemoteHistoryItem] { jumpBatchActive ? jumpBatchItems : items }
    var jumpBatchOlderPagingCursor: Int? { jumpBatchActive ? jumpBatchNextOlderBeforeSeq : nextOlderBeforeSeq }
    var jumpBatchOldestSeqValue: Int? { jumpBatchActive ? jumpBatchOldestSeq : oldestSeq }
    var jumpBatchHasMoreValue: Bool { jumpBatchActive ? jumpBatchHasMore : hasMore }
    var jumpBatchErrorMessage: String? { jumpBatchActive ? jumpBatchOlderErrorMessage : olderErrorMessage }

    /// 开始跳转批量：拷贝当前条目/游标到暂存区；期间不发布 items/游标/错误。
    func beginOlderJumpBatch() {
        if jumpBatchActive { discardJumpBatch() }
        jumpBatchActive = true
        jumpBatchItems = items
        jumpBatchNextOlderBeforeSeq = nextOlderBeforeSeq
        jumpBatchOldestSeq = oldestSeq
        jumpBatchHasMore = hasMore
        jumpBatchOlderErrorMessage = nil
        jumpBatchNeedsRepair = false
        jumpBatchInitialFirstID = items.first?.id
        jumpBatchHasNewRows = false
        jumpBatchPatchedIDs = []
    }

    /// 暂存一页：请求/合并/游标推进与 `loadOlder` 同规则，但只写暂存区。返回是否新增可见行。
    func stageOlderJumpPage() async -> Bool {
        guard jumpBatchActive else { return false }
        let countBefore = jumpBatchItems.count
        let before: Int
        if let cursor = jumpBatchNextOlderBeforeSeq {
            before = cursor
        } else if let firstSeq = jumpBatchItems.first?.seq {
            before = firstSeq
        } else if let oldest = jumpBatchOldestSeq {
            before = oldest
        } else {
            jumpBatchOlderErrorMessage = "更早历史的分页位置不可用，请刷新后重试。"
            return false
        }
        let token = beginOperation()
        isLoadingOlder = true
        jumpBatchOlderErrorMessage = nil
        let task = Task<Void, Never> { @MainActor in
            defer { if self.isCurrent(token) { self.isLoadingOlder = false } }
            do {
                let client = try self.makeClient()
                let reply = try await client.sessionMessages(sessionId: self.sessionID,
                                                             limit: 50,
                                                             beforeSeq: before)
                guard self.isCurrent(token), self.jumpBatchActive else { return }
                let page = try RemoteHistoryPage.parse(reply)
                let oldItems = self.jumpBatchItems
                let previousCount = oldItems.count
                var merged = RemoteHistoryMerge.mergeOlder(existing: oldItems,
                                                          incoming: page.items)
                let patchedIDs = RemoteHistoryMerge.applyToolPatches(page.toolResults, to: &merged)
                if !patchedIDs.isEmpty { self.jumpBatchPatchedIDs.formUnion(patchedIDs) }
                let hasNewRows = merged.count > previousCount
                let nextCursor = page.oldestSeq
                let cursorAdvanced = nextCursor.map { $0 < before } ?? false

                if !page.hasMore {
                    self.jumpBatchHasMore = false
                    self.jumpBatchOlderErrorMessage = nil
                    if cursorAdvanced, let nextCursor { self.jumpBatchNextOlderBeforeSeq = nextCursor }
                } else if cursorAdvanced, let nextCursor {
                    self.jumpBatchNextOlderBeforeSeq = nextCursor
                    self.jumpBatchHasMore = true
                    self.jumpBatchOlderErrorMessage = nil
                } else {
                    self.jumpBatchHasMore = true
                    self.jumpBatchOlderErrorMessage = "更早历史的翻页位置没有向前推进，已停止继续加载；请稍后重试。"
                }
                if merged != oldItems { self.jumpBatchItems = merged }
                if hasNewRows { self.jumpBatchHasNewRows = true }
                if let nextCursor, cursorAdvanced {
                    self.jumpBatchOldestSeq = min(self.jumpBatchOldestSeq ?? nextCursor, nextCursor)
                } else if self.jumpBatchOldestSeq == nil {
                    self.jumpBatchOldestSeq = merged.first?.seq
                }
            } catch {
                guard self.isCurrent(token), self.jumpBatchActive else { return }
                let friendly = Self.friendlyError(error)
                self.jumpBatchOlderErrorMessage = friendly.message
                self.jumpBatchNeedsRepair = friendly.needsRepair
            }
        }
        activeTask = task
        await task.value
        guard jumpBatchActive else { return false }
        return jumpBatchItems.count > countBefore
    }

    /// 合并发布：items（增量 delta）、游标、hasMore、错误、anchor 一次写入；返回是否发布了新 items。
    @discardableResult
    func commitOlderJumpBatch() -> Bool {
        guard jumpBatchActive else { return false }
        let merged = jumpBatchItems
        let newCursor = jumpBatchNextOlderBeforeSeq
        let anchor = jumpBatchInitialFirstID
        let hasNewRows = jumpBatchHasNewRows
        let errorMessage = jumpBatchOlderErrorMessage
        let needsRepairValue = jumpBatchNeedsRepair
        let patchedIDs = jumpBatchPatchedIDs
        var published = false
        if merged != items {
            var oldByID: [String: RemoteHistoryItem] = [:]
            oldByID.reserveCapacity(items.count)
            for item in items { oldByID[item.id] = item }
            let insertedFront = merged.filter { oldByID[$0.id] == nil }
            let updated: [RemoteHistoryItem] = patchedIDs.isEmpty ? [] : merged.filter { item in
                guard patchedIDs.contains(item.id), let old = oldByID[item.id] else { return false }
                return old != item
            }
            let delta: ItemsDelta
            if !insertedFront.isEmpty,
               !Self.isCleanFrontInsertion(insertedFront, before: items.first) {
                delta = .reset
            } else {
                delta = ItemsDelta(isReset: false,
                                   insertedFront: insertedFront,
                                   insertedBack: [],
                                   updated: updated)
            }
            publishItems(merged, delta: delta)
            published = true
        }
        if newCursor != nil { nextOlderBeforeSeq = newCursor }
        hasMore = jumpBatchHasMore
        if let stagedOldest = jumpBatchOldestSeq { oldestSeq = stagedOldest }
        olderErrorMessage = errorMessage
        if errorMessage != nil { needsRepair = needsRepairValue }
        if isLoadingOlder { isLoadingOlder = false }
        if hasNewRows, let anchor {
            prependAnchorID = anchor
            prependRequestID += 1
        }
        jumpBatchActive = false
        return published
    }

    /// 丢弃暂存：切会话/取消/authority 变化时使用，不发布任何暂存内容。
    func cancelOlderJumpBatch() {
        guard jumpBatchActive else { return }
        discardJumpBatch()
        if isLoadingOlder { isLoadingOlder = false }
    }

    // MARK: - 内部请求（实现）

    private func makeClient() throws -> AIHubDirectClient {
        if let client { return client }
        guard let baseURL = profile.resolvedBaseURL else { throw AIHubDirectError.invalidBaseURL }
        guard let credentials = AIHubPairedCredentials.load(profileID: profile.id.uuidString) else {
            throw AIHubDirectError.invalidCredentials
        }
        let created = AIHubDirectClient(baseURL: baseURL, credentials: credentials)
        client = created
        return created
    }

    private func isCurrent(_ token: UUID) -> Bool {
        generation == token && !Task.isCancelled
    }

    /// 会话元数据只是标题/cwd 的增强；失败不阻断历史正文读取。
    private func refreshMetadata(client: AIHubDirectClient, token: UUID) async {
        do {
            let reply = try await client.getSession(sessionId: sessionID)
            guard isCurrent(token), let detail = RemoteSessionDetail.parse(reply) else { return }
            sessionDetail = detail
            if !detail.title.isEmpty { title = detail.title }
        } catch {
            // 真正的 404 / 401 / 403 由 session/messages 报出并统一展示。
        }
    }

    /// 稀疏页至多 16 次，首个请求后只在 1.5s 内启动下一页；强制追平至多 32 次、12s 内提交。
    /// mandatoryAfter 非 nil 时只要还没接上旧水位就不能提交新水位，否则旧游标再也读不到中间缺口。
    private func collectPages(into batch: inout RemoteHistoryBatch, token: UUID, mandatoryAfter: Int? = nil,
                              request: (Int) async throws -> JSONObject) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: HistoryPageLimits.sparseInterval)
        var bridge = HistoryBridgeBudget(start: clock.now)
        var retried = false
        while batch.hasMore {
            if let mandatoryAfter {
                if !batch.hasGap(after: mandatoryAfter) { break }
                try bridge.beginRequest(at: clock.now)
            } else if !batch.wantsMoreContent || (!batch.pages.isEmpty && clock.now >= deadline) {
                break
            }
            guard isCurrent(token) else { throw CancellationError() }
            let reply: JSONObject
            do {
                reply = try await request(batch.before)
            } catch let error as AIHubDirectError {
                // 同一次追平只给网络/5xx 一次退避重试，保留已校验的页，不跨新的权威请求复用旧结果。
                guard mandatoryAfter != nil, !retried, isCurrent(token) else { throw error }
                switch error {
                case .network: break
                case .http(let status, _, _, _) where status >= 500: break
                default: throw error
                }
                retried = true
                try await Task.sleep(for: .milliseconds(250))
                continue
            }
            guard isCurrent(token) else { throw CancellationError() }
            let page = try RemoteHistoryPage.parse(reply, requireCompleteItems: mandatoryAfter != nil)
            guard !page.resyncRequired, RemoteHistoryJSON.bool(reply["hasMore"]) != nil else {
                throw AIHubDirectError.invalidResponse
            }
            batch.append(page)
            if batch.stalled { throw WebEngineError(message: "更早历史的翻页位置没有向前推进，请稍后重试。") }
            if mandatoryAfter != nil { try bridge.checkTime(at: clock.now) }
        }
        if let mandatoryAfter, batch.hasGap(after: mandatoryAfter) {
            throw WebEngineError(message: "远程历史记录不连续，已保留原历史，请刷新重试。")
        }
    }

    private func fetchAuthoritativeSnapshot(client: AIHubDirectClient, token: UUID) async throws {
        authoritativeGeneration &+= 1
        discardJumpBatch()
        let cold = isColdWindow
        // thin 只适合入口；重同步时使用完整尾页，避免同 id 的瘦身 blocks 覆盖已加载的工具结果。
        let reply = try await client.sessionMessages(sessionId: sessionID, limit: 50, thin: cold)
        guard isCurrent(token) else { return }
        guard RemoteHistoryJSON.bool(reply["hasMore"]) != nil else { throw AIHubDirectError.invalidResponse }
        var page = try RemoteHistoryPage.parse(reply, requireCompleteItems: !cold)
        if cold && page.items.isEmpty && page.hasMore {
            let fallbackReply = try await client.sessionMessages(sessionId: sessionID, limit: 50, thin: false)
            guard isCurrent(token) else { return }
            guard RemoteHistoryJSON.bool(fallbackReply["hasMore"]) != nil else { throw AIHubDirectError.invalidResponse }
            page = try RemoteHistoryPage.parse(fallbackReply)
        }
        let high = page.lastSeq ?? page.items.map(\.seq).max() ?? 0
        guard !page.resyncRequired, high >= lastSeq, cold || page.hasCoverage,
              page.oldestSeq.map({ $0 >= 0 && $0 <= high }) ?? true else {
            // 无覆盖证据的空窗、迟到的短水位和协议异常都不能动已提交的窗口、游标或锚点。
            throw AIHubDirectError.invalidResponse
        }
        let first = page.items.map(\.seq).min()
        // thin 可能裁掉最老半轮，首个 before 必须取实际首行；非 thin 追缺口用原始事件边界。
        let start = cold ? (first ?? page.oldestSeq) : (page.oldestSeq ?? first)
        var batch = RemoteHistoryBatch(before: start ?? 0, seed: page.items)
        if !cold, !page.hasMore, batch.hasGap(after: lastSeq) {
            throw AIHubDirectError.invalidResponse
        }
        var fillError: String?
        if page.hasMore {
            guard let start, start > 0 else { throw AIHubDirectError.invalidResponse }
            do {
                try await collectPages(into: &batch, token: token, mandatoryAfter: cold ? nil : lastSeq) { before in
                    try await client.sessionMessages(sessionId: self.sessionID, limit: 100,
                                                     beforeSeq: before, thin: false)
                }
            } catch {
                // 入口补页是增强：失败仍展示已到的页并保留可重试位置；追缺口失败不能跨洞推进 lastSeq。
                guard cold else { throw error }
                fillError = Self.friendlyError(error).message
            }
        }
        guard isCurrent(token) else { return }
        let old = RemoteHistoryWindow(items: items, lastSeq: lastSeq, boundary: pagingBoundary, olderError: olderErrorMessage)
        let window = try old.replacingTail(page, batch: batch, cold: cold, fillError: fillError)
        snapshotExtraPages = batch.pages.count
        nextOlderBeforeSeq = window.boundary.nextBefore
        oldestSeq = window.boundary.oldestSeq
        hasMore = window.boundary.hasMore
        lastSeq = window.lastSeq
        olderErrorMessage = window.olderError
        if window.olderError == nil { needsRepair = false }
        if window.items != items {
            publishItems(window.items, delta: cold ? .reset : Self.diffDelta(from: items, to: window.items))
            appendRequestID += 1
        }
        errorMessage = nil
    }

    private func apply(_ error: Error) {
        let friendly = Self.friendlyError(error)
        errorMessage = friendly.message
        needsRepair = friendly.needsRepair
    }

    private static func friendlyError(_ error: Error) -> (message: String, needsRepair: Bool) {
        guard let hubError = error as? AIHubDirectError else {
            return ("读取远程历史失败：\(error.localizedDescription)", false)
        }
        switch hubError {
        case .unauthorized, .invalidCredentials, .invalidBaseURL:
            return (hubError.localizedDescription, true)
        case .network(let message):
            return ("无法读取远程历史：\(message)", false)
        case .http(let status, let code, _, _):
            if status == 404 || code == "session-not-found" || code == "subagent-not-found" {
                return ("会话不存在或已在电脑端删除。", false)
            }
            if status == 403 || code == "subagent-unauthorized" {
                return ("没有权限读取该会话，请返回远程列表重新配对或检查电脑端权限。", true)
            }
            if status == 401 {
                return ("设备凭据已失效，请返回远程列表重新配对。", true)
            }
            if status >= 500 {
                return ("电脑端历史服务暂时不可用（HTTP \(status)），请稍后重试。", false)
            }
            return (hubError.localizedDescription, false)
        case .permissionDenied:
            return (hubError.localizedDescription, true)
        case .outsideAllowed, .sessionActive:
            return (hubError.localizedDescription, false)
        case .invalidTicket, .invalidRequest, .invalidResponse, .decryptionFailed, .unsupportedCompression:
            return ("远程历史响应无法解析，请重试或刷新；若持续出现请检查电脑端插件版本。", false)
        case .rateLimited:
            return (hubError.localizedDescription, false)
        }
    }
}
