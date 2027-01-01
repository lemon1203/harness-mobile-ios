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
    /// 父视图弹出的模型面板打开期间保持 composer 展开，避免背后折叠。
    var externalPanelPresented: Bool = false
    /// 顶部渐进模糊的滚动揭示单源（宿主创建并同时传给顶部背板）；nil 时不驱动揭示（独立使用 ChatView 的回退）。
    var headerReveal: HMChatHeaderReveal? = nil
    /// 打开权限选择面板前回调（远程注入按需重试加载；默认 nil 兼容本机/草稿调用）。
    var onPermissionPanelOpened: (() -> Void)? = nil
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
    @State private var showStatsDetail = false
    @State private var statsDetailSection: StatsDetailSection = .session
    @State internal var showPermissionPicker = false
    @State internal var pendingPermissionChoice: PermissionOption?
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
    internal var draftBinding: Binding<String> {
        Binding(
            get: { store.draftText(for: draftKey) },
            set: { store.setDraftText($0, for: draftKey) }
        )
    }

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

    var body: some View {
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
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    bottomColumn
                }
        }
        // 只忽略 container 底部安全区，让输入栏/统计条贴近屏幕底部；键盘安全区仍由系统正常上推 composer。
        .coordinateSpace(name: "hmChatRoot")
        .ignoresSafeArea(.container, edges: .bottom)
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
        .sheet(isPresented: $showStatsDetail) {
            StatsDetailSheet(store: store, initialSection: statsDetailSection)
                .environmentObject(settings)
        }
        .sheet(isPresented: $showPermissionPicker, onDismiss: { handlePendingPermissionChoice() }) {
            permissionPickerSheet
            .environmentObject(settings)
            .environment(\.hmSheetDismissing, !showPermissionPicker)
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
            HMPresetPicker(store: store)
        }
        .sheet(isPresented: $showAddWorkspace) { AddWorkspaceView(chat: store) }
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
                    Task { await applyPermissionChange(value) }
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
            if showsSlashPanel {
                SlashCommandPanel(commands: filteredSlashCommands, query: slashQuery ?? "") { command in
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
    }

    /// 权限选择 sheet（图 4，本机/远程共用的唯一 composer 入口）：远程注入真实档位名/选中值，
    /// 本机走 store 默认；危险档位仍由 `pendingPermissionChoice → confirmationDialog` 二次确认。
    private var permissionPickerSheet: some View {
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
                guard option.value != effectiveSelected else { return }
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
        store.sessionStats.hasVisibleStats
            && !SessionStatsBar.groups(for: store.sessionStats, detail: effectiveUsageDetail).isEmpty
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
        hasAvailableSessionStats && !isKeyboardVisible
    }

}
