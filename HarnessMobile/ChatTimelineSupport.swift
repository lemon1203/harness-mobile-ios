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
internal struct ChatTimelineAnchor: ViewModifier {
    let isEmpty: Bool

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
                    .defaultScrollAnchor(.bottom, for: .sizeChanges)
                    .defaultScrollAnchor(.top, for: .alignment)
            }
        } else {
            content.defaultScrollAnchor(isEmpty ? .top : .bottom)
        }
    }
}

/// 距底 25pt 内视为跟随（Fish Pocket BottomFollow）：内容增长自动贴底，
/// 视口因键盘/输入栏缩小而底边离开时补滚；用户上滑离开后不再强拉。
internal struct ChatBottomFollow: ViewModifier {
    @Binding var atBottom: Bool
    let follow: (_ animated: Bool) -> Void

    private struct Metrics: Equatable {
        var contentHeight: CGFloat
        var distance: CGFloat
        var offset: CGFloat
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: Metrics.self) { geometry in
                Metrics(
                    contentHeight: geometry.contentSize.height,
                    distance: geometry.contentSize.height + geometry.contentInsets.bottom - geometry.visibleRect.maxY,
                    offset: geometry.contentOffset.y
                )
            } action: { old, new in
                if new.contentHeight > old.contentHeight, old.distance <= Self.threshold {
                    follow(false)
                } else if atBottom, new.contentHeight == old.contentHeight, abs(new.offset - old.offset) < 0.5,
                          new.distance > old.distance, new.distance > Self.threshold {
                    follow(true)
                } else {
                    atBottom = new.distance <= Self.threshold
                }
            }
        } else {
            content
        }
    }

    fileprivate static let threshold: CGFloat = 25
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

/// 距顶部约 `lead` 屏时，等布局稳定再确认 near，然后按段或按页补更早历史。
internal struct ChatLoadOlderTrigger: View {
    let timelineTop: CGFloat
    let settled: Bool
    let taskKey: [String?]?
    let isLoading: Bool
    let errorMessage: String?
    let hiddenCount: Int
    let load: () async -> Void
    /// 触发距离（屏数）：本机默认两屏；远程窗口只按一段（16 行）展开，收得更紧，避免展开时下沿还在视口里。
    var lead: CGFloat = 2

    @State internal var near = false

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
        .task(id: near ? taskKey : nil) {
            guard near, errorMessage == nil else { return }
            try? await Task.sleep(for: .milliseconds(settled ? 80 : 300))
            guard !Task.isCancelled, near, errorMessage == nil else { return }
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
    let load: () async -> Void

    @State internal var near = false

    var body: some View {
        return Color.clear
            .frame(height: 1)
            .onGeometryChange(for: Bool.self) { proxy in
                let height = proxy.bounds(of: .scrollView)?.height ?? 0
                guard height > 0 else { return false }
                return proxy.frame(in: .global).minY < timelineTop + 2 * height
            } action: { near = $0 }
            .task(id: near ? taskKey : nil) {
                guard near else { return }
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled, near else { return }
                await load()
            }
            .accessibilityHidden(true)
    }
}

/// 一次视图求值内的时间线轻量快照：只读一次 `store.messages`，随后用预计算的行/轮次索引驱动渲染，
/// 避免每个可见行都再 `store.messages.filter` 全量扫描（O(n²)）。快照每次 store 发布都会重建，
/// 因此不存在跨轮次失效；同一次求值内再按 turn 缓存官方过程 flow。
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
}

/// 会话页顶部遮罩（参考 OpenCode `SessionHeaderBackdrop` / `SessionHeaderStyle.Appearance`）：
/// 顶部（含状态栏/灵动岛）到胶囊下沿保持 `HMColor.canvas` 纯色，从胶囊下方开始用 smoothstep
/// 多段平滑渐隐到透明，与 `HMBackdrop()` 无缝融合。不使用 material——暗色下 material 会把
/// 黑色 canvas 抬成灰带；纯色 wash 亮/暗/Reduce Transparency/Increase Contrast 都不会变灰。
/// 不拦截滚动与点击。
struct HMChatHeaderBackdrop: View {
    @Environment(\.hmDrawerSafeTop) private var safeTop
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    /// 胶囊位于 safeTop + 8、高 44 → 下沿 safeTop + 52；渐隐从胶囊下方（+52）开始。
    static let capsuleBottom: CGFloat = 52
    static let fadeEnd: CGFloat = 92
    static let increasedContrastFadeEnd: CGFloat = 104
    static let reducedTransparencyFadeEnd: CGFloat = 84

    private var bandHeight: CGFloat { max(safeTop + resolvedFadeEnd, 1) }
    private var resolvedFadeEnd: CGFloat {
        if reduceTransparency { return Self.reducedTransparencyFadeEnd }
        if colorSchemeContrast == .increased { return Self.increasedContrastFadeEnd }
        return Self.fadeEnd
    }

    /// 1 到 fadeStart，smoothstep 到 fadeEnd（与 OpenCode `Appearance.strength` 一致）。
    private func strength(at y: CGFloat) -> Double {
        let fadeStart = Self.capsuleBottom
        let fadeEnd = resolvedFadeEnd
        guard y > fadeStart else { return 1 }
        guard fadeEnd > fadeStart, y < fadeEnd else { return 0 }
        let t = Double((y - fadeStart) / (fadeEnd - fadeStart))
        return 1 - t * t * (3 - 2 * t)
    }

    /// 与 OpenCode `Appearance.stops` 相同的采样方式：顶部到 fadeEnd 之间取 9 段（含起点）。
    private var gradientStops: [Gradient.Stop] {
        let fadeEnd = resolvedFadeEnd
        let height = max(safeTop + fadeEnd, 1)
        let solidEnd = safeTop + min(max(Self.capsuleBottom, -safeTop), fadeEnd)
        var stops: [Gradient.Stop] = [.init(color: HMColor.canvas, location: 0)]
        for index in 0...8 {
            let y = solidEnd + (height - solidEnd) * CGFloat(index) / 8
            stops.append(.init(
                color: HMColor.canvas.opacity(strength(at: y - safeTop)),
                location: min(max(y / height, 0), 1)
            ))
        }
        return stops
    }

    private var washGradient: LinearGradient {
        LinearGradient(stops: gradientStops, startPoint: .top, endPoint: .bottom)
    }

    var body: some View {
        Rectangle()
            .fill(washGradient)
            .frame(height: bandHeight)
        // 宿主 safeAreaRegions = .container：内容原点在安全区下方，向上偏移 safeTop 覆盖状态栏。
        // 不能再叠加 .edgesIgnoringSafeArea(.top)，否则原点/覆盖区间会错位。
            .offset(y: -safeTop)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
