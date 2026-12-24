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

/// 聊天滚动内容顶部在滚动坐标系中的位置（负值表示内容向上滚出视口；用于区分“上翻历史”与短会话回弹/交互式收键盘）。
private struct ChatContentTopPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// 内容自身高度（未加 minHeight 撑满前的真实高度），用于判断是否真的有可上翻的历史内容。
private struct ChatContentHeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private final class ChatScrollMetrics {
    var contentMinY: CGFloat = 0
    var contentHeight: CGFloat = 0
}

/// iOS 18+ `onScrollGeometryChange` 的等价采样，避免依赖会过期的偏好设置度量。
private struct ChatScrollSample: Equatable {
    var visibleTop: CGFloat
    var canScrollBack: Bool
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

/// 区分“用户上翻阅读历史”与“程序化自动贴底”：
/// - iOS 18+：用 `onScrollPhaseChange` 确认用户正在拖拽/惯性滚动，再用 `onScrollGeometryChange`
///   观察 `visibleRect.origin.y` 减小（向更早内容移动）立即暂停跟随；程序化 `scrollTo` 的
///   `.animating`/`.idle` 阶段与正向位移都不会触发，远高于不可靠的 `DragGesture` 并存方案。
/// - iOS 17：回退到纵向占优的 `DragGesture`，并保留短会话橡皮筋/收键盘不过早暂停的阈值。
private struct ChatScrollPauseDetector: ViewModifier {
    let isFollowing: Bool
    let hasScrollableContent: Bool
    let isKeyboardFocused: Bool
    let onUserScrollsUp: () -> Void
    @Environment(\.scenePhase) private var scenePhase

    @State private var userInteracting = false
    @State private var userBacklog: CGFloat = 0
    @State private var canScrollBack = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onChange(of: scenePhase) { _, phase in
                    // 手势可能被后台切换打断而收不到 .idle；回到前台时清零瞬时状态，
                    // 避免旧 userInteracting 在布局变化时误触发暂停跟随。
                    if phase == .active {
                        userInteracting = false
                        userBacklog = 0
                    }
                }
                .onScrollPhaseChange { _, phase in
                    switch phase {
                    case .tracking:
                        userBacklog = 0
                    case .interacting, .decelerating:
                        userInteracting = true
                        // 用户真正开始拖拽/惯性滚动且有可翻看的历史时立即脱离跟随：
                        // 不等待几何增量，避免流式 token 的高频程序化 scrollTo 抢先拉回底部。
                        if isFollowing, canScrollBack {
                            userBacklog = 0
                            onUserScrollsUp()
                        }
                    default:
                        userInteracting = false
                        userBacklog = 0
                    }
                }
                .onScrollGeometryChange(for: ChatScrollSample.self) { geometry in
                    ChatScrollSample(
                        visibleTop: geometry.visibleRect.origin.y,
                        canScrollBack: geometry.contentSize.height > geometry.containerSize.height + 8
                            || geometry.visibleRect.origin.y > 2
                    )
                } action: { oldValue, newValue in
                    canScrollBack = newValue.canScrollBack
                    guard isFollowing, userInteracting, newValue.canScrollBack else { return }
                    let delta = newValue.visibleTop - oldValue.visibleTop
                    // 只累计“向更早内容”的负向位移：流式 token 触发的程序化贴底是正向位移，
                    // 不累计也不清零（避免高频 token 把用户拖拽的累计量冲掉）。
                    if delta < -0.5 {
                        userBacklog += -delta
                        if userBacklog >= 2 {
                            userBacklog = 0
                            onUserScrollsUp()
                        }
                    }
                }
        } else {
            content
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        userInteracting = false
                        userBacklog = 0
                    }
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            guard isFollowing, hasScrollableContent else { return }
                            let dy = value.translation.height
                            let dx = value.translation.width
                            let threshold: CGFloat = isKeyboardFocused ? 18 : 8
                            guard dy > threshold, dy > abs(dx) * 1.15 else { return }
                            onUserScrollsUp()
                        }
                )
        }
    }
}

struct ChatView: View {
    @ObservedObject var store: ChatStore
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var imagePreview = ChatImagePreviewCoordinator()
    @StateObject private var screenshotCoordinator = RecentScreenshotCoordinator()
    @State private var showModelPanel = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showCameraPicker = false
    @State private var showAttachmentMenu = false
    @State private var imageError: String?
    @State private var pendingPermission: PermissionOption?
    /// 本次繁忙发送的临时模式覆盖（默认跟随设置里的 busyEnter；点模式胶囊可切换为相反模式）。
    @State private var busyModeOverride: BusyEnterMode?
    /// 是否跟随最新输出。初次进入 / 发送消息时为 true；用户主动上翻阅读历史后置为 false，不再被流式输出强拉。
    @State private var followBottom = true
    /// 只读滚动度量（引用类型，不触发 SwiftUI 重绘）：记录内容顶部是否已滚出视口，用于区分上翻与短会话回弹。
    @State private var scrollMetrics = ChatScrollMetrics()
    /// 贴底补滚的调度令牌：新的调度或页面消失会让旧的延迟补滚自动作废。
    @State private var settleToken = 0
    /// 非懒加载消息列表的“最早可见消息”锚点。
    /// nil = 跟随底部时只渲染最近 historyWindowSize 条；用户上翻/加载更早后固定在这个锚点上，
    /// 新消息继续追加也不会把正在阅读的更早消息挤出窗口。
    @State private var oldestVisibleID: UUID?
    @State private var copiedMessageID: UUID?
    @State private var copyResetToken = 0
    @State private var commandNotice: HMChatCommandNotice?
    @State private var commandNoticeToken = 0
    @State private var isRunningCommand = false
    @State private var showPresetPicker = false
    @State private var showGoalSheet = false
    @State private var showStatsDetail = false
    @State private var statsDetailSection: StatsDetailSection = .session
    @State private var showPermissionPicker = false
    @State private var pendingPermissionChoice: PermissionOption?
    @FocusState private var composerFocused: Bool

    /// 与官方 dsh-attachment-local 的 maxImagesPerMessage=20 对齐；前端不再写死 4 张。
    private let maxDraftImages = 20

    // 草稿提升到 ChatStore（按会话 id 隔离；视图销毁/切 Tab/切侧栏后仍保留）。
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
        hasDraftContent && !store.isSending && !isRunningCommand && store.isReady && store.selectedModel != nil
    }

    private var canSendBusy: Bool {
        hasDraftContent && store.isSending && !isRunningCommand && store.isReady
            && store.selectedModel != nil && !store.busySendInFlight
    }

    private var effectiveBusyMode: BusyEnterMode {
        busyModeOverride ?? store.busyEnterMode
    }

    private var pendingForCurrentSession: [PendingBusySend] {
        let sid = store.currentSessionID
        return store.pendingBusySends.filter { $0.sessionID == sid }
    }

    private var lastAssistantID: UUID? {
        store.messages.last(where: { $0.role == .assistant })?.id
    }

    private var approvalBinding: Binding<ApprovalInfo?> {
        Binding(
            get: { store.pendingApproval },
            set: { _ in }
        )
    }

    private var panelAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86)
    }

    private var isDangerPermission: Bool {
        store.currentPermission == "danger-full-access" || store.currentPermission == "auto"
    }

    private var composerActive: Bool {
        composerFocused || !draft.isEmpty || !pendingImages.isEmpty || !pendingFiles.isEmpty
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
                composer
                // 统计条回到 composer 正下方（用户确认的底部布局），点开明细弹层能力保留。
                if store.sessionStats.hasVisibleStats {
                    SessionStatsBar(stats: store.sessionStats) { section in
                        HMHaptics.tap()
                        statsDetailSection = section
                        showStatsDetail = true
                    }
                }
            }

            if showModelPanel {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .onTapGesture { closeModelPanel() }
                    .zIndex(1)
                ModelPanelView(store: store) {
                    closeModelPanel()
                }
                .padding(.horizontal, 14)
                .padding(.bottom, floatingPanelBottomPadding)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
                .zIndex(2)
            }
        }
        .tint(HMColor.accent)
        .sheet(item: approvalBinding) { approval in
            ApprovalSheet(approval: approval, isBusy: store.isRespondingApproval) { allow in
                store.respondApproval(allow: allow)
            }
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
                title: "Agent 权限",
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
                },
                onOpenModel: { showModelPanel = true },
                onOpenPermission: store.selectedPreset == "chat" ? nil : { showPermissionPicker = true }
            )
            .environmentObject(settings)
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

    private var floatingPanelBottomPadding: CGFloat {
        // 统计条已回到 composer 正下方；模型面板底部留白需覆盖 composer + 统计条（以及目标/待办条）。
        var padding: CGFloat = store.sessionStats.hasVisibleStats ? 164 : 140
        if store.goal != nil { padding += 52 }
        if !store.todos.isEmpty { padding += 50 }
        return padding
    }

    // MARK: - 消息区域

    private var messagesArea: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                // 注意：这里必须是 VStack（非懒加载），不能用 LazyVStack。
                // LazyVStack 对屏幕外行只做估算高度，长会话中流式新增/不断增高的 assistant 行会让
                // scrollTo(id, anchor: .bottom) 落在尚未布局的估算区域，表现为整屏只剩背景；
                // 手动拖动触发重新布局后内容才回来。VStack 用真实行高定位，配合下方尾窗分段渲染控制行数。
                VStack(alignment: .leading, spacing: 18) {
                    if store.messages.isEmpty && !store.isSending {
                        emptyState
                    }

                    if hiddenEarlierCount > 0 {
                        earlierMessagesButton(proxy)
                            .frame(maxWidth: .infinity)
                    }

                    ForEach(visibleMessages) { message in
                        if message.role != .tool {
                            let isLastAssistant = message.role == .assistant && message.id == lastAssistantID
                            let isStreamingMessage = store.isSending && isLastAssistant
                            let showActions = isLastAssistant && !store.isSending && !message.text.isEmpty
                            if message.role == .assistant,
                               message.id == lastAssistantID,
                               store.turnStartedAt != nil,
                               settings.showsActivityBlock {
                                ActivityBlock(store: store)
                                    .id("activity-\(message.id.uuidString)")
                            }
                            Group {
                                if showActions {
                                    MessageBubble(
                                        message: message,
                                        isStreaming: false,
                                        showsActions: true,
                                        copied: copiedMessageID == message.id,
                                        onCopy: { copyMessageText(message) },
                                        onFork: { forkCurrentConversation() },
                                        onOpenImage: openSessionImage
                                    )
                                } else {
                                    // 普通消息只传稳定的画廊入口闭包，不携带逐帧变化的复制/分叉闭包。
                                    MessageBubble(message: message, isStreaming: isStreamingMessage, onOpenImage: openSessionImage)
                                }
                            }
                            .id(message.id)
                        }
                    }

                    if store.turnStartedAt != nil, store.messages.last?.role != .assistant, settings.showsActivityBlock {
                        ActivityBlock(store: store)
                            .id("activity-live")
                    }
                }
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.top, 12)
                .padding(.bottom, 20)
                .frame(maxWidth: HMMetrics.readableWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
                .background(
                    GeometryReader { geometry in
                        Color.clear
                            .preference(
                                key: ChatContentTopPreferenceKey.self,
                                value: geometry.frame(in: .named("hmChatScroll")).minY
                            )
                            .preference(
                                key: ChatContentHeightPreferenceKey.self,
                                value: geometry.size.height
                            )
                    }
                )
                // 短会话（含仅一条长回复）底部锚定：内容不足一屏时贴在 composer 上方而不是视口顶部；
                // 键盘弹出/收起、统计条出现使 messagesArea 高度变化时，内容随之贴底，不留大块空白。
                // 空会话欢迎页保持顶部对齐；长会话内容高度超过视口时此 minHeight 不产生额外空白。
                .frame(
                    minHeight: max(viewport.size.height, 1),
                    alignment: (store.messages.isEmpty && !store.isSending) ? .top : .bottom
                )
                // 挂在 ScrollView 内容内部，保证桥接 UIView 是底层 UIScrollView 的后代。
                .background(HMChatScrollBoundsBridge())
            }
            .coordinateSpace(name: "hmChatScroll")
            .onPreferenceChange(ChatContentTopPreferenceKey.self) { minY in
                scrollMetrics.contentMinY = minY
            }
            .onPreferenceChange(ChatContentHeightPreferenceKey.self) { height in
                scrollMetrics.contentHeight = height
            }
            .scrollDismissesKeyboard(.interactively)
            .overlay(alignment: .bottomTrailing) {
                // 生成中思考卡片先于消息出现时也应给出“回到底部”胶囊（带脉冲点），
                // 只要用户已脱离跟随且存在消息或正在生成即可点击恢复跟随。
                if !followBottom && (!store.messages.isEmpty || store.isSending || store.turnStartedAt != nil) {
                    backToBottomButton(proxy)
                        .padding(.trailing, 14)
                        .padding(.bottom, 10)
                        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottomTrailing)))
                }
            }
            .modifier(
                ChatScrollPauseDetector(
                    isFollowing: followBottom,
                    hasScrollableContent: (scrollMetrics.contentMinY < -2
                        || scrollMetrics.contentHeight > viewport.size.height + 8)
                        && !store.messages.isEmpty,
                    isKeyboardFocused: composerFocused,
                    onUserScrollsUp: pauseFollowForHistoryReading
                )
            )
            .onAppear {
                // 进入已有会话时，switchSession 在 push 之前已等待 openFollow，snapshot 往往在 ChatView 出现前
                // 就把 messages 填好了，messages.count 的 onChange 不会再触发，页面初始位置因此停在最顶部。
                // 这里出现即无动画定位到底部，并在 push 动画 / 懒加载布局稳定前补几次。
                performInitialScroll(proxy)
                screenshotCoordinator.refresh()
                // 回到同一会话且草稿非空时，尽量恢复输入焦点与光标（切 Tab / 侧栏再回来不丢编辑状态）。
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
                settleToken &+= 1
                if composerFocused || !draft.isEmpty || !pendingImages.isEmpty || !pendingFiles.isEmpty {
                    store.noteDraftFocus(for: draftKey)
                }
            }
            .onChange(of: store.currentSessionID) { _, _ in
                performInitialScroll(proxy)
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
            .onChange(of: store.messages.count) { oldCount, newCount in
                if oldCount == 0 && newCount > 0 {
                    // 空消息区 → 首个快照批量填充：直接跳到底部，不播放从顶部滑到底部的长动画。
                    // 若用户已主动上翻脱离跟随，则不可重置跟随或冻结窗口。
                    if followBottom {
                        oldestVisibleID = nil
                        performInitialScroll(proxy)
                    }
                } else if newCount == 0 {
                    oldestVisibleID = nil
                    followBottom = true
                } else if followBottom {
                    scrollToBottom(proxy, animated: true)
                }
            }
            .onChange(of: store.isSending) { _, sending in
                if sending {
                    followBottom = true
                    oldestVisibleID = nil
                }
                scrollToBottom(proxy, animated: true)
            }
            .onChange(of: store.messages.last?.text) { _ in
                if store.isSending { scrollToBottom(proxy, animated: false) }
            }
            .onChange(of: store.messages.last?.changedFiles) { _ in
                scrollToBottom(proxy, animated: true)
            }
            .onChange(of: store.turnStartedAt) { _ in
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: store.activityItems.count) { _ in
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: store.todos) { _ in
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: store.goal) { _ in
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: composerFocused) { _, focused in
                // 焦点变化早于/伴随键盘动画：布局稳定前多阶段补滚；仅 followBottom 时生效。
                guard followBottom else { return }
                if focused {
                    settleBottom(proxy, delays: [0.05, 0.16, 0.32, 0.55, 0.85])
                } else {
                    settleBottom(proxy, delays: [0.0, 0.05, 0.12, 0.22, 0.35, 0.55, 0.8, 1.05, 1.35])
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                guard followBottom else { return }
                settleBottom(proxy, delays: [0.03, 0.12, 0.26, 0.45, 0.7])
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                guard followBottom else { return }
                settleBottom(proxy, delays: [0.0, 0.08, 0.2, 0.4])
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { _ in
                guard followBottom else { return }
                settleBottom(proxy, delays: [0.04, 0.16, 0.35, 0.6])
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                guard followBottom else { return }
                // 键盘收起：SwiftUI 的键盘动画与安全区回弹需要若干帧；多阶段补滚直到新视口稳定。
                settleBottom(proxy, delays: [0.0, 0.05, 0.12, 0.22, 0.35, 0.55, 0.8, 1.05, 1.35])
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                guard followBottom else { return }
                settleBottom(proxy, delays: [0.0, 0.06, 0.16, 0.3, 0.5, 0.75])
            }
            .onChange(of: store.sessionStats.hasVisibleStats) { _, _ in
                // 统计条出现在 composer 下方会改变消息区高度；短会话由 minHeight 锚定，长会话补滚保持贴底。
                guard followBottom else { return }
                settleBottom(proxy, delays: [0.02, 0.1, 0.25, 0.45])
            }
            .onChange(of: scenePhase) { _, phase in
                handleChatScenePhase(phase, proxy)
            }
        }
        }
    }

    private var emptyState: some View {
            .environmentObject(settings)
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

    private var floatingPanelBottomPadding: CGFloat {
        // 统计条已回到 composer 正下方；模型面板底部留白需覆盖 composer + 统计条（以及目标/待办条）。
        var padding: CGFloat = store.sessionStats.hasVisibleStats ? 164 : 140
        if store.goal != nil { padding += 52 }
        if !store.todos.isEmpty { padding += 50 }
        return padding
    }

    // MARK: - 消息区域

    private var messagesArea: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                // 注意：这里必须是 VStack（非懒加载），不能用 LazyVStack。
                // LazyVStack 对屏幕外行只做估算高度，长会话中流式新增/不断增高的 assistant 行会让
                // scrollTo(id, anchor: .bottom) 落在尚未布局的估算区域，表现为整屏只剩背景；
                // 手动拖动触发重新布局后内容才回来。VStack 用真实行高定位，配合下方尾窗分段渲染控制行数。
                VStack(alignment: .leading, spacing: 18) {
                    if store.messages.isEmpty && !store.isSending {
                        emptyState
                    }

                    if hiddenEarlierCount > 0 {
                        earlierMessagesButton(proxy)
                            .frame(maxWidth: .infinity)
                    }

                    ForEach(visibleMessages) { message in
                        if message.role != .tool {
                            let isLastAssistant = message.role == .assistant && message.id == lastAssistantID
                            let isStreamingMessage = store.isSending && isLastAssistant
                            let showActions = isLastAssistant && !store.isSending && !message.text.isEmpty
                            if message.role == .assistant,
                               message.id == lastAssistantID,
                               store.turnStartedAt != nil,
                               settings.showsActivityBlock {
                                ActivityBlock(store: store)
                                    .id("activity-\(message.id.uuidString)")
                            }
                            Group {
                                if showActions {
                                    MessageBubble(
                                        message: message,
                                        isStreaming: false,
                                        showsActions: true,
                                        copied: copiedMessageID == message.id,
                                        onCopy: { copyMessageText(message) },
                                        onFork: { forkCurrentConversation() },
                                        onOpenImage: openSessionImage
                                    )
                                } else {
                                    // 普通消息只传稳定的画廊入口闭包，不携带逐帧变化的复制/分叉闭包。
                                    MessageBubble(message: message, isStreaming: isStreamingMessage, onOpenImage: openSessionImage)
                                }
                            }
                            .id(message.id)
                        }
                    }

                    if store.turnStartedAt != nil, store.messages.last?.role != .assistant, settings.showsActivityBlock {
                        ActivityBlock(store: store)
                            .id("activity-live")
                    }
                }
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.top, 12)
                .padding(.bottom, 20)
                .frame(maxWidth: HMMetrics.readableWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
                .background(
                    GeometryReader { geometry in
                        Color.clear
                            .preference(
                                key: ChatContentTopPreferenceKey.self,
                                value: geometry.frame(in: .named("hmChatScroll")).minY
                            )
                            .preference(
                                key: ChatContentHeightPreferenceKey.self,
                                value: geometry.size.height
                            )
                    }
                )
                // 短会话（含仅一条长回复）底部锚定：内容不足一屏时贴在 composer 上方而不是视口顶部；
                // 键盘弹出/收起、统计条出现使 messagesArea 高度变化时，内容随之贴底，不留大块空白。
                // 空会话欢迎页保持顶部对齐；长会话内容高度超过视口时此 minHeight 不产生额外空白。
                .frame(
                    minHeight: max(viewport.size.height, 1),
                    alignment: (store.messages.isEmpty && !store.isSending) ? .top : .bottom
                )
                // 挂在 ScrollView 内容内部，保证桥接 UIView 是底层 UIScrollView 的后代。
                .background(HMChatScrollBoundsBridge())
            }
            .coordinateSpace(name: "hmChatScroll")
            .onPreferenceChange(ChatContentTopPreferenceKey.self) { minY in
                scrollMetrics.contentMinY = minY
            }
            .onPreferenceChange(ChatContentHeightPreferenceKey.self) { height in
                scrollMetrics.contentHeight = height
            }
            .scrollDismissesKeyboard(.interactively)
            .overlay(alignment: .bottomTrailing) {
                // 生成中思考卡片先于消息出现时也应给出“回到底部”胶囊（带脉冲点），
                // 只要用户已脱离跟随且存在消息或正在生成即可点击恢复跟随。
                if !followBottom && (!store.messages.isEmpty || store.isSending || store.turnStartedAt != nil) {
                    backToBottomButton(proxy)
                        .padding(.trailing, 14)
                        .padding(.bottom, 10)
                        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottomTrailing)))
                }
            }
            .modifier(
                ChatScrollPauseDetector(
                    isFollowing: followBottom,
                    hasScrollableContent: (scrollMetrics.contentMinY < -2
                        || scrollMetrics.contentHeight > viewport.size.height + 8)
                        && !store.messages.isEmpty,
                    isKeyboardFocused: composerFocused,
                    onUserScrollsUp: pauseFollowForHistoryReading
                )
            )
            .onAppear {
                // 进入已有会话时，switchSession 在 push 之前已等待 openFollow，snapshot 往往在 ChatView 出现前
                // 就把 messages 填好了，messages.count 的 onChange 不会再触发，页面初始位置因此停在最顶部。
                // 这里出现即无动画定位到底部，并在 push 动画 / 懒加载布局稳定前补几次。
                performInitialScroll(proxy)
                screenshotCoordinator.refresh()
                // 回到同一会话且草稿非空时，尽量恢复输入焦点与光标（切 Tab / 侧栏再回来不丢编辑状态）。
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
                settleToken &+= 1
                if composerFocused || !draft.isEmpty || !pendingImages.isEmpty || !pendingFiles.isEmpty {
                    store.noteDraftFocus(for: draftKey)
                }
            }
            .onChange(of: store.currentSessionID) { _, _ in
                performInitialScroll(proxy)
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
            .onChange(of: store.messages.count) { oldCount, newCount in
                if oldCount == 0 && newCount > 0 {
                    // 空消息区 → 首个快照批量填充：直接跳到底部，不播放从顶部滑到底部的长动画。
                    // 若用户已主动上翻脱离跟随，则不可重置跟随或冻结窗口。
                    if followBottom {
                        oldestVisibleID = nil
                        performInitialScroll(proxy)
                    }
                } else if newCount == 0 {
                    oldestVisibleID = nil
                    followBottom = true
                } else if followBottom {
                    scrollToBottom(proxy, animated: true)
                }
            }
            .onChange(of: store.isSending) { _, sending in
                if sending {
                    followBottom = true
                    oldestVisibleID = nil
                }
                scrollToBottom(proxy, animated: true)
            }
            .onChange(of: store.messages.last?.text) { _ in
                if store.isSending { scrollToBottom(proxy, animated: false) }
            }
            .onChange(of: store.messages.last?.changedFiles) { _ in
                scrollToBottom(proxy, animated: true)
            }
            .onChange(of: store.turnStartedAt) { _ in
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: store.activityItems.count) { _ in
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: store.todos) { _ in
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: store.goal) { _ in
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: composerFocused) { _, focused in
                // 焦点变化早于/伴随键盘动画：布局稳定前多阶段补滚；仅 followBottom 时生效。
                guard followBottom else { return }
                if focused {
                    settleBottom(proxy, delays: [0.05, 0.16, 0.32, 0.55, 0.85])
                } else {
                    settleBottom(proxy, delays: [0.0, 0.05, 0.12, 0.22, 0.35, 0.55, 0.8, 1.05, 1.35])
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                guard followBottom else { return }
                settleBottom(proxy, delays: [0.03, 0.12, 0.26, 0.45, 0.7])
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                guard followBottom else { return }
                settleBottom(proxy, delays: [0.0, 0.08, 0.2, 0.4])
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { _ in
                guard followBottom else { return }
                settleBottom(proxy, delays: [0.04, 0.16, 0.35, 0.6])
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                guard followBottom else { return }
                // 键盘收起：SwiftUI 的键盘动画与安全区回弹需要若干帧；多阶段补滚直到新视口稳定。
                settleBottom(proxy, delays: [0.0, 0.05, 0.12, 0.22, 0.35, 0.55, 0.8, 1.05, 1.35])
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                guard followBottom else { return }
                settleBottom(proxy, delays: [0.0, 0.06, 0.16, 0.3, 0.5, 0.75])
            }
            .onChange(of: store.sessionStats.hasVisibleStats) { _, _ in
                // 统计条出现在 composer 下方会改变消息区高度；短会话由 minHeight 锚定，长会话补滚保持贴底。
                guard followBottom else { return }
                settleBottom(proxy, delays: [0.02, 0.1, 0.25, 0.45])
            }
            .onChange(of: scenePhase) { _, phase in
                handleChatScenePhase(phase, proxy)
            }
        }
        }
    }

    /// Fish Main 风格：极简居中字标 + 一句引导 + 轻量工作区/预设/模式胶囊 + 横滑建议任务胶囊。
    private var emptyState: some View {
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
                    Button {
                        HMHaptics.tap()
                        showPresetPicker = true
                        Task { await store.refreshAgentPresets() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "square.stack").font(.system(size: 12, weight: .medium))
                            Text(currentPresetLabel).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(HMColor.textPrimary)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(HMColor.field, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(HMScaleButtonStyle())
                    .disabled(store.isSending)
                    .accessibilityLabel("切换 Agent 预设，当前 \(currentPresetLabel)")

                    HStack(spacing: 5) {
                        Image(systemName: "folder").font(.system(size: 12, weight: .medium))
                        Text(workspaceTitle).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                    }
                    .foregroundStyle(HMColor.textSecondary)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .background(HMColor.field, in: Capsule())
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("当前工作区：\(workspaceTitle)")
                }
                .padding(.top, 6)

                HStack(spacing: 8) {
                    modeCard(preset: "standard", title: "Agent", icon: "sparkles")
                    modeCard(preset: "chat", title: "聊天", icon: "bubble.left")
                }
                .padding(.top, 4)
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
        if let match = store.agentPresets.first(where: { $0.id == store.selectedPreset }) { return match.name }
        switch store.selectedPreset {
        case "standard": return "Agent 模式"
        case "chat": return "聊天模式"
        default: return store.selectedPreset
        }
    }

    @ViewBuilder
    private func modeCard(preset: String, title: String, icon: String) -> some View {
        let active = store.selectedPreset == preset
        Button {
            guard store.selectedPreset != preset else { return }
            HMHaptics.select()
            Task { await store.switchPreset(preset) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                Text(title)
                    .font(.system(size: 14, weight: .medium))
            }
            .foregroundStyle(active ? HMColor.onInk : HMColor.textPrimary)
            .padding(.horizontal, 16)
            .frame(height: 36)
            .background(active ? AnyShapeStyle(HMColor.ink) : AnyShapeStyle(HMColor.control.opacity(0.45)), in: Capsule())
            .overlay(Capsule().strokeBorder(active ? Color.clear : HMColor.control, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(store.isSending)
        .opacity(store.isSending ? 0.55 : 1)
        .accessibilityLabel("\(title)模式\(active ? "，当前" : "")")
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
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(HMColor.danger.opacity(0.07), in: RoundedRectangle(cornerRadius: HMMetrics.radiusS, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.bottom, 4)
    }

    // MARK: - 输入栏（多行输入 + 附件 / 权限 / 模型 / 发送停止工具栏）

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let candidate = screenshotCoordinator.candidate {
                recentScreenshotChip(candidate)
            }
            if !pendingImages.isEmpty {
                attachmentTray
            }
            if !pendingFiles.isEmpty {
                fileTray
            }

            if let imageError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(HMColor.warning)
                    Text(imageError)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HMColor.danger)
                }
                .padding(.horizontal, 4)
            }

            ZStack(alignment: .topLeading) {
                if draft.isEmpty {
                    Text("发消息或创建任务，/ 调用指令，@ 文件或对话")
                        .font(.system(size: 16 * settings.chatFontScale))
                        .foregroundStyle(HMColor.textTertiary)
                        .padding(.horizontal, 4)
                        .padding(.top, 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                TextField("", text: draftBinding, axis: .vertical)
                    .lineLimit(2...6)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16 * settings.chatFontScale))
                    .foregroundStyle(HMColor.textPrimary)
                    .tint(HMColor.accent)
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                    .disabled(!store.isReady)
                    .focused($composerFocused)
                    .accessibilityLabel("消息输入")
            }
            .frame(minHeight: 38, alignment: .topLeading)

            // 模型 / 权限 / 忙碌方式已收进「+」托盘；此处最多一条轻量状态行（见 body 的 pendingBusyStrip / errorBanner）。

            HStack(spacing: 6) {
                attachButton
                Spacer(minLength: 2)

                if store.isSending && hasDraftContent && !isRunningCommand {
                    HMGlassChromeButton(systemName: "arrow.up", label: "以\(effectiveBusyMode.title)方式发送当前草稿") {
                        sendBusyDraft()
                    }
                    stopButton
                } else {
                    HMGlassChromeButton(systemName: "arrow.up", label: "发送消息", isEnabled: canSend) {
                        sendDraft()
                    }
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.82), value: store.isSending)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .modifier(HMGlassContainerModifier())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: composerActive)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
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
        HMGlassChromeButton(systemName: "plus", label: "添加图片、拍照、文件或斜杠命令", isEnabled: store.isReady && !store.isSending) {
            HMHaptics.tap()
            showAttachmentMenu = true
        }
    }

    private var permissionControl: some View {
        Button {
            HMHaptics.tap()
            showPermissionPicker = true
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

    private var modelPill: some View {
        Button {
            HMHaptics.tap()
            toggleModelPanel()
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(store.selectedModel == nil ? HMColor.textTertiary : HMColor.accent)
                    .frame(width: 6, height: 6)
                Text(store.selectedModel?.name ?? "选择模型")
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(HMColor.textPrimary)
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
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(store.isSending)
        .opacity(store.isSending ? 0.55 : 1)
        .layoutPriority(1)
        .accessibilityLabel("模型：\(store.selectedModel?.name ?? "未选择")，点击打开模型面板")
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

    private var stopButton: some View {
        HMGlassChromeButton(systemName: "stop.fill", label: "停止生成") {
            HMHaptics.press()
            store.cancelCurrentTurn()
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

    private var busySendButton: some View {
        Button {
            sendBusyDraft()
        } label: {
            ZStack {
                Circle()
                    .fill(canSendBusy ? HMColor.accent : HMColor.surfaceMuted)
                    .frame(width: 38, height: 38)
                if store.busySendInFlight {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(HMColor.accent)
                } else {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(canSendBusy ? HMColor.onInk : HMColor.textTertiary)
                }
            }
            .overlay(
                Circle()
                    .strokeBorder(canSendBusy || store.busySendInFlight ? Color.clear : HMColor.hairline, lineWidth: 0.8)
                    .frame(width: 38, height: 38)
            )
            .frame(width: 44, height: 44)
            .contentShape(Circle())
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(!canSendBusy)
        .accessibilityLabel("以\(effectiveBusyMode.title)方式发送当前草稿")
    }

    @ViewBuilder
    private var sendOrStopButton: some View {
        if store.isSending {
            stopButton
        } else if isRunningCommand {
            ZStack {
                Circle()
                    .fill(HMColor.surfaceMuted)
                    .frame(width: 38, height: 38)
                ProgressView()
                    .controlSize(.small)
                    .tint(HMColor.textSecondary)
            }
            .overlay(
                Circle()
                    .strokeBorder(HMColor.hairline, lineWidth: 0.8)
                    .frame(width: 38, height: 38)
            )
            .frame(width: 44, height: 44)
            .accessibilityLabel("正在执行命令")
        } else {
            Button {
                sendDraft()
            } label: {
                ZStack {
                    Circle()
                        .fill(canSend ? AnyShapeStyle(HMColor.ink) : AnyShapeStyle(HMColor.surfaceMuted))
                        .frame(width: 38, height: 38)
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(canSend ? HMColor.onInk : HMColor.textTertiary)
                }
                .overlay(
                    Circle()
                        .strokeBorder(canSend ? Color.clear : HMColor.hairline, lineWidth: 0.8)
                        .frame(width: 38, height: 38)
                )
                .contentShape(Circle())
                .frame(width: 44, height: 44)
            }
            .buttonStyle(HMScaleButtonStyle())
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
        let normalized = ChatStore.normalizedSessionPath(cwd)
        guard !normalized.isEmpty else { return fallback }
        return URL(fileURLWithPath: normalized, isDirectory: true).resolvingSymlinksInPath()
    }

    /// 把 UIDocumentPicker 返回的副本异步复制到当前工作区 `uploads/`，在草稿中保留相对路径与大小；
    /// 复制成功才加入草稿，失败在 composer 显示清晰中文原因，不乐观添加；大文件不阻塞主线程。
    private func importFiles(from urls: [URL]) {
        guard !urls.isEmpty else { return }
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
        let text = composedPromptText(base: draft, files: files)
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
        oldestVisibleID = nil
        commandNotice = nil
        // 草稿由 ChatStore.send 在确认接受后清空；session/prompt 失败时自动还原到原会话草稿。
        store.send(text, images: images)
    }

    private func sendBusyDraft() {
        guard canSendBusy else { return }
        let files = pendingFiles
        let images = pendingImages.map(\.data)
        let text = composedPromptText(base: draft, files: files)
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
        oldestVisibleID = nil
        store.send(text, images: images, busyMode: effectiveBusyMode)
    }

    // MARK: - 长会话尾窗分段渲染（VStack 真实行高 + 显式加载更早消息）

    /// 跟随底部时只渲染最近 30 条；用户上翻或加载更早后从 oldestVisibleID 起渲染到最新。
    private var historyWindowSize: Int { 30 }
    private var historyPageSize: Int { 30 }

    private var visibleMessages: [ChatMessage] {
        let all = store.messages
        guard !all.isEmpty else { return [] }
        if let anchor = oldestVisibleID, let index = all.firstIndex(where: { $0.id == anchor }) {
            return Array(all[index...])
        }
        if all.count <= historyWindowSize { return all }
        return Array(all.suffix(historyWindowSize))
    }

    private var hiddenEarlierCount: Int {
        guard let first = visibleMessages.first,
              let index = store.messages.firstIndex(where: { $0.id == first.id }) else { return 0 }
        return index
    }

    @ViewBuilder
    private func earlierMessagesButton(_ proxy: ScrollViewProxy) -> some View {
        let hidden = hiddenEarlierCount
        let step = min(historyPageSize, hidden)
        Button {
            loadEarlierMessages(proxy)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.up.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HMColor.accent)
                Text("显示更早的 \(step) 条消息")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                Text("还有 \(hidden) 条")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .padding(.horizontal, 13)
            .frame(height: 34)
            .background(HMColor.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
            .shadow(color: HMColor.shadow, radius: 8, x: 0, y: 3)
            .contentShape(Capsule())
        }
        .buttonStyle(HMScaleButtonStyle())
        .accessibilityLabel("显示更早的 \(step) 条消息，当前还有 \(hidden) 条更早消息未显示")
    }

    /// 向更早方向扩展窗口，并把原先第一条可见消息锚定在视口顶部，保持阅读位置不跳。
    private func loadEarlierMessages(_ proxy: ScrollViewProxy) {
        let all = store.messages
        guard hiddenEarlierCount > 0,
              let anchor = visibleMessages.first,
              let anchorIndex = all.firstIndex(where: { $0.id == anchor.id }) else { return }
        let newIndex = max(0, anchorIndex - historyPageSize)
        guard newIndex < anchorIndex else { return }
        HMHaptics.tap()
        settleToken &+= 1
        oldestVisibleID = all[newIndex].id
        followBottom = false
        DispatchQueue.main.async {
            proxy.scrollTo(anchor.id, anchor: .top)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            proxy.scrollTo(anchor.id, anchor: .top)
        }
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

    // MARK: - 消息操作（复制 / 分叉）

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

    /// 分叉当前会话（官方 session/fork），成功后切到分支会话；仅非生成中可用。
    private func forkCurrentConversation() {
        guard !store.isSending, let sid = store.currentSessionID else { return }
        HMHaptics.tap()
        Task {
            if let child = await store.forkSession(id: sid) {
                await store.switchSession(child)
            }
        }
    }

    private func scrollTarget() -> AnyHashable? {
        if settings.showsActivityBlock, store.turnStartedAt != nil, store.messages.last?.role != .assistant {
            return AnyHashable("activity-live")
        }
        if let last = store.messages.last { return AnyHashable(last.id) }
        if settings.showsActivityBlock, store.turnStartedAt != nil { return AnyHashable("activity-live") }
        return nil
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

    /// 无动画直接定位到底部，并在布局稳定前补滚若干次。
    /// 覆盖：导航 push 动画、LazyVStack 懒加载行、图片解码、Markdown 代码块 / 文件改动卡片 / 用量尾部的后续高度变化。
    private func performInitialScroll(_ proxy: ScrollViewProxy) {
        followBottom = true
        oldestVisibleID = nil
        if let target = scrollTarget() {
            proxy.scrollTo(target, anchor: .bottom)
        }
        settleBottom(proxy, delays: [0.0, 0.05, 0.16, 0.35, 0.7, 1.25])
    }

    /// 在接下来的若干时间点继续贴底（补滚）。新的调度会让旧调度作废；用户上翻后（followBottom == false）自动停止补滚。
    private func settleBottom(_ proxy: ScrollViewProxy, delays: [Double]) {
        settleToken &+= 1
        let token = settleToken
        for delay in delays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard token == self.settleToken, self.followBottom else { return }
                guard let target = self.scrollTarget() else { return }
                proxy.scrollTo(target, anchor: .bottom)
            }
        }
    }

    /// 点击“回到底部”：恢复跟随并以短动画滑到底部，之后再补滚几次确保停在真正的末尾。
    private func resumeFollow(_ proxy: ScrollViewProxy) {
        HMHaptics.tap()
        followBottom = true
        oldestVisibleID = nil
        if let target = scrollTarget() {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                proxy.scrollTo(target, anchor: .bottom)
            }
        }
        settleBottom(proxy, delays: [0.1, 0.28, 0.55])
    }

    /// 用户上翻阅读历史：立即脱离跟随、作废所有已排队的延迟补滚，并冻结当前可见窗口起点。
    /// 幂等：重复触发不会改写已冻结的锚点。
    private func pauseFollowForHistoryReading() {
        guard followBottom else { return }
        settleToken &+= 1
        followBottom = false
        if oldestVisibleID == nil { oldestVisibleID = visibleMessages.first?.id }
    }

    /// App 退到后台/回桌面再切回前台时，视口高度、error banner、安全区可能在几帧内变化。
    /// 跟随中则重新贴底；已主动上翻阅读历史则不恢复跟随、不抢位置，
    /// 仅由 `HMChatScrollBoundsBridge` 对越界 offset 做 clamp 保证内容可见。
    private func handleChatScenePhase(_ phase: ScenePhase, _ proxy: ScrollViewProxy) {
        switch phase {
        case .background:
            settleToken &+= 1
        case .active:
            settleToken &+= 1
            screenshotCoordinator.refresh()
            guard followBottom else { return }
            if let target = scrollTarget() {
                proxy.scrollTo(target, anchor: .bottom)
            }
            settleBottom(proxy, delays: [0.05, 0.18, 0.4, 0.8, 1.3])
        default:
            break
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        guard followBottom else { return }
        // 等 SwiftUI 完成这一轮布局后再滚动。
        DispatchQueue.main.async {
            guard self.followBottom, let target = self.scrollTarget() else { return }
            if animated {
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo(target, anchor: .bottom)
                }
            } else {
                proxy.scrollTo(target, anchor: .bottom)
            }
        }
        if animated {
            // 动画结束后继续补滚：覆盖用量 / 文件卡片 / 代码块等尾部内容的高度变化。
            settleBottom(proxy, delays: [0.08, 0.24, 0.5])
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
    @EnvironmentObject private var settings: AppSettings
    let stats: SessionStatsSummary
    let onOpen: (StatsDetailSection) -> Void

    private var items: [(icon: String, text: String, section: StatsDetailSection)] {
        var out: [(icon: String, text: String, section: StatsDetailSection)] = []
        let detailed = settings.usageDetail == .detailed
        if stats.turns > 0 || stats.steps > 0 {
            out.append((icon: "arrow.triangle.2.circlepath", text: "\(stats.turns) 轮", section: .session))
            out.append((icon: "list.number", text: "\(stats.steps) 步", section: .session))
        }
        if detailed, let tokensPerSecond = stats.tokensPerSecond {
            out.append((icon: "bolt.fill", text: "\(tokensPerSecond) tok/s", section: .session))
        }
        if stats.totalTokens > 0 {
            out.append((icon: "sum", text: "\(HMStatsFormat.compact(stats.totalTokens)) tok", section: .tokens))
        }
        if detailed, let cacheHitPercent = stats.cacheHitPercent {
            out.append((icon: "square.stack", text: "缓存命中 \(cacheHitPercent)%", section: .tokens))
        }
        if detailed, let contextPercent = stats.contextPercent {
            out.append((icon: "gauge", text: "上下文 \(contextPercent)%", section: .context))
        }
        return out
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items.indices, id: \.self) { index in
                    Button {
                        HMHaptics.tap()
                        onOpen(items[index].section)
                    } label: {
                        HStack(spacing: 4) {
                            Text(items[index].text)
                                .font(.system(size: 11, weight: .regular).monospacedDigit())
                                .foregroundStyle(HMColor.textSecondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 4)
                        .frame(height: 26)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(items[index].text)，轻点查看明细")
                }
                Button {
                    HMHaptics.tap()
                    onOpen(.session)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chart.bar")
                            .font(.system(size: 10, weight: .regular))
                        Text("明细")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(HMColor.accent)
                    .padding(.horizontal, 4)
                    .frame(height: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看会话统计、Token 用量与上下文明细")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 2)
        }
        .padding(.bottom, 2)
    }
}

// MARK: - 可折叠思考 / 工具过程块

struct ActivityBlock: View {
    @ObservedObject var store: ChatStore
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// nil = 遵循设置里的展开方式；非 nil = 用户在本轮内手动展开 / 收起过。
    @State private var userExpanded: Bool?

    /// 只有“完整”模式才展示并可展开详情；“简洁”只保留状态摘要。
    private var canExpand: Bool { settings.allowsActivityExpansion }

    private var effectiveExpanded: Bool {
        guard canExpand else { return false }
        if let userExpanded { return userExpanded }
        switch settings.activityExpansion {
        case .collapsed: return false
        case .auto: return store.isSending
        case .expanded: return true
        }
    }

    private var runningTool: ActivityItem? {
        store.activityItems.last(where: { $0.kind == .tool && $0.status == .running })
    }

    private var reasoningText: String {
        store.activityItems.filter { $0.kind == .reasoning }.map(\.text).joined()
    }

    private var toolItems: [ActivityItem] {
        store.activityItems.filter { $0.kind == .tool }
    }

    private var rankedProcessKeys: [(key: String, count: Int)] {
        var counts: [String: Int] = [:]
        for item in toolItems {
            let key = processKey(for: item.name ?? "")
            counts[key, default: 0] += 1
        }
        return counts.map { (key: $0.key, count: $0.value) }
            .sorted { $0.count == $1.count ? $0.key < $1.key : $0.count > $1.count }
    }

    private func processKey(for name: String) -> String {
        switch name {
        case "read": return "read"
        case "read_image": return "readImage"
        case "glob", "grep": return "search"
        case "write": return "write"
        case "edit", "apply_patch": return "edit"
        case "bash", "pwsh", "shell", "terminal": return "commands"
        case "web_search": return "webSearch"
        case "web_fetch": return "webFetch"
        case "subagent", "subagent_fork": return "subagents"
        case "todo_write", "todo_read": return "plan"
        case "ask_user_question": return "questions"
        default: return "tools"
        }
    }

    private func doneLabel(for key: String) -> String {
        switch key {
        case "read": return "已读取文件"
        case "readImage": return "已读取图片"
        case "search": return "已搜索代码"
        case "write": return "已写入文件"
        case "edit": return "修改了文件"
        case "commands": return "执行了命令"
        case "webSearch": return "已搜索网页"
        case "webFetch": return "已访问网页"
        case "subagents": return "已协调子智能体"
        case "plan": return "更新了计划"
        case "questions": return "向用户提出了问题"
        default: return "已调用工具"
        }
    }

    private var processTitle: String {
        let ranked = rankedProcessKeys
        let labels = ranked.prefix(3).map { doneLabel(for: $0.key) }
        guard let first = labels.first else { return "" }
        if labels.count == 1 { return first }
        let continuation: (String) -> String = { label in
            guard first.hasPrefix("已"), label.hasPrefix("已") else { return label }
            return String(label.dropFirst())
        }
        if labels.count == 2 { return first + "并" + continuation(labels[1]) }
        var title = first + "，" + labels.dropFirst().map(continuation).joined(separator: "，")
        if ranked.count > 3 { title += "等" }
        return title
    }

    private var headline: String {
        if store.isSending {
            if store.pendingApproval != nil { return "等待你的批准，正在思考下一步" }
            if let tool = runningTool, let name = tool.name { return "执行了\(toolDisplayName(name))，正在思考下一步" }
            if !processTitle.isEmpty { return "\(processTitle)，正在思考下一步" }
            return "正在分析请求"
        }
        return store.lastTurnFailed ? "分析未完成" : "已完成分析"
    }

    private func elapsed(at now: Date) -> Double {
        guard let start = store.turnStartedAt else { return 0 }
        let end = store.turnEndedAt ?? (store.isSending ? now : start)
        return max(0, end.timeIntervalSince(start))
    }

    private func durationText(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total >= 60 { return "\(total / 60)分\(total % 60)秒" }
        return "\(total)秒"
    }

    private func statusIcon(_ status: ChatMessage.ToolStatus) -> String {
        switch status {
        case .running: return "ellipsis.circle"
        case .succeeded: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        }
    }

    private func statusColor(_ status: ChatMessage.ToolStatus) -> Color {
        switch status {
        case .running: return HMColor.accent
        case .succeeded: return HMColor.success
        case .failed: return HMColor.warning
        }
    }

    private func statusText(_ status: ChatMessage.ToolStatus) -> String {
        switch status {
        case .running: return "进行中"
        case .succeeded: return "完成"
        case .failed: return "未完成"
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    guard canExpand else { return }
                    HMHaptics.tap()
                    withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.88)) {
                        userExpanded = !effectiveExpanded
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        if store.isSending {
                            HStack(spacing: 9) {
                                Text(headline)
                                    .font(.system(size: 14, weight: .regular))
                                    .foregroundStyle(HMColor.textSecondary)
                                    .lineLimit(1)
                                Spacer(minLength: 6)
                                if canExpand {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(HMColor.textTertiary)
                                        .rotationEffect(.degrees(effectiveExpanded ? 180 : 0))
                                }
                            }
                            HStack(spacing: 7) {
                                HMPulsingDot()
                                Text("深度求索中，用时 \(durationText(elapsed(at: context.date)))…")
                                    .font(.system(size: 13, weight: .regular).monospacedDigit())
                                    .foregroundStyle(HMColor.textSecondary)
                            }
                            .padding(.leading, 0)
                        } else {
                            HStack(spacing: 9) {
                                Text("\(headline) · \(store.lastTurnFailed ? "未完成" : "已完成")，用时 \(durationText(elapsed(at: context.date)))")
                                    .font(.system(size: 14, weight: .regular).monospacedDigit())
                                    .foregroundStyle(HMColor.textSecondary)
                                    .lineLimit(1)
                                Spacer(minLength: 6)
                                if canExpand {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(HMColor.textTertiary)
                                        .rotationEffect(.degrees(effectiveExpanded ? 180 : 0))
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(store.isSending ? headline : "\(headline)，用时 \(durationText(elapsed(at: context.date)))")
                .accessibilityHint(canExpand ? (effectiveExpanded ? "轻点收起过程详情" : "轻点查看思考过程与工具步骤") : "当前为简洁显示，可在设置中调整工作步骤显示")

                if effectiveExpanded {
                    HMDivider(leadingInset: 12)
                    VStack(alignment: .leading, spacing: 10) {
                        if !reasoningText.isEmpty {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 5) {
                                    Image(systemName: "lightbulb")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text("思考过程")
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                .foregroundStyle(HMColor.textSecondary)
                                Text(reasoningText)
                                    .font(.system(size: 13 * settings.chatFontScale))
                                    .foregroundStyle(HMColor.textSecondary)
                                    .lineSpacing(4)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(11)
                            .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        if !toolItems.isEmpty {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(toolItems.indices, id: \.self) { index in
                                    let item = toolItems[index]
                                    HStack(spacing: 8) {
                                        Image(systemName: statusIcon(item.status))
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(statusColor(item.status))
                                            .frame(width: 18)
                                        Text(toolDisplayName(item.name ?? "tool"))
                                            .font(.system(size: 12.5 * settings.chatFontScale, weight: .medium))
                                            .foregroundStyle(HMColor.textPrimary)
                                            .lineLimit(1)
                                        if let detail = item.detail, !detail.isEmpty {
                                            Text(shortenToolPath(detail))
                                                .font(.system(size: 11.5 * settings.chatFontScale, design: .monospaced))
                                                .foregroundStyle(HMColor.textTertiary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                        Spacer(minLength: 4)
                                        Text(statusText(item.status))
                                            .font(.system(size: max(10, 10.5 * settings.chatFontScale), weight: .semibold))
                                            .foregroundStyle(statusColor(item.status))
                                    }
                                    .padding(.vertical, 7)
                                    if index < toolItems.count - 1 {
                                        HMDivider(leadingInset: 26)
                                    }
                                }
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 3)
                            .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        if reasoningText.isEmpty && toolItems.isEmpty {
                            Text("本轮没有额外工具或思考记录")
                                .font(.system(size: 12.5 * settings.chatFontScale))
                                .foregroundStyle(HMColor.textTertiary)
                                .padding(.vertical, 2)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .padding(.bottom, 12)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            // 轻量状态行：去掉大白色卡片与粗描边，仅保留可展开的细分隔与浅色详情区。
            .padding(.vertical, 2)
        }
        .onChange(of: store.turnStartedAt) { _ in userExpanded = nil }
        .onChange(of: settings.activityExpansion) { _ in userExpanded = nil }
    }
}

// MARK: - 消息：用户气泡 / 助手无气泡正文

struct MessageBubble: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let message: ChatMessage
    var isStreaming: Bool = false
    var showsActions: Bool = false
    var copied: Bool = false
    var onCopy: (() -> Void)? = nil
    var onFork: (() -> Void)? = nil
    var onOpenImage: ((ChatImageAttachment) -> Void)? = nil
    /// 多图默认折叠（前 2 张 + "+N"），每条消息独立，点击 +N 展开 / 点"收起"复原。
    @State private var imagesExpanded = false

    private let gridThumbSize: CGFloat = 80
    private let gridSpacing: CGFloat = 6

    private var isUser: Bool { message.role == .user }

    var body: some View {
        if isUser {
            userMessage
        } else {
            assistantMessage
        }
    }

    private var userMessage: some View {
        HStack(alignment: .bottom, spacing: 0) {
            Spacer(minLength: 48)
            VStack(alignment: .leading, spacing: 0) {
                if !message.images.isEmpty {
                    userImagesView
                }
                if !message.text.isEmpty {
                    Text(message.text)
                        .font(.system(size: 16 * settings.chatFontScale))
                        .foregroundStyle(HMColor.ink)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, message.images.isEmpty ? 12 : 8)
                }
            }
            .padding(message.images.isEmpty ? 0 : 6)
            .background(HMColor.surfaceMuted,
                        in: UnevenRoundedRectangle(topLeadingRadius: 22, bottomLeadingRadius: 22, bottomTrailingRadius: 6, topTrailingRadius: 22, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// 用户消息图片区与文字共用同一个浅灰/深灰单色气泡：
    /// 单图完整比例显示；2 张并排；≥3 张默认前 2 张 + "+N" 折叠，展开后 3 列网格 + "收起"按钮。
    @ViewBuilder
    private var userImagesView: some View {
        let images = message.images
        if images.count == 1 {
            singleUserImageCell(images[0])
                .padding(.horizontal, 6)
                .padding(.top, 6)
        } else if images.count == 2 {
            HStack(spacing: 6) {
                ForEach(images) { attachment in userImageCell(attachment, size: 124) }
            }
            .padding(.horizontal, 6)
            .padding(.top, 6)
        } else if !imagesExpanded {
            HStack(spacing: gridSpacing) {
                userImageCell(images[0], size: gridThumbSize)
                userImageCell(images[1], size: gridThumbSize)
                moreImagesTile(count: images.count - 2, size: gridThumbSize)
            }
            .padding(.horizontal, 6)
            .padding(.top, 6)
        } else {
            VStack(alignment: .leading, spacing: gridSpacing) {
                let rows = stride(from: 0, to: images.count, by: 3).map { start in
                    Array(images[start..<min(start + 3, images.count)])
                }
                ForEach(rows.indices, id: \.self) { rowIndex in
                    HStack(spacing: gridSpacing) {
                        ForEach(rows[rowIndex]) { attachment in
                            userImageCell(attachment, size: gridThumbSize)
                        }
                    }
                }
                Button {
                    HMHaptics.tap()
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                        imagesExpanded = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10, weight: .bold))
                        Text("收起")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(HMColor.ink)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(HMColor.fillStrong, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(HMScaleButtonStyle())
                .accessibilityLabel("收起图片")
            }
            .padding(.horizontal, 6)
            .padding(.top, 6)
            .padding(.bottom, 2)
        }
    }

    /// 折叠态的 "+N" 格：以第 3 张降采样缩略图压暗为底，点击展开全部，热区 80×80。
    private func moreImagesTile(count: Int, size: CGFloat) -> some View {
        return Button {
            HMHaptics.tap()
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                imagesExpanded = true
            }
        } label: {
            ZStack {
                if let data = message.images[2].data,
                   let thumb = HMAttachmentThumbnail.image(for: data) {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size, height: size)
                        .overlay(Color.black.opacity(0.58))
                } else {
                    Rectangle().fill(HMColor.fillStrong)
                }
                Text("+\(count)")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Color.white)
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .accessibilityLabel("还有 \(count) 张图片，点按展开全部")
    }

    /// 单张聊天图片（尤其长截图）保持完整宽高比不裁切：按最大 220×320 等比缩放展示，
    /// 点击仍进入整屏 aspect-fit 预览；多图网格保持原方格布局。
    @ViewBuilder
    private func singleUserImageCell(_ attachment: ChatImageAttachment) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if let data = attachment.data,
           let image = HMAttachmentThumbnail.image(for: data, maxPixelSize: 640) {
            Button {
                HMHaptics.tap()
                onOpenImage?(attachment)
            } label: {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 220, maxHeight: 320)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .contentShape(shape)
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("查看已发送图片")
        } else if attachment.failed {
            ZStack {
                shape.fill(HMColor.surfaceMuted)
                VStack(spacing: 4) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                    Text("图片不可用")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                }
            }
            .frame(width: 176, height: 176)
            .overlay(shape.strokeBorder(HMColor.hairline, lineWidth: 0.8))
            .accessibilityLabel("历史图片暂不可用")
        } else {
            ZStack {
                shape.fill(HMColor.surfaceMuted)
                VStack(spacing: 5) {
                    ProgressView().controlSize(.mini).tint(HMColor.textSecondary)
                    Text("图片加载中…")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(HMColor.textTertiary)
                }
            }
            .frame(width: 176, height: 176)
            .overlay(shape.strokeBorder(HMColor.hairline, lineWidth: 0.8))
            .accessibilityLabel("历史图片加载中")
        }
    }

    @ViewBuilder
    private func userImageCell(_ attachment: ChatImageAttachment, size: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if let data = attachment.data, let image = HMAttachmentThumbnail.image(for: data) {
            Button {
                HMHaptics.tap()
                onOpenImage?(attachment)
            } label: {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .contentShape(shape)
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("查看已发送图片")
        } else if attachment.failed {
            ZStack {
                shape.fill(HMColor.surfaceMuted)
                VStack(spacing: 4) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                    Text("图片不可用")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                }
            }
            .frame(width: size, height: size)
            .overlay(shape.strokeBorder(HMColor.hairline, lineWidth: 0.8))
            .accessibilityLabel("历史图片暂不可用")
        } else {
            ZStack {
                shape.fill(HMColor.surfaceMuted)
                VStack(spacing: 5) {
                    ProgressView().controlSize(.mini).tint(HMColor.textSecondary)
                    Text("图片加载中…")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(HMColor.textTertiary)
                }
            }
            .frame(width: size, height: size)
            .overlay(shape.strokeBorder(HMColor.hairline, lineWidth: 0.8))
            .accessibilityLabel("历史图片加载中")
        }
    }

    private var assistantMessage: some View {
        HStack(alignment: .top, spacing: 10) {
            HMAssistantAvatar()
            VStack(alignment: .leading, spacing: 10) {
                if !message.text.isEmpty {
                    HMMarkdownText(text: message.text, isStreaming: isStreaming)
                } else if isStreaming {
                    HMTypingIndicator()
                }
                if !message.changedFiles.isEmpty {
                    ChangedFilesCard(files: message.changedFiles)
                }
                if let footer = message.footer {
                    usageFooter(footer)
                }
                if showsActions && !isStreaming {
                    messageActionsRow
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func usageFooter(_ footer: TurnUsageFooter) -> some View {
        return HStack(spacing: 5) {
            if footer.totalTokens > 0, settings.usageDetail == .detailed {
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

    /// 完成后的回复操作：复制与分叉（均为现有官方能力）。
    /// 重新生成/点赞点踩暂未接入（官方移动端 overlay 已禁用 feedback 类插件，且无 regenerate RPC），故不放置假按钮。
    private var messageActionsRow: some View {
        HStack(spacing: 8) {
            Button {
                onCopy?()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(copied ? "已复制" : "复制")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(copied ? HMColor.success : HMColor.textSecondary)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(HMColor.fillSoft.opacity(0.7), in: Capsule())
                .overlay(Capsule().strokeBorder(copied ? HMColor.success.opacity(0.28) : HMColor.hairline, lineWidth: 0.8))
                .contentShape(Capsule())
            }
            .buttonStyle(HMScaleButtonStyle())
            .disabled(onCopy == nil)
            .accessibilityLabel(copied ? "已复制回复" : "复制回复")

            Button {
                onFork?()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("分叉")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(HMColor.textSecondary)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(HMColor.fillSoft.opacity(0.7), in: Capsule())
                .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
                .contentShape(Capsule())
            }
            .buttonStyle(HMScaleButtonStyle())
            .disabled(onFork == nil)
            .opacity(onFork == nil ? 0.45 : 1)
            .accessibilityLabel("分叉为新会话")

            Spacer(minLength: 0)
        }
        .padding(.top, 1)
    }
}

struct HMAssistantAvatar: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(HMColor.brand)
                .frame(width: 26, height: 26)
            Image(systemName: "sparkles")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(HMColor.brandOn)
        }
        .padding(.top, 1)
        .accessibilityHidden(true)
    }
}

struct ChangedFilesCard: View {
    let files: [TurnChangedFile]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    private let collapsedLimit = 4

    private var addedTotal: Int { files.compactMap(\.added).reduce(0, +) }
    private var removedTotal: Int { files.compactMap(\.removed).reduce(0, +) }
    private var hasCounts: Bool { files.contains { $0.added != nil || $0.removed != nil } }
    private var visibleFiles: [TurnChangedFile] {
        if expanded || files.count <= collapsedLimit { return files }
        return Array(files.prefix(collapsedLimit))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("改动了 \(files.count) 个文件")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(HMColor.textPrimary)
                if hasCounts {
                    HStack(spacing: 5) {
                        Text("+\(addedTotal)").foregroundStyle(HMColor.success)
                        Text("−\(removedTotal)").foregroundStyle(HMColor.danger)
                    }
                    .font(.system(size: 13, weight: .regular, design: .monospaced))
                }
                Spacer(minLength: 8)
                if files.count > collapsedLimit {
                    Button {
                        HMHaptics.tap()
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 3) {
                            Text(expanded ? "收起" : "全部")
                                .font(.system(size: 11, weight: .semibold))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                                .rotationEffect(.degrees(expanded ? 180 : 0))
                        }
                        .foregroundStyle(HMColor.textSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(HMColor.fillSoft, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(HMScaleButtonStyle())
                    .accessibilityLabel(expanded ? "收起文件列表" : "展开全部 \(files.count) 个文件")
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 44)

            HMDivider()

            VStack(alignment: .leading, spacing: 0) {
                ForEach(visibleFiles.indices, id: \.self) { index in
                    let file = visibleFiles[index]
                    HStack(spacing: 8) {
                        Image(systemName: "doc")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(HMColor.textTertiary)
                            .frame(width: 16)
                        Text(file.path)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        if let added = file.added, added > 0 {
                            Text("+\(added)")
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HMColor.success)
                        }
                        if let removed = file.removed, removed > 0 {
                            Text("-\(removed)")
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HMColor.danger)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    if index < visibleFiles.count - 1 {
                        HMDivider(leadingInset: 36)
                    }
                }
            }
            .padding(.vertical, 3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .hmCard(radius: 22, fill: HMColor.surface, shadow: false)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - 审批弹层

struct ApprovalSheet: View {
    let approval: ApprovalInfo
    let isBusy: Bool
    let onDecision: (Bool) -> Void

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
                        if let detail = approval.detail, !detail.isEmpty {
                            HMDivider(leadingInset: 29)
                            approvalRow(icon: "scope", title: "目标", value: shortenToolPath(detail), mono: true)
                        }
                        if let reason = approval.reason, !reason.isEmpty {
                            HMDivider(leadingInset: 29)
                            approvalRow(icon: "text.alignleft", title: "说明", value: approvalReasonText(reason))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 3)
                    .hmCard(radius: 18, fill: HMColor.surface, shadow: false)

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

                    VStack(spacing: 10) {
                        Button {
                            HMHaptics.press()
                            onDecision(true)
                        } label: {
                            HStack(spacing: 8) {
                                if isBusy {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 13, weight: .bold))
                                }
                                Text("允许一次")
                            }
                        }
                        .buttonStyle(HMButtonStyle(kind: .primary, height: 50))
                        .disabled(isBusy)

                        Button(role: .destructive) {
                            HMHaptics.tap()
                            onDecision(false)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 12, weight: .bold))
                                Text("拒绝")
                            }
                        }
                        .buttonStyle(HMButtonStyle(kind: .destructive, height: 50))
                        .disabled(isBusy)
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
    private func approvalRow(icon: String, title: String, value: String, mono: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HMColor.textTertiary)
                .frame(width: 18)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
                    .tracking(0.4)
                Text(value)
                    .font(mono ? .system(size: 13, weight: .medium, design: .monospaced) : .system(size: 14, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 11)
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
