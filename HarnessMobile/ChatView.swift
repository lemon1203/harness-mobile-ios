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
    @EnvironmentObject internal var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) internal var reduceMotion
    @Environment(\.scenePhase) internal var scenePhase
    @StateObject internal var imagePreview = ChatImagePreviewCoordinator()
    @StateObject internal var screenshotCoordinator = RecentScreenshotCoordinator()
    @StateObject internal var timeline = ChatTimelineViewport()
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
    /// 远程显式翻页：下拉越过阈值、等待松手的状态。
    @State internal var remoteOlderPullArmed = false
    /// ScrollView 顶部在全局坐标中的位置，供顶部加载触发器判断距离。
    @State internal var timelineTop: CGFloat = 0
    /// 发送/回到底部时请求一次直接贴底（不依赖多次延迟补滚）。
    @State internal var scrollRequest = 0
    /// 轮次跳转期间暂停贴底跟随，避免补页/窗口展开时与目标滚动打架。
    @State internal var isJumpScrolling = false
    @State internal var jumpScrollToken = 0
    @State internal var copiedMessageID: UUID?
    @State internal var copyResetToken = 0
    /// 官方轮次总折叠（L1）手动选择：key = session|turn；nil 跟随官方默认。
    @State internal var officialTurnChoices: [String: Bool] = [:]
    @State internal var commandNotice: HMChatCommandNotice?
    @State internal var commandNoticeToken = 0
    @State internal var isRunningCommand = false
    @State private var showPresetPicker = false
    @State internal var showModeSheet = false
    @State internal var showWorkspaceCard = false
    @State internal var showAddWorkspace = false
    @State private var showGoalSheet = false
    @State private var showStatsDetail = false
    @State private var statsDetailSection: StatsDetailSection = .session
    @State internal var showPermissionPicker = false
    @State internal var pendingPermissionChoice: PermissionOption?
    @State internal var composerPlaceholderNotice: String?
    @State internal var composerPlaceholderToken = 0
    /// 软键盘可见期间统计条从底部 VStack 移除，不随键盘顶起；输入栏仍由系统键盘安全区正常上推。
    @State internal var isKeyboardVisible = false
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
            && hasDraftContent && store.currentSessionID != nil && !store.isSending && !isRunningCommand && store.isReady
            && (store.selectedModel != nil || !store.capabilities.canSelectModel)
    }

    internal var canSendBusy: Bool {
        store.capabilities.canSend && store.capabilities.supportsBusySend
            && hasDraftContent && store.currentSessionID != nil && store.isSending && !isRunningCommand && store.isReady
            && (store.selectedModel != nil || !store.capabilities.canSelectModel)
            && !store.busySendInFlight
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
    internal var showsSessionStatsBar: Bool {
        hasAvailableSessionStats && !isKeyboardVisible
    }

}
