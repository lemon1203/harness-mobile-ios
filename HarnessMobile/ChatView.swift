import SwiftUI
import UIKit
import PhotosUI
import Combine

struct PendingImageAttachment: Identifiable, Equatable {
    let id = UUID()
    let data: Data
    let mediaType: String
    let name: String
}

/// 空态「Agent / 聊天」分段的强类型选项；rawValue 与官方 preset id 对齐。
private enum ChatEmptyStateMode: String, CaseIterable, Identifiable {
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
private final class HMChatScrollBoundsView: UIView {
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

private struct HMChatScrollBoundsBridge: UIViewRepresentable {
    func makeUIView(context: Context) -> HMChatScrollBoundsView { HMChatScrollBoundsView() }
    func updateUIView(_ uiView: HMChatScrollBoundsView, context: Context) {}
}

/// 初始位置与尺寸变化由系统锚点稳定（Fish Pocket 同款）；空态保持顶部对齐。
private struct ChatTimelineAnchor: ViewModifier {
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
private struct ChatBottomFollow: ViewModifier {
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
private struct ChatLegacyBottomFollow: ViewModifier {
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

private struct ChatTimelineFill: Equatable {
    var height: CGFloat
    var room: CGFloat
}

/// 用户自己的消息与新一轮开始才主动贴底；流式/工具增长由 ChatBottomFollow 处理。
private struct ChatTimelineFollow: View {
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
private struct ChatLoadOlderTrigger: View {
    let timelineTop: CGFloat
    let settled: Bool
    let taskKey: [String?]?
    let isLoading: Bool
    let errorMessage: String?
    let hiddenCount: Int
    let load: () async -> Void
    /// 触发距离（屏数）：本机默认两屏；远程窗口只按一段（16 行）展开，收得更紧，避免展开时下沿还在视口里。
    var lead: CGFloat = 2

    @State private var near = false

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
private struct ChatWindowMoreTrigger: View {
    let timelineTop: CGFloat
    let taskKey: [String?]?
    let load: () async -> Void

    @State private var near = false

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
private final class ChatTimelineRenderSnapshot<Store: ConversationStoreProtocol> {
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

struct ChatView<Store: ConversationStoreProtocol>: View {
    @ObservedObject var store: Store
    /// 会话页由标题胶囊统一承接模式/权限浮层；为 nil 时（独立使用 ChatView）保留原底部 sheet 回退。
    var onOpenModePanel: (() -> Void)? = nil
    var onOpenPermissionPanel: (() -> Void)? = nil
    var onOpenModelPanel: (() -> Void)? = nil
    /// 顶部叠层 header 高度（约 56pt）；只加在滚动内容顶部，内容仍可滚到 header 后方，不把 header 放进 ScrollView。
    var topContentInset: CGFloat = 0
    /// 轮次导航等外部跳转请求：目标消息稳定 UUID；本地窗口/滚动完成后清回 nil。
    var jumpMessageID: Binding<UUID?>? = nil
    /// 父视图弹出的模型面板打开期间保持 composer 展开，避免背后折叠。
    var externalPanelPresented: Bool = false
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var imagePreview = ChatImagePreviewCoordinator()
    @StateObject private var screenshotCoordinator = RecentScreenshotCoordinator()
    @StateObject private var timeline = ChatTimelineViewport()
    @State private var showModelPanel = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showCameraPicker = false
    @State private var showAttachmentMenu = false
    @State private var imageError: String?
    @State private var pendingPermission: PermissionOption?
    /// 本次繁忙发送的临时模式覆盖（默认跟随设置里的 busyEnter；点模式胶囊可切换为相反模式）。
    @State private var busyModeOverride: BusyEnterMode?
    /// 是否位于底部并跟随最新输出；由 ChatBottomFollow 的 25pt 距底阈值驱动，不再依赖手势探测。
    @State private var followBottom = true
    /// 远程显式翻页：下拉越过阈值、等待松手的状态。
    @State private var remoteOlderPullArmed = false
    /// ScrollView 顶部在全局坐标中的位置，供顶部加载触发器判断距离。
    @State private var timelineTop: CGFloat = 0
    /// 发送/回到底部时请求一次直接贴底（不依赖多次延迟补滚）。
    @State private var scrollRequest = 0
    /// 轮次跳转期间暂停贴底跟随，避免补页/窗口展开时与目标滚动打架。
    @State private var isJumpScrolling = false
    @State private var jumpScrollToken = 0
    @State private var copiedMessageID: UUID?
    @State private var copyResetToken = 0
    /// 官方轮次总折叠（L1）手动选择：key = session|turn；nil 跟随官方默认。
    @State private var officialTurnChoices: [String: Bool] = [:]
    @State private var commandNotice: HMChatCommandNotice?
    @State private var commandNoticeToken = 0
    @State private var isRunningCommand = false
    @State private var showPresetPicker = false
    @State private var showModeSheet = false
    @State private var showWorkspaceCard = false
    @State private var showAddWorkspace = false
    @State private var showGoalSheet = false
    @State private var showStatsDetail = false
    @State private var statsDetailSection: StatsDetailSection = .session
    @State private var showPermissionPicker = false
    @State private var pendingPermissionChoice: PermissionOption?
    @State private var composerPlaceholderNotice: String?
    @State private var composerPlaceholderToken = 0
    /// 软键盘可见期间统计条从底部 VStack 移除，不随键盘顶起；输入栏仍由系统键盘安全区正常上推。
    @State private var isKeyboardVisible = false
    @FocusState private var composerFocused: Bool

    /// 与官方 dsh-attachment-local 的 maxImagesPerMessage=20 对齐；前端不再写死 4 张。
    private let maxDraftImages = 20
    /// 时间线末尾的稳定滚动哨兵；不随最后一条消息的高度、可见性或流式状态变化。
    private var chatBottomAnchorID: String { "hm-chat-bottom-anchor" }

    private var sessionKey: String { store.currentSessionID ?? "" }

    // 草稿提升到 ConversationStore（按会话 id 隔离；视图销毁/切 Tab/切侧栏后仍保留）。
    private var draftKey: String { store.currentDraftKey }
    private var draft: String { store.draftText(for: draftKey) }
    private var pendingImages: [PendingImageAttachment] { store.draftImages(for: draftKey) }
    private var pendingFiles: [PendingFileAttachment] { store.draftFiles(for: draftKey) }
    private var draftBinding: Binding<String> {
        Binding(
            get: { store.draftText(for: draftKey) },
            set: { store.setDraftText($0, for: draftKey) }
        )
    }

    private var hasDraftContent: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingImages.isEmpty || !pendingFiles.isEmpty
    }

    private var canSend: Bool {
        store.capabilities.canSend
            && hasDraftContent && store.currentSessionID != nil && !store.isSending && !isRunningCommand && store.isReady
            && (store.selectedModel != nil || !store.capabilities.canSelectModel)
    }

    private var canSendBusy: Bool {
        store.capabilities.canSend && store.capabilities.supportsBusySend
            && hasDraftContent && store.currentSessionID != nil && store.isSending && !isRunningCommand && store.isReady
            && (store.selectedModel != nil || !store.capabilities.canSelectModel)
            && !store.busySendInFlight
    }

    private var effectiveBusyMode: BusyEnterMode {
        busyModeOverride ?? store.busyEnterMode
    }

    private var pendingForCurrentSession: [PendingBusySend] {
        let sid = store.currentSessionID
        return store.pendingBusySends.filter { $0.sessionID == sid }
    }

    private var approvalBinding: Binding<ApprovalInfo?> {
        Binding(
            get: { store.pendingApproval },
            set: { _ in }
        )
    }

    private var questionSheetBinding: Binding<PendingQuestionRequest?> {
        Binding(
            get: { store.pendingQuestion },
            set: { _ in }
        )
    }

    private var panelAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86)
    }

    private var composerMorphAnimation: Animation? {
        reduceMotion ? nil : .interpolatingSpring(mass: 1, stiffness: 555, damping: 47)
    }

    private var isDangerPermission: Bool {
        store.currentPermission == "danger-full-access" || store.currentPermission == "auto"
    }

    private var composerActive: Bool {
        composerFocused || !draft.isEmpty || !pendingImages.isEmpty || !pendingFiles.isEmpty
            || showAttachmentMenu || showModelPanel || externalPanelPresented
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            HMBackdrop()

            VStack(spacing: 0) {
                messagesArea

                if let errorText = store.errorText, !errorText.isEmpty {
                    errorBanner(errorText)
                }
                if let goal = store.goal {
                    GoalBarView(goal: goal, onOpen: {
                        HMHaptics.tap()
                        showGoalSheet = true
                    })
                }
                if !store.todos.isEmpty {
                    TodoPanelView(todos: store.todos)
                }
                if let commandNotice {
                    commandNoticeCard(commandNotice)
                }
                if showsSlashPanel {
                    SlashCommandPanel(commands: filteredSlashCommands, query: slashQuery ?? "") { command in
                        selectSlashCommand(command)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                if !pendingForCurrentSession.isEmpty {
                    pendingBusyStrip
                }
            if let composerPlaceholderNotice {
                HMNotice(text: composerPlaceholderNotice, tone: .info, icon: "info.circle.fill")
                    .padding(.horizontal, 12)
                    .padding(.top, 2)
                    .padding(.bottom, 4)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
                composer
                // 统计条回到 composer 正下方（用户确认的底部布局），点开明细弹层能力保留。
                if showsSessionStatsBar {
                    SessionStatsBar(stats: store.sessionStats, usageDetail: effectiveUsageDetail) { section in
                        HMHaptics.tap()
                        statsDetailSection = section
                        showStatsDetail = true
                    }
                    .transition(.opacity)
                }
            }

        }
        // 只忽略 container 底部安全区，让输入栏/统计条贴近屏幕底部；键盘安全区仍由系统正常上推 composer。
        .ignoresSafeArea(.container, edges: .bottom)
        .tint(HMColor.accent)
        .sheet(isPresented: $showModelPanel) {
            ModelPanelView(store: store) {
                showModelPanel = false
            }
        }
        .sheet(item: approvalBinding) { approval in
            ApprovalSheet(approval: approval, isBusy: store.isRespondingApproval, errorText: store.approvalErrorText) { allow in
                store.respondApproval(allow: allow)
            }
            .id(approval.requestId)
            .interactiveDismissDisabled(true)
        }
        .sheet(item: questionSheetBinding) { request in
            QuestionSheet(
                request: request,
                isBusy: store.isRespondingQuestion,
                errorText: store.questionErrorText
            ) { answers in
                store.respondQuestion(answers)
            }
            .id(request.rpcId)
            .interactiveDismissDisabled(true)
        }
        .sheet(isPresented: $showGoalSheet) {
            GoalActionSheet(store: store)
                .environmentObject(settings)
        }
        .sheet(isPresented: $showPresetPicker) {
            PresetPickerSheet(store: store)
                .environmentObject(settings)
        }
        .sheet(isPresented: $showStatsDetail) {
            StatsDetailSheet(store: store, initialSection: statsDetailSection)
                .environmentObject(settings)
        }
        .sheet(isPresented: $showPermissionPicker, onDismiss: { handlePendingPermissionChoice() }) {
            PermissionPickerSheet(
                subtitle: "当前会话的权限，切换后立即生效（当前：\(store.currentPermissionDisplayName)）",
                options: store.permissionOptions,
                selectedValue: store.currentPermission,
                footerNote: "权限只影响当前会话；新会话默认权限在「设置 → 默认权限」中配置。选择完全访问或自动前会再次确认。",
                onChoose: { option in pendingPermissionChoice = option }
            )
            .environmentObject(settings)
        }
        .sheet(isPresented: $showAttachmentMenu) {
            ComposerAttachmentSheet(
                store: store,
                onPickPhoto: {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showPhotoPicker = true }
                },
                onTakePhoto: {
                    guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
                        imageError = "此设备没有可用相机，无法拍照"
                        return
                    }
                    imageError = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showCameraPicker = true }
                },
                onPickFile: {
                    imageError = nil
                    // 由 UIKit 从当前最顶层呈现 UIDocumentPickerViewController，
                    // 附件 sheet 由选择器关闭后统一收起，避免 SwiftUI sheet 呈现竞态。
                    HMDocumentPickerLauncher.present(
                        onPick: { urls in importFiles(from: urls) },
                        onCancel: { /* 用户取消不报错 */ },
                        onFinish: { showAttachmentMenu = false }
                    )
                },
                onInsertCommand: { command in
                    insertSlashCommand(command)
                }
            )
            .environmentObject(settings)
        }
        .sheet(isPresented: $showModeSheet) {
            HMPresetModeSheet(store: store)
        }
        .sheet(isPresented: $showAddWorkspace) { AddWorkspaceView(chat: store) }
        .overlay(alignment: .top) {
            if showWorkspaceCard {
                ZStack(alignment: .top) {
                    Color.clear
                        .contentShape(Rectangle())
                        .ignoresSafeArea()
                        .onTapGesture { showWorkspaceCard = false }
                    workspaceCard
                        .padding(.top, 12)
                        .transition(.opacity)
                }
            }
        }
        .photosPicker(isPresented: $showPhotoPicker,
                      selection: Binding(get: { photoItems }, set: { items in
                          photoItems = items
                          Task { await loadPhotos(items) }
                      }),
                      maxSelectionCount: maxDraftImages, matching: .images)
        .fullScreenCover(isPresented: $showCameraPicker) {
            HMCameraPicker { data in
                handleCameraImage(data)
            }
            .ignoresSafeArea()
            .preferredColorScheme(.dark)
            .background(Color.black.ignoresSafeArea())
        }
        .confirmationDialog("切换权限模式？", isPresented: Binding(get: { pendingPermission != nil }, set: { if !$0 { pendingPermission = nil } }), titleVisibility: .visible) {
            if let option = pendingPermission {
                Button("确认切换到「\(option.name)」") {
                    let value = option.value
                    pendingPermission = nil
                    Task { await store.setPermission(value) }
                }
                Button("取消", role: .cancel) { pendingPermission = nil }
            }
        } message: {
            Text("更高权限可能允许模型修改工作区之外的文件或执行更多操作，请确认。")
        }
        .fullScreenCover(item: $imagePreview.item) { item in
            ChatImagePreviewView(item: item)
        }
        .fullScreenCover(item: $imagePreview.galleryRequest) { request in
            ChatImageGalleryView(store: store, initialIndex: request.initialIndex)
        }
        .onChange(of: store.pendingBusySends.count) { _, _ in
            busyModeOverride = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
            // 本 App 内截屏后等系统写入相册再查；其它 App 的截屏在回到前台时由 scenePhase 触发。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                screenshotCoordinator.refresh()
            }
        }
        .environmentObject(imagePreview)
    }

    /// 当前显示模式下确实有可展示的统计组（避免简洁模式只有总 token 时出现空白条；键盘隐藏时才参与底部布局）。
    private var effectiveUsageDetail: UsageDetail {
        settings.usageDetail(for: store.activityDisplayBackend)
    }

    private var hasAvailableSessionStats: Bool {
        store.sessionStats.hasVisibleStats
            && !SessionStatsBar.groups(for: store.sessionStats, detail: effectiveUsageDetail).isEmpty
    }

    /// 实际显示统计条：键盘可见时按无统计条处理，composer 用最小底部间距、模型浮层用无统计条基准。
    private var showsSessionStatsBar: Bool {
        hasAvailableSessionStats && !isKeyboardVisible
    }

    // MARK: - 消息区域

    private var messagesArea: some View {
        GeometryReader { viewport in
            // 一次视图求值只取一次消息快照并预计算行/轮次索引；后续行渲染全部基于快照，
            // 不再每行回读 store.messages 做全量扫描。
            let snapshot = ChatTimelineRenderSnapshot(store: store)
            ScrollViewReader { proxy in
                timelineScrollSurface(viewport: viewport, proxy: proxy, snapshot: snapshot)
            }
        }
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
    }

    private func timelineScroll(viewport: GeometryProxy,
                                proxy: ScrollViewProxy,
                                snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        return timelineRemoteOlderEvents(
            ScrollView {
                timelineRows(viewport: viewport, snapshot: snapshot)
            }
            .id(sessionKey)
            .modifier(ChatTimelineAnchor(isEmpty: snapshot.messages.isEmpty && !store.isSending))
            .modifier(ChatBottomFollow(atBottom: $followBottom) { animated in
                guard !isJumpScrolling else { return }
                scrollToBottom(proxy, animated: animated)
            })
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { timelineTop = $0 }
            .scrollDismissesKeyboard(.interactively)
            .overlay(alignment: .bottomTrailing) {
                if !followBottom && (!snapshot.messages.isEmpty || store.isSending || store.turnStartedAt != nil) {
                    backToBottomButton(proxy)
                        .padding(.trailing, 14)
                        .padding(.bottom, 10)
                        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottomTrailing)))
                }
            },
            proxy: proxy, snapshot: snapshot)
    }

    @ViewBuilder
    private func timelineRows(viewport: GeometryProxy, snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        let range = timeline.window.range(in: snapshot.ids, session: sessionKey)
        let rows = range.isEmpty ? [] : Array(snapshot.messages[range])
        return timelineRowsContent(viewport: viewport, snapshot: snapshot, range: range, rows: rows)
    }

    @ViewBuilder
    private func timelineRowsContent(viewport: GeometryProxy,
                                     snapshot: ChatTimelineRenderSnapshot<Store>,
                                     range: Range<Int>,
                                     rows: [ChatMessage]) -> some View {
        let start = range.lowerBound
        let end = range.upperBound
        let ids = snapshot.ids
        let firstDrawnID: String? = ids.indices.contains(start) ? ids[start] : nil
        let lastDrawnID: String? = ids.indices.contains(end - 1) ? ids[end - 1] : nil
        let drawnKey: [String]? = rows.isEmpty ? nil : [sessionKey, firstDrawnID ?? "", lastDrawnID ?? ""]
        let reachTail = end >= ids.count
        return VStack(alignment: .leading, spacing: HMChatMetrics.flowGap) {
            if rows.isEmpty && !store.isSending {
                emptyState
            }
            if store.usesExplicitOlderHistoryLoading {
                if start == 0 {
                    ChatRemoteOlderHistoryBar(store: store,
                                              pullArmed: remoteOlderPullArmed,
                                              onLoad: { beginRemoteOlderLoad() })
                } else {
                    ChatLoadOlderTrigger(
                        timelineTop: timelineTop,
                        settled: true,
                        taskKey: [sessionKey, firstDrawnID, ids.first],
                        isLoading: false,
                        errorMessage: nil,
                        hiddenCount: start,
                        load: { await loadOlderPart(start: start, ids: ids) },
                        lead: 1
                    )
                }
            } else if start > 0 {
                ChatLoadOlderTrigger(
                    timelineTop: timelineTop,
                    settled: timeline.settled,
                    taskKey: [sessionKey, firstDrawnID, ids.first],
                    isLoading: false,
                    errorMessage: nil,
                    hiddenCount: start,
                    load: { await loadOlderPart(start: start, ids: ids) }
                )
            } else if store.hasMoreHistory {
                ChatLoadOlderTrigger(
                    timelineTop: timelineTop,
                    settled: timeline.settled,
                    taskKey: [sessionKey, ids.first, ids.first],
                    isLoading: store.isLoadingOlderHistory,
                    errorMessage: store.olderHistoryError,
                    hiddenCount: 0,
                    load: { await loadOlderPage() }
                )
            }
            ForEach(rows) { message in
                timelineMessageItem(message, snapshot: snapshot)
                    .padding(.top, message.role == .user && rows.first?.id != message.id
                             ? HMChatMetrics.turnGap - HMChatMetrics.flowGap : 0)
                    .padding(.bottom, message.role == .user && message.id != rows.last?.id
                             ? HMChatMetrics.turnGap - HMChatMetrics.flowGap : 0)
            }
            if !reachTail {
                ChatWindowMoreTrigger(
                    timelineTop: timelineTop,
                    taskKey: [sessionKey, firstDrawnID, lastDrawnID, ids.last],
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
            Color.clear
                .frame(height: 1)
                .modifier(ChatLegacyBottomFollow(atBottom: $followBottom))
                .id(chatBottomAnchorID)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, HMChatMetrics.contentGutter)
        .padding(.top, 12 + topContentInset)
        .padding(.bottom, 2)
        .frame(maxWidth: HMChatMetrics.readableWidth, alignment: .leading)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: ChatTimelineFill.self) { geometry in
            ChatTimelineFill(height: geometry.size.height,
                             room: geometry.bounds(of: .scrollView)?.height ?? 0)
        } action: { fill in
            timeline.short = fill.room > 0 && fill.height < fill.room
            guard timeline.short, start > 0 else { return }
            if store.usesExplicitOlderHistoryLoading {
                remoteExpandOlder(to: ChatTimelineWindow.back(from: start), in: ids)
            } else {
                timeline.hold(ChatTimelineWindow.back(from: start), in: ids, session: sessionKey)
            }
        }
        .frame(minHeight: max(viewport.size.height, 1), alignment: .top)
        .background(HMChatScrollBoundsBridge())
        .background(ChatScrollViewFinder(viewport: timeline))
        .onChange(of: drawnKey, initial: true) { _, drawn in
            guard drawn != nil else { return }
            // 只在初始/切会话（窗口 session 尚未建立）时把已画行记入窗口；
            // 跳转/展开/裁剪后的窗口由 focus/expand/trim 维护，hold 会把 48 行压回 16 行尾窗且无补偿，不能在这里重复调用。
            if timeline.window.session != sessionKey {
                timeline.hold(start, in: ids, session: sessionKey)
            }
        }
    }

    /// 远程非尾部窗口向下展开一段；展开后若上沿超出上限，隔帧再从上方裁剪（避免两端补偿互相抵消）。
    @MainActor
    private func loadNewerPart(in ids: [String]) async {
        guard !Task.isCancelled, !ids.isEmpty else { return }
        guard timeline.window.session == sessionKey,
              timeline.window.first == ids[timeline.window.start(in: ids, session: sessionKey)] else { return }
        timeline.expandDown(in: ids, session: sessionKey)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, timeline.window.session == sessionKey else { return }
            // 延迟裁剪用最新快照：并发 prepend 时旧 ids 会让 last/tail 写错。
            let fresh = ChatTimelineRenderSnapshot(store: store)
            guard !fresh.ids.isEmpty,
                  let first = timeline.window.first, fresh.ids.contains(first) else { return }
            timeline.trimHeadIfNeeded(in: fresh.ids, session: sessionKey)
        }
    }

    /// 远程向上展开一段（只揭示已加载的更早消息）：先做一次上方增长补偿，隔帧再从下沿裁剪，
    /// 避免同一次高度变化里混合两端导致补偿偏移。
    @MainActor
    private func remoteExpandOlder(to index: Int, in ids: [String]) {
        guard timeline.window.session == sessionKey else { return }
        timeline.expandUp(to: index, in: ids, session: sessionKey, force: true)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, timeline.window.session == sessionKey else { return }
            // 延迟裁剪用最新快照：并发 prepend 时旧 ids 会让 last/tail 写错。
            let fresh = ChatTimelineRenderSnapshot(store: store)
            guard !fresh.ids.isEmpty,
                  let first = timeline.window.first, fresh.ids.contains(first) else { return }
            timeline.trimTailIfNeeded(in: fresh.ids, session: sessionKey)
        }
    }

    /// 向上展开一段（远程：只揭示已加载的更早消息；本机：沿用原尾窗展开）。
    @MainActor
    private func loadOlderPart(start: Int, ids: [String]) async {
        guard !Task.isCancelled, ids.indices.contains(start) else { return }
        let above = ChatTimelineWindow.back(from: start)
        guard timeline.window.session == sessionKey,
              timeline.window.first == ids[start] else { return }
        if store.usesExplicitOlderHistoryLoading {
            remoteExpandOlder(to: above, in: ids)
        } else {
            timeline.addAbove { timeline.hold(above, in: ids, session: sessionKey) }
        }
    }

    @ViewBuilder
    private func timelineMessageItem(_ message: ChatMessage,
                                     snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        officialTimelineMessageItem(message, snapshot: snapshot)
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
        if let turn = resolvedTurn {
            flow = snapshot.flow(forTurn: turn, store: store)
        }
        if flow == nil, message.role == .user, resolvedTurn == nil,
           snapshot.lastMessageID == message.id, let live = snapshot.liveFlow(store: store) {
            flow = live
            resolvedTurn = live.timeline.turn
        }
        guard let flow, let turn = resolvedTurn ?? flow.timeline.turn else { return nil }
        let timeline = flow.timeline
        let switchOn = settings.showsWorkProcess(for: backend)
        let folded = settings.foldedReplies(for: backend)
        let mode = settings.workStepsMode(for: backend)
        let rawHeader = OfficialTurnHeaderPresentation.state(for: flow)
        let header: OfficialTurnHeaderState? = rawHeader.map { state in
            guard mode == .verbose else { return state }
            return OfficialTurnHeaderState(title: state.title,
                                           canCollapse: false,
                                           defaultOpen: true,
                                           isFailed: state.isFailed,
                                           isStopped: state.isStopped)
        }
        let choiceKey = "\(sessionKey)|\(turn)"
        let processOpen: Bool = {
            guard switchOn else { return false }
            if mode == .verbose { return true }
            guard let header else { return true }
            if header.canCollapse { return officialTurnChoices[choiceKey] ?? header.defaultOpen }
            return header.defaultOpen
        }()

        // 快照按 turn 预计算的助手行 ID（原来每个可见行都 filter 全量消息）。
        let assistantIDs = snapshot.assistantIDsByTurn[turn] ?? []
        let segments = flow.processSegments(forReplyMessageIDs: assistantIDs)
        let finalReplyID = flow.finalReplyMessageID() ?? assistantIDs.last
        let collapsedCompleted = header != nil && timeline.terminalKind != nil && !processOpen
        let hideNonFinalReplies = collapsedCompleted && (!switchOn || folded == .final)
        let visibleAssistantIDs = assistantIDs.filter {
            hideNonFinalReplies ? $0 == finalReplyID : true
        }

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
            let suffix = isLastVisible && segments.indices.contains(assistantIDs.count)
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
                isUserAnchor: false
            )
        }

        if message.role == .user, assistantIDs.isEmpty {
            let lastUserID = snapshot.lastUserID(forTurn: turn)
            guard lastUserID == message.id else { return nil }
            guard header != nil || timeline.isOpen || flow.hasProcessContent else { return nil }
            let items = segments.first ?? []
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
                isUserAnchor: true
            )
        }
        return nil
    }

    @ViewBuilder
    private func officialTimelineMessageItem(_ message: ChatMessage,
                                             snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        if let context = officialContext(for: message, snapshot: snapshot) {
            if !context.showCore && !context.showHeader && !context.showPrefix
                && !context.showSuffix && !context.showRunningStatus {
                EmptyView()
            } else {
            VStack(alignment: .leading, spacing: HMChatMetrics.clustered) {
                if context.isUserAnchor {
                    if context.showCore { legacyTimelineMessageItem(message, suppressLegacyActivity: true, snapshot: snapshot) }
                    if context.showHeader, let header = context.header {
                        OfficialTurnHeaderView(state: header,
                                               choice: officialChoiceBinding(for: context.turn))
                    }
                    officialFlowSection(context, message: message)
                } else {
                    if context.showHeader, let header = context.header {
                        OfficialTurnHeaderView(state: header,
                                               choice: officialChoiceBinding(for: context.turn))
                    }
                    officialFlowSection(context, message: message)
                    if context.showCore {
                        legacyTimelineMessageItem(message, suppressLegacyActivity: true, snapshot: snapshot)
                    }
                    if context.showSuffix {
                        OfficialFlowItemsView(items: context.suffixItems,
                                              timeline: context.flow.timeline,
                                              backend: store.activityDisplayBackend) { step, turn in
                            Task { await store.loadActivityStepDetail(step, turn: turn) }
                        }
                    }
                    if context.showRunningStatus {
                        OfficialRunningStatusView(startedAt: context.flow.timeline.startedAt ?? store.turnStartedAt)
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
    private func officialFlowSection(_ context: OfficialMessageContext, message: ChatMessage) -> some View {
        if context.showPrefix {
            OfficialFlowItemsView(items: context.prefixItems,
                                  timeline: context.flow.timeline,
                                  backend: store.activityDisplayBackend,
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
        if context.isUserAnchor && context.showRunningStatus {
            OfficialRunningStatusView(startedAt: context.flow.timeline.startedAt ?? store.turnStartedAt)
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
            // 远程富行（工具/思考活动、只读图片、元数据、结构化系统/未知占位）统一复用共享行组件；
            // 按稳定消息 id 保持每行 activityChoice，AppSettings 决定显示与默认折叠。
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
                                })
                .id(message.id)
        } else if message.role != .tool {
            let isLastAssistant = message.role == .assistant && message.id == snapshot.lastAssistantID
            let isStreamingMessage = store.isSending && isLastAssistant && snapshot.lastMessageID == message.id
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
            Group {
                if showActions {
                    MessageBubble(
                        message: message,
                        isStreaming: false,
                        showsCopyAction: true,
                        copied: copiedMessageID == message.id,
                        onCopy: { copyMessageText(message) },
                        onOpenImage: openSessionImage,
                        activityGroup: historyActivity,
                        activityBackend: store.activityDisplayBackend,
                        onLoadOlderSteps: loadOlderSteps,
                        onLoadStepDetail: loadStepDetail
                    )
                } else {
                    MessageBubble(message: message,
                                  isStreaming: isStreamingMessage,
                                  onOpenImage: openSessionImage,
                                  activityGroup: historyActivity,
                                  activityBackend: store.activityDisplayBackend,
                                  onLoadOlderSteps: loadOlderSteps,
                                  onLoadStepDetail: loadStepDetail)
                }
            }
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

    /// 在同一 transaction 里用系统键盘 duration/curve 更新 isKeyboardVisible，
    /// 让统计条收起与 composer 底部间距共用同一条过渡，不与 UIKit 容器动画打架。
    private func applyKeyboardVisibility(_ visible: Bool, note: Notification) {
        let animation = reduceMotion ? nil : HMKeyboardAnimation.animation(from: note)
        withTransaction(Transaction(animation: animation)) {
            isKeyboardVisible = visible
            composerPlaceholderNotice = nil
        }
    }

    private func timelineStatsAndSceneEvents<Base: View>(_ base: Base, proxy: ScrollViewProxy) -> some View {
        return base
            .onChange(of: followBottom) { _, now in
                guard !now else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !isJumpScrolling else { return }
                    if !followBottom, timeline.atEnd { followBottom = true }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { isKeyboardVisible = false }
                handleChatScenePhase(phase, proxy)
            }
    }

    @MainActor
    private func loadOlderPage() async {
        guard !Task.isCancelled, !store.isSending, store.pendingBusySends.isEmpty,
              store.hasMoreHistory, !store.isLoadingOlderHistory else { return }
        _ = await store.loadOlderHistory()
    }

    // MARK: - 远程显式单页翻更早历史（下拉松手 / 顶部按钮；一次一页）

    private func canExplicitlyLoadOlder(in ids: [String]) -> Bool {
        store.usesExplicitOlderHistoryLoading
            && store.isReady
            && store.hasMoreHistory
            && !store.isLoadingOlderHistory
            && (store.olderHistoryError?.isEmpty ?? true)
            // 只有窗口已经顶到已加载历史头部时才允许显式翻页；否则先让上滑展开已加载的更早消息。
            && timeline.window.isAtHead(in: ids, session: sessionKey)
    }

    @ViewBuilder
    private func timelineRemoteOlderEvents<Base: View>(_ base: Base,
                                                       proxy: ScrollViewProxy,
                                                       snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        if store.usesExplicitOlderHistoryLoading {
            base
                .modifier(ChatRemotePullOlderModifier(enabled: canExplicitlyLoadOlder(in: snapshot.ids),
                                                      threshold: 56,
                                                      onArmedChange: { armed in
                                                          if remoteOlderPullArmed != armed {
                                                              remoteOlderPullArmed = armed
                                                          }
                                                      },
                                                      onTrigger: { beginRemoteOlderLoad() }))
                .onDisappear {
                    if remoteOlderPullArmed { remoteOlderPullArmed = false }
                }
        } else {
            base
        }
    }

    /// 远程显式翻页：一次一页。加载完成前先记录内容高度与锚点，加载完成后用一次性内容增长
    /// 补偿把阅读位置保持在原锚点，不调用 scrollTo、不反复采样，不与手指/惯性滚动打架。
    private func beginRemoteOlderLoad() {
        guard store.usesExplicitOlderHistoryLoading,
              store.isReady,
              store.hasMoreHistory,
              !store.isLoadingOlderHistory else { return }
        let anchorID = store.messages.first?.id
        let expectedHeight = timeline.scrollView?.contentSize.height ?? 0
        Task { @MainActor in
            let changed = await store.loadOlderHistory()
            guard !Task.isCancelled, changed, anchorID != nil else { return }
            await Task.yield()
            // 新页插在锚点上方；一次性补偿保持锚点在屏幕上的位置不变。
            timeline.compensateGrowthFrom(expectedHeight) {}
        }
    }

    @MainActor
    private func applyRemoteAnchorScroll(_ anchorID: UUID, proxy: ScrollViewProxy) {
        guard topContentInset > 0 else {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                proxy.scrollTo(anchorID, anchor: .top)
            }
            return
        }
        let inset = topContentInset
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(anchorID, anchor: .top)
        }
        // scrollTo(anchor: .top) 会把目标行贴到 ScrollView 顶部（叠层 header 后面）；
        // 底层 contentOffset 由 SwiftUI 在 transaction 提交阶段写入，因此下一拍再上移 topContentInset，
        // 让目标行顶部落在 header 下方约 12pt，且每次 scrollTo 只扣减一次，避免累计偏移。
        let viewport = timeline
        Task { @MainActor [weak viewport] in
            guard let scroll = viewport?.scrollView else { return }
            scroll.contentOffset.y = max(-scroll.adjustedContentInset.top,
                                         scroll.contentOffset.y - inset)
        }
    }

    // MARK: - 轮次导航目标滚动（稳定消息 UUID → 本地窗口展开/远程窗口聚焦后滚动）

    private func timelineJumpEvents<Base: View>(_ base: Base,
                                                proxy: ScrollViewProxy,
                                                snapshot: ChatTimelineRenderSnapshot<Store>) -> some View {
        return base.task(id: jumpMessageID?.wrappedValue) {
            guard let target = jumpMessageID?.wrappedValue else { return }
            await performJumpScroll(to: target, proxy: proxy, snapshot: snapshot)
        }
    }

    /// 只在主线程执行：本机先把窗口展开到目标行；远程直接聚焦到目标附近的有界窗口，
    /// 不把全部已加载历史铺出来。等 SwiftUI 提交目标窗口后无动画一次性滚到目标。
    @MainActor
    private func performJumpScroll(to target: UUID,
                                   proxy: ScrollViewProxy,
                                   snapshot: ChatTimelineRenderSnapshot<Store>) async {
        jumpScrollToken &+= 1
        let token = jumpScrollToken
        isJumpScrolling = true
        defer {
            if token == jumpScrollToken {
                isJumpScrolling = false
                if !Task.isCancelled, let binding = jumpMessageID, binding.wrappedValue == target {
                    binding.wrappedValue = nil
                }
            }
        }

        followBottom = false
        await Task.yield()
        guard !Task.isCancelled, jumpScrollToken == token else { return }

        // 重试循环内每次重新读 store.messages 重建快照：store 批量发布后目标才出现，
        // 用 task 求值时的旧 snapshot 会找不到目标、focus 用旧 ids，导致跳第一轮失败或锚错。
        var latest = snapshot
        var targetIndex = latest.index(of: target)
        if targetIndex == nil {
            // store 的 @Published 提交与 SwiftUI 体更新可能差一个 runloop，短暂等待稳定 UUID 出现。
            for _ in 0..<6 {
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                guard !Task.isCancelled, jumpScrollToken == token else { return }
                latest = ChatTimelineRenderSnapshot(store: store)
                targetIndex = latest.index(of: target)
                if targetIndex != nil { break }
            }
        }
        guard let targetIndex, latest.ids.indices.contains(targetIndex) else { return }

        if store.usesExplicitOlderHistoryLoading {
            // 远程：聚焦目标附近一段（目标在上沿，后续下滚再逐段展开），而不是铺开全部已加载历史。
            timeline.focus(on: targetIndex, in: latest.ids, session: sessionKey)
        } else {
            timeline.hold(targetIndex, in: latest.ids, session: sessionKey)
        }

        // 等 SwiftUI 提交目标窗口的首轮布局，一次性锚定；不再做多轮高度采样或重复 scrollTo。
        await Task.yield()
        do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
        guard !Task.isCancelled, jumpScrollToken == token else { return }
        applyRemoteAnchorScroll(target, proxy: proxy)
    }

    private var isChatMode: Bool { store.selectedPreset == "chat" }

    /// 空态门控：只有本机能力才显示欢迎/工作区/模式入口；远程（只读或可写）只显示远程空态，不暴露本机入口。
    @ViewBuilder
    private var emptyState: some View {
        if store.capabilities.supportsLocalWorkspaceSetup {
            localWelcomeState
        } else {
            remoteEmptyState
        }
    }

    private var remoteEmptyState: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 20)
            if !store.isReady {
                ProgressView()
                    .controlSize(.regular)
                    .tint(HMColor.accent)
                Text("正在读取远程会话历史…")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
            } else if store.capabilities.canSend {
                HMStateCard(
                    icon: "bubble.left.and.bubble.right",
                    title: "此会话暂无可见历史消息",
                    message: "发一句开始对话；电脑端的回复会实时显示在这里。",
                    tint: HMColor.textSecondary
                )
            } else {
                HMStateCard(
                    icon: "bubble.left.and.bubble.right",
                    title: "此会话暂无可见历史消息",
                    message: "只读模式 · 电脑端产生新的对话后会自动显示在这里。",
                    tint: HMColor.textSecondary
                )
            }
            Spacer(minLength: 20)
        }
        .padding(.horizontal, HMMetrics.pagePadding)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .padding(.top, 30)
        .accessibilityElement(children: .combine)
    }

    /// 本机空态：大标题/引导/工作区胶囊 + Agent|聊天 分段；聊天隐藏模式胶囊并显示说明，Agent 显示真实模式胶囊。
    private var localWelcomeState: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .center, spacing: 14) {
                Text("Harness")
                    .font(.system(size: 44, weight: .bold))
                    .tracking(-2)
                    .foregroundStyle(HMColor.textPrimary)
                Text("今天想做点什么？")
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)

                HStack(spacing: 8) {
                    if !isChatMode {
                        Button {
                            HMHaptics.tap()
                            if let openModePanel = onOpenModePanel {
                                openModePanel()
                            } else {
                                showModeSheet = true
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(currentPresetLabel).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                            }
                            .foregroundStyle(HMColor.textPrimary)
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .modifier(HMGlassCapsuleModifier())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isSending)
                        .accessibilityLabel("切换模式，当前 \(currentPresetLabel)")
                    }

                    Button {
                        HMHaptics.tap()
                        withAnimation(.easeOut(duration: 0.16)) { showWorkspaceCard.toggle() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "folder").font(.system(size: 12, weight: .medium))
                            Text(workspaceTitle).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(HMColor.textPrimary)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .modifier(HMGlassCapsuleModifier())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("当前工作区：\(workspaceTitle)，轻点切换工作区")
                }
                .padding(.top, 6)

                HMSegmentedPicker(
                    options: ChatEmptyStateMode.allCases,
                    selection: Binding(get: { isChatMode ? ChatEmptyStateMode.chat : ChatEmptyStateMode.standard },
                                       set: { mode in
                                           Task { await store.switchPreset(mode.rawValue) }
                                       }),
                    title: { $0.title }
                )
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .accessibilityLabel("工作方式：Agent 或聊天")

                if isChatMode {
                    Text("轻量对话模式：即问即答，适合快速问答与日常交流。")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: 560)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(welcomeSuggestions.indices, id: \.self) { index in
                        let suggestion = welcomeSuggestions[index]
                        Button {
                            applyWelcomeSuggestion(suggestion.prompt)
                        } label: {
                            Text(suggestion.title)
                                .font(.system(size: 14, weight: .regular))
                                .foregroundStyle(HMColor.textPrimary)
                                .padding(.horizontal, 16)
                                .frame(height: 40)
                                .background(HMColor.control.opacity(0.45), in: Capsule())
                                .overlay(Capsule().strokeBorder(HMColor.control, lineWidth: 1))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(HMScaleButtonStyle())
                        .disabled(store.isSending)
                        .accessibilityLabel("建议任务：\(suggestion.title)")
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.top, 28)
            .frame(maxWidth: .infinity)

            if store.selectedModel == nil {
                Text("还没有可用模型，点击下方「选择模型」添加提供商。")
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 12)
                    .padding(.horizontal, 24)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .padding(.bottom, 12)
    }

    private var workspaceTitle: String {
        store.workspaces.first(where: { $0.id == store.workspaceForNewSession })?.title ?? "默认工作区"
    }

    private var currentPresetLabel: String {
        HMPresetDisplay.name(for: store.selectedPreset,
                             officialName: store.agentPresets.first(where: { $0.id == store.selectedPreset })?.name)
    }

    /// 单层玻璃工作区选择卡片：首行添加工作区，分隔线 + 真实 store.workspaces，当前 ✓。
    private var workspaceCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                HMHaptics.tap()
                showWorkspaceCard = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { showAddWorkspace = true }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "folder.badge.plus").font(.system(size: 14, weight: .medium)).frame(width: 20)
                    Text("添加工作区").font(.system(size: 14, weight: .medium))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(HMColor.textPrimary)
                .padding(.horizontal, 16)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("添加工作区")

            HMDivider(leadingInset: 16)
            Text("工作区")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 4)

            if store.workspaces.isEmpty {
                Text("暂无工作区，点上方添加")
                    .font(.system(size: 13))
                    .foregroundStyle(HMColor.textTertiary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
            } else {
                ForEach(store.workspaces) { ws in
                    let active = store.workspaceForNewSession == ws.id
                    Button {
                        guard !store.isSending else { return }
                        HMHaptics.select()
                        showWorkspaceCard = false
                        Task { await store.startNewSession(in: ws) }
                    } label: {
                        HStack(spacing: 10) {
                            Text(ws.title)
                                .font(.system(size: 14, weight: .regular))
                                .foregroundStyle(HMColor.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            if active {
                                Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(HMColor.accent)
                            }
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 42)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isSending)
                    .accessibilityLabel("切换到工作区 \(ws.title)")
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.bottom, 4)
        .frame(maxWidth: 280)
        .modifier(HMGlassContainerModifier(cornerRadius: 20))
        .shadow(color: HMColor.shadow, radius: 12, x: 0, y: 8)
    }

    private var welcomeSuggestions: [(icon: String, title: String, prompt: String)] {
        if store.selectedPreset == "standard" {
            return [
                (icon: "folder.fill", title: "整理工作区", prompt: "帮我看看当前工作区里有哪些文件，并整理出一份结构说明。"),
                (icon: "list.bullet.rectangle", title: "制定分步计划", prompt: "帮我把这个想法拆解成可执行的分步计划："),
                (icon: "doc.text.fill", title: "起草文档", prompt: "帮我起草一份结构清晰、可以直接修改的文档：")
            ]
        }
        return [
            (icon: "lightbulb.fill", title: "解释一个概念", prompt: "用通俗的语言和例子解释一下："),
            (icon: "text.alignleft", title: "润色文字", prompt: "帮我润色下面这段文字，让它更自然、清晰："),
            (icon: "list.bullet", title: "头脑风暴", prompt: "围绕这个主题帮我发散 5 个不同的想法：")
        ]
    }

    private func applyWelcomeSuggestion(_ prompt: String) {
        HMHaptics.select()
        store.setDraftText(prompt, for: draftKey)
        composerFocused = true
    }

    private func errorBanner(_ text: String) -> some View {
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(HMColor.warning)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(HMColor.danger)
                .lineLimit(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                HMHaptics.tap()
                store.dismissError()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭错误提示")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(HMColor.danger.opacity(0.07), in: RoundedRectangle(cornerRadius: HMMetrics.radiusS, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.bottom, 4)
    }

    // MARK: - 输入栏（多行输入 + 附件 / 权限 / 模型 / 发送停止工具栏）

    @ViewBuilder
    private var composer: some View {
        if store.capabilities.canSend {
            writableComposer
        } else {
            remoteReadOnlyBar
        }
    }

    /// 只读后端底栏：不渲染 TextField、附件、发送/停止、模型/权限等任何可写入口。
    private var remoteReadOnlyBar: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "lock.shield")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(HMColor.textSecondary)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text("只读历史 · 来自电脑端会话")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                Text("不支持在此发送、审批或编辑；电脑端继续对话后，这里会自动更新。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(HMColor.hairline, lineWidth: 0.8)
        )
        .padding(.horizontal, 13)
        .padding(.top, 6)
        .padding(.bottom, showsSessionStatsBar ? 0 : (isKeyboardVisible ? 6 : 12))
        .accessibilityElement(children: .combine)
    }

    private var writableComposer: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.capabilities.supportsComposerAttachments, let candidate = screenshotCoordinator.candidate {
                recentScreenshotChip(candidate)
                    .padding(.bottom, 6)
            }
            if store.capabilities.supportsComposerAttachments, !pendingImages.isEmpty {
                attachmentTray
                    .padding(.bottom, 6)
            }
            if store.capabilities.supportsFileAttachments, !pendingFiles.isEmpty {
                fileTray
                    .padding(.bottom, 6)
            }
            if store.capabilities.supportsComposerAttachments, let imageError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(HMColor.warning)
                    Text(imageError)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HMColor.danger)
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 6)
            }

            // 整块输入栏只一层玻璃；外层固定三子视图（输入 / leading / trailing），
            // 控件不按 composerActive 条件增删，聚焦与光标在折叠↔展开间保持稳定。
            VStack(alignment: .leading, spacing: 0) {
                HMComposerMorphLayout(progress: composerActive ? 1 : 0) {
                    ZStack(alignment: .topLeading) {
                        if draft.isEmpty {
                            Text(composerActive
                                 ? composerPlaceholderText
                                 : "发消息")
                                 .font(.system(size: 16 * settings.chatFontScale))
                                 .foregroundStyle(HMColor.textTertiary)
                                .lineLimit(1)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        TextField("", text: draftBinding, axis: .vertical)
                            .lineLimit(1...6)
                            .textFieldStyle(.plain)
                            .font(.system(size: 16 * settings.chatFontScale))
                            .foregroundStyle(HMColor.textPrimary)
                            .tint(HMColor.accent)
                            .disabled(!store.isReady)
                            .focused($composerFocused)
                            .accessibilityLabel("消息输入")
                    }
                    .background(
                        // 折叠态把输入区可点高度扩到 44pt；背景在 TextField 之下，不阻挡点击/光标。
                        Color.clear
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                guard !composerFocused, store.isReady else { return }
                                composerFocused = true
                            }
                    )
                    HStack(spacing: 2) {
                        attachButton
                        modelChip
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 2) {
                        micButton
                        sendOrStopButton
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, composerActive ? 0 : 6)
            .padding(.bottom, 6)
            .modifier(HMGlassContainerModifier(cornerRadius: 28))
            .animation(composerMorphAnimation, value: composerActive)
            .padding(.horizontal, 13)
            // 根视图已忽略 container 底部安全区：有统计条时由统计条紧接并负责底部显式留白；
            // 无统计条且键盘隐藏保留 12pt；键盘可见保留 6pt，不贴死键盘。
            .padding(.bottom, showsSessionStatsBar ? 0 : (isKeyboardVisible ? 6 : 12))
            .padding(.top, 4)
        }
    }

    private var attachmentTray: some View {
        ZStack(alignment: .topLeading) {
            ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(pendingImages) { item in
                    ZStack(alignment: .topTrailing) {
                        Button {
                            HMHaptics.tap()
                            imagePreview.present(data: item.data, name: item.name)
                        } label: {
                            Group {
                                if let image = HMAttachmentThumbnail.image(for: item.data) {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                } else {
                                    Rectangle()
                                        .fill(HMColor.surfaceMuted)
                                        .overlay(
                                            Image(systemName: "photo")
                                                .font(.system(size: 18, weight: .medium))
                                                .foregroundStyle(HMColor.textTertiary)
                                        )
                                }
                            }
                            .frame(width: 68, height: 68)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
                            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(HMScaleButtonStyle())
                        .accessibilityLabel("预览待发送图片 \(item.name)")

                        Button {
                            HMHaptics.tap()
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                                store.removeDraftImage(id: item.id, for: draftKey)
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .heavy))
                                .foregroundStyle(Color.white)
                                .frame(width: 24, height: 24)
                                .background(Color.black.opacity(0.82), in: Circle())
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.7))
                                .contentShape(Circle())
                        }
                        .buttonStyle(HMScaleButtonStyle())
                        .offset(x: 7, y: -7)
                        .accessibilityLabel("移除图片 \(item.name)")
                    }
                    .padding(.top, 7)
                    .padding(.trailing, 7)
                }
            }
            .padding(.horizontal, 4)
            }
            if pendingImages.count > 1 {
                Text("\(pendingImages.count) 张")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .padding(.horizontal, 7)
                    .frame(height: 18)
                    .background(HMColor.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.7))
                    .padding(.leading, 4)
                    .allowsHitTesting(false)
            }
        }
        .frame(height: 80)
    }

    /// 聊天输入区左上角的新截屏提示：点击导入草稿，X 忽略；未点击不读取原图、不上传。
    private func recentScreenshotChip(_ candidate: RecentScreenshotCandidate) -> some View {
        return HStack(spacing: 8) {
            Button {
                HMHaptics.tap()
                addRecentScreenshot()
            } label: {
                HStack(spacing: 8) {
                    Group {
                        if let thumbnail = candidate.thumbnail {
                            Image(uiImage: thumbnail)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Rectangle()
                                .fill(HMColor.surfaceMuted)
                                .overlay(
                                    Image(systemName: "photo")
                                        .font(.system(size: 14))
                                        .foregroundStyle(HMColor.textTertiary)
                                )
                        }
                    }
                    .frame(width: 38, height: 38)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("新截屏")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Text("点按添加到草稿")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(HMColor.accent.opacity(0.35), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("添加最新截屏到草稿")

            Button {
                HMHaptics.tap()
                screenshotCoordinator.ignore()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(HMColor.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(HMColor.fillSoft, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("忽略最新截屏")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var fileTray: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(pendingFiles) { file in
                    HStack(spacing: 6) {
                        Image(systemName: "doc.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(HMColor.accent)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(file.name)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(HMColor.textPrimary)
                                .lineLimit(1)
                            Text(hmFileSizeText(file.byteCount))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(HMColor.textTertiary)
                        }
                        .frame(maxWidth: 160, alignment: .leading)
                        Button {
                            HMHaptics.tap()
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                                store.removeDraftFile(id: file.id, for: draftKey)
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .heavy))
                                .foregroundStyle(HMColor.textSecondary)
                                .frame(width: 20, height: 20)
                                .background(HMColor.fillSoft, in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(HMScaleButtonStyle())
                        .accessibilityLabel("移除文件 \(file.name)")
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(HMColor.fillSoft.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 44)
    }

    private var attachButton: some View {
        Button {
            HMHaptics.tap()
            if store.capabilities.supportsComposerAttachments {
                showAttachmentMenu = true
            } else {
                showComposerPlaceholder("远程附件与命令入口待接入")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 17, weight: .medium))
                .imageScale(.large)
                .foregroundStyle(HMColor.textPrimary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!store.isReady || store.isSending)
        .opacity((!store.isReady || store.isSending) ? 0.4 : 1)
        .accessibilityLabel(attachButtonAccessibilityLabel)
    }

    /// 展开态输入栏占位按能力区分：本机保持原长文案；仅图片能力提示图片；无附件能力保持诚实占位。
    private var composerPlaceholderText: String {
        if store.capabilities.supportsFileAttachments && store.capabilities.supportsLocalFileUpload {
            return "发消息或创建任务，/ 调用指令，@ 文件或对话"
        }
        if store.capabilities.supportsFileAttachments {
            return "发消息、添加图片或文件…"
        }
        if store.capabilities.supportsComposerAttachments {
            return "发消息或添加图片…"
        }
        return "发消息给远程 Agent…"
    }

    private var attachButtonAccessibilityLabel: String {
        if store.capabilities.supportsFileAttachments && store.capabilities.supportsLocalFileUpload {
            return "添加图片、拍照、文件或斜杠命令"
        }
        if store.capabilities.supportsFileAttachments {
            return "添加图片、拍照或文件"
        }
        if store.capabilities.supportsComposerAttachments {
            return "添加图片或拍照"
        }
        return "远程附件与命令入口待接入"
    }

    private var modelChip: some View {
        Button {
            HMHaptics.tap()
            if let openModelPanel = onOpenModelPanel {
                openModelPanel()
            } else {
                toggleModelPanel()
            }
        } label: {
            HStack(spacing: 5) {
                Text(store.selectedModel?.name ?? "选择模型")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let current = store.selectedModel, !current.efforts.isEmpty {
                    let effort = store.selectedEffort ?? current.defaultEffort ?? ""
                    if !effort.isEmpty {
                        Text(effort.uppercased())
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(HMColor.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(HMColor.accentSoft, in: Capsule())
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .frame(height: 44)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.isSending || !composerActive)
        .opacity(composerActive ? (store.isSending ? 0.55 : 1) : 0)
        .offset(y: composerActive ? 0 : 6)
        .blur(radius: composerActive ? 0 : 3)
        .allowsHitTesting(composerActive && !store.isSending)
        .accessibilityHidden(!composerActive)
        .layoutPriority(1)
        .accessibilityLabel("模型：\(store.selectedModel?.name ?? "未选择")，轻点切换模型")
    }

    private var micButton: some View {
        Button {
            HMHaptics.tap()
            showComposerPlaceholder("语音输入暂未接入")
        } label: {
            Image(systemName: "mic")
                .font(.system(size: 17, weight: .medium))
                .imageScale(.large)
                .foregroundStyle(HMColor.textSecondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("语音输入暂未接入")
    }

    private func showComposerPlaceholder(_ text: String) {
        composerPlaceholderNotice = text
        composerPlaceholderToken &+= 1
        let token = composerPlaceholderToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) {
            guard token == composerPlaceholderToken else { return }
            composerPlaceholderNotice = nil
        }
    }

    private var permissionControl: some View {
        Button {
            HMHaptics.tap()
            if let openPermissionPanel = onOpenPermissionPanel {
                openPermissionPanel()
            } else {
                showPermissionPicker = true
            }
        } label: {
            HStack(spacing: 5) {
                HMPermissionGlyph(value: store.currentPermission, size: 24)
                Text(store.currentPermissionDisplayName)
                    .font(.system(size: 12.5, weight: .regular))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
            }
            .foregroundStyle(isDangerPermission ? HMColor.warning : HMColor.textSecondary)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(store.isSending || !store.isReady)
        .opacity(store.isSending || !store.isReady ? 0.55 : 1)
        .accessibilityLabel("Agent 权限：\(store.currentPermissionDisplayName)，轻点切换")
    }

    /// 权限选择 sheet 完全收起后再处理选择：危险权限继续走原有 confirmationDialog 二次确认，其余直接调用原 setPermission。
    private func handlePendingPermissionChoice() {
        guard let option = pendingPermissionChoice else { return }
        pendingPermissionChoice = nil
        if option.value == "danger-full-access" || option.value == "auto" {
            pendingPermission = option
        } else {
            Task { await store.setPermission(option.value) }
        }
    }

    private var pendingBusyStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(pendingForCurrentSession) { item in
                HStack(spacing: 8) {
                    Image(systemName: item.mode == .steer ? "bolt.fill" : "hourglass")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HMColor.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.mode == .steer ? "已请求立即插话 · 等待引擎中断当前回复" : "已排队 · 当前回复结束后发送")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Text(item.previewText)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: item.mode == .steer ? "arrow.down.right" : "clock")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 4)
    }

    private var busyModeChip: some View {
        let mode = effectiveBusyMode
        return Button {
            HMHaptics.select()
            busyModeOverride = mode.opposite
        } label: {
            HStack(spacing: 4) {
                Image(systemName: mode.icon)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(mode.shortTitle)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 8, weight: .bold))
                    .opacity(0.65)
            }
            .foregroundStyle(busyModeOverride == nil ? HMColor.textSecondary : HMColor.accent)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(store.busySendInFlight)
        .opacity(store.busySendInFlight ? 0.5 : 1)
        .accessibilityLabel("本次繁忙发送方式：\(mode.title)")
        .accessibilityHint("当前默认：\(store.busyEnterMode.title)；轻点切换为\(mode.opposite.title)")
    }

    private var stopButton: some View {
        Button {
            HMHaptics.press()
            store.cancelCurrentTurn()
        } label: {
            ZStack {
                Circle()
                    .fill(HMColor.ink)
                    .frame(width: 34, height: 34)
                Image(systemName: "stop.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(HMColor.onInk)
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("停止生成")
    }

    private func sendCircle(enabled: Bool) -> some View {
        return ZStack {
            Circle()
                .fill(HMColor.ink)
                .frame(width: 34, height: 34)
            Image(systemName: "arrow.up")
                .font(.system(size: 17, weight: .medium))
                .imageScale(.medium)
                .foregroundStyle(HMColor.onInk)
        }
        .compositingGroup()
        .opacity(enabled ? 1 : 0.3)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var sendOrStopButton: some View {
        // 仅当确实有草稿可忙发送或忙发送在途时才占用主按钮；否则空闲生成要让位给 Stop。
        if store.isSending && store.capabilities.supportsBusySend && !isRunningCommand
            && (canSendBusy || store.busySendInFlight) {
            if store.busySendInFlight {
                ZStack {
                    Circle()
                        .fill(HMColor.ink)
                        .frame(width: 34, height: 34)
                    ProgressView()
                        .controlSize(.mini)
                        .tint(HMColor.onInk)
                }
                .frame(width: 44, height: 44)
                .accessibilityLabel("正在发送当前草稿")
            } else if canSendBusy {
                Button {
                    sendBusyDraft()
                } label: {
                    sendCircle(enabled: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("以\(effectiveBusyMode.title)方式发送当前草稿")
            } else {
                sendCircle(enabled: false)
                    .accessibilityLabel("当前不可发送")
                    .accessibilityAddTraits(.isButton)
            }
        } else if store.isSending && store.capabilities.canStop {
            stopButton
        } else if isRunningCommand {
            ProgressView()
                .controlSize(.small)
                .tint(HMColor.textSecondary)
                .frame(width: 44, height: 44)
                .accessibilityLabel("正在执行命令")
        } else {
            Button {
                sendDraft()
            } label: {
                sendCircle(enabled: canSend)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("发送")
        }
    }

    private func toggleModelPanel() {
        withAnimation(panelAnimation) { showModelPanel.toggle() }
    }

    private func closeModelPanel() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { showModelPanel = false }
    }

    @MainActor
    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        let key = draftKey
        imageError = nil
        let capacity = max(0, maxDraftImages - store.draftImages(for: key).count)
        guard capacity > 0 else {
            imageError = "每条消息最多附带 \(maxDraftImages) 张图片，请先移除部分图片"
            photoItems = []
            return
        }
        var loaded: [PendingImageAttachment] = []
        for item in items.prefix(capacity) {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let jpeg = ImageAttachmentPreparer.jpeg(from: data, quality: settings.imageSendQuality) else { continue }
            loaded.append(PendingImageAttachment(data: jpeg, mediaType: "image/jpeg", name: "photo-\(store.draftImages(for: key).count + loaded.count + 1).jpg"))
        }
        if items.count > capacity {
            imageError = "每条消息最多附带 \(maxDraftImages) 张图片，已按选择顺序添加前 \(capacity) 张"
        }
        if loaded.isEmpty {
            if imageError == nil { imageError = "无法读取所选图片" }
        } else {
            HMHaptics.select()
        }
        store.appendDraftImages(loaded, for: key)
        photoItems = []
    }

    private func handleCameraImage(_ data: Data) {
        let key = draftKey
        guard store.draftImages(for: key).count < maxDraftImages else {
            imageError = "每条消息最多附带 \(maxDraftImages) 张图片，请先移除部分图片"
            return
        }
        guard let jpeg = ImageAttachmentPreparer.jpeg(from: data, quality: settings.imageSendQuality) else {
            imageError = "无法处理拍摄的照片"
            return
        }
        let name = "camera-\(store.draftImages(for: key).count + 1).jpg"
        store.appendDraftImages(
            [PendingImageAttachment(data: jpeg, mediaType: "image/jpeg", name: name)],
            for: key
        )
        imageError = nil
        HMHaptics.select()
    }

    private func addRecentScreenshot() {
        let key = draftKey
        guard store.draftImages(for: key).count < maxDraftImages else {
            imageError = "每条消息最多附带 \(maxDraftImages) 张图片，请先移除部分图片"
            screenshotCoordinator.ignore()
            return
        }
        screenshotCoordinator.importCandidate { data in
            guard let data else { return }
            guard let jpeg = ImageAttachmentPreparer.jpeg(from: data, quality: settings.imageSendQuality) else {
                imageError = "无法读取最新截屏"
                return
            }
            let name = "screenshot-\(store.draftImages(for: key).count + 1).jpg"
            store.appendDraftImages(
                [PendingImageAttachment(data: jpeg, mediaType: "image/jpeg", name: name)],
                for: key
            )
            imageError = nil
            HMHaptics.select()
        }
    }

    /// 当前会话用 read/文件工具时的工作区根目录：优先会话 cwd，回退默认工作区。
    private func currentWorkspaceRoot() -> URL {
        let fm = FileManager.default
        let fallback = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("harness-mobile/workspace", isDirectory: true)
        guard let sid = store.currentSessionID,
              let cwd = store.sessions.first(where: { $0.id == sid })?.cwd else { return fallback }
        let normalized = ConversationStore.normalizedSessionPath(cwd)
        guard !normalized.isEmpty else { return fallback }
        return URL(fileURLWithPath: normalized, isDirectory: true).resolvingSymlinksInPath()
    }

    /// 把 UIDocumentPicker 返回的副本异步复制到当前工作区 `uploads/`，在草稿中保留相对路径与大小；
    /// 复制成功才加入草稿，失败在 composer 显示清晰中文原因，不乐观添加；大文件不阻塞主线程。
    private func importFiles(from urls: [URL]) {
        guard !urls.isEmpty else { return }
        if !store.capabilities.supportsLocalFileUpload {
            importRemoteFiles(from: urls)
            return
        }
        let key = draftKey
        imageError = nil
        let uploadsDir = currentWorkspaceRoot().appendingPathComponent("uploads", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: uploadsDir, withIntermediateDirectories: true)
        } catch {
            imageError = "无法创建工作区 uploads 目录：\(error.localizedDescription)"
            return
        }
        // 主线程先完成路径安全净化与冲突序号规划；后台闭包只做纯文件复制，不触碰 self 的实例方法。
        var plan: [(source: URL, dest: URL, originalName: String)] = []
        var reserved: Set<String> = []
        for url in urls {
            let originalName = url.lastPathComponent.isEmpty ? "file" : url.lastPathComponent
            let dest = hmUniqueFileURL(for: hmSanitizedFileName(originalName), in: uploadsDir, reserved: reserved)
            reserved.insert(dest.path)
            plan.append((url, dest, originalName))
        }
        let store = self.store
        DispatchQueue.global(qos: .userInitiated).async {
            var imported: [PendingFileAttachment] = []
            var failures: [(name: String, reason: String)] = []
            for item in plan {
                let accessed = item.source.startAccessingSecurityScopedResource()
                defer {
                    if accessed { item.source.stopAccessingSecurityScopedResource() }
                }
                do {
                    try FileManager.default.copyItem(at: item.source, to: item.dest)
                    let size = (try? item.dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    let name = item.dest.lastPathComponent
                    imported.append(PendingFileAttachment(
                        relativePath: "uploads/\(name)",
                        name: name,
                        byteCount: Int64(size)
                    ))
                } catch {
                    failures.append((item.originalName, error.localizedDescription))
                }
            }
            DispatchQueue.main.async {
                if !imported.isEmpty {
                    store.appendDraftFiles(imported, for: key)
                    HMHaptics.select()
                }
                if !failures.isEmpty {
                    let shown = failures.prefix(2).map { "\($0.name)（\($0.reason)）" }.joined(separator: "、")
                    imageError = "以下文件复制失败：\(shown)\(failures.count > 2 ? "等 \(failures.count) 个" : "")"
                }
            }
        }
    }

    /// 远程附件：只把系统选择器给的临时文件复制到 App 自己的暂存目录；发送时再由远程 store
    /// 分片上传到电脑端本会话收件箱，不在手机上伪造工作区路径。
    private func importRemoteFiles(from urls: [URL]) {
        guard !urls.isEmpty else { return }
        let key = draftKey
        imageError = nil
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            imageError = "无法创建附件暂存目录。"
            return
        }
        let outbox = caches.appendingPathComponent("HarnessMobileRemoteOutbox", isDirectory: true)
        do {
            try fm.createDirectory(at: outbox, withIntermediateDirectories: true)
        } catch {
            imageError = "无法创建附件暂存目录：\(error.localizedDescription)"
            return
        }
        var plan: [(source: URL, dest: URL, originalName: String)] = []
        var reserved: Set<String> = []
        for url in urls {
            let originalName = url.lastPathComponent.isEmpty ? "file" : url.lastPathComponent
            let dest = hmUniqueFileURL(for: hmSanitizedFileName(originalName), in: outbox, reserved: reserved)
            reserved.insert(dest.path)
            plan.append((url, dest, originalName))
        }
        let store = self.store
        DispatchQueue.global(qos: .userInitiated).async {
            var imported: [PendingFileAttachment] = []
            var failures: [(name: String, reason: String)] = []
            for item in plan {
                let accessed = item.source.startAccessingSecurityScopedResource()
                defer {
                    if accessed { item.source.stopAccessingSecurityScopedResource() }
                }
                do {
                    try FileManager.default.copyItem(at: item.source, to: item.dest)
                    let size = (try? item.dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    let name = item.dest.lastPathComponent
                    imported.append(PendingFileAttachment(
                        relativePath: "",
                        name: name,
                        byteCount: Int64(size),
                        localFileURL: item.dest
                    ))
                } catch {
                    failures.append((item.originalName, error.localizedDescription))
                }
            }
            DispatchQueue.main.async {
                if !imported.isEmpty {
                    store.appendDraftFiles(imported, for: key)
                    HMHaptics.select()
                }
                if !failures.isEmpty {
                    let shown = failures.prefix(2).map { "\($0.name)（\($0.reason)）" }.joined(separator: "、")
                    imageError = "以下文件处理失败：\(shown)\(failures.count > 2 ? "等 \(failures.count) 个" : "")"
                }
            }
        }
    }

    private func hmSanitizedFileName(_ raw: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "._-")
        var cleaned = raw.components(separatedBy: allowed.inverted).joined(separator: "_")
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "._"))
        if cleaned.isEmpty { cleaned = "file" }
        if cleaned.count > 80 { cleaned = String(cleaned.prefix(80)) }
        return cleaned
    }

    private func hmUniqueFileURL(for name: String, in directory: URL, reserved: Set<String> = []) -> URL {
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        let candidate = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: candidate.path) || reserved.contains(candidate.path) else { return candidate }
        for index in 1...999 {
            let suffix = ext.isEmpty ? "-\(index)" : "-\(index).\(ext)"
            let next = directory.appendingPathComponent(stem + suffix)
            if !FileManager.default.fileExists(atPath: next.path), !reserved.contains(next.path) { return next }
        }
        return directory.appendingPathComponent("\(UUID().uuidString)\(ext.isEmpty ? "" : "." + ext)")
    }

    private func hmFileSizeText(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024.0) }
        return String(format: "%.1f MB", Double(bytes) / (1024.0 * 1024.0))
    }

    /// 在用户正文后附带已复制到工作区的文件相对路径，便于 Agent 用 read / 文件工具读取；仅文件无文本也可发送。
    private func composedPromptText(base: String, files: [PendingFileAttachment]) -> String {
        guard !files.isEmpty else { return base }
        let header = "已上传文件（相对工作区路径，可用 read / 文件工具读取）："
        let lines = files.map { "- \($0.relativePath)（\($0.name)，\(hmFileSizeText($0.byteCount))）" }
        let note = header + "\n" + lines.joined(separator: "\n")
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? note : trimmed + "\n\n" + note
    }

    private func sendDraft() {
        guard canSend else { return }
        let files = pendingFiles
        let rawDraft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let images = pendingImages.map(\.data)
        let text = store.capabilities.supportsLocalFileUpload
            ? composedPromptText(base: draft, files: files)
            : draft
        if let command = matchedSlashCommand(in: rawDraft) {
            guard !isRunningCommand else { return }
            if !files.isEmpty {
                HMHaptics.warning()
                showCommandNotice("斜杠命令暂不支持附带文件，请先移除文件再执行。", isError: true, autoDismiss: false)
                return
            }
            if !images.isEmpty, !command.allowsAttachments {
                HMHaptics.warning()
                showCommandNotice("「/\(command.name)」不支持附带图片，请先移除图片再执行。", isError: true, autoDismiss: false)
                return
            }
            store.clearDraft(for: draftKey)
            imageError = nil
            HMHaptics.tap()
            closeModelPanel()
            isRunningCommand = true
            Task {
                let result = await store.executeSlashCommand(rawDraft, images: images)
                isRunningCommand = false
                presentCommandResult(result, commandName: command.name)
            }
            return
        }
        imageError = nil
        HMHaptics.tap()
        closeModelPanel()
        followBottom = true
        scrollRequest &+= 1
        commandNotice = nil
        // 草稿由 ConversationStore.send 在确认接受后清空；session/prompt 失败时自动还原到原会话草稿。
        store.send(text, images: images, busyMode: nil)
    }

    private func sendBusyDraft() {
        guard canSendBusy else { return }
        let files = pendingFiles
        let images = pendingImages.map(\.data)
        let text = store.capabilities.supportsLocalFileUpload
            ? composedPromptText(base: draft, files: files)
            : draft
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && images.isEmpty && files.isEmpty { return }
        if matchedSlashCommand(in: draft.trimmingCharacters(in: .whitespacesAndNewlines)) != nil {
            HMHaptics.warning()
            showCommandNotice("生成中暂不能执行斜杠命令，请先停止或等当前回复完成后再发送。", isError: true, autoDismiss: false)
            return
        }
        HMHaptics.tap()
        closeModelPanel()
        followBottom = true
        scrollRequest &+= 1
        store.send(text, images: images, busyMode: effectiveBusyMode)
    }

    // MARK: - 斜杠命令面板 / 命令结果反馈

    /// 仅当输入以 `/` 开头且还在输入命令名（尚未输入空格/参数）时返回查询串。
    private var slashQuery: String? {
        guard draft.hasPrefix("/") else { return nil }
        let remainder = draft.dropFirst()
        if remainder.contains(where: { $0 == " " || $0 == "\n" || $0 == "\t" }) { return nil }
        return String(remainder).lowercased()
    }

    private var filteredSlashCommands: [SlashCommandOption] {
        guard let query = slashQuery else { return [] }
        let commands = store.slashCommands
        guard !query.isEmpty else { return commands }
        let prefixMatches = commands.filter { $0.name.lowercased().hasPrefix(query) }
        if !prefixMatches.isEmpty { return prefixMatches }
        return commands.filter {
            $0.name.lowercased().contains(query) || $0.description.lowercased().contains(query)
        }
    }

    private var showsSlashPanel: Bool {
        slashQuery != nil && !store.slashCommands.isEmpty && !store.isSending && !isRunningCommand && store.isReady && !showModelPanel
    }

    private func selectSlashCommand(_ command: SlashCommandOption) {
        HMHaptics.select()
        store.setDraftText("/\(command.name) ", for: draftKey)
    }

    private func insertSlashCommand(_ command: SlashCommandOption) {
        HMHaptics.select()
        store.setDraftText("/\(command.name) ", for: draftKey)
    }

    /// 输入框里的 `/name ...` 是否对应官方 `commands/list` 返回的命令；未知 `/xxx` 仍按普通文本发送给模型。
    private func matchedSlashCommand(in trimmed: String) -> SlashCommandOption? {
        guard trimmed.hasPrefix("/") else { return nil }
        let body = trimmed.dropFirst()
        let name = body.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
            .first.map(String.init)?.lowercased() ?? ""
        guard !name.isEmpty else { return nil }
        return store.slashCommands.first(where: { $0.name.lowercased() == name })
    }

    private func presentCommandResult(_ result: SlashCommandResult, commandName: String) {
        switch result.kind {
        case .success:
            let text = (result.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            HMHaptics.success()
            showCommandNotice(text.isEmpty ? "已执行 /\(commandName)" : text, isError: false, autoDismiss: true)
        case .error:
            let text = (result.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            HMHaptics.error()
            showCommandNotice(text.isEmpty ? "命令 /\(commandName) 执行失败" : text, isError: true, autoDismiss: false)
        case .unknown:
            HMHaptics.warning()
            showCommandNotice("未识别的命令：/\(commandName)。请检查命令名或参数，或重新输入 / 查看可用命令。", isError: true, autoDismiss: false)
        }
    }

    private func showCommandNotice(_ text: String, isError: Bool, autoDismiss: Bool) {
        commandNoticeToken &+= 1
        let token = commandNoticeToken
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            commandNotice = HMChatCommandNotice(text: text, isError: isError)
        }
        if autoDismiss {
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                guard commandNoticeToken == token else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { commandNotice = nil }
            }
        }
    }

    @ViewBuilder
    private func commandNoticeCard(_ notice: HMChatCommandNotice) -> some View {
        let tint = notice.isError ? HMColor.warning : HMColor.accent
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "terminal.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(notice.text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(HMColor.textPrimary)
                .lineSpacing(2)
                .lineLimit(5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                HMHaptics.tap()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { commandNotice = nil }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(HMColor.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(HMColor.fillSoft, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("关闭命令结果")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(tint.opacity(0.25), lineWidth: 0.9)
        )
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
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

    /// 用户主动上翻后浮在消息区右下角的“回到底部”胶囊；生成中附带脉冲点提示仍在输出。
    private func backToBottomButton(_ proxy: ScrollViewProxy) -> some View {
        return Button {
            resumeFollow(proxy)
        } label: {
            HStack(spacing: 5) {
                if store.isSending {
                    HMPulsingDot(color: HMColor.accent)
                }
                Image(systemName: "arrow.down")
                    .font(.system(size: 11, weight: .semibold))
                Text("回到底部")
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(HMColor.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(HMColor.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.6))
            .shadow(color: HMColor.shadow, radius: 6, x: 0, y: 2)
            .contentShape(Capsule())
        }
        .buttonStyle(HMScaleButtonStyle())
        .accessibilityLabel(store.isSending ? "正在生成，回到底部并跟随最新输出" : "回到底部")
    }

    /// 点击“回到底部”：恢复跟随并滚到稳定底部哨兵；不需要多次延迟补滚。
    private func resumeFollow(_ proxy: ScrollViewProxy) {
        HMHaptics.tap()
        followBottom = true
        scrollToBottom(proxy, animated: true)
    }

    /// App 退到后台/回桌面再切回前台时，视口高度、error banner、安全区可能在几帧内变化。
    /// 跟随中则重新贴底；已主动上翻阅读历史则不恢复跟随、不抢位置，
    /// 仅由 `HMChatScrollBoundsBridge` 对越界 offset 做 clamp 保证内容可见。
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

    /// 远程长会话里如果窗口聚焦在历史中段（不贴尾），贴底/跟随最新输出前先切回尾部尾窗，
    /// 否则底部哨兵只是窗口下沿，滚到的是已画行而不是真正的最新消息。
    private func ensureTailWindow() {
        guard store.usesExplicitOlderHistoryLoading else { return }
        guard timeline.window.session == sessionKey, !timeline.window.followsTail else { return }
        guard !store.messages.isEmpty else { return }
        let ids = store.messages.map(\.id.uuidString)
        timeline.resetTail(in: ids, session: sessionKey)
    }

    /// 下一轮布局后滚到稳定底部哨兵（Fish Pocket 同款）；是否应滚由调用方根据 followBottom 决定。
    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool = true) {
        ensureTailWindow()
        Task { @MainActor in
            await Task.yield()
            if animated, !reduceMotion {
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo(chatBottomAnchorID, anchor: .bottom)
                }
            } else {
                proxy.scrollTo(chatBottomAnchorID, anchor: .bottom)
            }
        }
    }
}

// MARK: - 输入区上方目标 / 任务（官方 goal / todos 投影）

struct GoalBarView: View {
    let goal: SessionGoal
    var onOpen: (() -> Void)? = nil

    private var phaseText: String {
        switch goal.phase {
        case "active": return "进行中"
        case "paused": return "已暂停"
        case "blocked": return "已阻塞"
        default: return goal.phase
        }
    }

    private var phaseTint: Color {
        switch goal.phase {
        case "active": return HMColor.accent
        case "blocked": return HMColor.warning
        default: return HMColor.textSecondary
        }
    }

    private var phaseIcon: String {
        switch goal.phase {
        case "active": return "scope"
        case "paused": return "pause.circle.fill"
        case "blocked": return "exclamationmark.triangle.fill"
        default: return "scope"
        }
    }

    var body: some View {
        Button {
            onOpen?()
        } label: {
            HStack(spacing: 10) {
                HMIconTile(systemName: phaseIcon, tint: phaseTint, size: 32, iconSize: 13)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("目标")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(HMColor.textSecondary)
                            .tracking(0.4)
                        Text(phaseText)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(phaseTint)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(phaseTint.opacity(0.12), in: Capsule())
                    }
                    Text(goal.blockedMessage ?? goal.objective)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if onOpen != nil {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .hmCard(radius: 16, fill: HMColor.surface, shadow: false)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .accessibilityLabel("目标：\(goal.blockedMessage ?? goal.objective)，\(phaseText)")
        .accessibilityHint(onOpen != nil ? "轻点管理目标：暂停、恢复、编辑或清除" : "")
    }
}

struct TodoPanelView: View {
    let todos: [SessionTodoItem]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var collapsed = true

    private var doneCount: Int { todos.filter { $0.status == "completed" }.count }
    private var activeCount: Int { todos.filter { $0.status == "in_progress" }.count }
    private var pendingCount: Int { todos.count - doneCount - activeCount }
    private var totalCount: Int { todos.count }
    private var allDone: Bool { totalCount > 0 && doneCount == totalCount }
    private var progress: Double { totalCount > 0 ? Double(doneCount) / Double(totalCount) : 0 }

    private var progressText: String {
        var parts: [String] = []
        if doneCount > 0 { parts.append("\(doneCount)已完成") }
        if activeCount > 0 { parts.append("\(activeCount)进行中") }
        if pendingCount > 0 { parts.append("\(pendingCount)待处理") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                HMHaptics.tap()
                withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86)) {
                    collapsed.toggle()
                }
            } label: {
                HStack(spacing: 9) {
                    progressRing
                    Text("任务")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text("\(doneCount)/\(totalCount)")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HMColor.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(HMColor.fillSoft, in: Capsule())
                    Spacer(minLength: 4)
                    Text(progressText)
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .layoutPriority(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(HMColor.textTertiary)
                        .rotationEffect(.degrees(collapsed ? 0 : 180))
                }
                .padding(.horizontal, 12)
                .frame(height: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("任务，\(progressText)")
            .accessibilityHint(collapsed ? "轻点展开任务清单" : "轻点收起任务清单")

            if !collapsed {
                HMDivider(leadingInset: 12)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(todos.indices, id: \.self) { index in
                        let item = todos[index]
                        HStack(alignment: .top, spacing: 9) {
                            Image(systemName: todoIcon(item.status))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(todoColor(item.status))
                                .frame(width: 18)
                                .padding(.top, 1)
                            Text(item.content)
                                .font(.system(size: 13.5, weight: item.status == "in_progress" ? .semibold : .regular))
                                .strikethrough(item.status == "completed", color: HMColor.textTertiary)
                                .foregroundStyle(item.status == "completed" ? HMColor.textSecondary : HMColor.textPrimary)
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 8)
                        if index < todos.count - 1 {
                            HMDivider(leadingInset: 27)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 5)
                .padding(.bottom, 7)
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    private var progressRing: some View {
        ZStack {
            Circle()
                .stroke(HMColor.hairline, lineWidth: 2.4)
                .frame(width: 20, height: 20)
            Circle()
                .trim(from: 0, to: CGFloat(max(0.001, min(1, progress))))
                .stroke(allDone ? HMColor.success : HMColor.accent, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: 20, height: 20)
            if allDone {
                Image(systemName: "checkmark")
                    .font(.system(size: 7.5, weight: .heavy))
                    .foregroundStyle(HMColor.success)
            } else if activeCount > 0 {
                Circle()
                    .fill(HMColor.accent)
                    .frame(width: 5, height: 5)
            }
        }
    }

    private func todoIcon(_ status: String) -> String {
        switch status {
        case "completed": return "checkmark.circle.fill"
        case "in_progress": return "circle.inset.filled"
        default: return "circle"
        }
    }

    private func todoColor(_ status: String) -> Color {
        switch status {
        case "completed": return HMColor.success
        case "in_progress": return HMColor.accent
        default: return HMColor.textTertiary
        }
    }
}

// MARK: - 会话统计条（官方 sessionStats / tokenUsage / contextPressure）

struct SessionStatsBar: View {
    let stats: SessionStatsSummary
    let usageDetail: UsageDetail
    let onOpen: (StatsDetailSection) -> Void

    struct StatGroup: Identifiable {
        enum Icon {
            case symbol(String)
            case ring(Int)
        }

        let section: StatsDetailSection
        let icon: Icon
        let text: String
        let accessibilityLabel: String
        var id: StatsDetailSection { section }
    }

    /// 官方桌面三组统计：会话速度 / Token 与缓存 / 上下文占用。按模式与数据可用性生成，缺失组与连接符不显示。
    static func groups(for stats: SessionStatsSummary, detail: UsageDetail) -> [StatGroup] {
        var out: [StatGroup] = []

        if detail == .detailed {
            var sessionParts: [String] = []
            var sessionLabels: [String] = []
            var countParts: [String] = []
            if stats.turns > 0 { countParts.append("\(stats.turns) 轮") }
            if stats.steps > 0 { countParts.append("\(stats.steps) 步") }
            if !countParts.isEmpty {
                let counts = countParts.joined(separator: " ")
                sessionParts.append(counts)
                sessionLabels.append("轮次与步数：\(counts)")
            }
            if let speed = stats.tokensPerSecond {
                sessionParts.append("\(speed) tok/s")
                sessionLabels.append("生成速度：\(speed) tok/s")
            }
            if !sessionParts.isEmpty {
                out.append(StatGroup(section: .session,
                                     icon: .symbol("gauge"),
                                     text: sessionParts.joined(separator: " · "),
                                     accessibilityLabel: sessionLabels.joined(separator: "，")))
            }

            var tokenParts: [String] = []
            var tokenLabels: [String] = []
            if stats.totalTokens > 0 {
                let total = HMStatsFormat.compact(stats.totalTokens)
                tokenParts.append("\(total) tok")
                tokenLabels.append("总 Token：\(total) tok")
            }
            if let cache = stats.cacheHitPercent {
                tokenParts.append("缓存命中 \(cache)%")
                tokenLabels.append("缓存命中率：\(cache)%")
            }
            if !tokenParts.isEmpty {
                out.append(StatGroup(section: .tokens,
                                     icon: .symbol("cylinder"),
                                     text: tokenParts.joined(separator: " · "),
                                     accessibilityLabel: tokenLabels.joined(separator: "，")))
            }
        } else {
            if let speed = stats.tokensPerSecond {
                out.append(StatGroup(section: .session,
                                     icon: .symbol("gauge"),
                                     text: "\(speed) tok/s",
                                     accessibilityLabel: "生成速度：\(speed) tok/s"))
            }
            if let cache = stats.cacheHitPercent {
                out.append(StatGroup(section: .tokens,
                                     icon: .symbol("cylinder"),
                                     text: "缓存命中 \(cache)%",
                                     accessibilityLabel: "缓存命中率：\(cache)%"))
            }
        }

        if let context = stats.contextPercent {
            out.append(StatGroup(section: .context,
                                 icon: .ring(context),
                                 text: "\(context)%",
                                 accessibilityLabel: "上下文占用：\(context)%"))
        }
        return out
    }

    @ViewBuilder
    private func groupIcon(_ group: StatGroup) -> some View {
        switch group.icon {
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
                .frame(width: 12, height: 12)
                .accessibilityHidden(true)
        case .ring(let percent):
            let clamped = CGFloat(max(0, min(100, percent))) / 100
            ZStack {
                Circle()
                    .stroke(HMColor.textSecondary.opacity(0.24), lineWidth: 1.6)
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(HMColor.textSecondary, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 12, height: 12)
            .accessibilityHidden(true)
        }
    }

    private func groupLabel(_ group: StatGroup) -> some View {
        return HStack(spacing: 4) {
            groupIcon(group)
            Text(group.text)
                .font(.system(size: 11, weight: .regular).monospacedDigit())
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .allowsTightening(true)
        }
        .padding(.horizontal, 2)
        .frame(height: 30)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    var body: some View {
        let groups = Self.groups(for: stats, detail: usageDetail)
        if !groups.isEmpty {
            HStack(spacing: 10) {
                ForEach(groups) { group in
                    Button {
                        onOpen(group.section)
                    } label: {
                        groupLabel(group)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(group.accessibilityLabel)
                    .accessibilityHint("轻点查看\(group.section.title)明细")
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
    }
}

// MARK: - 可折叠思考 / 工具过程块

// MARK: - 消息：用户气泡 / 助手无气泡正文

struct MessageBubble: View {
    @EnvironmentObject private var settings: AppSettings
    let message: ChatMessage
    var isStreaming: Bool = false
    var showsCopyAction: Bool = false
    var copied: Bool = false
    var onCopy: (() -> Void)? = nil
    var onOpenImage: ((ChatImageAttachment) -> Void)? = nil
    var activityGroup: ConversationActivityGroup? = nil
    var activityBackend: ActivityDisplayBackend = .local
    var onLoadOlderSteps: (() async -> Void)? = nil
    var onLoadStepDetail: ((ConversationActivityStep) -> Void)? = nil
    @State private var activityChoice: Bool? = nil

    private var effectiveUsageDetail: UsageDetail {
        settings.usageDetail(for: activityBackend)
    }

    var body: some View {
        if message.role == .user {
            let row = LocalChatUIMapper.messageRow(message,
                                                   isStreaming: isStreaming,
                                                   showsCopyAction: false,
                                                   copied: false,
                                                   onCopy: nil,
                                                   onOpenImage: onOpenImage)
            VStack(alignment: .leading, spacing: HMChatMetrics.clustered) {
                ConversationRowView(row: .message(row), activityChoice: $activityChoice)
                if let activityGroup, !activityGroup.isEmpty {
                    ConversationActivityGroupView(activity: activityGroup,
                                                  choice: $activityChoice,
                                                  backend: activityBackend,
                                                  timingText: nil,
                                                  onLoadOlderSteps: onLoadOlderSteps,
                                                  onLoadStepDetail: onLoadStepDetail)
                }
            }
            .environmentObject(settings)
        } else {
            assistantMessage
        }
    }

    /// 本机助手正文为无头像全宽内容列：用量页脚、复制按钮都在正文列内，顺序与样式不变。
    private var assistantMessage: some View {
        VStack(alignment: .leading, spacing: HMChatMetrics.clustered) {
            if let activityGroup, !activityGroup.isEmpty {
                ConversationActivityGroupView(activity: activityGroup,
                                              choice: $activityChoice,
                                              backend: activityBackend,
                                              timingText: nil,
                                              onLoadOlderSteps: onLoadOlderSteps,
                                              onLoadStepDetail: onLoadStepDetail)
            }
            if !message.text.isEmpty {
                HMMarkdownText(text: message.text, isStreaming: isStreaming)
            }
            if message.isTurnTail, let footer = message.footer {
                usageFooter(footer)
            }
            if showsCopyAction && !isStreaming {
                messageActionsRow
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func usageFooter(_ footer: TurnUsageFooter) -> some View {
        return HStack(spacing: 5) {
            if footer.totalTokens > 0, effectiveUsageDetail == .detailed {
                Image(systemName: "sum")
                    .font(.system(size: 8.5, weight: .semibold))
                Text("用量 \(HMStatsFormat.compact(footer.totalTokens)) tok")
                Text("·")
            }
            Image(systemName: "clock")
                .font(.system(size: 8.5, weight: .semibold))
            Text(footer.time, style: .time)
        }
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .foregroundStyle(HMColor.textTertiary)
        .padding(.leading, 2)
        .accessibilityElement(children: .combine)
    }

    /// 每轮收口后的最终助手回复才提供「复制」；分叉是整段会话级操作，统一由侧栏原生 contextMenu 提供。
    /// 重新生成/点赞点踩暂未接入（官方移动端 overlay 已禁用 feedback 类插件，且无 regenerate RPC），故不放置假按钮。
    private var messageActionsRow: some View {
        HStack(spacing: 8) {
            Button {
                onCopy?()
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 15, weight: .medium))
                .foregroundStyle(copied ? HMColor.success : HMColor.textSecondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(onCopy == nil)
            .accessibilityLabel(copied ? "已复制回复" : "复制回复")
            Spacer(minLength: 0)
        }
        .padding(.top, 1)
    }
}

// MARK: - 审批弹层

struct ApprovalSheet: View {
    let approval: ApprovalInfo
    let isBusy: Bool
    let errorText: String?
    let onDecision: (Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var commandExpanded = false

    private var factText: String? {
        guard let raw = approval.fact?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw
    }

    private var commandText: String? {
        guard let raw = approval.command?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw
    }

    private var detailText: String? {
        guard let raw = approval.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw
    }

    private var reasonText: String? {
        guard let raw = approval.reason?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw
    }

    /// 后端不同来源可能把同一段路径/命令同时填进 detail、fact、command；只保留一份，避免重复刷屏。
    private var showsDetail: Bool {
        guard let detail = detailText else { return false }
        if detail == factText || detail == commandText { return false }
        if let fact = factText, fact.contains(detail), detail.count < fact.count { return false }
        return true
    }

    private var showsCommand: Bool {
        guard let command = commandText else { return false }
        return command != factText
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(HMColor.warning.opacity(0.14))
                            Image(systemName: "exclamationmark.shield.fill")
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundStyle(HMColor.warning)
                        }
                        .frame(width: 54, height: 54)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("需要你的批准")
                                .font(.system(size: 22, weight: .bold))
                                .foregroundStyle(HMColor.textPrimary)
                            Text("模型请求执行下面的操作，等待你确认。")
                                .font(.system(size: 13))
                                .foregroundStyle(HMColor.textSecondary)
                        }
                        .padding(.top, 2)
                        Spacer(minLength: 0)
                    }

                    VStack(alignment: .leading, spacing: 0) {
                        approvalRow(icon: "wrench.and.screwdriver", title: "操作", value: toolDisplayName(approval.toolName))
                        if let fact = factText {
                            HMDivider(leadingInset: 29)
                            approvalRow(
                                icon: approval.factHighlight ? "exclamationmark.triangle.fill" : "doc.text",
                                title: "请求内容",
                                value: fact,
                                valueColor: approval.factHighlight ? HMColor.warning : HMColor.textPrimary,
                                bold: approval.factHighlight
                            )
                        }
                        if showsCommand, let command = commandText {
                            HMDivider(leadingInset: 29)
                            commandRow(command)
                        }
                        if showsDetail, let detail = detailText {
                            HMDivider(leadingInset: 29)
                            approvalRow(icon: "scope", title: "目标", value: shortenToolPath(detail), mono: true)
                        }
                        if let reason = reasonText, reason != factText {
                            HMDivider(leadingInset: 29)
                            approvalRow(icon: "text.alignleft", title: "说明", value: approvalReasonText(reason))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 3)
                    .hmCard(radius: 18, fill: HMColor.surface, shadow: false)

                    if let errorText, !errorText.isEmpty {
                        quietErrorLine(errorText)
                    }

                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(HMColor.textTertiary)
                            .padding(.top, 1)
                        Text("只允许这一次操作；拒绝后模型不能执行它。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 2)

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { approvalActions }
                        VStack(spacing: 10) { approvalActions }
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 18)
            }
            .navigationTitle("需要你的批准")
            .navigationBarTitleDisplayMode(.inline)
        }
        .hmSolidSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden)
    }

    @ViewBuilder
    private func approvalRow(
        icon: String,
        title: String,
        value: String,
        mono: Bool = false,
        valueColor: Color = HMColor.textPrimary,
        bold: Bool = false
    ) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(bold ? valueColor : HMColor.textTertiary)
                .frame(width: 18)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
                    .tracking(0.4)
                Text(value)
                    .font(mono
                        ? .system(size: 13, weight: bold ? .semibold : .medium, design: .monospaced)
                        : .system(size: 14, weight: bold ? .semibold : .medium))
                    .foregroundStyle(valueColor)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 11)
    }

    private var approvalActions: some View {
        Group {
            approvalActionButton(title: "允许一次", kind: .primary, showsProgress: isBusy) {
                HMHaptics.press()
                onDecision(true)
            }
            approvalActionButton(title: "拒绝", kind: .destructive, showsProgress: false) {
                HMHaptics.tap()
                onDecision(false)
            }
        }
    }

    private enum ApprovalActionKind {
        case primary, destructive
    }

    private func approvalActionButton(
        title: String,
        kind: ApprovalActionKind,
        showsProgress: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(kind == .primary ? HMColor.onInk : HMColor.danger)
                    .opacity(showsProgress ? 0 : 1)
                if showsProgress {
                    ProgressView()
                        .controlSize(.small)
                        .tint(HMColor.onInk)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(
                (kind == .primary ? HMColor.ink : HMColor.danger.opacity(0.09)),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(kind == .primary ? Color.clear : HMColor.danger.opacity(0.35), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .accessibilityLabel(title)
    }

    /// 先给一行摘要；点开后查看完整命令原文（等宽、可选择、滚动）。
    @ViewBuilder
    private func commandRow(_ command: String) -> some View {
        let flattened = command.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: "terminal")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HMColor.textTertiary)
                .frame(width: 18)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 5) {
                Text("命令")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
                    .tracking(0.4)
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                        commandExpanded.toggle()
                    }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(flattened)
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(HMColor.textPrimary)
                            .lineLimit(commandExpanded ? nil : 2)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: commandExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(HMColor.textSecondary)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("命令摘要：\(flattened)")
                .accessibilityValue(commandExpanded ? "已展开" : "已折叠")
                .accessibilityHint(commandExpanded ? "收起命令原文" : "展开查看完整命令")
                if commandExpanded {
                    ScrollView([.horizontal, .vertical]) {
                        Text("\(Text(verbatim: "$ ").foregroundStyle(HMColor.textTertiary))\(Text(verbatim: command))")
                            .font(.system(size: 12, weight: .regular, design: .monospaced))
                            .foregroundStyle(HMColor.textPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: true, vertical: true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 170, alignment: .topLeading)
                    .padding(10)
                    .background(HMColor.codeSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 11)
    }

    @ViewBuilder
    private func quietErrorLine(_ message: String) -> some View {
        Label {
            Text(message)
                .font(.footnote)
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(3)
                .textSelection(.enabled)
        } icon: {
            Image(systemName: "exclamationmark.circle")
                .font(.footnote)
        }
        .foregroundStyle(HMColor.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

func toolDisplayName(_ rawName: String) -> String {
    switch rawName {
    case "read": return "读取文件"
    case "write": return "写入文件"
    case "edit": return "编辑文件"
    case "apply_patch": return "应用补丁"
    case "read_image": return "读取图片"
    case "bash", "pwsh", "shell", "terminal": return "命令"
    case "glob", "grep": return "搜索文件"
    case "web_search", "web_fetch": return "联网搜索"
    case "todo_write", "todo_read": return "整理待办"
    case "ask_user_question": return "询问用户"
    case "subagent", "subagent_fork": return "子代理"
    default: return rawName
    }
}

func shortenToolPath(_ path: String) -> String {
    let normalized = path.replacingOccurrences(of: "\\", with: "/")
    let components = normalized.split(separator: "/").map { String($0) }
    guard components.count > 2 else { return path }
    return components.suffix(2).joined(separator: "/")
}

func approvalReasonText(_ reason: String) -> String {
    let parts = reason.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: true)
    if parts.count == 2, parts[0].contains("escalate sandbox to") {
        let mode = String(parts[0]).replacingOccurrences(of: "escalate sandbox to ", with: "")
        let detail = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
        return "申请一次性「\(mode)」权限：\(detail)"
    }
    return reason
}

// MARK: - 远程提问弹层（ask_user_question / plan-review / approval）

private struct QuestionDraft {
    var selected: [String] = []
    var custom: String = ""
    var skipped: Bool = false
}

private struct QuestionSheet: View {
    let request: PendingQuestionRequest
    let isBusy: Bool
    let errorText: String?
    let onSubmit: ([UserQuestionAnswerItem]) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drafts: [String: QuestionDraft] = [:]

    private var sheetTitle: String {
        switch request.questions.first?.intentKind {
        case "plan-review": return "计划待审"
        case "approval": return "需要授权"
        default: return "等待你的回答"
        }
    }

    private var subtitle: String {
        switch request.questions.first?.intentKind {
        case "plan-review": return "模型提交了执行计划，请审阅后选择或补充说明。"
        case "approval": return "模型需要你的确认才能继续，请选择官方选项。"
        default: return "模型正在等待你的回答，选择选项或直接输入。"
        }
    }

    /// CUA 授权卡：宿主约定自由文本永不授权且 custom 非空等同拒绝，只渲染官方选项。
    private func allowsCustom(_ question: UserQuestionItem) -> Bool {
        question.intentKind != "approval"
    }

    private var canSubmit: Bool {
        !isBusy && !request.questions.isEmpty && request.questions.allSatisfy { isAnswered($0) }
    }

    private func draft(for question: UserQuestionItem) -> QuestionDraft {
        drafts[question.id] ?? QuestionDraft()
    }

    private func setDraft(_ value: QuestionDraft, for question: UserQuestionItem) {
        drafts[question.id] = value
    }

    private func trimmedCustom(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isAnswered(_ question: UserQuestionItem) -> Bool {
        let draft = draft(for: question)
        return draft.skipped || !draft.selected.isEmpty
            || (allowsCustom(question) && !trimmedCustom(draft.custom).isEmpty)
    }

    private func pick(_ option: UserQuestionOption, in question: UserQuestionItem) {
        var next = draft(for: question)
        next.skipped = false
        if question.multiSelect {
            if next.selected.contains(option.label) {
                next.selected.removeAll { $0 == option.label }
            } else {
                next.selected.append(option.label)
            }
        } else {
            next.selected = [option.label]
            next.custom = ""
        }
        setDraft(next, for: question)
    }

    private func customBinding(_ question: UserQuestionItem) -> Binding<String> {
        Binding(
            get: { self.draft(for: question).custom },
            set: { text in
                guard self.allowsCustom(question) else { return }
                var next = self.draft(for: question)
                next.custom = text
                next.skipped = false
                if !question.multiSelect && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    next.selected = []
                }
                self.drafts[question.id] = next
            }
        )
    }

    private func toggleSkip(_ question: UserQuestionItem) {
        var next = draft(for: question)
        next.skipped.toggle()
        if next.skipped {
            next.selected = []
            next.custom = ""
        }
        setDraft(next, for: question)
    }

    private func submit() {
        guard canSubmit else { return }
        HMHaptics.press()
        onSubmit(assembleAnswers())
    }

    private func skipAll() {
        guard !isBusy, !request.questions.isEmpty else { return }
        HMHaptics.tap()
        onSubmit(request.questions.map { UserQuestionAnswerItem(id: $0.id, selected: []) })
    }

    /// 官方口径：跳过 → selected:[]；单选自定义 → selected:[] + custom；
    /// 多选保留 selected + custom；空 custom 不传；推荐后缀在提交时尽量剥离。
    private func assembleAnswers() -> [UserQuestionAnswerItem] {
        request.questions.map { question in
            let current = draft(for: question)
            if current.skipped {
                return UserQuestionAnswerItem(id: question.id, selected: [])
            }
            let custom = allowsCustom(question) ? trimmedCustom(current.custom) : ""
            let selected = current.selected.map { Self.cleanedOptionLabel($0, options: question.options) }
            if !question.multiSelect {
                if !custom.isEmpty {
                    return UserQuestionAnswerItem(id: question.id, selected: [], custom: custom)
                }
                return UserQuestionAnswerItem(id: question.id, selected: selected)
            }
            return UserQuestionAnswerItem(id: question.id, selected: selected, custom: custom.isEmpty ? nil : custom)
        }
    }

    private static func recommendedSuffixLength(_ label: String) -> Int? {
        let lower = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for suffix in ["(推荐)", "（推荐）", "(recommended)", "（recommended）"] {
            if lower.hasSuffix(suffix) { return suffix.count }
        }
        return nil
    }

    private static func displayOptionLabel(_ label: String) -> String {
        guard let length = recommendedSuffixLength(label) else { return label }
        return String(label.trimmingCharacters(in: .whitespacesAndNewlines).dropLast(length))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 仅当剥离后的文案不与同题其它选项原名冲突时才去后缀（如 ["A", "A (推荐)"] 保留原 label）。
    private static func cleanedOptionLabel(_ label: String, options: [UserQuestionOption]) -> String {
        let stripped = displayOptionLabel(label)
        guard stripped != label else { return label }
        if options.contains(where: { $0.label == stripped }) { return label }
        return stripped
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(HMColor.textSecondary)
                        if request.questions.count > 1 {
                            Text("共 \(request.questions.count) 个问题")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(HMColor.textTertiary)
                        }
                    }

                    ForEach(Array(request.questions.enumerated()), id: \.offset) { index, question in
                        questionCard(question, index: index)
                    }

                    if let errorText, !errorText.isEmpty {
                        errorRow(errorText)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 20)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 10) {
                    Button {
                        submit()
                    } label: {
                        HStack(spacing: 8) {
                            if isBusy {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "paperplane.fill")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            Text(isBusy ? "正在提交…" : "提交回答")
                        }
                    }
                    .buttonStyle(HMButtonStyle(kind: .primary, height: 50))
                    .disabled(!canSubmit)

                    Button {
                        skipAll()
                    } label: {
                        Text("跳过全部")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 12)
                .background(HMColor.canvas)
            }
            .navigationTitle(sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
        }
        .hmSolidSheet()
        .presentationDetents([.large])
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.hidden)
        .onChange(of: request.rpcId) { _, _ in drafts.removeAll() }
    }

    @ViewBuilder
    private func questionCard(_ question: UserQuestionItem, index: Int) -> some View {
        let current = draft(for: question)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                if request.questions.count > 1 {
                    Text("\(index + 1)/\(request.questions.count)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(HMColor.textTertiary)
                }
                if let header = question.header, !header.isEmpty {
                    Text(header)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                        toggleSkip(question)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: current.skipped ? "forward.end.fill" : "forward.end")
                            .font(.system(size: 11, weight: .semibold))
                        Text(current.skipped ? "已跳过" : "跳过")
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(current.skipped ? HMColor.warning : HMColor.textSecondary)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .background(HMColor.fillSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .accessibilityLabel(current.skipped ? "取消跳过第\(index + 1)题" : "跳过第\(index + 1)题")
            }

            let localizedPrompt = question.displayQuestion?.trimmingCharacters(in: .whitespacesAndNewlines)
            let prompt = (localizedPrompt?.isEmpty == false ? localizedPrompt : nil) ?? question.question
            Text(prompt)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            if let detail = (question.displayDetail ?? question.detail), !detail.isEmpty {
                detailView(detail, format: question.detailFormat)
            }

            let links = question.links.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if !links.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                        if let url = URL(string: link),
                           let scheme = url.scheme?.lowercased(),
                           scheme == "http" || scheme == "https" {
                            Link(destination: url) {
                                Text(link)
                                    .font(.system(size: 12))
                                    .foregroundStyle(HMColor.accent)
                                    .underline()
                                    .textSelection(.enabled)
                            }
                        } else {
                            Text(link)
                                .font(.system(size: 12))
                                .foregroundStyle(HMColor.textSecondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            }

            if !question.options.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(question.options.enumerated()), id: \.offset) { optionIndex, option in
                        if optionIndex > 0 { HMDivider(leadingInset: 34) }
                        optionRow(option, in: question)
                    }
                }
                .background(HMColor.canvas, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }

            if !current.skipped && allowsCustom(question) {
                let placeholder = question.options.isEmpty
                    ? "输入你的答案"
                    : (question.multiSelect ? "补充你的答案" : "用自己的话回答")
                TextField(placeholder, text: customBinding(question), axis: .vertical)
                    .font(.system(size: 14))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1...5)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .padding(.vertical, 8)
                    .background(HMColor.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .disabled(isBusy)
                    .accessibilityLabel("第\(index + 1)题自定义回答")
            }
        }
        .padding(14)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private func optionRow(_ option: UserQuestionOption, in question: UserQuestionItem) -> some View {
        return Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                pick(option, in: question)
            }
        } label: {
            let selected = draft(for: question).selected.contains(option.label)
            let recommended = Self.recommendedSuffixLength(option.label) != nil
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: selected
                    ? (question.multiSelect ? "checkmark.square.fill" : "checkmark.circle.fill")
                    : (question.multiSelect ? "square" : "circle"))
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(selected ? HMColor.ink : HMColor.textTertiary)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .frame(width: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(Self.displayOptionLabel(option.label))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(HMColor.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        if recommended {
                            Text("推荐")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(HMColor.textSecondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(HMColor.control, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                        Spacer(minLength: 0)
                    }
                    if let description = option.description, !description.isEmpty {
                        Text(description)
                            .font(.system(size: 12))
                            .foregroundStyle(HMColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .background(selected ? HMColor.accentSurface.opacity(0.7) : Color.clear)
        }
        .buttonStyle(.plain)
        .disabled(isBusy || draft(for: question).skipped)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(draft(for: question).selected.contains(option.label) ? .isSelected : [])
    }

    @ViewBuilder
    private func detailView(_ text: String, format: String?) -> some View {
        if format == "code" || format == "diff" {
            ScrollView([.horizontal, .vertical]) {
                Text(text)
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .foregroundStyle(HMColor.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 220, alignment: .topLeading)
            .padding(11)
            .background(HMColor.codeSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            ScrollView {
                HMMarkdownText(text: text, isStreaming: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 280)
            .padding(11)
            .background(HMColor.canvas, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    @ViewBuilder
    private func errorRow(_ message: String) -> some View {
        Label {
            Text(message)
                .font(.footnote)
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(3)
                .textSelection(.enabled)
        } icon: {
            Image(systemName: "exclamationmark.circle")
                .font(.footnote)
        }
        .foregroundStyle(HMColor.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 输入栏折叠 / 展开可动画布局（参考 OpenCode `ComposerLayout`）

/// 三个稳定子视图（输入、leading(+ 与模型 chip)、trailing(mic 与发送/停止)）只改变位置/尺寸，
/// 不替换身份，聚焦与光标在折叠↔展开之间保持一致；mic 永远在 trailing，modelChip 常驻 leading。
/// - collapsed：整体 44pt，文本垂直居中、x≈52，+ 在左、mic + 发送/停止在右；
/// - expanded：inputHeight + topInset(12) + rowGap(8) + 控件行 44，inputY = minY + 12，
///   控件顶 = maxY - 44（文本底↔控件 8pt gap），文本左对齐到 x≈11。
private struct HMComposerMorphLayout: Layout, Animatable {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private static let collapsedHeight: CGFloat = 44
    private static let expandedTopInset: CGFloat = 12
    private static let expandedRowGap: CGFloat = 8
    private static let controlsHeight: CGFloat = 44
    private static let collapsedTextX: CGFloat = 52
    private static let expandedTextX: CGFloat = 11
    private static let expandedRightInset: CGFloat = 4

    private func textWidth(width: CGFloat, trailingWidth: CGFloat, progress p: CGFloat) -> CGFloat {
        let collapsed = width - Self.collapsedTextX - trailingWidth - 8
        let expanded = width - Self.expandedTextX - Self.expandedRightInset
        return max(40, collapsed + (expanded - collapsed) * p)
    }

    private func measuredInputHeight(_ subview: LayoutSubviews.Element, width: CGFloat) -> CGFloat {
        // TextField 实测高度，不设 6*24 硬上限，适配 chatFontScale 与动态大字。
        max(24, subview.sizeThatFits(.init(width: width, height: nil)).height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        let p = min(max(progress, 0), 1)
        let trailingWidth = subviews[2].sizeThatFits(.init(width: nil, height: Self.controlsHeight)).width
        let inputHeight = measuredInputHeight(subviews[0],
                                              width: textWidth(width: width, trailingWidth: trailingWidth, progress: p))
        let collapsed = max(Self.collapsedHeight, inputHeight)
        let expanded = inputHeight + Self.expandedTopInset + Self.expandedRowGap + Self.controlsHeight
        return CGSize(width: width, height: collapsed + (expanded - collapsed) * p)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let p = min(max(progress, 0), 1)
        let width = bounds.width
        let trailingWidth = subviews[2].sizeThatFits(.init(width: nil, height: Self.controlsHeight)).width
        let textX = Self.collapsedTextX + (Self.expandedTextX - Self.collapsedTextX) * p
        let textW = textWidth(width: width, trailingWidth: trailingWidth, progress: p)
        let inputHeight = measuredInputHeight(subviews[0], width: textW)
        let collapsedHeight = max(Self.collapsedHeight, inputHeight)
        let expandedHeight = inputHeight + Self.expandedTopInset + Self.expandedRowGap + Self.controlsHeight
        let totalHeight = collapsedHeight + (expandedHeight - collapsedHeight) * p
        let collapsedInputTop = bounds.minY + (collapsedHeight - inputHeight) / 2
        let expandedInputTop = bounds.minY + Self.expandedTopInset
        let inputTop = collapsedInputTop + (expandedInputTop - collapsedInputTop) * p
        let controlsTop = bounds.minY + totalHeight - Self.controlsHeight
        subviews[0].place(
            at: CGPoint(x: bounds.minX + textX, y: inputTop),
            proposal: .init(width: textW, height: inputHeight)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: controlsTop),
            proposal: .init(width: max(44, width - trailingWidth), height: Self.controlsHeight)
        )
        subviews[2].place(
            at: CGPoint(x: bounds.maxX - trailingWidth, y: controlsTop),
            proposal: .init(width: trailingWidth, height: Self.controlsHeight)
        )
    }
}
