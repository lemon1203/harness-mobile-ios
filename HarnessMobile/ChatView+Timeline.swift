import SwiftUI
import UIKit
import PhotosUI
import Combine

extension ChatView {

    // MARK: - 消息区域

    internal var messagesArea: some View {
        GeometryReader { viewport in
            let snapshot = snapshotCache.snapshot(store: store, sessionKey: sessionKey)
            ScrollViewReader { proxy in
                timelineScrollSurface(viewport: viewport, proxy: proxy, snapshot: snapshot)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { timelineBottom = $0 }
    }

    /// 按 Fish Pocket 的 TimelineAnchor / BottomFollow / LoadOlderTrigger 组合滚动与历史窗口。
    private func timelineScrollSurface(viewport: GeometryProxy,
                                       proxy: ScrollViewProxy,
                                       snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        return timelineJumpEvents(
            timelineLateEvents(
                timelineEarlyEvents(timelineScroll(viewport: viewport, proxy: proxy, snapshot: snapshot),
                                    proxy: proxy, snapshot: snapshot),
                proxy: proxy, snapshot: snapshot),
            proxy: proxy, snapshot: snapshot)
            // 回底钮挂 messagesArea 层 overlay：底边与 scroll 容器一致，按 bottomColumnGap 上浮到 composer 上方。
            .overlay(alignment: .bottomTrailing) {
                if !followBottom && (!snapshot.messages.isEmpty || store.isSending || store.turnStartedAt != nil) {
                    backToBottomButton(proxy)
                        .padding(.trailing, 14)
                        .padding(.bottom, bottomColumnGap + 12)
                        // 滚动中淡出且不可点，停稳后再显示；只对按钮自身做短动画，不带动整条时间线。
                        .opacity(isTimelineScrolling ? 0 : 1)
                        .allowsHitTesting(!isTimelineScrolling)
                        .accessibilityHidden(isTimelineScrolling)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isTimelineScrolling)
                        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottomTrailing)))
                }
            }
    }

    private func timelineScroll(viewport: GeometryProxy,
                                proxy: ScrollViewProxy,
                                snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        return timelineRemoteOlderEvents(
            ScrollView {
                timelineRows(viewport: viewport, snapshot: snapshot, proxy: proxy)
            }
            .id(sessionKey)
            .modifier(ChatTimelineAnchor(isEmpty: snapshot.messages.isEmpty && !store.isSending))
            .modifier(ChatBottomFollow(atBottom: $followBottom,
                                       followsTail: timeline.window.followsTail,
                                       isJumping: isJumpScrolling) { animated in
                guard followBottom, !isJumpScrolling, timeline.window.followsTail else { return }
                scrollToBottom(proxy, animated: animated, force: !animated)
            } pin: { contentHeight in
                // build 128：前缀揭示逐行长高的同一几何回调里先同步贴底（只跟随且未拖动/惯性/跳转时）。
                pinBottomSynchronously(contentHeight: contentHeight)
            })
            .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minY }, action: { timelineTop = $0 })
            .onScrollPhaseChange { _, newPhase, _ in
                let scrolling = newPhase != .idle
                if isTimelineScrolling != scrolling {
                    isTimelineScrolling = scrolling
                }
                // 上行历史加载统一闸门：`.interacting` 武装（新一次手指拖动）；仅 `.idle` 视为停稳。
                timeline.noteScrollPhase(idle: newPhase == .idle, interacting: newPhase == .interacting)
            },
            // 手指开始拖动（任何方向）即收起键盘：HMChatDragKeyboardDismissBridge 监听主 UIScrollView pan .began。
            proxy: proxy, snapshot: snapshot)
    }

    @ViewBuilder
    private func timelineRows(viewport: GeometryProxy,
                              snapshot: ChatTimelineRenderSnapshot<Store>,
                              proxy: ScrollViewProxy) -> some View {
        let baseRange = timeline.window.range(in: snapshot.ids, session: sessionKey)
        // 窗口下沿切在 turn 中间时补齐该轮剩余行（含 interleaved user 之后）。
        let range = ChatOfficialVisibility.renderRangeClosingTurn(
            baseRange, turns: snapshot.turns, isUser: snapshot.isUserRow)
        let rows = range.isEmpty ? [] : Array(snapshot.messages[range])
        return timelineRowsContent(viewport: viewport, snapshot: snapshot, range: range, rows: rows, proxy: proxy)
    }

    @ViewBuilder
    private func timelineRowsContent(viewport: GeometryProxy,
                                     snapshot: ChatTimelineRenderSnapshot<Store>,
                                     range: Range<Int>,
                                     rows: [ChatMessage],
                                     proxy: ScrollViewProxy) -> some View {
        let start = range.lowerBound
        let end = range.upperBound
        let ids = snapshot.ids
        let firstDrawnID: String? = ids.indices.contains(start) ? ids[start] : nil
        let lastDrawnID: String? = ids.indices.contains(end - 1) ? ids[end - 1] : nil
        let reachTail = end >= ids.count
        // 每行只算一次官方过程 context，并选出唯一的尾部运行状态。
        let contexts = rows.map { officialContext(for: $0, snapshot: snapshot) }
        // 隐藏行不进列表/绘制登记（EmptyView 也占 flowGap 并留陈旧几何）。
        let contextVisibility: [Bool?] = contexts.map { $0.map { $0.hasVisibleContent } }
        let visibleIndices = ChatOfficialVisibility.visibleRowIndices(contextsVisible: contextVisibility)
        let visibleRows: [OfficialDrawnRow] = visibleIndices.map {
            OfficialDrawnRow(message: rows[$0], context: contexts[$0])
        }
        let visibleRowIDs: [String] = visibleIndices.map { rows[$0].id.uuidString }
        let visibleKey = visibleRowIDs.isEmpty ? "v0"
            : "v\(visibleRowIDs.count)|\(visibleRowIDs.first ?? "")|\(visibleRowIDs.last ?? "")"
        let drawnKey: [String]? = rows.isEmpty ? nil
            : [sessionKey, firstDrawnID ?? "", lastDrawnID ?? "", visibleKey]
        let runningStatus = reachTail ? officialRunningStatus(in: contexts) : nil
        let lastVisible = visibleRows.last
        // 分割线（官方前一可见 flow 非 user/hidden/empty；build 128 不把空 ActivityBlock 当可见组）。
        let runningShowsDivider: Bool = {
            guard let lastVisible else { return false }
            if lastVisible.message.role != .user { return true }
            if let ctx = lastVisible.context, ctx.isUserAnchor {
                return ctx.showPrefix || ctx.showHeader
            }
            return false
        }()
        // 拆 builder / 泛型修饰，避免巨型 ViewBuilder 类型检查超时。
        let stack = timelineRowsStack(snapshot: snapshot,
                                      range: range,
                                      rows: rows,
                                      visibleRows: visibleRows,
                                      runningStatus: runningStatus, runningShowsDivider: runningShowsDivider)
        let framed = timelineRowsFrame(stack, viewport: viewport, start: start, ids: ids,
                                       pinsToBottom: !visibleRowIDs.isEmpty)
        // 尾条 id：流式揭示在「新消息到达」时立即对齐全文、结束排水。
        return timelineRowsBackgrounds(framed,
                                       proxy: proxy,
                                       start: start,
                                       ids: ids,
                                       drawnKey: drawnKey,
                                       drawnIDs: visibleRowIDs)
            .environment(\.hmStreamTailMessageID, snapshot.lastMessageID)
    }

    /// 时间线 VStack 本体：三块内容按原顺序排列，间距/对齐与原实现一致。
    @ViewBuilder
    private func timelineRowsStack(snapshot: ChatTimelineRenderSnapshot<Store>,
                                   range: Range<Int>,
                                   rows: [ChatMessage],
                                   visibleRows: [OfficialDrawnRow],
                                   runningStatus: OfficialRunningStatusState?, runningShowsDivider: Bool) -> some View {
        let start = range.lowerBound
        let end = range.upperBound
        let ids = snapshot.ids
        let firstDrawnID: String? = ids.indices.contains(start) ? ids[start] : nil
        let lastDrawnID: String? = ids.indices.contains(end - 1) ? ids[end - 1] : nil
        let reachTail = end >= ids.count
        // 上滑锚点用「当前渲染范围首条可见行」（window.first 可能是被折叠隐藏的助手行，无几何可锚）。
        let firstVisibleID: String? = visibleRows.first?.id.uuidString
        VStack(alignment: .leading, spacing: HMChatMetrics.flowGap) {
            timelineLeadingContent(rows: rows, start: start, firstDrawnID: firstDrawnID,
                                   ids: ids, anchorID: firstVisibleID)
            timelineRowsList(visibleRows: visibleRows, snapshot: snapshot)
            timelineTrailingContent(snapshot: snapshot,
                                    firstDrawnID: firstDrawnID,
                                    lastDrawnID: lastDrawnID,
                                    ids: ids,
                                    reachTail: reachTail,
                                    runningStatus: runningStatus, runningShowsDivider: runningShowsDivider)
        }
        // 行几何以内容坐标上报（不随滚动变化）：锚定收敛读取该坐标，滚动时不触发几何回调。
        .coordinateSpace(name: ChatTimelineCoordinateSpace.content)
        // B1.3：只观察「是否有活动运行状态」这一个 Bool 来同步同高占位，不随流式正文增长触发。
        .onChange(of: runningStatus != nil, initial: true) { _, active in
            syncRunningStatusHold(active: active,
                                  startedAt: runningStatus?.startedAt,
                                  snapshot: snapshot)
        }
        .onChange(of: reachTail) { _, tail in
            if !tail { clearRunningStatusHold() }
        }
    }

    /// 前导块：空态 + 三种「加载更早」触发器（远程显式加载 / 窗口上方隐藏行 / 本机分页），条件与参数与原实现一致。
    @ViewBuilder
    private func timelineLeadingContent(rows: [ChatMessage],
                                        start: Int,
                                        firstDrawnID: String?,
                                        ids: [String],
                                        anchorID: String? = nil) -> some View {
        if rows.isEmpty && !store.isSending {
            emptyState
        }
        if store.usesExplicitOlderHistoryLoading {
            if start == 0 {
                ChatRemoteOlderHistoryBar(store: store,
                                          pullArmed: remoteOlderPullArmed,
                                          onLoad: { beginRemoteOlderLoad() })
                    // 到已加载头部后继续靠近顶部：自动翻下一页（一次一页；按钮/下拉 UI 与错误重试不变）。
                    .background(alignment: .top) {
                        if store.hasMoreHistory,
                           !store.isLoadingOlderHistory,
                           (store.olderHistoryError?.isEmpty ?? true) {
                            ChatAutoOlderPageTrigger(viewport: timeline,
                                                     timelineTop: timelineTop,
                                                     taskKey: [sessionKey, firstDrawnID, ids.first],
                                                     load: { beginRemoteOlderLoad() },
                                                     isJumping: isJumpScrolling)
                        }
                    }
            } else {
                ChatLoadOlderTrigger(
                    viewport: timeline,
                    timelineTop: timelineTop,
                    settled: true,
                    taskKey: [sessionKey, firstDrawnID, ids.first],
                    isLoading: false,
                    errorMessage: nil,
                    hiddenCount: start,
                    load: { await loadOlderPart(start: start, ids: ids, anchorID: anchorID) },
                    lead: 1,
                    isJumping: isJumpScrolling
                )
            }
        } else if start > 0 {
            ChatLoadOlderTrigger(
                viewport: timeline,
                timelineTop: timelineTop,
                settled: timeline.settled,
                taskKey: [sessionKey, firstDrawnID, ids.first],
                isLoading: false,
                errorMessage: nil,
                hiddenCount: start,
                load: { await loadOlderPart(start: start, ids: ids, anchorID: anchorID) },
                isJumping: isJumpScrolling
            )
        } else if store.hasMoreHistory {
            ChatLoadOlderTrigger(
                viewport: timeline,
                timelineTop: timelineTop,
                settled: timeline.settled,
                taskKey: [sessionKey, ids.first, ids.first],
                isLoading: store.isLoadingOlderHistory,
                errorMessage: store.olderHistoryError,
                hiddenCount: 0,
                load: { await loadOlderPage() },
                isJumping: isJumpScrolling
            )
        }
    }

    /// 行列表：只渲染可见行（隐藏行已在 `timelineRowsContent` 过滤，不占行距/不登记几何）。
    @ViewBuilder
    private func timelineRowsList(visibleRows: [OfficialDrawnRow],
                                  snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        let firstRowID: UUID? = visibleRows.first?.id
        let lastRowID: UUID? = visibleRows.last?.id
        ForEach(visibleRows) { row in
            timelineRowView(message: row.message,
                            context: row.context,
                            snapshot: snapshot,
                            firstID: firstRowID,
                            lastID: lastRowID)
        }
    }

    /// 尾部块：窗口向下展开触发器 / 实时活动块 / 唯一运行状态行 / 底部哨兵，顺序与修饰符与原实现一致。
    @ViewBuilder
    private func timelineTrailingContent(snapshot: ChatTimelineRenderSnapshot<Store>,
                                         firstDrawnID: String?,
                                         lastDrawnID: String?,
                                         ids: [String],
                                         reachTail: Bool,
                                         runningStatus: OfficialRunningStatusState?, runningShowsDivider: Bool) -> some View {
        if !reachTail {
            ChatWindowMoreTrigger(
                timelineTop: timelineTop,
                taskKey: [sessionKey, firstDrawnID, lastDrawnID, ids.last],
                scrollSettled: olderScrollSettled,
                isJumping: isJumpScrolling,
                load: { await loadNewerPart(in: ids) }
            )
        }
        if reachTail,
           store.showsLiveActivityBlock,
           store.turnStartedAt != nil,
           snapshot.messages.last?.role != .assistant,
           snapshot.messages.last.flatMap { store.activityGroup(for: $0) } == nil,
           store.liveActivityGroup != nil {
            ActivityBlock(store: store, backend: store.activityDisplayBackend)
                 .id("activity-live")
        }
        // 运行状态独立尾行，仅窗口贴尾时渲染；B1.3 结束后按需留同高隐形占位（不占最后可见行）。
        if reachTail, runningStatus != nil || runningStatusHoldStart != nil {
            let active = runningStatus != nil
            OfficialRunningStatusView(startedAt: active ? runningStatus?.startedAt : runningStatusHoldStart,
                                      showsDivider: runningShowsDivider)
                // 官方 flow-gap 12pt：视觉行上移 4pt（divider 落在上间距内），布局槽仍占 32pt 保持 hold 同高。
                .offset(y: -4)
                .opacity(active ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: active)
                .allowsHitTesting(active)
                .accessibilityHidden(!active)
                .id("hm-official-running-status")
        }
        Color.clear
            .frame(height: 1)
            .modifier(ChatLegacyBottomFollow(atBottom: $followBottom))
            .id(chatBottomAnchorID)
            .accessibilityHidden(true)
    }

    /// 行间距：user 行不在窗口首/末时补 `turnGap - flowGap`（VStack 自带 flowGap）。
    private func timelineRowGaps(for message: ChatMessage, firstID: UUID?, lastID: UUID?) -> (top: CGFloat, bottom: CGFloat) {
        let gap: CGFloat = HMChatMetrics.turnGap - HMChatMetrics.flowGap
        guard message.role == .user else { return (top: 0, bottom: 0) }
        return (top: firstID != message.id ? gap : 0, bottom: lastID != message.id ? gap : 0)
    }

    /// 单行：只做间距计算 + 两次 padding，不含条件分支，便于类型检查。
    @ViewBuilder
    private func timelineRowView(message: ChatMessage,
                                 context: OfficialMessageContext?,
                                 snapshot: ChatTimelineRenderSnapshot<Store>,
                                 firstID: UUID?,
                                 lastID: UUID?) -> some View {
        let gaps = timelineRowGaps(for: message, firstID: firstID, lastID: lastID)
        return timelineMessageItem(message, context: context, snapshot: snapshot)
            .padding(.top, gaps.top)
            .padding(.bottom, gaps.bottom)
            // 行几何（内容坐标）上报给 ChatTimelineViewport：上行加载时以变更前窗口首行为锚做残差收敛。
            .onGeometryChange(for: ChatRowExtent.self) { proxy in
                let frame = proxy.frame(in: .named(ChatTimelineCoordinateSpace.content))
                return ChatRowExtent(minY: frame.minY, maxY: frame.maxY)
            } action: { extent in
                timeline.noteRowExtent(id: message.id.uuidString, extent: extent)
            }
    }

    /// 外层尺寸修饰：边距 / 可读宽度 / 高度测量（短内容自动补窗）/ 最小高度撑满视口。
    /// `pinsToBottom`（有可见行）时 minHeight 帧底对齐贴住 composer；空态保持 `.top`。
    private func timelineRowsFrame<Base: View>(_ base: Base,
                                               viewport: GeometryProxy,
                                               start: Int,
                                               ids: [String],
                                               pinsToBottom: Bool) -> some View {
        // 可见消息区高度 = 视口高 − 底部列高度（room/minHeight 同基准，不二次扣减）。
        let visibleHeight = max(viewport.size.height - bottomColumnGap, 1)
        return base
            .padding(.horizontal, HMChatMetrics.contentGutter)
            .padding(.top, 12 + topContentInset)
            .padding(.bottom, 2)
            .frame(maxWidth: HMChatMetrics.readableWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: ChatTimelineFill.self) { geometry in
                ChatTimelineFill(height: geometry.size.height, room: visibleHeight)
            } action: { fill in
                timeline.short = fill.room > 0 && fill.height < fill.room
                guard timeline.short, start > 0 else { return }
                if store.usesExplicitOlderHistoryLoading || !timeline.window.followsTail {
                    expandOlderWindow(to: ChatTimelineWindow.back(from: start), in: ids)
                } else {
                    timeline.hold(ChatTimelineWindow.back(from: start), in: ids, session: sessionKey)
                }
            }
            .frame(minHeight: visibleHeight, alignment: pinsToBottom ? .bottom : .top)
    }

    /// 外层背景与窗口事件：滚动边界 / 拖动收键盘 / 视口测量桥 + 首次绘出的窗口登记 + 首屏贴底。
    private func timelineRowsBackgrounds<Base: View>(_ base: Base,
                                                     proxy: ScrollViewProxy,
                                                     start: Int,
                                                     ids: [String],
                                                     drawnKey: [String]?,
                                                     drawnIDs: [String]) -> some View {
        return base
            .background(HMChatScrollBoundsBridge())
            .background(HMChatDragKeyboardDismissBridge())
            .background(ChatScrollViewFinder(viewport: timeline))
            .background(HMChatScrollRevealBridge(reveal: headerReveal,
                                                 scrollSettled: $olderScrollSettled))
            .onChange(of: drawnKey, initial: true) { _, drawn in
                timeline.syncDrawnRows(drawnIDs)
                guard drawn != nil else { return }
                // 只在初始/切会话把已画行记入窗口；跳转/裁剪后的窗口由 focus/expand/trim 维护，避免重复 hold 压窗。
                if timeline.window.session != sessionKey {
                    timeline.hold(start, in: ids, session: sessionKey)
                }
                // 首屏/切会话/回尾窗：空态 ScrollView 以 .top 建立，消息到达后 .bottom 不重放 → 跟随中无动画贴底（读历史不介入）。
                if followBottom, timeline.window.followsTail {
                    scrollToBottom(proxy, animated: false, force: true, reveal: true)
                }
            }
    }

    /// 远程非尾部窗口向下展开一段；展开后若上沿超出上限，隔帧再从上方裁剪（避免两端补偿互相抵消）。
    @MainActor
    private func loadNewerPart(in ids: [String]) async {
        guard !Task.isCancelled, !isJumpScrolling, !ids.isEmpty else { return }
        guard timeline.window.session == sessionKey,
              timeline.window.first == ids[timeline.window.start(in: ids, session: sessionKey)] else { return }
        timeline.expandDown(in: ids, session: sessionKey)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, !isJumpScrolling, timeline.window.session == sessionKey else { return }
            let fresh = ChatTimelineRenderSnapshot(store: store)
            guard !fresh.ids.isEmpty,
                  let first = timeline.window.first, fresh.ids.contains(first) else { return }
            timeline.trimHeadIfNeeded(in: fresh.ids, session: sessionKey)
        }
    }

    /// 远程向上展开一段（只揭示已加载的更早消息）：`expandUp` 内部做锚定硬保（KVO 首遍 + 锚行残差收敛），
    /// 隔帧再从下沿裁剪，避免同一次高度变化里混合两端；本机跳转后的有界窗口也复用这一路径。
    @MainActor
    private func expandOlderWindow(to index: Int, in ids: [String]) {
        guard timeline.window.session == sessionKey else { return }
        timeline.expandUp(to: index, in: ids, session: sessionKey, force: true)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, timeline.window.session == sessionKey else { return }
            let fresh = ChatTimelineRenderSnapshot(store: store)
            guard !fresh.ids.isEmpty,
                  let first = timeline.window.first, fresh.ids.contains(first) else { return }
            // 下沿裁剪前确认下方余量足够（让路门 144 行内先不裁），避免 UIKit 夹回 contentOffset 导致读历史下跳。
            let range = timeline.window.range(in: fresh.ids, session: sessionKey)
            if let scroll = timeline.scrollView,
               range.count <= ChatTimelineWindow.maxRows + 96 {
                let inset = scroll.adjustedContentInset
                let below = scroll.contentSize.height + inset.bottom
                    - (scroll.contentOffset.y + scroll.bounds.height)
                // 下方余量至少覆盖裁掉行高 + 半屏才裁，行几何缺失时保守按一屏估。
                let cut = range.lowerBound + ChatTimelineWindow.maxRows
                let trimmedHeight = cut < range.upperBound
                    ? (timeline.estimatedHeight(ofRowIDs: fresh.ids[cut..<range.upperBound]) ?? scroll.bounds.height)
                    : 0
                guard below >= trimmedHeight + scroll.bounds.height * 0.5 else { return }
            }
            // 窗口超过 144 行后不再让路，下一次检查（≤160）强制裁剪回 48 行保证有界。
            timeline.trimTailIfNeeded(in: fresh.ids, session: sessionKey)
        }
    }

    /// 向上展开一段（远程/本机跳转后的有界窗口：逐段展开并裁剪下沿；本机普通尾窗：保持 tail 展开）。
    @MainActor
    private func loadOlderPart(start: Int, ids: [String], anchorID: String? = nil) async {
        guard !Task.isCancelled, ids.indices.contains(start) else { return }
        let above = ChatTimelineWindow.back(from: start)
        guard timeline.window.session == sessionKey,
              timeline.window.first == ids[start] else { return }
        if store.usesExplicitOlderHistoryLoading {
            expandOlderWindow(to: above, in: ids)
        } else if !timeline.window.followsTail {
            expandOlderWindow(to: above, in: ids)
        } else {
            // 本机尾窗：锚定硬保——变更前首条可见行（window.first 可能被折叠隐藏、无几何）屏幕位置不动。
            timeline.anchoredAbove(anchorID: anchorID ?? ids[start]) {
                timeline.hold(above, in: ids, session: sessionKey)
            }
        }
    }

    @ViewBuilder
    private func timelineMessageItem(_ message: ChatMessage,
                                     context: OfficialMessageContext?,
                                     snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        officialTimelineMessageItem(message, context: context, snapshot: snapshot)
    }

    private struct OfficialMessageContext {
        let turn: Int
        let flow: OfficialTurnFlow
        let header: OfficialTurnHeaderState?
        let showHeader: Bool
        let showCore: Bool
        let showPrefix: Bool
        let prefixItems: [OfficialFlowItem]
        let showSuffix: Bool
        let suffixItems: [OfficialFlowItem]
        let showRunningStatus: Bool
        let showOlderControl: Bool
        let isUserAnchor: Bool
        var stepDeferCollapse: Bool = false

        var hasVisibleContent: Bool {
            ChatOfficialVisibility.hasVisibleContent(showCore: showCore, showHeader: showHeader,
                                                     showPrefix: showPrefix, showSuffix: showSuffix)
        }
    }

    private struct OfficialDrawnRow: Identifiable {
        let message: ChatMessage
        let context: OfficialMessageContext?
        var id: UUID { message.id }
    }

    private func rowWithoutActivity(_ row: ConversationRow) -> ConversationRow {
        guard case .message(var message) = row else { return row }
        message.activity = nil
        return .message(message)
    }

    private func officialChoiceBinding(for turn: Int) -> Binding<Bool?> {
        let key = "\(sessionKey)|\(turn)"
        return Binding(
            get: { officialTurnChoices[key] },
            set: { newValue in
                if let newValue { officialTurnChoices[key] = newValue }
                else { officialTurnChoices.removeValue(forKey: key) }
            }
        )
    }

    private func officialContext(for message: ChatMessage,
                                snapshot: ChatTimelineRenderSnapshot<Store>) -> OfficialMessageContext? {
        let backend = store.activityDisplayBackend
        var resolvedTurn = message.turn
        var flow: OfficialTurnFlow?
        var flowIsLive = false
        if let turn = resolvedTurn {
            flow = snapshot.flow(forTurn: turn, store: store)
        }
        if flow == nil, message.role == .user, resolvedTurn == nil,
           snapshot.lastMessageID == message.id, let live = snapshot.liveFlow(store: store) {
            flow = live
            resolvedTurn = live.timeline.turn
            flowIsLive = true
        }
        guard let flow, let turn = resolvedTurn ?? flow.timeline.turn else { return nil }
        let timeline = flow.timeline
        let switchOn = settings.showsWorkProcess(for: backend)
        let folded = settings.foldedReplies(for: backend)
        let policy = settings.presentationPolicy(for: backend)
        let rawHeader = snapshot.headerState(forTurn: turn, flow: flow, isLive: flowIsLive)
        let stepDefer = snapshot.stepDeferCollapse(for: turn, policy: policy)
        let header = rawHeader.map { OfficialTurnHeaderPresentation.displayState($0, policy: policy, stepDefer: stepDefer) }
        let choiceKey = "\(sessionKey)|\(turn)"
        let processOpen: Bool = {
            guard switchOn else { return false }
            if policy.mode == .verbose { return true }
            guard let header else { return true }
            if header.canCollapse { return officialTurnChoices[choiceKey] ?? header.defaultOpen }
            return header.defaultOpen
        }()

        let assistantIDs = snapshot.assistantIDsByTurn[turn] ?? []
        let messageIndex = snapshot.index(of: message.id)
        let lastAssistantIndex = assistantIDs.last.flatMap { snapshot.ids.firstIndex(of: $0) }
        let lastUserIndex = snapshot.messages.lastIndex(where: { $0.role == .user })
        // build 128：live 下 interleaved 用户行（在最后助手行之后）是实时过程组的新锚点（官方按新 exchange 处理）。
        let userAfterLastAssistant = message.role == .user
            && (lastAssistantIndex.map { (messageIndex ?? -1) > $0 } ?? true)
            && messageIndex == lastUserIndex
        let liveTailMovedToUser = lastUserIndex.map { user in lastAssistantIndex.map { user > $0 } ?? false } ?? false
        let segments = snapshot.segments(forTurn: turn, flow: flow, ids: assistantIDs, isLive: flowIsLive)
        let finalReplyID = snapshot.finalReplyID(forTurn: turn, flow: flow, ids: assistantIDs, isLive: flowIsLive)
        let collapsedCompleted = header != nil && timeline.terminalKind != nil && !processOpen
        // 设置页契约：关闭「显示工作过程」或 folded == .final 且过程折叠 ⇒ 只保留最终回答。
        let hideNonFinalReplies = collapsedCompleted && (!switchOn || folded == .final)
        // 优先带 footer 的 turn-tail 行，其次 flow 的 finalReplyID，再回退最后一条助手正文；过滤不能为空。
        let visibleAssistantIDs = ChatOfficialVisibility.visibleAssistantIDs(
            assistantIDs: assistantIDs, finalReplyID: finalReplyID,
            footerRowID: snapshot.footerRowID(forTurn: turn),
            hideNonFinalReplies: hideNonFinalReplies)

        if message.role == .assistant, let index = assistantIDs.firstIndex(of: message.id.uuidString) {
            let isVisible = visibleAssistantIDs.contains(message.id.uuidString)
            guard isVisible else {
                return OfficialMessageContext(turn: turn, flow: flow, header: header,
                                              showHeader: false, showCore: false,
                                              showPrefix: false, prefixItems: [],
                                              showSuffix: false, suffixItems: [],
                                              showRunningStatus: false,
                                              showOlderControl: false,
                                              isUserAnchor: false)
            }
            let isFirstVisible = visibleAssistantIDs.first == message.id.uuidString
            let isLastVisible = visibleAssistantIDs.last == message.id.uuidString
            let prefix = segments.indices.contains(index) ? segments[index] : []
            // 实时过程已挪到 interleaved 用户锚点（渲染在用户气泡之后）→ 最后助手行不再把 suffix 顶在用户气泡上面。
            let suffixMovedToUser = timeline.isOpen && isLastVisible && liveTailMovedToUser
            let suffix = isLastVisible && !suffixMovedToUser && segments.indices.contains(assistantIDs.count)
                ? segments[assistantIDs.count] : []
            let showProcess = switchOn && processOpen
            return OfficialMessageContext(
                turn: turn, flow: flow, header: header,
                showHeader: switchOn && header != nil && isFirstVisible,
                showCore: true,
                showPrefix: showProcess && !prefix.isEmpty,
                prefixItems: showProcess ? prefix : [],
                showSuffix: showProcess && !suffix.isEmpty,
                suffixItems: showProcess ? suffix : [],
                showRunningStatus: timeline.isOpen && isLastVisible,
                showOlderControl: showProcess && isFirstVisible
                    && (flow.olderStepsHasMore || flow.olderStepsLoading || flow.olderStepsError != nil),
                isUserAnchor: false,
                stepDeferCollapse: stepDefer
            )
        }

        let isInterleavedLiveUser = !assistantIDs.isEmpty && userAfterLastAssistant && timeline.isOpen
        if message.role == .user, assistantIDs.isEmpty || isInterleavedLiveUser {
            let isUserRow = assistantIDs.isEmpty ? snapshot.lastUserID(forTurn: turn) == message.id : userAfterLastAssistant
            guard isUserRow else { return nil }
            guard header != nil || timeline.isOpen || flow.hasProcessContent else { return nil }
            let segmentIndex = assistantIDs.isEmpty ? 0 : assistantIDs.count
            let items = segments.indices.contains(segmentIndex) ? segments[segmentIndex] : []
            let shouldShowProcess = switchOn && processOpen
            return OfficialMessageContext(
                turn: turn, flow: flow, header: header,
                showHeader: switchOn && header != nil,
                showCore: true,
                showPrefix: shouldShowProcess && !items.isEmpty,
                prefixItems: shouldShowProcess ? items : [],
                showSuffix: false, suffixItems: [],
                showRunningStatus: switchOn && timeline.isOpen,
                showOlderControl: shouldShowProcess
                    && (flow.olderStepsHasMore || flow.olderStepsLoading || flow.olderStepsError != nil),
                isUserAnchor: true,
                stepDeferCollapse: stepDefer
            )
        }
        // build 126：不在 assistantIDs（空正文）的纯工具步骤行，官方整条 return null，不再留空行吃 flowGap；isStreaming 仅限 sourceSeq == nil 的未落盘草稿（历史纯工具行末尾在 isSending 时不得误判）；whitespace-only assistant 不在 assistantIDs、unknownBlocks 吞掉属低风险边界未扩范围。
        if message.role == .assistant,
           ChatOfficialVisibility.isContentlessAssistantRow(
               text: message.text, imageCount: message.images.count,
               showsFooter: message.isTurnTail && message.footer != nil,
               isStreaming: store.isSending && message.sourceSeq == nil && message.id == snapshot.lastAssistantID
                   && snapshot.lastMessageID == message.id) {
            return OfficialMessageContext(turn: turn, flow: flow, header: header,
                                          showHeader: false, showCore: false, showPrefix: false,
                                          prefixItems: [], showSuffix: false, suffixItems: [],
                                          showRunningStatus: false, showOlderControl: false, isUserAnchor: false)
        }
        return nil
    }

    /// 尾部唯一运行状态的启动时间；nil 表示当前没有运行中的 turn。
    private struct OfficialRunningStatusState {
        let startedAt: Date?
    }

    /// 从尾向前取第一个仍标记 `showRunningStatus` 的可见行（常规只有当前运行 turn 一行），
    /// 保证同一时刻最多渲染一个运行状态；复用已算好的 context，不额外扫描全量消息。
    private func officialRunningStatus(in contexts: [OfficialMessageContext?]) -> OfficialRunningStatusState? {
        for context in contexts.reversed() {
            guard let context, context.showRunningStatus else { continue }
            return OfficialRunningStatusState(startedAt: context.flow.timeline.startedAt ?? store.turnStartedAt)
        }
        return nil
    }

    /// B1.3：运行状态「有 → 无」时保留同高占位（有替代行不留；无替代行约 0.18s 后释放）。
    private func syncRunningStatusHold(active: Bool,
                                       startedAt: Date?,
                                       snapshot: ChatTimelineRenderSnapshot<Store>) {
        runningStatusHoldToken &+= 1
        if active {
            runningStatusHoldStart = startedAt
            return
        }
        guard runningStatusHoldStart != nil, !completionAddsTrailingReplacement(snapshot) else {
            runningStatusHoldStart = nil
            return
        }
        let token = runningStatusHoldToken
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            guard runningStatusHoldToken == token else { return }
            runningStatusHoldStart = nil
        }
    }

    private func clearRunningStatusHold() {
        runningStatusHoldToken &+= 1
        runningStatusHoldStart = nil
    }

    /// 完成帧是否新增 footer / 复制 actions（footer 非 nil 或正文 trim 后非空）。
    private func completionAddsTrailingReplacement(_ snapshot: ChatTimelineRenderSnapshot<Store>) -> Bool {
        guard let last = snapshot.messages.last, last.role == .assistant, last.isTurnTail else { return false }
        return last.footer != nil || !last.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder
    private func officialTimelineMessageItem(_ message: ChatMessage,
                                             context: OfficialMessageContext?,
                                             snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        if let context {
            if !context.hasVisibleContent {
                EmptyView()
            } else {
                VStack(alignment: .leading, spacing: HMChatMetrics.clustered) {
                    if context.isUserAnchor {
                        if context.showCore { legacyTimelineMessageItem(message, suppressLegacyActivity: true, snapshot: snapshot) }
                        if context.showHeader, let header = context.header {
                            OfficialTurnHeaderView(state: header,
                                                   choice: officialChoiceBinding(for: context.turn))
                        }
                        officialFlowSection(context)
                    } else {
                        if context.showHeader, let header = context.header {
                            OfficialTurnHeaderView(state: header,
                                                   choice: officialChoiceBinding(for: context.turn))
                        }
                        officialFlowSection(context)
                        if context.showCore {
                            legacyTimelineMessageItem(message, suppressLegacyActivity: true, snapshot: snapshot)
                        }
                        if context.showSuffix {
                            OfficialFlowItemsView(items: context.suffixItems,
                                                  timeline: context.flow.timeline,
                                                  backend: store.activityDisplayBackend,
                                                  stepDeferCollapse: context.stepDeferCollapse) { step, turn in
                                    Task { await store.loadActivityStepDetail(step, turn: turn) }
                            }
                        }
                    }
                }
            }
        } else {
            let officialExists: Bool = {
                if let turn = message.turn, snapshot.flow(forTurn: turn, store: store) != nil { return true }
                return message.role == .user && snapshot.liveFlow(store: store) != nil
            }()
            legacyTimelineMessageItem(message, suppressLegacyActivity: officialExists, snapshot: snapshot)
        }
    }

    @ViewBuilder
    private func officialFlowSection(_ context: OfficialMessageContext) -> some View {
        if context.showPrefix {
            OfficialFlowItemsView(items: context.prefixItems,
                                  timeline: context.flow.timeline,
                                  backend: store.activityDisplayBackend, stepDeferCollapse: context.stepDeferCollapse,
                                  olderControl: context.showOlderControl
                                    ? OfficialOlderStepsControl(hasMore: context.flow.olderStepsHasMore,
                                                                loading: context.flow.olderStepsLoading,
                                                                error: context.flow.olderStepsError)
                                    : nil,
                                  onLoadOlder: context.showOlderControl
                                    ? { loadOfficialOlderSteps(turn: context.turn, flow: context.flow) }
                                    : nil,
                                   onLoadDetail: { step, turn in
                                       Task { await store.loadActivityStepDetail(step, turn: turn) }
                                   })
        }
    }

    private func loadOfficialOlderSteps(turn: Int, flow: OfficialTurnFlow) {
        let steps: [ConversationActivityStep] = flow.timeline.entries.compactMap { entry in
            switch entry {
            case .reasoning(let step): return step
            case .tool(let record): return record.step
            default: return nil
            }
        }
        guard !steps.isEmpty else { return }
        let group = ConversationActivityGroup(steps: steps,
                                              stepCount: steps.count,
                                              stepsTruncated: true,
                                              turn: turn)
        Task { await store.loadMoreActivitySteps(for: group) }
    }

    @ViewBuilder
    private func legacyTimelineMessageItem(_ message: ChatMessage,
                                           suppressLegacyActivity: Bool = false,
                                           snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        let isStreamingMessage = store.isSending && message.role == .assistant
            && message.id == snapshot.lastAssistantID && snapshot.lastMessageID == message.id
        let assistantFooter: HMAssistantTurnFooterConfig? = {
            guard message.role == .assistant, message.isTurnTail, !isStreamingMessage else { return nil }
            return HMAssistantTurnFooterConfig(
                footer: message.footer,
                showsCopy: !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                copied: copiedMessageID == message.id,
                onCopy: { copyMessageText(message) })
        }()
        if let rawRichRow = store.conversationRow(for: message) {
            let richRow: ConversationRow = {
                var resolved = suppressLegacyActivity ? rowWithoutActivity(rawRichRow) : rawRichRow
                if case .message(var richMessage) = resolved {
                    richMessage.onOpenImage = { image in
                        if let attachment = message.images.first(where: { $0.id == image.id }) {
                            openSessionImage(attachment)
                        }
                    }
                    resolved = .message(richMessage)
                }
                return resolved
            }()
            // 远程富行复用共享行组件；按稳定消息 id 保持每行 activityChoice，AppSettings 决定默认折叠。
            let richActivity = richRow.messageActivity
            let loadOlderSteps: (() async -> Void)? = richActivity.map { group in
                { await store.loadMoreActivitySteps(for: group) }
            }
            let loadStepDetail: ((ConversationActivityStep) -> Void)? = richActivity.map { group in
                { step in
                    Task { await store.loadActivityStepDetail(step, turn: group.turn) }
                }
            }
            if !suppressLegacyActivity,
               store.showsLiveActivityBlock,
               store.turnStartedAt != nil,
               message.id == snapshot.lastMessageID,
               message.role == .assistant,
               richActivity == nil,
               store.liveActivityGroup != nil {
                ActivityBlock(store: store, backend: store.activityDisplayBackend)
                    .id("activity-\(message.id.uuidString)")
            }
            ConversationRowHost(row: richRow,
                                activityBackend: store.activityDisplayBackend,
                                activityTimingText: nil,
                                waitingApproval: store.pendingApproval != nil,
                                onLoadOlderSteps: loadOlderSteps,
                                onLoadStepDetail: loadStepDetail,
                                artifactInfoLoader: { path in
                                    try await store.fetchRemoteArtifactInfo(path: path)
                                },
                                artifactDownloader: { path in
                                    try await store.downloadRemoteArtifact(path: path)
                                },
                                assistantFooter: assistantFooter)
                .id(message.id)
        } else if message.role != .tool {
            let showActions = message.role == .assistant && !isStreamingMessage
                && !message.text.isEmpty && message.isTurnTail
            let historyActivity = suppressLegacyActivity ? nil : store.activityGroup(for: message)
            if !suppressLegacyActivity,
               store.showsLiveActivityBlock,
               message.role == .assistant,
               message.id == snapshot.lastAssistantID,
               snapshot.lastMessageID == message.id,
               store.turnStartedAt != nil,
               historyActivity == nil,
               store.liveActivityGroup != nil {
                ActivityBlock(store: store, backend: store.activityDisplayBackend)
                    .id("activity-\(message.id.uuidString)")
            }
            let loadOlderSteps: (() async -> Void)? = historyActivity.map { group in
                { await store.loadMoreActivitySteps(for: group) }
            }
            let loadStepDetail: ((ConversationActivityStep) -> Void)? = historyActivity.map { group in
                { step in
                    Task { await store.loadActivityStepDetail(step, turn: group.turn) }
                }
            }
            // 单个 MessageBubble（身份稳定保 revealBox）；showActions 只改参数（复制行由内部门控）。
            MessageBubble(
                message: message,
                isStreaming: isStreamingMessage,
                showsCopyAction: showActions,
                copied: showActions && copiedMessageID == message.id,
                onCopy: showActions ? { copyMessageText(message) } : nil,
                onOpenImage: openSessionImage,
                activityGroup: historyActivity,
                activityBackend: store.activityDisplayBackend,
                onLoadOlderSteps: loadOlderSteps,
                onLoadStepDetail: loadStepDetail
            )
            .id(message.id)
        }
    }

    private func timelineEarlyEvents<Base: View>(_ base: Base,
                                                  proxy: ScrollViewProxy,
                                                  snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        return timelineSessionEvents(timelineLifecycleEvents(base), proxy: proxy, snapshot: snapshot)
    }

    private func timelineLifecycleEvents<Base: View>(_ base: Base) -> some View {
        return base
            .onAppear {
                screenshotCoordinator.refresh()
                let key = draftKey
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
                    guard store.consumeDraftFocus(for: key) else { return }
                    if !store.draftText(for: key).isEmpty || !store.draftImages(for: key).isEmpty {
                        composerFocused = true
                    }
                }
                Task {
                    await store.refreshAgentPresets()
                    await store.refreshSlashCommands()
                }
            }
            .onDisappear {
                isTimelineScrolling = false
                if composerFocused || !draft.isEmpty || !pendingImages.isEmpty || !pendingFiles.isEmpty {
                    store.noteDraftFocus(for: draftKey)
                }
            }
    }

    private func timelineSessionEvents<Base: View>(_ base: Base,
                                                   proxy: ScrollViewProxy,
                                                   snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        return base
            .onChange(of: store.currentSessionID) { _, _ in
                clearRunningStatusHold()
                isTimelineScrolling = false
                timeline.resetOlderGate()
                // 切会话后旧会话若在上滑读历史，不重置 followBottom 会让回底钮常显、生成中不跟随。
                followBottom = true
                Task { await store.refreshSlashCommands() }
            }
            .onChange(of: store.selectedPreset) { _ in
                Task { await store.refreshSlashCommands() }
            }
            .onChange(of: draft) { newValue in
                if newValue.isEmpty { busyModeOverride = nil }
                if newValue == "/", store.slashCommands.isEmpty {
                    Task { await store.refreshSlashCommands() }
                }
            }
            .background {
                ChatTimelineFollow(messages: snapshot.messages, isSending: store.isSending) {
                    guard !isJumpScrolling else { return }
                    followBottom = true
                    scrollToBottom(proxy, animated: false)
                } turnStarted: {
                    guard !isJumpScrolling else { return }
                    if followBottom { scrollToBottom(proxy, animated: false) }
                }
            }
    }

    private func timelineLateEvents<Base: View>(_ base: Base,
                                                 proxy: ScrollViewProxy,
                                                 snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        return timelineStatsAndSceneEvents(
            timelineKeyboardEvents(timelineScrollRequestEvents(base, proxy: proxy)),
            proxy: proxy)
    }

    private func timelineScrollRequestEvents<Base: View>(_ base: Base, proxy: ScrollViewProxy) -> some View {
        return base.onChange(of: scrollRequest) { _, _ in
            if followBottom { scrollToBottom(proxy, animated: false) }
        }
                // 底部浮动列自身高度变化（统计条/待发条等）时：跟随中按实测列高贴底，上滑读历史不介入。
        .onChange(of: bottomColumnGap) { oldGap, newGap in
            guard canRescrollForBottomColumnChange, abs(newGap - oldGap) > 0.5 else { return }
            bottomColumnRescrollToken &+= 1
            let token = bottomColumnRescrollToken
            Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(48)) } catch { return }
                guard !Task.isCancelled, token == bottomColumnRescrollToken,
                      canRescrollForBottomColumnChange else { return }
                // force：列高变化可小于 25pt 阈值（多行输入逐行长高），也必须贴到真正底部；
                // 只会由「列高实测变化 + 跟随中 + 防抖去重」触发一次，滚动本身不改变列高，不会成环。
                scrollToBottom(proxy, animated: false, force: true)
            }
        }
    }

    /// 列高补滚介入条件：跟随中、非跳转、键盘不在显隐（键盘引起的统计条增减已由既有几何跟随处理）。
    private var canRescrollForBottomColumnChange: Bool {
        followBottom && !isJumpScrolling && !isKeyboardVisible
            && Date().timeIntervalSince(keyboardLastChangedAt) > 0.6
    }

    private func timelineKeyboardEvents<Base: View>(_ base: Base) -> some View {
        return base
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
                applyKeyboardVisibility(true, note: note)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { note in
                applyKeyboardVisibility(true, note: note)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { note in
                applyKeyboardVisibility(false, note: note)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { note in
                applyKeyboardVisibility(false, note: note)
            }
    }

    /// 同一 transaction 里用系统键盘 duration/curve 更新 isKeyboardVisible（统计条与 composer 共用过渡）。
    private func applyKeyboardVisibility(_ visible: Bool, note: Notification) {
        let animation = reduceMotion ? nil : HMKeyboardAnimation.animation(from: note)
        withTransaction(Transaction(animation: animation)) {
            if isKeyboardVisible != visible {
                keyboardLastChangedAt = Date()
            }
            isKeyboardVisible = visible
        }
    }

    private func timelineStatsAndSceneEvents<Base: View>(_ base: Base, proxy: ScrollViewProxy) -> some View {
        return base
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    isKeyboardVisible = false
                    isTimelineScrolling = false
                }
                handleChatScenePhase(phase, proxy)
            }
    }

    @MainActor
    private func loadOlderPage() async {
        // 生成长回复期间也允许翻更早历史（rebuild 在 store 内保留进行中的 live 流式态）。
        guard !Task.isCancelled, !isJumpScrolling, store.pendingBusySends.isEmpty,
              store.hasMoreHistory, !store.isLoadingOlderHistory else { return }
        _ = await store.loadOlderHistory()
    }

    // MARK: - 消息操作（仅复制单条回复；会话级分叉在侧栏 contextMenu）

    private func copyMessageText(_ message: ChatMessage) {
        UIPasteboard.general.string = message.text
        HMHaptics.success()
        copyResetToken &+= 1
        let token = copyResetToken
        copiedMessageID = message.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            guard copyResetToken == token else { return }
            copiedMessageID = nil
        }
    }

    /// 从被点击的已发送图片打开会话级画廊：按 store.messages 时间顺序与消息内顺序计算初始索引，
    /// 覆盖全部消息（含尾窗外历史加载的图片），不依赖 visibleMessages 尾窗。
    private func openSessionImage(_ attachment: ChatImageAttachment) {
        let all = store.messages.flatMap { $0.images }
        guard let index = all.firstIndex(where: { $0.id == attachment.id }) else { return }
        imagePreview.presentGallery(initialIndex: index)
    }

    /// 用户主动上翻后浮在 composer 上方右侧的 44pt 圆形回到底部按钮；
    /// 生成中对整个圆按钮施加呼吸 glow/scale（reduceMotion 时静止），不再用旁边小圆点。
    private func backToBottomButton(_ proxy: ScrollViewProxy) -> some View {
        return Button {
            resumeFollow(proxy)
        } label: {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(Circle().strokeBorder(HMColor.hairline, lineWidth: 0.6))
                .shadow(color: HMColor.shadow, radius: 6, x: 0, y: 2)
                .frame(width: 44, height: 44)
                .overlay {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                }
                .modifier(HMBackToBottomBreathing(active: store.isSending && !reduceMotion))
                .contentShape(Circle())
        }
        .buttonStyle(HMScaleButtonStyle())
        .accessibilityLabel(store.isSending ? "正在生成，回到底部并跟随最新输出" : "回到底部")
    }

    /// 正在生成时整圆呼吸：外圈 accent glow + 轻微 scale 脉冲；reduceMotion 时修饰为空、保持静止。
    private struct HMBackToBottomBreathing: ViewModifier {
        let active: Bool
        @State private var pulsing = false

        func body(content: Content) -> some View {
            return content
                .scaleEffect(active && pulsing ? 1.06 : 1)
                .shadow(color: HMColor.accent.opacity(active && pulsing ? 0.48 : 0.12),
                        radius: active && pulsing ? 14 : 4, x: 0, y: 0)
                .onAppear {
                    guard active else { return }
                    withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                        pulsing = true
                    }
                }
                .onChange(of: active) { _, now in
                    if now {
                        withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                            pulsing = true
                        }
                    } else {
                        pulsing = false
                    }
                }
        }
    }

    /// 点击回到底部：恢复跟随并滚到稳定底部哨兵；不需要多次延迟补滚。
    private func resumeFollow(_ proxy: ScrollViewProxy) {
        HMHaptics.tap()
        followBottom = true
        scrollToBottom(proxy, animated: true)
    }

    /// App 回前台时视口高度/error banner/安全区可能几帧内变化：跟随中重新贴底，已上翻阅读历史则不抢位置
    /// （仅由 `HMChatScrollBoundsBridge` 对越界 offset 做 clamp）。
    private func handleChatScenePhase(_ phase: ScenePhase, _ proxy: ScrollViewProxy) {
        switch phase {
        case .active:
            screenshotCoordinator.refresh()
            guard followBottom else { return }
            scrollToBottom(proxy, animated: false)
        default:
            break
        }
    }

    /// 窗口聚焦在历史中段（不贴尾）时，贴底前先切回尾部尾窗，否则底部哨兵只是窗口下沿、滚不到最新消息。
    private func ensureTailWindow() -> Bool {
        guard timeline.window.session == sessionKey, !timeline.window.followsTail else { return false }
        guard !store.messages.isEmpty else { return false }
        let ids = store.messages.map(\.id.uuidString)
        timeline.resetTail(in: ids, session: sessionKey)
        return true
    }

    /// 滚到底部哨兵：resetTail 后等首轮布局提交再有限重试；force 跳过 atEnd 早退；reveal 走 revealBottom。
    private func scrollToBottom(_ proxy: ScrollViewProxy,
                                animated: Bool = true,
                                force: Bool = false,
                                reveal: Bool = false) {
        let reset = ensureTailWindow()
        Task { @MainActor in
            await Task.yield()
            // yield 期间用户拖动/跳转或窗口翻成非尾窗 → 放弃这次贴底滚动。
            guard followBottom, !isJumpScrolling, timeline.window.followsTail else { return }
            let scroll = timeline.scrollView
            // resetTail 后新尾窗未提交时旧聚焦窗口的 atEnd 不代表到底：观察到布局变化或至少提交一次 scrollTo 才允许早退。
            var observedTailLayout = !reset
            if reset {
                for _ in 0..<4 {
                    if let scroll {
                        let before = scroll.contentSize.height
                        let previousOffset = scroll.contentOffset.y
                        scroll.layoutIfNeeded()
                        if scroll.contentSize.height != before || scroll.contentOffset.y != previousOffset {
                            observedTailLayout = true
                            break
                        }
                    }
                    do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                    scroll?.layoutIfNeeded()
                }
            }
            if reveal {
                await revealBottom(proxy)
                return
            }
            let attempts = reset ? 3 : 1
            for attempt in 0..<attempts {
                if !force, observedTailLayout, timeline.atEnd { break }
                if animated, !reduceMotion {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(chatBottomAnchorID, anchor: .bottom)
                    }
                } else {
                    proxy.scrollTo(chatBottomAnchorID, anchor: .bottom)
                }
                observedTailLayout = true
                guard attempt + 1 < attempts else { break }
                do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
                scroll?.layoutIfNeeded()
                if !force, observedTailLayout, timeline.atEnd { break }
                await Task.yield()
            }
        }
    }

    /// 首屏/切会话 reveal：.initialOffset(.bottom) 只在 ScrollView 初次建立时生效（空态建在 top）→ 有限轮贴底。
    @MainActor
    private func revealBottom(_ proxy: ScrollViewProxy) async {
        for attempt in 0..<6 {
            if Task.isCancelled { return }
            guard followBottom, !isJumpScrolling, timeline.window.followsTail else { return }
            let scroll = timeline.scrollView
            if let scroll, scroll.isDragging || scroll.isDecelerating { return }
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                proxy.scrollTo(chatBottomAnchorID, anchor: .bottom)
            }
            scroll?.layoutIfNeeded()
            if let scroll, bottomDistance(scroll) <= 1.5 { return }
            guard attempt + 1 < 6 else { return }
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
            await Task.yield()
        }
    }

    /// build 128：内容增高的同一几何回调里同步贴底（仅跟随中、未拖动/惯性/跳转、窗口贴尾时）。
    private func pinBottomSynchronously(contentHeight: CGFloat) {
        guard followBottom, !isJumpScrolling, timeline.window.followsTail,
              let scroll = timeline.scrollView,
              !scroll.isDragging, !scroll.isTracking, !scroll.isDecelerating else { return }
        let inset = scroll.adjustedContentInset
        let target = max(-inset.top, contentHeight + inset.bottom - scroll.bounds.height)
        guard target > scroll.contentOffset.y + 0.25 else { return }
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)
    }

    /// 滚动区底部余量（contentSize + bottomInset − 视口下沿）；与 ChatBottomFollow.distance 同口径。
    private func bottomDistance(_ scroll: UIScrollView) -> CGFloat {
        let inset = scroll.adjustedContentInset
        return scroll.contentSize.height + inset.bottom - (scroll.contentOffset.y + scroll.bounds.height)
    }

}
