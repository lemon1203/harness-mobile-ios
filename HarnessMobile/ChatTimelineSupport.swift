import SwiftUI
import UIKit
import PhotosUI
import Combine

/// 空态「Agent / 聊天」分段的强类型选项；rawValue 与官方 preset id 对齐。
internal enum ChatEmptyStateMode: String, CaseIterable, Identifiable {
    case standard
    case chat

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return "Agent"
        case .chat: return "聊天"
        }
    }
}

/// 后台/前台切换时，SwiftUI ScrollView 的 contentOffset 可能停留在旧内容高度之外
/// （视口因 error banner、活动卡片或尾窗变化而缩小），导致聊天区整片空白、必须手动拖动才恢复。
/// 这个透明桥接只在前台恢复后的几帧内把越界 offset clamp 回有效范围，不干预正常滚动/手势，
/// 也不改变 followBottom（用户正在读历史时保持其阅读位置）。
/// 注意：必须挂在 `ScrollView` 内容内部（其 superview 链才经过底层 UIScrollView），
/// 挂在 ScrollView 本体 `.background` 会变成 UIScrollView 的兄弟宿主视图而找不到目标。
internal final class HMChatScrollBoundsView: UIView {
    private var observers: [NSObjectProtocol] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        let center = NotificationCenter.default
        for name in [UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.scheduleClamp()
            })
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    private func scheduleClamp() {
        for delay in [0.02, 0.14, 0.35, 0.7, 1.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.clampIfNeeded()
            }
        }
    }

    private func clampIfNeeded() {
        // 从 ScrollView 内容视图向上找最近的一个 UIScrollView：即聊天主滚动视图
        // （代码块的横向 ScrollView 是内容的子视图，不会出现在 superview 链里）。
        var current: UIView? = superview
        var target: UIScrollView?
        while let view = current {
            if let scrollView = view as? UIScrollView { target = scrollView; break }
            current = view.superview
        }
        guard let scroll = target else { return }
        let inset = scroll.adjustedContentInset
        let minY = -inset.top
        let maxY = max(minY, scroll.contentSize.height - scroll.bounds.height + inset.bottom)
        let offsetY = scroll.contentOffset.y
        let clamped = min(max(offsetY, minY), maxY)
        if abs(clamped - offsetY) > 1 {
            scroll.contentOffset.y = clamped
        }
    }
}

internal struct HMChatScrollBoundsBridge: UIViewRepresentable {
    func makeUIView(context: Context) -> HMChatScrollBoundsView { HMChatScrollBoundsView() }
    func updateUIView(_ uiView: HMChatScrollBoundsView, context: Context) {}
}

/// 初始位置与尺寸变化由系统锚点稳定（Fish Pocket 同款）；空态保持顶部对齐。
/// 尺寸变化锚点只在跟随中（贴底）时锚到底部：用户上滑读历史后任何内容增高
/// （展开更早一段 / 翻更早一页 / 流式追加 / 裁剪后重排）都不能被系统把 offset 拉回底部。
internal struct ChatTimelineAnchor: ViewModifier {
    let isEmpty: Bool
    @Binding var followBottom: Bool

    /// sizeChanges 角色锚点：读历史时返回 nil（不干预，保留当前 contentOffset，阅读位置交给
    /// addAbove / compensateGrowthFrom 等一次性补偿维持）。
    private var sizeChangeAnchor: UnitPoint? {
        if isEmpty { return UnitPoint.top }
        return followBottom ? UnitPoint.bottom : nil
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            if isEmpty {
                content
                    .defaultScrollAnchor(.top, for: .initialOffset)
                    .defaultScrollAnchor(.top, for: .sizeChanges)
                    .defaultScrollAnchor(.top, for: .alignment)
            } else {
                content
                    .defaultScrollAnchor(.bottom, for: .initialOffset)
                    .defaultScrollAnchor(sizeChangeAnchor, for: .sizeChanges)
                    .defaultScrollAnchor(.top, for: .alignment)
            }
        } else {
            content.defaultScrollAnchor(isEmpty ? .top : .bottom)
        }
    }
}

/// 距底 25pt 内视为跟随（Fish Pocket BottomFollow）：内容增长自动贴底，
/// 视口因键盘/输入栏缩小或底部浮动列（草稿条等）只增 inset 而底边离开时同样补滚；
/// 后者不算用户上滑、不清 atBottom；用户真正上滑离开后不再强拉。
internal struct ChatBottomFollow: ViewModifier {
    @Binding var atBottom: Bool
    let follow: (_ animated: Bool) -> Void

    private struct Metrics: Equatable {
        var contentHeight: CGFloat
        var distance: CGFloat
        var offset: CGFloat
        /// 滚动区底部 inset（safeAreaInset 底部浮动列高度与键盘避让合计）。
        var bottomInset: CGFloat
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: Metrics.self) { geometry in
                Metrics(
                    contentHeight: geometry.contentSize.height,
                    distance: geometry.contentSize.height + geometry.contentInsets.bottom - geometry.visibleRect.maxY,
                    offset: geometry.contentOffset.y,
                    bottomInset: geometry.contentInsets.bottom
                )
            } action: { old, new in
                // 底部浮动列（新截屏草稿条/错误条/Goal/Todo/附件托盘/多行输入/统计条）长高时，
                // 内容高度和 offset 都不变，只有底部 inset 与可见区变化，旧 distance 因此变大。
                // 这是「底部让路」而不是用户上滑，跟随中的读者不能被它判成离开底部。
                let insetDelta = new.bottomInset - old.bottomInset
                let distanceDelta = new.distance - old.distance
                // distance 的增量不超过 inset（+ 内容）增量：说明变多的只是底部让出的高度，
                // 同一事件里没有额外的用户上滑（上滑会让增量超过它）。
                let roomShrankOnly = insetDelta > Self.insetEpsilon
                    && distanceDelta > 0
                    && distanceDelta <= insetDelta + max(new.contentHeight - old.contentHeight, 0) + 1
                if new.contentHeight > old.contentHeight, atBottom || old.distance <= Self.threshold {
                    // 内容长高：跟随中（含补滚动画/让路过渡里 distance 短暂 >25 的帧）继续贴底；
                    // 读历史（atBottom=false 且 old.distance > 25）不触发。
                    follow(false)
                } else if atBottom, new.contentHeight == old.contentHeight, abs(new.offset - old.offset) < 0.5,
                          new.distance > old.distance, new.distance > Self.threshold {
                    // 内容高度与 offset 都没变，只有可见区变矮（键盘/底部浮动列）：继续补滚，atBottom 保持 true。
                    follow(true)
                } else if roomShrankOnly, atBottom,
                          new.distance > old.distance, new.distance > Self.threshold {
                    // 同上，但系统已顺手挪了一点 offset、内容高度同时变化，或 atBottom 处于跟随过渡中时上一条不成立：
                    // 仍在跟随（atBottom=true）就立即贴底；读历史/轮次跳转（atBottom=false）不进来，也不改 atBottom。
                    follow(false)
                } else if new.contentHeight == old.contentHeight {
                    // 只有偏移/视口自身变化（内容高度不变）才用 distance 判定贴底；
                    // 内容增长或收缩（展开/翻页/裁剪远端行/收起占位）一律不更新 atBottom，
                    // 避免读历史中的用户被被动恢复跟随、锚点切回 .bottom 后又拉回底部。
                    // 跟随中向底部滚动的过渡帧（offset 增大但还没到 25pt 内）不算离开底部，
                    // 否则补滚动画/逐帧让路中途把 atBottom 清掉，后续回调就不再补滚。
                    let followingTowardBottom = atBottom && new.offset > old.offset + 0.5
                        && new.distance > Self.threshold
                    if !followingTowardBottom {
                        atBottom = new.distance <= Self.threshold
                    }
                }
            }
        } else {
            content
        }
    }

    fileprivate static let threshold: CGFloat = 25
    /// inset 变化噪声阈值：避免亚点/取整抖动在布局往返中反复触发。
    fileprivate static let insetEpsilon: CGFloat = 0.5
}

/// iOS 17 无 scroll geometry：通过底部哨兵是否在可见范围内判断是否在底部。
internal struct ChatLegacyBottomFollow: ViewModifier {
    @Binding var atBottom: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
        } else {
            content.onGeometryChange(for: Bool.self) { proxy in
                guard let visible = proxy.bounds(of: .scrollView) else { return true }
                return proxy.size.height - visible.maxY <= ChatBottomFollow.threshold
            } action: { atBottom = $0 }
        }
    }
}

internal struct ChatTimelineFill: Equatable {
    var height: CGFloat
    var room: CGFloat
}

/// 用户自己的消息与新一轮开始才主动贴底；流式/工具增长由 ChatBottomFollow 处理。
internal struct ChatTimelineFollow: View {
    let messages: [ChatMessage]
    let isSending: Bool
    let ownMessage: () -> Void
    let turnStarted: () -> Void

    var body: some View {
        return Color.clear
            .onChange(of: messages.last?.id) { _, _ in
                if messages.last?.role == .user { ownMessage() }
            }
            .onChange(of: isSending) { _, sending in
                if sending { turnStarted() }
            }
    }
}

/// 用户手指一开始拖动时间线就收起键盘（对齐 OpenCode `scrollViewWillBeginDragging` → `dismissKeyboard()`）：
/// SwiftUI 的 `.scrollDismissesKeyboard(.interactively)` 只在朝键盘方向拖时才交互收起，
/// 上滑翻看更早消息不会收。这里挂在聊天 ScrollView 内容内部，向上找到主 UIScrollView，
/// 只在其 `panGestureRecognizer` 进入 `.began`（真实用户拖动，任何方向）时 resignFirstResponder；
/// 程序化 `scrollTo`/内容增长/键盘动画不触发 pan，composer 内部 text view 的滚动与选择也不经过该 pan。
internal struct HMChatDragKeyboardDismissBridge: UIViewRepresentable {
    func makeUIView(context: Context) -> Bridge { Bridge() }

    func updateUIView(_ uiView: Bridge, context: Context) {
        uiView.attach()
    }

    final class Bridge: UIView {
        private weak var attachedScrollView: UIScrollView?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        deinit { detach() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                attach()
            } else {
                detach()
            }
        }

        func attach() {
            var current: UIView? = superview
            var target: UIScrollView?
            while let view = current {
                if let scrollView = view as? UIScrollView { target = scrollView; break }
                current = view.superview
            }
            guard let scroll = target, attachedScrollView !== scroll else { return }
            detach()
            attachedScrollView = scroll
            scroll.panGestureRecognizer.addTarget(self, action: #selector(handlePan(_:)))
        }

        func detach() {
            guard let scroll = attachedScrollView else { return }
            scroll.panGestureRecognizer.removeTarget(self, action: #selector(handlePan(_:)))
            attachedScrollView = nil
        }

        @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard gesture.state == .began,
                  gesture === attachedScrollView?.panGestureRecognizer else { return }
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                            to: nil, from: nil, for: nil)
        }
    }
}

/// 距顶部约 `lead` 屏时，等布局稳定再确认 near，然后按段或按页补更早历史。
/// 自动展开是**用户滚动驱动的一次手势一段**：`scrollSettled` 只在用户手势停下时递增，
/// 一次展开后的窗口首行变化 / 内容补偿不递增，避免重启 `.task` 造成自动连发。
internal struct ChatLoadOlderTrigger: View {
    let timelineTop: CGFloat
    let settled: Bool
    let taskKey: [String?]?
    /// 用户滚动停止序号；每次手势只武装一次。
    let scrollSettled: Int
    let isLoading: Bool
    let errorMessage: String?
    let hiddenCount: Int
    let load: () async -> Void
    /// 触发距离（屏数）：本机默认两屏；远程窗口只按一段（16 行）展开，收得更紧，避免展开时下沿还在视口里。
    var lead: CGFloat = 2

    @State internal var near = false
    @State private var firedSettled = -1

    private var fireKey: String? {
        guard near else { return nil }
        let base = taskKey?.map { $0 ?? "" }.joined(separator: "|") ?? ""
        return "\(base)|\(scrollSettled)"
    }

    var body: some View {
        return Group {
            if let errorMessage, !isLoading {
                olderErrorCard(errorMessage)
            } else if isLoading {
                loadingRow
            } else if hiddenCount > 0 {
                hiddenHint
            } else {
                loadingRow
            }
        }
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.frame(in: .global).maxY > timelineTop - lead * (proxy.bounds(of: .scrollView)?.height ?? 0)
        } action: { near = $0 }
        .task(id: fireKey) {
            guard near, errorMessage == nil, firedSettled != scrollSettled else { return }
            try? await Task.sleep(for: .milliseconds(settled ? 80 : 300))
            guard !Task.isCancelled, near, errorMessage == nil, firedSettled != scrollSettled else { return }
            firedSettled = scrollSettled
            await load()
        }
        .accessibilityLabel("正在加载更早的消息")
    }

    private var loadingRow: some View {
        return HStack(spacing: 6) {
            ProgressView()
                .controlSize(.small)
                .tint(HMColor.textSecondary)
            Text("正在加载更早的消息…")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
        }
        .frame(maxWidth: .infinity, minHeight: 36)
    }

    private var hiddenHint: some View {
        return HStack(spacing: 6) {
            Image(systemName: "chevron.up")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(HMColor.textTertiary)
            Text("还有 \(hiddenCount) 条更早消息，继续上滑展开")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(HMColor.textTertiary)
        }
        .frame(maxWidth: .infinity, minHeight: 36)
    }

    private func olderErrorCard(_ message: String) -> some View {
        return VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HMColor.warning)
                Text("更早的消息加载失败")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
            }
            Text(message)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineSpacing(2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                HMHaptics.tap()
                Task { await load() }
            } label: {
                Text("重试")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.accent)
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(HMColor.accentSoft, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(HMScaleButtonStyle())
            .disabled(isLoading)
            .accessibilityLabel("重新加载更早的消息")
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
    }
}

/// 远程非尾部窗口：滚动到已画行下沿附近时，把已加载的更新消息再展开一段（不发起网络请求）。
/// 目标行只在上沿（跳转/首屏），下沿越近越自动铺开，直到贴到已加载尾部（followsTail 恢复）。
internal struct ChatWindowMoreTrigger: View {
    let timelineTop: CGFloat
    let taskKey: [String?]?
    /// 用户滚动停止序号：每次手势一段，窗口下沿变化重启 task 也不会自动连发。
    let scrollSettled: Int
    let load: () async -> Void

    @State internal var near = false
    @State private var firedSettled = -1

    private var fireKey: String? {
        guard near else { return nil }
        let base = taskKey?.map { $0 ?? "" }.joined(separator: "|") ?? ""
        return "\(base)|\(scrollSettled)"
    }

    var body: some View {
        return Color.clear
            .frame(height: 1)
            .onGeometryChange(for: Bool.self) { proxy in
                let height = proxy.bounds(of: .scrollView)?.height ?? 0
                guard height > 0 else { return false }
                return proxy.frame(in: .global).minY < timelineTop + 2 * height
            } action: { near = $0 }
            .task(id: fireKey) {
                guard near, firedSettled != scrollSettled else { return }
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled, near, firedSettled != scrollSettled else { return }
                firedSettled = scrollSettled
                await load()
            }
            .accessibilityHidden(true)
    }
}

/// 时间线快照的引用缓存（P0-B）：同一消息版本内复用 O(n) 建好的行/轮次索引，避免每次 body 重建都全量重扫。
/// 无 @Published，不驱动视图失效。键含 messagesRevision + 条数 + 首末条 id + 会话键；
/// 流式 flush / 历史重建 / 切换会话 / 远程对账都会改键。
@MainActor
internal final class ChatTimelineSnapshotCache: ObservableObject {
    /// 显式提供（类内无 @Published，不主动发送）：避免依赖默认合成的 objectWillChange。
    let objectWillChange = ObservableObjectPublisher()

    private struct Key: Equatable {
        let session: String
        let revision: Int
        let count: Int
        let firstID: UUID?
        let lastID: UUID?
    }

    private var cachedKey: Key?
    private var cachedSnapshot: AnyObject?

    func snapshot<Store: ConversationStoreProtocol>(store: Store,
                                                    sessionKey: String) -> ChatTimelineRenderSnapshot<Store> {
        let messages = store.messages
        let key = Key(session: sessionKey,
                      revision: store.messagesRevision,
                      count: messages.count,
                      firstID: messages.first?.id,
                      lastID: messages.last?.id)
        if cachedKey == key, let cached = cachedSnapshot as? ChatTimelineRenderSnapshot<Store> {
            // 每次视图求值重新开始记忆化：flow/header/segments/finalReply 只在该次求值内复用，
            // 避免过程/实时状态变化（messages 未变）时读到旧 flow。
            cached.beginEvaluation()
            return cached
        }
        let snapshot = ChatTimelineRenderSnapshot<Store>(store: store)
        cachedKey = key
        cachedSnapshot = snapshot
        snapshot.beginEvaluation()
        return snapshot
    }
}

/// 一次视图求值内的时间线轻量快照：只读一次 `store.messages`，随后用预计算的行/轮次索引驱动渲染，
/// 避免每个可见行都再 `store.messages.filter` 全量扫描（O(n²)）。实例由 `ChatTimelineSnapshotCache`
/// 按消息版本复用；`beginEvaluation()` 每次求值清空 flow/header/segments/finalReply 记忆化，
/// 同一次求值内按 turn（+ live/history 来源）只计算一次。
@MainActor
internal final class ChatTimelineRenderSnapshot<Store: ConversationStoreProtocol> {
    let messages: [ChatMessage]
    let ids: [String]
    let indexByID: [UUID: Int]
    let assistantIDsByTurn: [Int: [String]]
    let lastUserIDByTurn: [Int: UUID]
    let untypedLastUserID: UUID?
    let lastMessageID: UUID?
    let lastAssistantID: UUID?
    private var flowCache: [Int: OfficialTurnFlow?] = [:]
    private var liveFlowLoaded = false
    private var liveFlowValue: OfficialTurnFlow?
    /// 过程派生缓存键：同一 turn 可能同时存在历史 flow 与 live flow（turnStartedAt 未清时），
    /// 用 isLive 区分来源，避免两种 flow 的结果互相串用。
    private struct TurnFlowKey: Hashable {
        let turn: Int
        let isLive: Bool
    }
    private struct HeaderCacheEntry { let state: OfficialTurnHeaderState? }
    private struct SegmentsCacheEntry {
        let ids: [String]
        let segments: [[OfficialFlowItem]]
    }
    private struct FinalReplyCacheEntry {
        let ids: [String]
        let replyID: String?
    }
    private var headerCache: [TurnFlowKey: HeaderCacheEntry] = [:]
    private var segmentsCache: [TurnFlowKey: SegmentsCacheEntry] = [:]
    private var finalReplyCache: [TurnFlowKey: FinalReplyCacheEntry] = [:]

    init(store: Store) {
        let all = store.messages
        messages = all
        ids = all.map(\.id.uuidString)
        var idIndex: [UUID: Int] = [:]
        for (index, message) in all.enumerated() {
            idIndex[message.id] = index
        }
        indexByID = idIndex

        var assistants: [Int: [String]] = [:]
        for message in all where message.role == .assistant && !message.text.isEmpty {
            guard let turn = message.turn else { continue }
            assistants[turn, default: []].append(message.id.uuidString)
        }
        assistantIDsByTurn = assistants

        // 与原 `store.messages.last { $0.role == .user && ($0.turn == turn || $0.turn == nil) }` 等价：
        // 反向扫描，先遇到（数组更靠后）的无轮次 user 覆盖此前尚未定位的轮次。
        var users: [Int: UUID] = [:]
        var untyped: UUID?
        for message in all.reversed() where message.role == .user {
            if untyped != nil { continue }
            if let turn = message.turn {
                if users[turn] == nil { users[turn] = message.id }
            } else if untyped == nil {
                untyped = message.id
            }
        }
        lastUserIDByTurn = users
        untypedLastUserID = untyped

        lastMessageID = all.last?.id
        lastAssistantID = all.last(where: { $0.role == .assistant })?.id
    }

    func index(of id: UUID) -> Int? { indexByID[id] }

    func lastUserID(forTurn turn: Int) -> UUID? { lastUserIDByTurn[turn] ?? untypedLastUserID }

    /// 按 turn 取官方过程 flow：同一 turn 在本次求值内只请求一次 store。
    func flow(forTurn turn: Int, store: Store) -> OfficialTurnFlow? {
        if let cached = flowCache[turn] { return cached }
        let value = store.officialTurnFlow(forTurn: turn)
        flowCache[turn] = value
        return value
    }

    /// 实时轮 flow 只读一次（生成中每个可见行都用到）。
    func liveFlow(store: Store) -> OfficialTurnFlow? {
        if !liveFlowLoaded {
            liveFlowValue = store.officialLiveTurnFlow
            liveFlowLoaded = true
        }
        return liveFlowValue
    }

    /// 每次视图求值开始时调用：清空本次求值内的全部记忆化（保留已建好的消息索引）。
    func beginEvaluation() {
        flowCache.removeAll(keepingCapacity: true)
        headerCache.removeAll(keepingCapacity: true)
        segmentsCache.removeAll(keepingCapacity: true)
        finalReplyCache.removeAll(keepingCapacity: true)
        liveFlowLoaded = false
        liveFlowValue = nil
    }

    /// 按 turn 记忆化官方头状态（纯函数，输入为 flow）。
    func headerState(forTurn turn: Int, flow: OfficialTurnFlow, isLive: Bool) -> OfficialTurnHeaderState? {
        let key = TurnFlowKey(turn: turn, isLive: isLive)
        if let cached = headerCache[key] { return cached.state }
        let state = OfficialTurnHeaderPresentation.state(for: flow)
        headerCache[key] = HeaderCacheEntry(state: state)
        return state
    }

    /// 按 turn 记忆化过程分段；ids 变化（同 turn 助手行集合变化）时重算。
    func segments(forTurn turn: Int, flow: OfficialTurnFlow, ids: [String], isLive: Bool) -> [[OfficialFlowItem]] {
        let key = TurnFlowKey(turn: turn, isLive: isLive)
        if let cached = segmentsCache[key], cached.ids == ids { return cached.segments }
        let segments = flow.processSegments(forReplyMessageIDs: ids)
        segmentsCache[key] = SegmentsCacheEntry(ids: ids, segments: segments)
        return segments
    }

    /// 按 turn 记忆化最终回复行 id（`flow.finalReplyMessageID() ?? ids.last`）。
    func finalReplyID(forTurn turn: Int, flow: OfficialTurnFlow, ids: [String], isLive: Bool) -> String? {
        let key = TurnFlowKey(turn: turn, isLive: isLive)
        if let cached = finalReplyCache[key], cached.ids == ids { return cached.replyID }
        let replyID = flow.finalReplyMessageID() ?? ids.last
        finalReplyCache[key] = FinalReplyCacheEntry(ids: ids, replyID: replyID)
        return replyID
    }
}

/// 会话页顶部渐进模糊（对齐 OpenCode `SessionHeaderBackdrop` / `SessionHeaderAppBlur` / `SessionHeaderStyle`）：
/// 通过 UIKit `UIVisualEffectView + CAFilter(type: "variableBlur") + 1px 灰度 ramp mask`，
/// 自屏幕顶端柔和渐隐到 safeTop + 64；默认 washOpacity = 0，不叠 canvas 实色块，暗色下不会出现 material 抬灰的色带。
/// **滚动揭示**：内容滚到 header 下方 0→24pt 时 radius 从 0→全强度（`revealed = clamp(scrolledUnderHeader/24,0,1)`），
/// 静止在顶部时干净无模糊，滚动中平滑揭示；参数取 OpenCode tunables 默认的轻量渐隐（radius 4.5 / fadeStart −20 / fadeEnd 64），
/// 整段 header 都在渐隐区而非 40pt 全强度实板，文字能透过顶栏被柔和模糊掉而不是被暗带截断。
/// Reduce Transparency / Increase Contrast / variableBlur 不可用时回退到 canvas 渐变 wash（对齐 OpenCode）。
/// 不拦截滚动与点击。
struct HMChatHeaderBackdrop: View {
    /// 滚动揭示单源：由聊天页内的 `HMChatScrollRevealBridge` 写入，只有本背板订阅（见 `HMChatHeaderReveal`）。
    @ObservedObject var reveal: HMChatHeaderReveal
    @Environment(\.hmDrawerSafeTop) private var safeTop
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    /// OpenCode tunables 默认（`HeaderBlurTunables`）：radius 4.5 / fadeStart −20 / fadeEnd 64 / fadeIn 24。
    /// fadeStart/fadeEnd 相对安全区顶：−20 让渐隐从状态栏内开始、贯穿整个 header，避免全强度实板。
    static let blurRadius: CGFloat = 4.5
    static let blurFadeStart: CGFloat = -20
    static let blurFadeEnd: CGFloat = 64
    static let blurFadeIn: CGFloat = 24

    /// 无障碍与 variableBlur 不可用时的 wash 参数（capsule 下沿 = safeTop + 52）。
    static let capsuleBottom: CGFloat = 52
    static let fadeEnd: CGFloat = 92
    static let increasedContrastWashOpacity: Double = 0.92
    static let increasedContrastFadeEnd: CGFloat = 104
    static let reducedTransparencyFadeEnd: CGFloat = 84

    private var blurEnabled: Bool { !reduceTransparency && HMVariableBlurView.isAvailable }
    /// 滚动揭示比例 0…1（对齐 OpenCode `SessionHeaderAppBlur.revealed`）：radius 随揭示比例缩放，
    /// 用 radius 而非 opacity 揭示——半透明 blur view 直接画会出错。
    private var revealed: CGFloat {
        Self.blurFadeIn > 0 ? min(max(reveal.scrolledUnderHeader / Self.blurFadeIn, 0), 1) : 1
    }
    private var washOpacity: Double {
        if reduceTransparency || !HMVariableBlurView.isAvailable { return 1 }
        if colorSchemeContrast == .increased { return Self.increasedContrastWashOpacity }
        return 0
    }
    private var washFadeStart: CGFloat { Self.capsuleBottom }
    private var washFadeEnd: CGFloat {
        if reduceTransparency { return Self.reducedTransparencyFadeEnd }
        if colorSchemeContrast == .increased { return Self.increasedContrastFadeEnd }
        return Self.fadeEnd
    }

    private var blurBandHeight: CGFloat { max(safeTop + max(Self.blurFadeStart, Self.blurFadeEnd), 1) }
    private var washBandHeight: CGFloat { max(safeTop + washFadeEnd, 1) }

    /// 1 到 fadeStart，smoothstep 到 fadeEnd（与 OpenCode `Appearance.strength` 一致）。
    private func strength(at y: CGFloat, fadeStart: CGFloat, fadeEnd: CGFloat) -> Double {
        guard y > fadeStart else { return 1 }
        guard fadeEnd > fadeStart, y < fadeEnd else { return 0 }
        let t = Double((y - fadeStart) / (fadeEnd - fadeStart))
        return 1 - t * t * (3 - 2 * t)
    }

    /// 与 OpenCode `Appearance.stops` 相同的采样方式：顶部到 fadeEnd 之间取 9 段（含起点）。
    private func gradientStops(opacity: Double, fadeStart: CGFloat, fadeEnd: CGFloat) -> [Gradient.Stop] {
        let height = max(safeTop + fadeEnd, 1)
        let solidEnd = safeTop + min(max(fadeStart, -safeTop), fadeEnd)
        var stops: [Gradient.Stop] = [.init(color: HMColor.canvas, location: 0)]
        for index in 0...8 {
            let y = solidEnd + (height - solidEnd) * CGFloat(index) / 8
            stops.append(.init(
                color: HMColor.canvas.opacity(
                    opacity * strength(at: y - safeTop, fadeStart: fadeStart, fadeEnd: fadeEnd)
                ),
                location: min(max(y / height, 0), 1)
            ))
        }
        return stops
    }

    var body: some View {
        ZStack(alignment: .top) {
            if blurEnabled {
                HMHeaderProgressiveBlurView(
                    safeTop: safeTop,
                    fadeStart: Self.blurFadeStart,
                    fadeEnd: Self.blurFadeEnd,
                    radius: Self.blurRadius * revealed
                )
                .frame(height: blurBandHeight)
            }
            if washOpacity > 0 {
                Rectangle()
                    .fill(
                        LinearGradient(
                            stops: gradientStops(
                                opacity: washOpacity,
                                fadeStart: washFadeStart,
                                fadeEnd: washFadeEnd
                            ),
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(height: washBandHeight)
            }
        }
        // 宿主 safeAreaRegions = .container：内容原点在安全区下方，向上偏移 safeTop 覆盖状态栏。
        // 不能再叠加 .edgesIgnoringSafeArea(.top)，否则原点/覆盖区间会错位。
        .offset(y: -safeTop)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 底部 composer 列的背板（对齐 OpenCode 浮动 composer 的玻璃/渐变透明观感）：
/// 自下而上全强度渐进模糊 → 顶缘渐隐，叠一层极淡 canvas 渐变保证可读；滚到输入栏下方的文本被柔和模糊而非黑底遮挡。
/// 作为底部列 `.background` 自动随列高（提示条/多行输入/键盘）伸缩；`allowsHitTesting(false)` 不拦滚动/点击。
/// Reduce Transparency / Increase Contrast / variableBlur 不可用时回退到更实的 canvas 渐变（系统材质自动降级）。
struct HMComposerBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    static let blurRadius: CGFloat = 6

    private var blurEnabled: Bool { !reduceTransparency && HMVariableBlurView.isAvailable }
    /// 底部渐变不透明度：正常极淡（文本可透见），无障碍/不可用时按系统材质回退更实。
    private var washOpacity: Double {
        if reduceTransparency || !HMVariableBlurView.isAvailable { return 0.92 }
        if colorSchemeContrast == .increased { return 0.6 }
        return 0.18
    }

    var body: some View {
        ZStack {
            if blurEnabled {
                HMComposerProgressiveBlurView(radius: Self.blurRadius)
            }
            // 顶部一小段保持全透明，让滚到输入栏上方的文字仍可见，再平滑渐隐进玻璃底色。
            LinearGradient(
                stops: [
                    .init(color: HMColor.canvas.opacity(0), location: 0),
                    .init(color: HMColor.canvas.opacity(0), location: 0.18),
                    .init(color: HMColor.canvas.opacity(washOpacity * 0.45), location: 0.62),
                    .init(color: HMColor.canvas.opacity(washOpacity), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
