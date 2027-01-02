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

/// composer 权限选择 sheet 的真实数据通道：本机 nil 走 store 默认；远程注入真实档位/选项与加载态。
struct HMPermissionPanelInfo {
    let value: String
    let name: String
    let options: [PermissionOption]
    let loaded: Bool
    let errorMessage: String?
    /// 远程权限正在读取（冷启动 gate 放行后的 /permission 加载在途）：空态显示进行态而非死文本。
    var isLoading: Bool = false
    /// 远程权限读取失败/被门控跳过的真实原因（不是切换失败错误）：空态展示真实原因。
    var loadErrorMessage: String? = nil
}

struct ChatView<Store: ConversationStoreProtocol>: View {
    @ObservedObject var store: Store
    /// 模式选择统一走 `HMPresetPicker`：本机会话页由宿主回调弹出，nil 时（远程草稿/独立 ChatView）走内置底部 sheet。
    var onOpenModePanel: (() -> Void)? = nil
    var onOpenModelPanel: (() -> Void)? = nil
    /// 欢迎页工作区选择卡的「添加工作区」回调；nil 时本机回退 AddWorkspaceView sheet。
    var onOpenAddWorkspace: (() -> Void)? = nil
    /// 权限 chip / 选择 sheet 的真实显示数据（远程注入真实档位/选项/加载态；本机 nil 走 store 默认）。
    var permissionInfoProvider: (() -> HMPermissionPanelInfo?)? = nil
    /// 统一顶部 HMNotice 通道：composer 内联提示（语音/未接入入口）不再另起一套底部提示。
    var onShowNotice: ((String, HMNotice.Tone) -> Void)? = nil
    /// 顶部叠层 header 高度（约 56pt）；只加在滚动内容顶部，内容仍可滚到 header 后方，不把 header 放进 ScrollView。
    var topContentInset: CGFloat = 0
    /// 轮次导航等外部跳转请求：目标消息稳定 UUID；本地窗口/滚动完成后清回 nil。
    var jumpMessageID: Binding<UUID?>? = nil
    /// 保留宿主传入的导航协调器；聚合滚动态包含程序动画，不能据此取消 UUID 交接前的解析。
    var turnJump: HMTurnJumpCoordinator? = nil
    var emptyHistoryStatus: (() -> HMEmptyHistoryStatus)? = nil
    /// 父视图弹出的模型面板打开期间保持 composer 展开，避免背后折叠。
    var externalPanelPresented: Bool = false
    /// 顶栏面板仅阻挡聚焦和呈现，不改变输入栏折叠状态。
    var headerSheetPresented: Bool = false
    /// 顶部渐进模糊的滚动揭示单源（宿主创建并同时传给顶部背板）；nil 时不驱动揭示（独立使用 ChatView 的回退）。
    var headerReveal: HMChatHeaderReveal? = nil
    /// 打开权限选择面板前回调（远程注入按需重试加载；默认 nil 兼容本机/草稿调用）。
    var onPermissionPanelOpened: (() -> Void)? = nil
    /// 协作悬浮球子智能体只读目录加载能力：仅远程会话宿主注入；nil（本机/草稿）时不显示子智能体节。
    var subagentDirectoryLoader: (@MainActor () async -> AIHubSubagentDirectory?)? = nil
    /// 紧凑协作面板里打开只读子会话：成员为 `.oneShot/.continuable` 且宿主提供该回调时才可点；
    /// external/unknown 不提供打开动作。宿主（远程会话页）自行 guard 后再呈现只读子会话页。
    var onOpenSubagent: ((AIHubSubagentEntry) -> Void)? = nil
    @EnvironmentObject internal var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) internal var reduceMotion
    @Environment(\.horizontalSizeClass) internal var horizontalSizeClass
    @Environment(\.scenePhase) internal var scenePhase
    @StateObject internal var imagePreview = ChatImagePreviewCoordinator()
    @StateObject internal var screenshotCoordinator = RecentScreenshotCoordinator()
    @StateObject internal var timeline = ChatTimelineViewport()
    /// build 136 Wave2：UIKit 时间线专属状态（legacy 分支不读取，开关回退互不影响）。
    @State internal var uikitTimelineDisclosure = HMChatRowDisclosureStore()
    @State internal var uikitPlanCache = HMChatTimelinePlanCache<Store>()
    @State internal var uikitCommandRequest: HMChatListCommandRequest?
    @State internal var uikitCommandSerial = 0
    @State internal var uikitPullArmed = false
    /// 时间线快照引用缓存（P0-B）：无 @Published，不触发视图失效；仅按消息版本复用 O(n) 索引。
    @StateObject internal var snapshotCache = ChatTimelineSnapshotCache()
    /// 共享「日切令牌」时钟：整个聊天页唯一（单 Timer 排到下一个本地午夜），经 Environment 下发给
    /// MessageBubble 与富行共用的 HMAssistantTurnFooter；不按秒/帧轮询，不在每条消息上挂时钟。
    @StateObject internal var dayClock = HMDayChangeClock()
    @State internal var showModelPanel = false
    @State internal var photoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showCameraPicker = false
    @State internal var showAttachmentMenu = false
    private struct PresentationScope: Equatable {
        let key: String
        let navigation: Int?
    }
    private var presentationScope: PresentationScope {
        PresentationScope(key: draftKey, navigation: (store as? ConversationStore)?.localNavigationGeneration)
    }
    private struct AttachmentRequest {
        enum Destination { case photos, camera, command, file, screenshot }
        enum Phase { case dismissingMenu, ready, presented }
        let id: UUID
        let scope: PresentationScope
        let destination: Destination
        let ticket: HMComposerImports.Ticket?
        var phase: Phase
    }
    @State private var attachmentRequest: AttachmentRequest?
    @State private var documentPickerFailed = false
    @State private var interactionPresented = false
    @State internal var imageError: String?
    @State internal var pendingPermission: PermissionOption?
    /// 本次繁忙发送的临时模式覆盖（默认跟随设置里的 busyEnter；点模式胶囊可切换为相反模式）。
    @State internal var busyModeOverride: BusyEnterMode?
    /// 是否位于底部并跟随最新输出；由 ChatBottomFollow 的 25pt 距底阈值驱动，不再依赖手势探测。
    @State internal var followBottom = true
    /// 时间线滚动中（手指拖动/惯性/程序化滚动）：回到底部按钮暂时淡出且不可点，停稳（.idle）后再显示。
    @State internal var isTimelineScrolling = false
    /// 底部浮动列自身高度（ScrollView 底边 − 底部列顶边，全局坐标派生）：
    /// 两处 onGeometryChange 各自只写自己的坐标，任一更新自动重算，不依赖回调顺序；
    /// 供「回到底部」按钮上浮，可见消息区高度为 `viewport.size.height - bottomColumnGap`。
    internal var bottomColumnGap: CGFloat {
        timelineBottom > 0 && bottomColumnTop > 0
            ? max(timelineBottom - bottomColumnTop, 0) : 0
    }
    /// ScrollView 在全局坐标中的底边。
    @State internal var timelineBottom: CGFloat = 0
    /// 底部浮动列在全局坐标中的顶边。
    @State internal var bottomColumnTop: CGFloat = 0
    /// 输入栏容器顶在 `hmChatRoot` 坐标中的位置：协作球停靠到输入栏右上方（随键盘/多行/统计条/只读栏自动移动）。
    @State internal var composerTopInRoot: CGFloat = 0
    /// UIKit 底部遮挡专用几何（与 legacy bottomColumnGap 解耦）：同一命名坐标空间 `hmChatRoot` 的根高与列顶 minY，
    /// 加 bottomColumn 实测列高兜底；避免外层 onGeometryChange 与内层 ignoresSafeArea 后列表真实底边相差 34pt 安全区。
    @State internal var chatRootHeight: CGFloat = 0
    @State internal var bottomColumnMinYInRoot: CGFloat = -1
    @State internal var bottomColumnHeight: CGFloat = 0
    /// UIKit 列表底部遮挡（= 列表真实底到 bottomColumn 顶的距离），供 bottomObstruction / 回底钮上浮 / 防抖补滚使用。
    internal var uikitBottomObstruction: CGFloat {
        HMChatScrollPolicy.bottomObstruction(
            rootHeight: chatRootHeight,
            columnMinYInRoot: bottomColumnMinYInRoot,
            columnHeight: bottomColumnHeight,
            legacyGap: bottomColumnGap
        )
    }
    /// 远程显式翻页：下拉越过阈值、等待松手的状态。
    @State internal var remoteOlderPullArmed = false
    /// 用户滚动停止序号：每次手势停下递增一次，历史展开触发器据此做到一次手势只展开一段。
    @State internal var olderScrollSettled = 0
    /// ScrollView 顶部在全局坐标中的位置，供顶部加载触发器判断距离。
    @State internal var timelineTop: CGFloat = 0
    /// 发送/回到底部时请求一次直接贴底（不依赖多次延迟补滚）。
    @State internal var scrollRequest = 0
    /// 底部浮动列高度变化后的补滚令牌：合并连续布局变化，只对停稳后的最后一次补滚。
    @State internal var bottomColumnRescrollToken = 0
    /// 轮次跳转期间暂停贴底跟随，避免补页/窗口展开时与目标滚动打架。
    @State internal var isJumpScrolling = false
    @State internal var jumpScrollToken = 0
    @State internal var copiedMessageID: UUID?
    @State internal var copyResetToken = 0
    /// 运行状态行结束后保留同高占位（B1.3）：最近一次运行状态的开始时间；
    /// 非 nil 且当前没有活动运行状态时，尾部渲染同高 32pt 的隐形占位，避免完成瞬间尾部回缩。
    @State internal var runningStatusHoldStart: Date?
    /// 占位令牌：活动状态重新出现 / 切会话 / 离开尾部时递增，令旧的清除任务失效。
    @State internal var runningStatusHoldToken = 0
    /// 官方轮次总折叠（L1）手动选择：key = session|turn；nil 跟随官方默认。
    @State internal var officialTurnChoices: [String: Bool] = [:]
    @State internal var commandNotice: HMChatCommandNotice?
    @State internal var commandNoticeToken = 0
    @State internal var isRunningCommand = false
    @State internal var showModeSheet = false
    @State internal var showAddWorkspace = false
    @State private var showGoalSheet = false
    @State internal var showCollaborationPanel = false
    @State private var showStatsDetail = false
    @State private var statsDetailSection: StatsDetailSection = .session
    @State internal var showPermissionPicker = false
    @State internal var pendingPermissionChoice: PermissionOption?
    @State private var permissionScope: PresentationScope?
    /// 软键盘可见期间统计条从底部 VStack 移除，不随键盘顶起；输入栏仍由系统键盘安全区正常上推。
    @State internal var isKeyboardVisible = false
    /// 最近一次键盘显隐切换的时刻：统计条随键盘出现/移除造成的列高变化交给现有键盘跟随，列高补滚不重复介入。
    @State internal var keyboardLastChangedAt: Date = .distantPast
    @FocusState internal var composerFocused: Bool

    /// 与官方 dsh-attachment-local 的 maxImagesPerMessage=20 对齐；前端不再写死 4 张。
    internal let maxDraftImages = 20
    /// 时间线末尾的稳定滚动哨兵；不随最后一条消息的高度、可见性或流式状态变化。
    internal var chatBottomAnchorID: String { "hm-chat-bottom-anchor" }

    internal var sessionKey: String { store.currentSessionID ?? "" }

    // 草稿提升到 ConversationStore（按会话 id 隔离；视图销毁/切 Tab/切侧栏后仍保留）。
    internal var draftKey: String { store.currentDraftKey }
    internal var draft: String { store.draftText(for: draftKey) }
    internal var pendingImages: [PendingImageAttachment] { store.draftImages(for: draftKey) }
    internal var pendingFiles: [PendingFileAttachment] { store.draftFiles(for: draftKey) }
    private var hasDraftContent: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingImages.isEmpty || !pendingFiles.isEmpty
    }

    internal var canSend: Bool {
        store.capabilities.canSend
            && hasDraftContent && hasSessionBinding && !store.isSending && !store.busySendInFlight
            && !isRunningCommand && store.isReady
            && (store.selectedModel != nil || !store.capabilities.canSelectModel)
            && store.welcomeDisabledReason == nil
    }

    internal var canSendBusy: Bool {
        store.capabilities.canSend && store.capabilities.supportsBusySend
            && hasDraftContent && hasSessionBinding && store.isSending && !isRunningCommand && store.isReady
            && (store.selectedModel != nil || !store.capabilities.canSelectModel)
            && !store.busySendInFlight
    }

    /// 远程新建草稿首次发送时还没有 sessionID，用能力位豁免该 guard；本机/既有远程保持原语义。
    private var hasSessionBinding: Bool {
        store.currentSessionID != nil || store.canSendWithoutSessionID
    }

    internal var effectiveBusyMode: BusyEnterMode {
        busyModeOverride ?? store.busyEnterMode
    }

    internal var pendingForCurrentSession: [PendingBusySend] {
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

    internal var panelAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86)
    }

    internal var composerMorphAnimation: Animation? {
        reduceMotion ? nil : .interpolatingSpring(mass: 1, stiffness: 555, damping: 47)
    }

    internal var isDangerPermission: Bool {
        store.currentPermission == "danger-full-access" || store.currentPermission == "auto"
    }

    internal var composerActive: Bool {
        composerFocused || !draft.isEmpty || !pendingImages.isEmpty || !pendingFiles.isEmpty
            || showAttachmentMenu || showModelPanel || externalPanelPresented
    }

    private var timelineWithSheets: some View {
        ZStack(alignment: .bottom) {
            HMBackdrop()

            // 消息区占满整个聊天页高度并延伸到 composer 之下；底部列经 safeAreaInset 浮在滚动内容上，
            // 滚动底部 inset 随底部列高度自适应（提示条/多行输入/键盘），末条消息仍能完整滚到 composer 上方。
            Group {
                if HMNativeTimelineFeature.isEnabled {
                    nativeMessagesArea
                } else if HMChatTimelineFeature.useUIKitList {
                    uikitMessagesArea
                } else {
                    legacyMessagesArea
                }
            }
                // 协作紧凑面板打开时，时间线区域是“面板外部”：点按/拖动即收起（底部列与球/面板绘制在它上方，不受影响）。
                .overlay { collaborationOutsideTapCatcher }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    bottomColumn
                }
        }
        // 只忽略 container 底部安全区，让输入栏/统计条贴近屏幕底部；键盘安全区仍由系统正常上推 composer。
        .coordinateSpace(name: "hmChatRoot")
        .ignoresSafeArea(.container, edges: .bottom)
        // build 152：协作球从聊天右上角移到输入栏右上方（底部 trailing 锚点，按实测输入栏顶停靠）；
        // 紧凑面板在同一容器里从球上方展开，不再弹全屏 sheet。挂载在根 ZStack 之上，只有球/面板自身响应手势。
        .overlay(alignment: .bottomTrailing) {
            ChatCollaborationBallOverlay(
                store: store,
                sessionScope: "\(store.currentSessionID ?? "")|\(store.currentDraftKey)",
                subagentDirectoryLoader: subagentDirectoryLoader,
                onOpenSubagent: onOpenSubagent,
                timelineScrolling: isTimelineScrolling,
                backToBottomVisible: showsBackToBottomButton,
                animationsPaused: otherPresentationPresented,
                anchor: ChatCollaborationAnchor(rootHeight: chatRootHeight,
                                                composerTop: composerTopInRoot,
                                                columnTop: bottomColumnMinYInRoot,
                                                topContentInset: topContentInset),
                isPresented: $showCollaborationPanel
            )
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
            chatRootHeight = newHeight
        }
        .tint(HMColor.accent)
        .sheet(isPresented: $showModelPanel) {
            ModelPanelView(store: store) {
                showModelPanel = false
            }
            .environment(\.hmSheetDismissing, !showModelPanel)
        }
        .sheet(item: approvalBinding, onDismiss: { interactionPresented = false }) { approval in
            ApprovalSheet(approval: approval, isBusy: store.isRespondingApproval, errorText: store.approvalErrorText) { allow in
                store.respondApproval(allow: allow)
            }
            .id(approval.requestId)
            .onAppear { interactionPresented = true }
            .interactiveDismissDisabled(true)
        }
        .sheet(item: questionSheetBinding, onDismiss: { interactionPresented = false }) { request in
            QuestionSheet(
                request: request,
                isBusy: store.isRespondingQuestion,
                errorText: store.questionErrorText
            ) { answers in
                store.respondQuestion(answers)
            }
            .id(request.rpcId)
            .onAppear { interactionPresented = true }
            .interactiveDismissDisabled(true)
        }
        .sheet(isPresented: $showGoalSheet) {
            GoalActionSheet(store: store)
                .environmentObject(settings)
        }
        .sheet(isPresented: $showStatsDetail) {
            StatsDetailSheet(store: store, initialSection: statsDetailSection)
                .environmentObject(settings)
        }
        .sheet(isPresented: $showPermissionPicker, onDismiss: { finishPermissionPicker() }) {
            permissionPickerSheet
            .environmentObject(settings)
            .environment(\.hmSheetDismissing, !showPermissionPicker)
        }
        .sheet(isPresented: $showAttachmentMenu, onDismiss: { finishAttachmentMenu() }) {
            attachmentMenu
        }
        .sheet(isPresented: $showModeSheet) {
            HMPresetPicker(store: store)
        }
        .sheet(isPresented: $showAddWorkspace) { AddWorkspaceView(chat: store) }
        .background { photoPickerPresenter }
        .fullScreenCover(isPresented: $showCameraPicker, onDismiss: { [request = attachmentRequest] in
            if let request, request.destination == .camera { finishAttachment(request) }
        }) { [request = attachmentRequest] in
            HMCameraPicker { data in
                guard let request, request.destination == .camera, ownsAttachment(request),
                      let lease = request.ticket?.lease else { return }
                handleCameraImage(data, lease: lease)
                finishAttachment(request)
            }
            .ignoresSafeArea()
            .preferredColorScheme(.dark)
            .background(Color.black.ignoresSafeArea())
            .onDisappear {
                if let request, request.destination == .camera { finishAttachment(request) }
            }
        }
        .confirmationDialog("切换权限模式？", isPresented: Binding(get: { pendingPermission != nil }, set: { if !$0 { pendingPermission = nil } }), titleVisibility: .visible) {
            if let option = pendingPermission {
                Button("确认切换到「\(option.name)」") {
                    guard let scope = permissionScope, scope == presentationScope else { return }
                    let value = option.value
                    pendingPermission = nil
                    Task { if scope == presentationScope { await applyPermissionChange(value) } }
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
    }

    var body: some View {
        timelineWithSheets
        .onChange(of: store.pendingBusySends.count) { _, _ in
            busyModeOverride = nil
        }
        .onChange(of: presentationScope) { _, _ in resetSessionPanels() }
        .onChange(of: showAttachmentMenu) { _, visible in
            documentPickerFailed = false
            if visible || attachmentRequest?.destination == .file { cancelAttachmentRequest() }
        }
        .onDisappear {
            // 全屏相机（以及紧凑高度下的系统相册）本身也可能遮住父视图。保留到自身 dismissal；
            // 真正拆页而系统没有交付 dismissal 时由 Ticket 的生存期兜底。
            let waitingForInteraction = attachmentRequest?.phase != .presented &&
                (interactionPresented || store.pendingApproval != nil || store.pendingQuestion != nil)
            if !showCameraPicker && !showPhotoPicker && !waitingForInteraction { cancelAttachmentRequest() }
        }
        .onChange(of: invalidAttachmentID) { _, id in
            if let id, attachmentRequest?.id == id { cancelAttachmentRequest() }
        }
        .onChange(of: readyAttachmentID) { _, id in
            if let id { presentAttachment(id) }
        }
        .task(id: focusableDraft) { [scope = focusableDraft] in
            guard let scope else { return }
            do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
            guard !Task.isCancelled, focusableDraft == scope, store.consumeDraftFocus(for: scope.key) else { return }
            if !draft.isEmpty || !pendingImages.isEmpty || !pendingFiles.isEmpty { composerFocused = true }
        }
        .onAppear { mirrorUnifiedSendingBehaviorIfNeeded() }
        .onChange(of: scenePhase) { _, phase in
            // 后台挂起期间午夜 Timer 不触发：回前台立刻对齐日切令牌并重排下一次午夜。
            if phase == .active { dayClock.refresh() }
        }
        .onChange(of: store.busyEnterMode) { _, _ in mirrorUnifiedSendingBehaviorIfNeeded() }
        .onChange(of: settings.sendingBehaviorScope) { _, _ in mirrorUnifiedSendingBehaviorIfNeeded() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
            // 本 App 内截屏后等系统写入相册再查；其它 App 的截屏在回到前台时由 scenePhase 触发。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                screenshotCoordinator.refresh()
            }
        }
        .environmentObject(imagePreview)
        .environment(\.hmDayStart, dayClock.dayStart)
    }

    /// 底部浮动列（顺序与原 VStack 完全一致）：错误横幅 → Goal → Todo → 命令提示 → slash 面板 → 待发条 → composer → 统计条。
    /// 经 `safeAreaInset(edge:.bottom)` 浮在滚动内容上；背板为渐进模糊 + 极淡渐变玻璃，文本可透过输入栏被柔和看到。
    /// 统计条仍在 composer 正下方；列高变化（提示条/多行/键盘）由 safeAreaInset 自动转为滚动底部 inset。
    @ViewBuilder
    private var bottomColumn: some View {
        VStack(spacing: 0) {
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
            if let query = visibleSlashQuery {
                SlashCommandPanel(commands: filteredSlashCommands(for: query), query: query) { command in
                    selectSlashCommand(command)
                }
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            if showsPendingBusyStrip {
                pendingBusyStrip
            }
            composer
                // 实测输入栏容器顶（随键盘、多行输入、附件托盘、统计条、只读栏变化），供协作球精确停靠在其右上方。
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("hmChatRoot")).minY } action: { newMinY in
                    composerTopInRoot = newMinY
                }
            if showsSessionStatsBar {
                SessionStatsBar(stats: store.sessionStats, usageDetail: effectiveUsageDetail) { section in
                    HMHaptics.tap()
                    statsDetailSection = section
                    showStatsDetail = true
                }
                .transition(.opacity)
            }
        }
        // build 137：背板延伸到屏幕底（含 home indicator 安全区），与输入栏下方全宽模糊一致；
        // 仍只忽略容器底部安全区，键盘高度由 safeAreaInset / 滚动 inset 正常避让。
        .background { HMComposerBackdrop().ignoresSafeArea(.container, edges: .bottom) }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { bottomColumnTop = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("hmChatRoot")).minY } action: { newMinY in
            bottomColumnMinYInRoot = newMinY
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
            bottomColumnHeight = newHeight
        }
        // 协作面板打开时，点到底部列里面板/球以外的区域（输入栏、目标条、错误横幅等）也收起面板；
        // 球与面板是根级 overlay（在其上方），它们自身的手势不会被这里截获。收起后再点即正常输入。
        .simultaneousGesture(TapGesture().onEnded { closeCollaborationPanel() })
    }

    /// 除协作紧凑面板外的其他呈现（父页/模型/相机/确认框/审批/提问等）：既阻挡草稿聚焦，
    /// 也让协作球与面板内“运行中”环停下——被其他呈现遮住时不做无谓刷新（离屏/后台另由 TimelineView 暂停）。
    private var otherPresentationPresented: Bool {
        externalPanelPresented || headerSheetPresented || showAttachmentMenu || showModelPanel || showModeSheet || showAddWorkspace
            || showPermissionPicker || pendingPermissionChoice != nil || pendingPermission != nil
            || showGoalSheet || showStatsDetail || showCameraPicker || showPhotoPicker
            || imagePreview.item != nil || imagePreview.galleryRequest != nil
            || interactionPresented || store.pendingApproval != nil || store.pendingQuestion != nil
    }

    /// 三种时间线共用。面板出现时取消等待，不消费焦点；真正关闭后由 task(id:) 恢复一次。
    private var presentationBlocked: Bool {
        otherPresentationPresented || showCollaborationPanel
    }

    private var focusableDraft: PresentationScope? {
        guard store.isReady, !presentationBlocked,
              attachmentRequest == nil || attachmentRequest?.phase == .presented else { return nil }
        return presentationScope
    }

    internal var retainComposerFocus: Bool { composerFocused && focusableDraft != nil }

    /// 与三条时间线路径（legacy / 141 UIKit / 原生）回底钮的显示条件一致：离底 + 有消息/发送中/本轮已开始。
    /// 只用于协作球的避让几何（回底钮可见时球上移到它上方，不重叠）。
    private var showsBackToBottomButton: Bool {
        !followBottom && (!store.messages.isEmpty || store.isSending || store.turnStartedAt != nil)
    }

    /// 协作紧凑面板是输入栏上方的浮层（不是 sheet）：点面板与球以外的时间线/输入区即收起。
    private func closeCollaborationPanel() {
        guard showCollaborationPanel else { return }
        withAnimation(ChatCollaborationMotion.panel(reduceMotion)) { showCollaborationPanel = false }
    }

    /// 面板打开时覆盖时间线区域（不含底部列）的外部点击/拖动捕获层：点按收起，拖动首帧即收起。
    @ViewBuilder
    private var collaborationOutsideTapCatcher: some View {
        if showCollaborationPanel {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { closeCollaborationPanel() }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8).onChanged { _ in closeCollaborationPanel() }
                )
                .accessibilityHidden(true)
        }
    }

    /// 选择器本身按请求隔离，旧系统代理不能在重开时拿到新选择的 Binding。
    @ViewBuilder
    private var photoPickerPresenter: some View {
        if let request = attachmentRequest, request.destination == .photos {
            Color.clear
                .allowsHitTesting(false)
                .photosPicker(isPresented: photoPresentation(for: request), selection: photoSelection(for: request),
                              maxSelectionCount: maxDraftImages, matching: .images)
                .id(request.id)
        }
    }

    private func photoPresentation(for request: AttachmentRequest) -> Binding<Bool> {
        Binding(get: { attachmentRequest?.id == request.id && showPhotoPicker }, set: { visible in
            guard attachmentRequest?.id == request.id, attachmentRequest?.phase == .presented else { return }
            showPhotoPicker = visible
            guard !visible else { return }
            // 系统可能在同一轮先关闭、再写选择。优先交付有内容的选择；取消不一定写空数组。
            Task { @MainActor in
                guard !showPhotoPicker, photoItems.isEmpty, attachmentRequest?.id == request.id else { return }
                finishAttachment(request)
            }
        })
    }

    private func photoSelection(for request: AttachmentRequest) -> Binding<[PhotosPickerItem]> {
        Binding(get: { attachmentRequest?.id == request.id ? photoItems : [] }, set: { items in
            guard !items.isEmpty, ownsAttachment(request), attachmentRequest?.phase == .presented,
                  let lease = request.ticket?.lease else { return }
            photoItems = items
            Task { @MainActor in
                guard ownsAttachment(request), photoItems == items else { return }
                loadPhotos(items, lease: lease)
                finishAttachment(request)
            }
        })
    }

    @discardableResult
    private func startAttachment(_ destination: AttachmentRequest.Destination, scope: PresentationScope,
                                 phase: AttachmentRequest.Phase = .dismissingMenu) -> AttachmentRequest? {
        guard presentationScope == scope, attachmentRequest == nil else { return nil }
        let id = UUID()
        let ticket: HMComposerImports.Ticket?
        if destination == .command {
            ticket = nil
        } else {
            guard store.composerCanAddAttachments,
                  let reserved = HMComposerImports.shared.reserve(for: scope.key, requestID: id) else { return nil }
            ticket = reserved
            imageError = nil
        }
        let request = AttachmentRequest(id: id, scope: scope, destination: destination, ticket: ticket, phase: phase)
        attachmentRequest = request
        return request
    }

    private func ownsAttachment(_ request: AttachmentRequest) -> Bool {
        guard request.scope == presentationScope, attachmentRequest?.id == request.id else { return false }
        guard let lease = request.ticket?.lease else { return request.destination == .command }
        return lease.key == draftKey && lease.requestID == request.id && HMComposerImports.shared.isPending(lease)
    }

    private var invalidAttachmentID: UUID? {
        guard let request = attachmentRequest, !ownsAttachment(request) else { return nil }
        return request.id
    }

    /// 已交接给 worker 的租约由 run 负责收尾。旧 picker 的 dismissal 不能解锁新请求。
    private func finishAttachment(_ request: AttachmentRequest) {
        if let lease = request.ticket?.lease { HMComposerImports.shared.releasePending(lease) }
        guard attachmentRequest?.id == request.id else { return }
        attachmentRequest = nil
        if request.destination == .photos {
            showPhotoPicker = false
            photoItems = []
        }
    }

    private func cancelAttachmentRequest() {
        guard let request = attachmentRequest else { return }
        finishAttachment(request)
        if request.destination == .file { HMDocumentPickerLauncher.cancelActive(requestID: request.id) }
        if request.destination == .camera { showCameraPicker = false }
    }

    internal func addRecentScreenshot() {
        guard let request = startAttachment(.screenshot, scope: presentationScope, phase: .presented),
              let lease = request.ticket?.lease else { return }
        let quality = settings.imageSendQuality
        let coordinator = screenshotCoordinator
        coordinator.importCandidate { data in
            withExtendedLifetime(coordinator) {
                guard ownsAttachment(request) else { return }
                handleScreenshotImage(data, quality: quality, lease: lease)
                finishAttachment(request)
            }
        }
    }

    private var attachmentMenu: some View {
        let scope = presentationScope
        return ComposerAttachmentSheet(
            store: store,
            onPickPhoto: { startAttachment(.photos, scope: scope) },
            onTakePhoto: { startAttachment(.camera, scope: scope) },
            onPickFile: {
                guard showAttachmentMenu, let request = startAttachment(.file, scope: scope, phase: .presented),
                      let lease = request.ticket?.lease else { return }
                // 文件选择器仍从附件 sheet 之上呈现，由其完成回调统一关闭。
                HMDocumentPickerLauncher.present(
                    requestID: request.id,
                    onPick: { urls in
                        guard ownsAttachment(request), showAttachmentMenu else { return }
                        importFiles(from: urls, lease: lease)
                    },
                    onFinish: {
                        // onPick 可能已经消费票据，关闭面板只校验原呈现身份。
                        guard request.scope == presentationScope, attachmentRequest?.id == request.id else { return }
                        finishAttachment(request)
                        showAttachmentMenu = false
                    },
                    onPresentationFailed: {
                        guard ownsAttachment(request) else { return }
                        finishAttachment(request)
                        if showAttachmentMenu { documentPickerFailed = true }
                    }
                )
            },
            onInsertCommand: { command in
                guard presentationScope == scope, attachmentRequest == nil else { return }
                insertSlashCommand(command)
                startAttachment(.command, scope: scope)
            }
        )
        .environmentObject(settings)
        .alert("无法打开文件选择器", isPresented: $documentPickerFailed) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请稍后重新选择文件。")
        }
    }

    private func finishAttachmentMenu() {
        guard !showAttachmentMenu, let request = attachmentRequest, ownsAttachment(request),
              request.phase == .dismissingMenu else { return }
        attachmentRequest?.phase = .ready
    }

    private var readyAttachmentID: UUID? {
        guard let request = attachmentRequest, request.phase == .ready,
              ownsAttachment(request), !presentationBlocked else { return nil }
        return request.id
    }

    private func presentAttachment(_ id: UUID) {
        guard let request = attachmentRequest, readyAttachmentID == id else { return }
        attachmentRequest?.phase = .presented
        switch request.destination {
        case .photos:
            showPhotoPicker = true
        case .camera:
            guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
                finishAttachment(request)
                imageError = "此设备没有可用相机，无法拍照"
                return
            }
            imageError = nil
            showCameraPicker = true
        case .command:
            finishAttachment(request)
            composerFocused = true
        case .file, .screenshot:
            break // 直接呈现或交给 Photos，不经过二次呈现。
        }
    }

    private func resetSessionPanels() {
        bottomColumnRescrollToken &+= 1
        cancelAttachmentRequest()
        documentPickerFailed = false
        photoItems = []
        permissionScope = nil
        pendingPermissionChoice = nil
        pendingPermission = nil
        showAttachmentMenu = false
        showPhotoPicker = false
        showCameraPicker = false
        showPermissionPicker = false
        showGoalSheet = false
        showCollaborationPanel = false
        showStatsDetail = false
        showModelPanel = false
        showModeSheet = false
        showAddWorkspace = false
        busyModeOverride = nil
        commandNoticeToken &+= 1
        commandNotice = nil
        imageError = nil
    }

    private func finishPermissionPicker() {
        guard permissionScope == presentationScope else { pendingPermissionChoice = nil; return }
        handlePendingPermissionChoice()
    }

    /// 权限选择 sheet（图 4，本机/远程共用的唯一 composer 入口）：远程注入真实档位名/选中值，
    /// 本机走 store 默认；危险档位仍由 `pendingPermissionChoice → confirmationDialog` 二次确认。
    private var permissionPickerSheet: some View {
        let scope = presentationScope
        let info = permissionInfoProvider?()
        let providerLoaded = info?.loaded == true
        let effectiveSelected = providerLoaded ? (info?.value ?? "") : store.currentPermission
        let options = info?.options ?? store.permissionOptions
        let displayName = info?.name ?? store.currentPermissionDisplayName
        // 远程 provider 未加载到真实档位时不拿「可输入/只读」回退名冒充当前权限；加载在途明示读取中。
        let subtitle: String
        if info == nil || providerLoaded {
            subtitle = "当前会话的权限，切换后立即生效（当前：\(displayName)）"
        } else if info?.isLoading == true {
            subtitle = "当前会话的权限，切换后立即生效（当前：读取中…）"
        } else {
            subtitle = "当前会话的权限，切换后立即生效"
        }
        return PermissionPickerSheet(
            subtitle: subtitle,
            options: options,
            selectedValue: effectiveSelected,
            footerNote: "权限只影响当前会话；新会话默认权限在「设置 → 默认权限」中配置。选择完全访问或自动前会再次确认。",
            onChoose: { option in
                // 远程 provider 存在但档位未加载时不允许误切；已加载则按真实档位比较与切换。
                if info != nil && !providerLoaded {
                    onShowNotice?("远程权限档位尚未加载，请稍后再试", .warning)
                    return
                }
                guard scope == presentationScope, option.value != effectiveSelected else { return }
                permissionScope = scope
                pendingPermissionChoice = option
            },
            isLoading: info?.isLoading ?? false,
            loadErrorMessage: info?.loadErrorMessage
        )
    }

    /// 当前显示模式下确实有可展示的统计组（避免简洁模式只有总 token 时出现空白条；键盘隐藏时才参与底部布局）。
    private var effectiveUsageDetail: UsageDetail {
        settings.usageDetail(for: store.activityDisplayBackend)
    }

    private var hasAvailableSessionStats: Bool {
        // 与 SessionStatsBar.groups 的可见条件一致；这里只判断是否占位，不构造图标/格式化文案。
        let stats = store.sessionStats
        if effectiveUsageDetail == .detailed { return stats.hasVisibleStats }
        return stats.tokensPerSecond != nil || stats.cacheHitPercent != nil || stats.contextPercent != nil
    }

    /// 统一作用域：本机 DSH 引擎的 `busyEnterMode` 是唯一真源，变化时镜像到远程默认。
    /// 仅本机 `ConversationStore` 执行（远程 store 的 busyEnterMode 本身来自 settings；草稿 store 无引擎值）。
    private func mirrorUnifiedSendingBehaviorIfNeeded() {
        guard settings.sendingBehaviorScope == .unified else { return }
        guard (type(of: store) as Any.Type) == (ConversationStore.self as Any.Type) else { return }
        let engineMode = store.busyEnterMode
        guard settings.remoteBusyEnterMode != engineMode else { return }
        settings.remoteBusyEnterMode = engineMode
    }

    /// 实际显示统计条：键盘可见时按无统计条处理，composer 用最小底部间距、模型浮层用无统计条基准。
    internal var showsSessionStatsBar: Bool {
        !isKeyboardVisible && hasAvailableSessionStats
    }

}
