import Foundation

// MARK: - 行级复用缓存（非泛型，宿主持有；token 精确相等比较避免重映射）

struct HMNativeRowCacheToken {
    let message: ChatMessage?
    let context: HMChatOfficialMessageContext?
    let historyActivity: ConversationActivityGroup?
    let topGap: CGFloat
    let extrasHash: Int
    /// 与 mapper 的 footer 默认值一致。首见历史的 nil 和显式 true 不能造成两次量高。
    var revealSettled: Bool

    func matches(_ other: HMNativeRowCacheToken, ignoringTopGap: Bool = false) -> Bool {
        guard ignoringTopGap || topGap == other.topGap, extrasHash == other.extrasHash,
              revealSettled == other.revealSettled else { return false }
        guard message == other.message, context == other.context else { return false }
        return historyActivity == other.historyActivity
    }
}

struct HMNativeCachedRow {
    let token: HMNativeRowCacheToken
    let model: HMNativeRowModel
    /// 内容 token 只缓存全文排版，不能以逐字游标失效。显示缓存另按该布局身份 + 前缀行高在表提交时投影。
    let layout: HMNativeRowLayout
}

struct HMNativeIncrementalBundle {
    /// layout 唯一来源是 cache；变更下标按输出顺序递增，宿主仅对这些行同步揭示和提交补丁。
    var models: [HMNativeRowModel] = []
    var changedIndices: [Int] = []
    var cache: [HMNativeRowID: HMNativeCachedRow] = [:]
}

// HMNativeStoreRowAdapter.swift — 给桥接层使用的非视图、泛型 Store 行模型批量适配器（仅 import Foundation）。
// 把 store / snapshot / HMChatRowContextBuilder / HMChatListItem 输入转给非泛型 HMNativeTimelineModelMapper，
// 并解析懒加载步骤详情与「加载更早步骤」动作所需的真实 DTO。cell/view/原生 VC 不引用本类型。

extension HMNativeRowID {
    static func fromListItem(_ item: HMChatListItem) -> HMNativeRowID? {
        switch item {
        case .historyBar: return .historyBar
        case .emptyState: return .emptyState
        case .message(let id): return .message(id)
        case .liveActivity: return .liveActivity
        case .runningStatus: return .runningStatus
        case .bottomAnchor: return nil
        }
    }

    var listItem: HMChatListItem? {
        if let messageID { return .message(messageID) }
        switch rawValue {
        case "history-bar": return .historyBar
        case "empty-state": return .emptyState
        case "live-activity": return .liveActivity
        case "running-status": return .runningStatus
        default: return nil
        }
    }

    var messageID: UUID? {
        guard rawValue.hasPrefix("msg-") else { return nil }
        return UUID(uuidString: String(rawValue.dropFirst(4)))
    }
}

@MainActor
struct HMNativeStoreRowAdapter<Store: ConversationStoreProtocol> {
    let store: Store
    let settings: AppSettings
    let builder: HMChatRowContextBuilder<Store>
    let planKey: HMChatTimelinePlanKey
    let dayStart: Date

    init(store: Store,
         settings: AppSettings,
         builder: HMChatRowContextBuilder<Store>,
         planKey: HMChatTimelinePlanKey,
         dayStart: Date) {
        self.store = store
        self.settings = settings
        self.builder = builder
        self.planKey = planKey
        self.dayStart = dayStart
    }

    struct Bundle {
        /// 与输入 items 对应的列表项顺序（显示序 newest→oldest），已剔除 bottomAnchor 与 nil 模型。
        let listItems: [HMChatListItem]
        let rowIDs: [HMNativeRowID]
        let models: [HMNativeRowModel]
        let layouts: [HMNativeRowLayout]
        let heights: [CGFloat]
        let geometry: HMNativeTimelineGeometry

        var rowCount: Int { models.count }
    }

    func makeEnvironment(viewportWidth: CGFloat,
                         officialTurnChoices: [String: Bool],
                         copiedMessageID: UUID?,
                         pullArmed: Bool) -> HMNativeRowEnvironment {
        HMNativeRowEnvironment.make(
            settings: settings, backend: store.activityDisplayBackend,
            sessionKey: planKey.sessionKey, viewportWidth: viewportWidth,
            officialTurnChoices: officialTurnChoices, dayStart: dayStart,
            copiedMessageID: copiedMessageID, pullArmed: pullArmed,
            // Host 下一 main 拍才执行闭包，不能拿实时 store 的下一版身份去判定上一版消息和 footer。
            isSending: planKey.isSending, turnStartedAt: planKey.turnStartedAt,
            lastMessageID: builder.snapshot.lastMessageID,
            lastAssistantID: builder.snapshot.lastAssistantID,
            isLoadingOlderHistory: store.isLoadingOlderHistory,
            hasMoreHistory: store.hasMoreHistory,
            olderHistoryError: store.olderHistoryError, isReady: store.isReady,
            usesExplicitOlderHistoryLoading: store.usesExplicitOlderHistoryLoading,
            hasMessages: !builder.snapshot.messages.isEmpty,
            waitingApproval: store.pendingApproval != nil)
    }

    /// 推荐主入口：纯值 disclosure 字典 + plan 现成字段一次性构建整表模型/布局/高度/几何账本。
    func buildBundle(
        items: [HMChatListItem],
        topGaps: [HMChatListItem: CGFloat],
        precomputedRows: [UUID: HMChatPrecomputedRowData],
        runningStatus: HMChatOfficialRunningStatusState?,
        runningShowsDivider: Bool,
        availableViewportHeight: CGFloat,
        disclosureFlags: [String: Bool],
        disclosureChoices: [String: Bool],
        activityStepExpanded: [String: Bool] = [:],
        viewportWidth: CGFloat,
        officialTurnChoices: [String: Bool],
        copiedMessageID: UUID?,
        pullArmed: Bool,
        runningStatusHoldStart: Date?,
        revealSettledByID: [UUID: Bool] = [:],
        documentCache: HMNativeMarkdownDocumentCache = .shared
    ) -> Bundle {
        let env = makeEnvironment(
            viewportWidth: viewportWidth, officialTurnChoices: officialTurnChoices,
            copiedMessageID: copiedMessageID, pullArmed: pullArmed)
        let disclosure = HMNativeExpansionSnapshot(
            flags: disclosureFlags, choices: disclosureChoices,
            turnChoices: officialTurnChoices, activityStepExpanded: activityStepExpanded)
        // 展开/收起状态哈希一次算好：任何 flags/choices/activityStepExpanded 变化都进入每行 extrasHash，
        // 确保折叠/图片展开/重试展开/活动选择/子步骤展开后对应行 token 必变并触发重映射。
        var disclosureHasher = Hasher()
        disclosureHasher.combine(disclosureFlags)
        disclosureHasher.combine(disclosureChoices)
        disclosureHasher.combine(activityStepExpanded)
        let disclosureStateHash = disclosureHasher.finalize()

        var outListItems: [HMChatListItem] = []
        var outRowIDs: [HMNativeRowID] = []
        var outModels: [HMNativeRowModel] = []
        var outLayouts: [HMNativeRowLayout] = []
        var outHeights: [CGFloat] = []

        for item in items {
            guard item != .bottomAnchor, let rowID = HMNativeRowID.fromListItem(item) else { continue }
            let topGap = topGaps[item] ?? 0
            let model: HMNativeRowModel?
            switch item {
            case .message(let id):
                guard let index = builder.snapshot.index(of: id),
                      builder.snapshot.messages.indices.contains(index) else { continue }
                model = messageModel(
                    for: builder.snapshot.messages[index],
                    context: precomputedRows[id]?.context,
                    precomputed: precomputedRows[id], topGap: topGap,
                    env: env, disclosure: disclosure,
                    revealSettled: revealSettledByID[id], documentCache: documentCache)
            case .historyBar:
                model = HMNativeTimelineModelMapper.historyBarModel(environment: env, topGap: topGap)
            case .emptyState:
                model = HMNativeTimelineModelMapper.emptyStateModel(
                    topGap: topGap, availableViewportHeight: availableViewportHeight)
            case .liveActivity:
                model = HMNativeTimelineModelMapper.liveActivityModel(topGap: topGap)
            case .runningStatus:
                let active = runningStatus != nil
                let started = active ? runningStatus?.startedAt : runningStatusHoldStart
                model = HMNativeTimelineModelMapper.runningStatusModel(
                    startedAt: started ?? env.turnStartedAt, active: active,
                    showsDivider: runningShowsDivider, environment: env, topGap: topGap,
                    glyph: settings.runningGlyph, customImage: settings.runningGlyphImage)
            case .bottomAnchor:
                model = nil
            }
            guard let model else { continue }
            let layout = HMNativeRowHeightCalculator.layout(model: model, viewportWidth: env.viewportWidth,
                                                            fontScale: env.fontScale)
            outListItems.append(item)
            outRowIDs.append(rowID)
            outModels.append(model)
            outLayouts.append(layout)
            outHeights.append(layout.rowHeight)
        }
        let geometry = HMNativeTimelineGeometry(items: outRowIDs, heights: outHeights)
        return Bundle(listItems: outListItems, rowIDs: outRowIDs, models: outModels,
                      layouts: outLayouts, heights: outHeights, geometry: geometry)
    }

    /// 行级增量构建：只为 token 变化或新增的行运行 mapper 和量高；未变行直接复用 previousCache 的 model/layout。
    /// 官方行 richRow（store.conversationRow）只在 token 未命中需要重建该行时才调用（恢复 140 lazy 语义）。
    func buildIncrementalBundle(
        items: [HMChatListItem],
        topGaps: [HMChatListItem: CGFloat],
        precomputedRows: [UUID: HMChatPrecomputedRowData],
        runningStatus: HMChatOfficialRunningStatusState?,
        runningShowsDivider: Bool,
        availableViewportHeight: CGFloat,
        disclosureFlags: [String: Bool],
        disclosureChoices: [String: Bool],
        activityStepExpanded: [String: Bool] = [:],
        viewportWidth: CGFloat,
        officialTurnChoices: [String: Bool],
        copiedMessageID: UUID?,
        pullArmed: Bool,
        runningStatusHoldStart: Date?,
        revealSettledByID: [UUID: Bool] = [:],
        previousCache: [HMNativeRowID: HMNativeCachedRow] = [:],
        forceReloadAll: Bool = false,
        documentCache: HMNativeMarkdownDocumentCache = .shared
    ) -> HMNativeIncrementalBundle {
        let env = makeEnvironment(
            viewportWidth: viewportWidth, officialTurnChoices: officialTurnChoices,
            copiedMessageID: copiedMessageID, pullArmed: pullArmed)
        let disclosure = HMNativeExpansionSnapshot(
            flags: disclosureFlags, choices: disclosureChoices,
            turnChoices: officialTurnChoices, activityStepExpanded: activityStepExpanded)
        // 展开/收起状态哈希一次算好并进入每行 extrasHash：任何 flags/choices/activityStepExpanded
        // 变化都必须使对应行 token 变化，否则增量缓存会吞掉展开/折叠动作。
        var common = Hasher()
        common.combine(env.fontScale.bitPattern)
        common.combine(env.sessionKey)
        common.combine(env.backend)
        common.combine(env.dayStart)
        common.combine(env.usageDetail)
        common.combine(env.showsWorkProcess)
        common.combine(env.activityExpansionMode)
        common.combine(env.allowsActivityExpansion)
        common.combine(disclosureFlags)
        common.combine(disclosureChoices)
        common.combine(activityStepExpanded)
        let activityRevision = planKey.processActivityRevision
        var bundle = HMNativeIncrementalBundle()
        bundle.models.reserveCapacity(items.count)
        bundle.cache.reserveCapacity(items.count)

        for item in items {
            guard item != .bottomAnchor, let rowID = HMNativeRowID.fromListItem(item) else { continue }
            let planTopGap = topGaps[item] ?? 0

            var rowContext: HMChatOfficialMessageContext? = nil
            var rowMessage: ChatMessage? = nil
            var rowHistoryActivity: ConversationActivityGroup? = nil
            var officialExists = false
            var precomputed: HMChatPrecomputedRowData? = nil
            var isMessageItem = false

            if case .message(let id) = item {
                isMessageItem = true
                guard let index = builder.snapshot.index(of: id),
                      builder.snapshot.messages.indices.contains(index) else { continue }
                let message = builder.snapshot.messages[index]
                rowMessage = message
                precomputed = precomputedRows[id]
                // nil context 是 plan 已判定的 legacy 行，只有 plan 缺项才需要再查 builder。
                if let precomputed {
                    rowContext = precomputed.context
                    officialExists = rowContext == nil && precomputed.officialExists
                } else {
                    rowContext = builder.context(for: message)
                    officialExists = rowContext == nil && computeOfficialExists(for: message)
                }
                if rowContext == nil {
                    rowHistoryActivity = store.activityGroup(for: message)
                }
            }
            // 消息行一旦出现，冻结其首次布局的 topGap：历史页向前插入会改写“首条消息”的额外间距，
            // 不冻结则边界旧消息高度随每页 +4/+8 变化，结构事务只能整表 reload，连续加载就会一段一段跳。
            // 新消息（无缓存）仍按当前 plan 取 gap；翻页新增的旧消息也按新页内相对关系取 gap。
            let topGap: CGFloat = isMessageItem ? (previousCache[rowID]?.model.topGap ?? planTopGap) : planTopGap

            var hasher = common
            var revealSettled = true
            if let turn = rowContext?.turn {
                hasher.combine(officialTurnChoices["\(env.sessionKey)|\(turn)"])
            }
            switch item {
            case .message(let mid):
                let isStreamingMessage = rowMessage.map { env.isStreamingAssistant($0) } ?? false
                revealSettled = revealSettledByID[mid] ?? !isStreamingMessage
                hasher.combine(copiedMessageID == mid)
                hasher.combine(isStreamingMessage)
                if rowContext == nil {
                    hasher.combine(officialExists)
                    hasher.combine(activityRevision)
                    hasher.combine(env.waitingApproval)
                }
            case .historyBar:
                hasher.combine(env.isLoadingOlderHistory)
                hasher.combine(env.hasMoreHistory)
                hasher.combine(env.olderHistoryError)
                hasher.combine(env.isReady)
                hasher.combine(env.usesExplicitOlderHistoryLoading)
                hasher.combine(env.pullArmed)
                hasher.combine(env.hasMessages)
            case .emptyState:
                hasher.combine(availableViewportHeight.bitPattern)
            case .runningStatus:
                let started = runningStatus != nil ? runningStatus?.startedAt : runningStatusHoldStart
                hasher.combine(started ?? env.turnStartedAt)
                hasher.combine(runningStatus != nil)
                hasher.combine(runningShowsDivider)
                hasher.combine(settings.runningGlyph)
                if let image = settings.runningGlyphImage { hasher.combine(ObjectIdentifier(image)) }
            case .liveActivity, .bottomAnchor:
                break
            }

            let token = HMNativeRowCacheToken(
                message: rowMessage, context: rowContext, historyActivity: rowHistoryActivity,
                topGap: topGap, extrasHash: hasher.finalize(), revealSettled: revealSettled)

            if !forceReloadAll, let cached = previousCache[rowID],
               // 历史页向前插入时，上一页最旧消息从“首条”变成普通消息，plan 重算的 topGap 可能多 4pt；
               // 若因此重映射并改变存活行高度，applyStructural 只能整表 reload（翻页时一段一段跳）。
               // 已显示的消息行冻结首次布局的 topGap，让旧页成为纯插入；新页行仍按当前 plan 取 gap。
               cached.token.matches(token, ignoringTopGap: isMessageItem),
               abs(cached.layout.viewportWidth - viewportWidth) <= 0.5,
               abs(cached.layout.fontScale - env.fontScale) < 0.0001 {
                bundle.models.append(cached.model)
                bundle.cache[rowID] = cached
                continue
            }

            let model: HMNativeRowModel?
            switch item {
            case .message(let id):
                guard let rowMessage else { continue }
                // 仅在行需要重映射时解析 richRow（官方行恢复 lazy；非官方行优先用 precomputed 非 nil 值）。
                let richRow: ConversationRow? = {
                    if rowContext != nil { return store.conversationRow(for: rowMessage) }
                    if let precomputed, let preRich = precomputed.richRow { return preRich }
                    return store.conversationRow(for: rowMessage)
                }()
                let historyActivity: ConversationActivityGroup? = rowContext == nil
                    ? (richRow?.messageActivity ?? rowHistoryActivity) : nil
                let input = HMNativeMessageRowInput(
                    message: rowMessage, context: rowContext, officialExists: officialExists,
                    richRow: richRow, historyActivity: historyActivity, topGap: topGap,
                    revealSettled: revealSettledByID[id])
                model = HMNativeTimelineModelMapper.rowModel(
                    for: input, environment: env, disclosure: disclosure, documentCache: documentCache)
            case .historyBar:
                model = HMNativeTimelineModelMapper.historyBarModel(environment: env, topGap: topGap)
            case .emptyState:
                model = HMNativeTimelineModelMapper.emptyStateModel(
                    topGap: topGap, availableViewportHeight: availableViewportHeight)
            case .liveActivity:
                model = HMNativeTimelineModelMapper.liveActivityModel(topGap: topGap)
            case .runningStatus:
                let active = runningStatus != nil
                let started = active ? runningStatus?.startedAt : runningStatusHoldStart
                model = HMNativeTimelineModelMapper.runningStatusModel(
                    startedAt: started ?? env.turnStartedAt, active: active,
                    showsDivider: runningShowsDivider, environment: env, topGap: topGap,
                    glyph: settings.runningGlyph, customImage: settings.runningGlyphImage)
            case .bottomAnchor:
                model = nil
            }
            guard let model else { continue }
            let layout = HMNativeRowHeightCalculator.layout(
                model: model, viewportWidth: env.viewportWidth, fontScale: env.fontScale)
            bundle.changedIndices.append(bundle.models.count)
            bundle.models.append(model)
            bundle.cache[rowID] = HMNativeCachedRow(token: token, model: model, layout: layout)
        }
        return bundle
    }

    private func computeOfficialExists(for message: ChatMessage) -> Bool {
        if let turn = message.turn, builder.snapshot.flow(forTurn: turn, store: store) != nil { return true }
        if message.role == .user, builder.snapshot.liveFlow(store: store) != nil { return true }
        return false
    }

    func messageModel(for message: ChatMessage,
                      context: HMChatOfficialMessageContext?,
                      precomputed: HMChatPrecomputedRowData?,
                      topGap: CGFloat,
                      env: HMNativeRowEnvironment,
                      disclosure: HMNativeExpansionSnapshot,
                      revealSettled: Bool?,
                      documentCache: HMNativeMarkdownDocumentCache = .shared) -> HMNativeRowModel {
        let richRow: ConversationRow? = {
            if context != nil { return store.conversationRow(for: message) } // 官方行 lazy 规则（仅单行映射时调用）
            if let precomputed, let cachedRich = precomputed.richRow { return cachedRich }
            return store.conversationRow(for: message)
        }()
        let officialExists = context == nil && (precomputed?.officialExists ?? false)
        let historyActivity: ConversationActivityGroup? = context == nil
            ? (richRow?.messageActivity ?? store.activityGroup(for: message)) : nil
        let input = HMNativeMessageRowInput(
            message: message, context: context, officialExists: officialExists,
            richRow: richRow, historyActivity: historyActivity, topGap: topGap,
            revealSettled: revealSettled)
        return HMNativeTimelineModelMapper.rowModel(
            for: input, environment: env, disclosure: disclosure, documentCache: documentCache)
    }

    // MARK: 动作到 store 的 DTO 解析辅助（桥接可直接调用）

    /// 官方「加载更早步骤」：把该 row context.flow 里已加载的 reasoning/tool 步骤打包走 builder.loadOfficialOlderSteps。
    @discardableResult
    func loadOfficialOlderForRow(rowMessageID: UUID?) -> Bool {
        guard let id = rowMessageID,
              let index = builder.snapshot.index(of: id),
              let context = builder.context(for: builder.snapshot.messages[index]) else { return false }
        builder.loadOfficialOlderSteps(turn: context.turn, flow: context.flow)
        return true
    }

    /// 按 stepID 在 flow / activity 中查找真实 ConversationActivityStep 再请求详情（store API 需要完整 step 值）。
    @discardableResult
    func loadStepDetail(stepID: String, turn: Int?, rowMessageID: UUID?) -> Bool {
        if let step = findStep(stepID: stepID, rowMessageID: rowMessageID, preferredTurn: turn) {
            Task { await store.loadActivityStepDetail(step, turn: step.turn ?? turn) }
            return true
        }
        return false
    }

    func findStep(stepID: String, rowMessageID: UUID?, preferredTurn: Int?) -> ConversationActivityStep? {
        func fromGroup(_ group: ConversationActivityGroup?) -> ConversationActivityStep? {
            guard let group else { return nil }
            return ConversationActivitySummary.resolvedSteps(group).first { $0.id == stepID }
        }
        func fromMembers(_ members: [OfficialTurnEntry]) -> ConversationActivityStep? {
            for entry in members {
                switch entry {
                case .reasoning(let step): if step.id == stepID { return step }
                case .tool(let record): if record.step.id == stepID { return record.step }
                default: continue
                }
            }
            return nil
        }
        func fromFlow(_ flow: OfficialTurnFlow?) -> ConversationActivityStep? {
            guard let flow else { return nil }
            if let hit = fromMembers(flow.timeline.entries) { return hit }
            for item in flow.items {
                if case .group(let group) = item, let hit = fromMembers(group.members) { return hit }
            }
            return nil
        }

        if let id = rowMessageID, let index = builder.snapshot.index(of: id) {
            let message = builder.snapshot.messages[index]
            if let found = fromFlow(message.turn.flatMap { builder.snapshot.flow(forTurn: $0, store: store) }) {
                return found
            }
            if let found = fromGroup(store.activityGroup(for: message)) { return found }
        }
        if let turn = preferredTurn, let found = fromFlow(builder.snapshot.flow(forTurn: turn, store: store)) {
            return found
        }
        if let found = fromFlow(store.officialLiveTurnFlow) { return found }
        for message in store.messages where message.role == .assistant {
            if let turn = message.turn, let found = fromFlow(builder.snapshot.flow(forTurn: turn, store: store)) {
                return found
            }
        }
        return nil
    }

    /// 非官方活动组「加载更早步骤」：按 row messageID 找 group 再交 store.loadMoreActivitySteps。
    @discardableResult
    func loadActivityOlderSteps(messageID: UUID?) -> Bool {
        guard let id = messageID,
              let message = store.messages.first(where: { $0.id == id }),
              let group = store.activityGroup(for: message) ?? store.conversationRow(for: message)?.messageActivity else {
            return false
        }
        Task { await store.loadMoreActivitySteps(for: group) }
        return true
    }

    /// 通过 row 关联上下文反查「全屏查看」完整工具输出原文（HMNativeStepBodyLayout 只存了截断 inlineOutput）。
    func fullToolOutput(stepID: String, rowMessageID: UUID?) -> String? {
        findStep(stepID: stepID, rowMessageID: rowMessageID, preferredTurn: nil)?.output
    }
}
