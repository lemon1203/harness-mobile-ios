import SwiftUI
import UIKit

enum HMSessionInfoStatus: Equatable {
    case attention
    case running
    case idle

    var label: String {
        switch self {
        case .attention: return "等待处理"
        case .running: return "正在生成"
        case .idle: return "空闲"
        }
    }
}

struct HMSessionInfoLocation: Equatable {
    let title: String
    let detail: String?

    init(title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }
}

struct HMSessionMediaRevision: Equatable {
    let sessionID: String?
    let content: Int
    var attachments: Int = 0
}

/// 在主线程只快照值类型输入；正则提取链接、文件去重和图片汇总不放在信息页 body 内。
enum HMSessionMediaSource {
    case local([ChatMessage])
    case remote([RemoteHistoryItem], [String: Data])

    func snapshot() async -> SessionMediaSnapshot {
        switch self {
        case .local(let messages):
            return SessionMediaSnapshot(messages: messages, isRemote: false)
        case .remote(let items, let data):
            return SessionMediaSnapshot(remoteHistoryItems: items, attachmentData: data)
        }
    }
}

/// 会话信息模型：只保留参考图需要的字段（头部 / 六个图标 / 模型 / 媒体 / 任务提醒 / 删除）。
struct HMSessionInfoModel: Equatable {
    var title: String
    var status: HMSessionInfoStatus
    var location: HMSessionInfoLocation?
    var isRemote: Bool
    var modelTitle: String
    var modelBlockedReason: String? = nil
    var canOpenModel: Bool = false
    var isPinned: Bool = false
    var canPin: Bool = false
    var pinBlockedReason: String? = nil
    var canFork: Bool = false
    var forkBlockedReason: String? = nil
    var isMuted: Bool = false
    var alwaysNotify: Bool = false
    var canChangeNotification: Bool = false
    var notificationMasterEnabled: Bool = false
    var canTrash: Bool = false
    var trashBlockedReason: String? = nil
    let mediaRevision: HMSessionMediaRevision
    /// Agent 权限（权限目录为空即隐藏；本机与远程共用同一行，远端由 RemotePermissionSupport 提供真实数据）。
    var permissionValue: String = ""
    var permissionName: String = ""
    var permissionOptions: [PermissionOption] = []
    /// 权限异步加载/切换失败的真实原因（仅非空显示，不造假状态）。
    var permissionError: String? = nil
    /// 当前会话本身是子代理（目录 `rootSessionId` 与当前会话 ID 不一致）；无法确认时保守为 false。
    var parentIsSubagent: Bool = false
    /// 远程子智能体只读目录行（空数组/旧宿主/请求失败均不渲染整节；本机默认空不显示）。
    var subagentEntries: [AIHubSubagentEntry] = []
}

enum HMSessionInfoActionOutcome: Equatable {
    case success(notice: String?, dismiss: Bool)
    case failure(String)
}

struct HMSessionInfoActions {
    var mediaSource: () -> HMSessionMediaSource = { .local([]) }
    var togglePin: (() async -> HMSessionInfoActionOutcome)?
    var fork: (() async -> HMSessionInfoActionOutcome)?
    var setMuted: ((Bool) -> Void)?
    var setAlwaysNotify: ((Bool) -> Void)?
    var trash: (() async -> HMSessionInfoActionOutcome)?
    /// 切换当前会话权限（本机 `permissionPresets/set` 经 ChatStore.setPermission）。
    var setPermission: ((String) async -> HMSessionInfoActionOutcome)?
    var remoteArtifactInfoLoader: ArtifactRemoteInfoLoader?
    var remoteArtifactDownloader: ArtifactRemoteDownloader?
}

/// 权限选择结果（Picker 收起后统一处理：危险值走二次确认，其余直接提交）。
private struct HMSessionInfoPermissionChoice: Equatable {
    let option: PermissionOption
}

/// 公共 sheet 真玻璃底：presentationBackground(.clear) + 超薄材质，透出下方聊天；浅/深色都保持通透与可读。
struct HMSheetGlassBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if reduceTransparency {
                HMColor.canvas
            } else {
                Rectangle().fill(.ultraThinMaterial)
                Rectangle().fill(colorScheme == .dark
                                   ? Color.black.opacity(contrast == .increased ? 0.30 : 0.14)
                                   : Color.white.opacity(contrast == .increased ? 0.34 : 0.08))
            }
        }
        .ignoresSafeArea()
    }
}

/// 本机/远程共用的会话信息 Sheet（标题胶囊点击）：自适应内容高度的原生玻璃卡片（OpenCode SessionSheetView 口径）。
/// 默认 detent 贴合内容高度（初始 420 占位，内容变化自动跟随）；可上拉 `.large`，内容超高在卡片内滚动；无顶部标题/X/状态文字/只读长说明。
enum HMSessionInfoFocus: Equatable {
    case permission
}

struct HMSessionInfoSheet: View {
    let model: HMSessionInfoModel
    let actions: HMSessionInfoActions
    var focus: HMSessionInfoFocus? = nil
    /// 模型子面板：非 nil 时点模型行在信息页之上直接弹子 sheet（关闭后回到信息页），不再先关信息页。
    var modelPanel: (() -> AnyView)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var scenePhase
    /// 信息页自身已被判定关闭、关闭动画进行中：冻结 detent 回写并暂停运行中环。
    @Environment(\.hmSheetDismissing) private var sheetDismissing
    @ScaledMetric(relativeTo: .title2) private var orbSize: CGFloat = 22
    @ScaledMetric(relativeTo: .title2) private var orbToBaseline: CGFloat = 8

    /// 内容实际高度（onGeometryChange 量 ScrollView 内 VStack）：detent 贴合内容，初始 420 仅首帧占位。
    @State private var contentHeight: CGFloat = 420
    @State private var busyAction: BusyAction?
    @State private var actionError: String?
    @State private var actionNotice: String?
    @State private var tileNotice: String?
    @State private var tileNoticeToken = 0
    @State private var actionNoticeToken = 0
    @State private var showTrashConfirm = false
    @State private var showMedia = false
    @State private var openingMedia = false
    @State private var media = SessionMediaSnapshot.empty
    @State private var resolvedMediaRevision: HMSessionMediaRevision?
    @State private var showPermissionPicker = false
    @State private var showModelPanel = false
    @State private var permissionChoiceBuffer: HMSessionInfoPermissionChoice?
    @State private var pendingPermissionConfirm: HMSessionInfoPermissionChoice?
    @State private var permissionBusy = false

    private enum BusyAction: String {
        case pin
        case fork
        case trash
    }

    // MARK: - 材质与尺寸

    private var canOpenModelRow: Bool {
        model.canOpenModel && modelPanel != nil
    }

    private var modelAccessibilityValue: String {
        if canOpenModelRow { return model.modelTitle }
        if let reason = model.modelBlockedReason, !reason.isEmpty {
            return "\(model.modelTitle)，\(reason)"
        }
        return model.modelTitle
    }

    /// 三列；辅助功能字号先 3 列、accessibility3 起 2 列（同 OpenCode SessionSheetView）。
    private var tileColumns: [GridItem] {
        let across: Int
        if dynamicTypeSize >= .accessibility3 {
            across = 2
        } else if dynamicTypeSize.isAccessibilitySize {
            across = 3
        } else {
            across = 3
        }
        return Array(repeating: GridItem(.flexible(), spacing: 0, alignment: .top), count: across)
    }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                hero

                if let actionError, !actionError.isEmpty {
                    HMNotice(text: actionError, tone: .error, icon: "exclamationmark.triangle.fill")
                }
                if let actionNotice, !actionNotice.isEmpty {
                    HMNotice(text: actionNotice, tone: .success, icon: "checkmark.circle.fill")
                }
                if let permissionError = model.permissionError, !permissionError.isEmpty {
                    HMNotice(text: permissionError, tone: .error, icon: "exclamationmark.triangle.fill")
                }

                tiles

                permissionRow
                    .confirmationDialog("切换权限模式？",
                                        isPresented: Binding(get: { pendingPermissionConfirm != nil },
                                                             set: { if !$0 { pendingPermissionConfirm = nil } }),
                                        titleVisibility: .visible) {
                        if let pending = pendingPermissionConfirm {
                            Button("确认切换到「\(pending.option.name)」") {
                                pendingPermissionConfirm = nil
                                HMHaptics.select()
                                applyPermissionChoice(pending)
                            }
                            Button("取消", role: .cancel) { pendingPermissionConfirm = nil }
                        }
                    } message: {
                        Text("更高权限可能允许模型修改工作区之外的文件或执行更多操作，请确认。")
                    }
                    .sheet(isPresented: $showPermissionPicker, onDismiss: handlePermissionPickerDismiss) {
                        permissionPickerSheet
                            .environment(\.hmSheetDismissing, !showPermissionPicker)
                    }
                    .id("hm-permission-row")

                detailsCard
                subagentSection
                mediaCard
                notificationCard
                if !model.isRemote && model.canTrash {
                    deleteRow
                }
            }
            .padding(.horizontal, HMSheetMetrics.horizontalPadding)
            .padding(.top, HMSheetMetrics.topPadding)
            .padding(.bottom, HMSheetMetrics.bottomPadding)
            .frame(maxWidth: HMSheetMetrics.maxWidth)
            .frame(maxWidth: .infinity)
            // 内容高度实时回传：detent 贴合内容（错误/成功提示/占位提示出现或消失时跟随），不再用固定屏高比例。
            .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { height in
                // 关闭动画期间不再改 detent：流式状态/权限数据等在关闭瞬间变化时也不会重建 detent。
                guard !sheetDismissing, height.isFinite, height > 0, height != contentHeight else { return }
                contentHeight = height
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .scrollContentBackground(.hidden)
        .onAppear {
            if focus == .permission {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    proxy.scrollTo("hm-permission-row", anchor: .top)
                }
            }
        }
        // 走原生 sheet 表面（同 ComposerAttachmentSheet：不设 presentationBackground(.clear)、不叠自绘 glassEffect 容器），
        // 避免真机上“原生玻璃 + 自绘玻璃容器”两层背景叠加；仅保留系统拖拽指示与自适应 detent。
        .overlay(alignment: .bottom) {
            if let tileNotice, !tileNotice.isEmpty {
                HMNotice(text: tileNotice, tone: .info, icon: "info.circle")
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: tileNotice)
        .presentationDetents([.height(contentHeight), .large])
        .presentationDragIndicator(.visible)
        .confirmationDialog("移入回收站？", isPresented: $showTrashConfirm, titleVisibility: .visible) {
            Button("移入回收站", role: .destructive) { performTrash() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("「\(model.title)」将移入本机回收站，可在会话管理中恢复。")
        }
        .task(id: mediaRequest) { await updateMedia() }
        .sheet(isPresented: $showMedia) {
            SessionMediaSheet(media: media,
                              remoteInfoLoader: actions.remoteArtifactInfoLoader,
                              remoteDownloader: actions.remoteArtifactDownloader)
        }
        .sheet(isPresented: $showModelPanel) {
            if let modelPanel {
                modelPanel()
                    .environment(\.hmSheetDismissing, !showModelPanel)
            }
        }
        }
    }

    // MARK: - 头部：状态点 / 大号标题 / 工作区+真实路径

    private var hero: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            let toBaseline = orbToBaseline
            statusIndicator
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + toBaseline }
            VStack(alignment: .leading, spacing: 3) {
                Text(model.title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(HMColor.textPrimary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(3)
                    .accessibilityAddTraits(.isHeader)
                if let location = model.location {
                    locationLine(location)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func locationLine(_ location: HMSessionInfoLocation) -> some View {
        let path = location.detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            if !location.title.isEmpty {
                Text(location.title)
                    .font(.subheadline)
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            if !path.isEmpty {
                Text(path)
                    .font(.footnote)
                    .foregroundStyle(HMColor.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .layoutPriority(0)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("位置：\(location.title)\(path.isEmpty ? "" : "，\(path)")")
    }

    @ViewBuilder
    private var statusIndicator: some View {
        let scale = orbSize / 18
        switch model.status {
        case .attention:
            Circle()
                .fill(HMColor.warning)
                .frame(width: 9 * scale, height: 9 * scale)
                .frame(width: orbSize, height: orbSize)
                .accessibilityLabel("状态")
                .accessibilityValue(model.status.label)
        case .running:
            HMSessionInfoRunningRing(reduceMotion: reduceMotion,
                                     size: orbSize,
                                     paused: sheetDismissing || scenePhase != .active || showMedia || showModelPanel || showPermissionPicker)
                .accessibilityLabel("状态")
                .accessibilityValue(model.status.label)
        case .idle:
            Circle()
                .strokeBorder(HMColor.textTertiary.opacity(0.7), lineWidth: 1.6 * scale)
                .frame(width: 10 * scale, height: 10 * scale)
                .frame(width: orbSize, height: orbSize)
                .accessibilityLabel("状态")
                .accessibilityValue(model.status.label)
        }
    }

    // MARK: - 三个固定图标位

    private var tiles: some View {
        LazyVGrid(columns: tileColumns, spacing: 4) {
            pinTile
            muteTile
            forkTile
        }
        .padding(.horizontal, -6)
    }

    private var pinTile: some View {
        Button {
            handlePinTap()
        } label: {
            SessionSheetTile(title: model.isPinned ? "已置顶" : "置顶",
                             systemImage: model.isPinned ? "pin.fill" : "pin",
                             isOn: model.isPinned,
                             isBusy: busyAction == .pin,
                             dimmed: !model.canPin || busyAction != nil)
        }
        .buttonStyle(.plain)
        .disabled(busyAction != nil || permissionBusy || openingMedia)
        .accessibilityLabel("置顶")
        .accessibilityValue(model.isPinned ? "已置顶" : "未置顶")
        .accessibilityHint(model.canPin ? (model.isPinned ? "取消置顶" : "置顶该会话") : (model.pinBlockedReason ?? "当前不可置顶"))
    }

    private var muteTile: some View {
        Button {
            handleMuteTap()
        } label: {
            SessionSheetTile(title: model.isMuted ? "已静音" : "静音",
                             systemImage: model.isMuted ? "bell.slash.fill" : "bell",
                             isOn: model.isMuted,
                             dimmed: !model.canChangeNotification)
        }
        .buttonStyle(.plain)
        .disabled(!model.canChangeNotification || actions.setMuted == nil)
        .accessibilityLabel("静音")
        .accessibilityValue(model.isMuted ? "已静音" : "未静音")
        .accessibilityHint(model.isMuted ? "取消静音并恢复跟随全局默认" : "静音该会话的本地任务提醒")
    }

    private var forkTile: some View {
        Button {
            handleForkTap()
        } label: {
            SessionSheetTile(title: "分叉",
                             systemImage: "arrow.triangle.branch",
                             isBusy: busyAction == .fork,
                             dimmed: !model.canFork || busyAction != nil)
        }
        .buttonStyle(.plain)
        .disabled(busyAction != nil || permissionBusy || openingMedia)
        .accessibilityLabel("分叉")
        .accessibilityValue(model.canFork ? "可用" : "不可用")
        .accessibilityHint(model.canFork ? "创建分叉并打开新会话" : (model.forkBlockedReason ?? "当前不可分叉"))
    }

    // MARK: - 详情卡：仅「模型」

    private var detailsCard: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 10))
        return Button {
            openModel()
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                layout {
                    Text("模型")
                        .foregroundStyle(HMColor.textSecondary)
                        .layoutPriority(1)
                    if !dynamicTypeSize.isAccessibilitySize {
                        Spacer(minLength: 8)
                    }
                    HStack(spacing: 7) {
                        Text(model.modelTitle)
                            .foregroundStyle(canOpenModelRow ? HMColor.textSecondary : HMColor.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(HMColor.textTertiary)
                            .accessibilityHidden(true)
                    }
                }
                if !canOpenModelRow, let reason = model.modelBlockedReason, !reason.isEmpty {
                    Text(reason)
                        .font(.footnote)
                        .foregroundStyle(HMColor.textTertiary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 10 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canOpenModelRow || openingMedia || busyAction != nil || permissionBusy)
        .background(HMSheetRowFill(), in: RoundedRectangle(cornerRadius: HMSheetMetrics.rowCornerRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("模型")
        .accessibilityValue(modelAccessibilityValue)
        .accessibilityHint(canOpenModelRow ? "打开模型与推理设置" : (model.modelBlockedReason ?? "当前不可切换模型"))
        .accessibilityAddTraits(canOpenModelRow ? .isButton : [])
    }

    // MARK: - 子智能体只读目录（规范 §6.4 方案 B；只读行，不提供打开/发送/打断入口）

    @ViewBuilder
    private var subagentSection: some View {
        if AIHubSubagentDirectory.shouldRenderSection(isRemoteSession: model.isRemote,
                                                       parentIsSubagent: model.parentIsSubagent,
                                                       entries: model.subagentEntries) {
            VStack(alignment: .leading, spacing: 8) {
                Text("子智能体")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                    .padding(.horizontal, HMSheetMetrics.rowHorizontalPadding)
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: 8) {
                    ForEach(model.subagentEntries) { entry in
                        subagentRow(entry)
                    }
                }
            }
        }
    }

    private func subagentRow(_ entry: AIHubSubagentEntry) -> some View {
        return HStack(alignment: .center, spacing: HMSettingsTokens.glyphSpacing) {
            HMSettingGlyph(systemName: "person.2")
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(.system(size: 16.5, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(entry.subtitle)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, HMSheetMetrics.rowHorizontalPadding)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .background(HMSheetRowFill(), in: RoundedRectangle(cornerRadius: HMSheetMetrics.rowCornerRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.title)
        .accessibilityValue(entry.subtitle)
    }

    // MARK: - 媒体行

    private enum MediaRequest: Equatable {
        case open(String?)
        case refresh(HMSessionMediaRevision)
    }

    private var mediaRequest: MediaRequest? {
        guard !sheetDismissing else { return nil }
        // 打开时只锁会话身份，不让连续 75ms 流式写入一直取消首次构建。
        if openingMedia { return .open(model.mediaRevision.sessionID) }
        if voiceOver || showMedia { return .refresh(model.mediaRevision) }
        return nil
    }

    private func updateMedia() async {
        guard let request = mediaRequest else {
            if !showMedia, resolvedMediaRevision != nil {
                media = .empty
                resolvedMediaRevision = nil
            }
            return
        }
        let revision = model.mediaRevision
        if resolvedMediaRevision != revision {
            if case .refresh = request, resolvedMediaRevision != nil {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            let snapshot = await actions.mediaSource().snapshot()
            guard !Task.isCancelled else { return }
            media = snapshot
            resolvedMediaRevision = revision
        }
        if case .open = request, !Task.isCancelled, openingMedia {
            openingMedia = false
            showMedia = true
        }
    }

    private var mediaCard: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 10))
        return Button {
            guard !openingMedia, !sheetDismissing, !showMedia else { return }
            HMHaptics.tap()
            openingMedia = true
        } label: {
            layout {
                Text("媒体")
                    .foregroundStyle(HMColor.textSecondary)
                    .layoutPriority(1)
                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer(minLength: 8)
                }
                HStack(spacing: 7) {
                    Text("文件与链接")
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                    if openingMedia {
                        ProgressView().controlSize(.mini).accessibilityHidden(true)
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(HMColor.textTertiary)
                            .accessibilityHidden(true)
                    }
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 10 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(openingMedia || busyAction != nil || permissionBusy)
        .background(HMSheetRowFill(), in: RoundedRectangle(cornerRadius: HMSheetMetrics.rowCornerRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("媒体")
        .accessibilityValue(mediaAccessibilityValue)
        .accessibilityHint("打开已加载消息中的媒体、文件与链接")
        .accessibilityAddTraits(.isButton)
    }

    private var mediaAccessibilityValue: String {
        if openingMedia { return "正在加载" }
        guard resolvedMediaRevision != nil else { return "文件与链接" }
        var parts: [String] = []
        if !media.images.isEmpty { parts.append("\(media.images.count) 张图片") }
        if !media.files.isEmpty { parts.append("\(media.files.count) 个文件") }
        if !media.links.isEmpty { parts.append("\(media.links.count) 个链接") }
        return parts.isEmpty ? "文件与链接，暂无已加载内容" : parts.joined(separator: "，")
    }

    // MARK: - 任务提醒卡（绑定当前会话本地覆盖）

    private var notificationFootnote: String {
        if !model.canChangeNotification { return "当前会话没有可用的本地任务提醒设置。" }
        return model.notificationMasterEnabled
            ? "仅 App 存活且收到状态变化时提醒；后台推送未接入，总开关在设置→通知"
            : "总开关已关闭（设置→通知），本会话暂不会提醒；仍可先设好偏好"
    }

    private var notificationCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("任务提醒", isOn: Binding(
                get: { model.alwaysNotify },
                set: { newValue in
                    guard model.canChangeNotification else { return }
                    HMHaptics.select()
                    actionError = nil
                    actionNotice = nil
                    actions.setAlwaysNotify?(newValue)
                }
            ))
            .font(.callout)
            .tint(HMColor.accent)
            .disabled(!model.canChangeNotification || actions.setAlwaysNotify == nil)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 10 : 0)
            .background(HMSheetRowFill(), in: RoundedRectangle(cornerRadius: HMSheetMetrics.rowCornerRadius, style: .continuous))
            // 说明在卡片外下方（同 OpenCode alwaysNotifyCard）：footnote secondary、可两行，随内容自适应高度。
            Text(notificationFootnote)
                .font(.footnote)
                .foregroundStyle(HMColor.textSecondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
        }
    }

    // MARK: - Agent 权限（本机/远程同结构；目录非空才显示，不造假）

    @ViewBuilder
    private var permissionRow: some View {
        if !model.permissionOptions.isEmpty {
            Button {
                guard !sheetDismissing, !permissionBusy, busyAction == nil, actions.setPermission != nil else { return }
                HMHaptics.tap()
                actionError = nil
                actionNotice = nil
                showPermissionPicker = true
            } label: {
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                    : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    Text("Agent 权限")
                        .foregroundStyle(HMColor.textSecondary)
                        .layoutPriority(1)
                    if !dynamicTypeSize.isAccessibilitySize {
                        Spacer(minLength: 8)
                    }
                    HStack(spacing: 7) {
                        Text(model.permissionName.isEmpty ? "—" : model.permissionName)
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(HMColor.textTertiary)
                            .accessibilityHidden(true)
                    }
                }
                .font(.callout)
                .frame(maxWidth: .infinity, minHeight: HMSheetMetrics.rowMinHeight, alignment: .leading)
                .padding(.horizontal, HMSheetMetrics.rowHorizontalPadding)
                .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 10 : 0)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(permissionBusy || busyAction != nil || openingMedia || actions.setPermission == nil)
            .background(HMSheetRowFill(), in: RoundedRectangle(cornerRadius: HMSheetMetrics.rowCornerRadius, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Agent 权限")
            .accessibilityValue(model.permissionName.isEmpty ? "未设置" : model.permissionName)
            .accessibilityHint("打开 Agent 权限选择，切换当前会话的权限")
            .accessibilityAddTraits(permissionBusy ? [] : .isButton)
        }
    }

    private var permissionPickerSheet: some View {
        PermissionPickerSheet(
            subtitle: "当前会话的权限，切换后立即生效（当前：\(model.permissionName)）",
            options: model.permissionOptions,
            selectedValue: model.permissionValue,
            footerNote: "仅影响当前会话；选择「完全访问」或「自动」前会再次确认，失败时保持原权限并提示真实错误。",
            onChoose: { option in
                permissionChoiceBuffer = HMSessionInfoPermissionChoice(option: option)
            }
        )
    }

    /// Picker 已自行收起后再处理选择：危险值（完全访问 / 自动）进二次确认，其余直接提交。
    private func handlePermissionPickerDismiss() {
        guard let choice = permissionChoiceBuffer else { return }
        permissionChoiceBuffer = nil
        guard !sheetDismissing, choice.option.value != model.permissionValue,
              model.permissionOptions.contains(where: { $0.value == choice.option.value }) else { return }
        if choice.option.value == "danger-full-access" || choice.option.value == "auto" {
            pendingPermissionConfirm = choice
        } else {
            applyPermissionChoice(choice)
        }
    }

    private func applyPermissionChoice(_ choice: HMSessionInfoPermissionChoice) {
        guard !sheetDismissing, !permissionBusy, busyAction == nil,
              choice.option.value != model.permissionValue,
              model.permissionOptions.contains(where: { $0.value == choice.option.value }) else { return }
        guard let setPermission = actions.setPermission else {
            HMHaptics.error()
            actionError = "当前无法切换权限"
            return
        }
        permissionBusy = true
        actionError = nil
        actionNotice = nil
        Task { @MainActor in
            let outcome = await setPermission(choice.option.value)
            permissionBusy = false
            finishPermissionOutcome(outcome)
        }
    }

    private func finishPermissionOutcome(_ outcome: HMSessionInfoActionOutcome) {
        switch outcome {
        case .success(let notice, _):
            if let notice, !notice.isEmpty {
                actionNotice = notice
                scheduleActionNoticeAutoClear(notice)
            }
        case .failure(let message):
            HMHaptics.error()
            actionError = message.isEmpty ? "操作失败" : message
        }
    }

    // MARK: - 删除行（仅本机；远程隐藏整行）

    private var deleteRow: some View {
        Button(role: .destructive) {
            requestTrash()
        } label: {
            HStack(spacing: 8) {
                Text("移入回收站")
                    .font(.callout)
                    .foregroundStyle(HMColor.danger)
                Spacer(minLength: 8)
                if busyAction == .trash {
                    ProgressView()
                        .controlSize(.small)
                        .tint(HMColor.textSecondary)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 10 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busyAction != nil || permissionBusy || openingMedia || actions.trash == nil)
        .background(HMSheetRowFill(), in: RoundedRectangle(cornerRadius: HMSheetMetrics.rowCornerRadius, style: .continuous))
        .accessibilityLabel("移入回收站")
        .accessibilityValue(model.trashBlockedReason ?? "可用")
        .accessibilityHint(model.trashBlockedReason ?? "移入本机回收站，可在会话管理中恢复")
    }

    // MARK: - 动作执行

    private func openModel() {
        guard !sheetDismissing, canOpenModelRow, !openingMedia else { return }
        HMHaptics.tap()
        actionError = nil
        actionNotice = nil
        showModelPanel = true
    }

    private func handlePinTap() {
        guard busyAction == nil else { return }
        guard model.canPin, actions.togglePin != nil else {
            showTransientNotice(model.pinBlockedReason ?? "当前无法置顶该会话")
            return
        }
        HMHaptics.tap()
        beginAction(.pin)
        Task { @MainActor in
            let outcome = await actions.togglePin?() ?? .failure("置顶操作失败")
            finishAction(outcome, for: .pin)
        }
    }

    private func handleForkTap() {
        guard busyAction == nil else { return }
        guard model.canFork, actions.fork != nil else {
            showTransientNotice(model.forkBlockedReason ?? "当前无法分叉会话")
            return
        }
        HMHaptics.tap()
        beginAction(.fork)
        Task { @MainActor in
            let outcome = await actions.fork?() ?? .failure("分叉失败")
            finishAction(outcome, for: .fork)
        }
    }

    private func handleMuteTap() {
        guard model.canChangeNotification, let setMuted = actions.setMuted else {
            showTransientNotice("当前会话没有本地任务提醒设置")
            return
        }
        HMHaptics.select()
        actionError = nil
        actionNotice = nil
        if model.isMuted {
            setMuted(false)
            showTransientNotice("已取消静音，恢复跟随全局 / 工作区默认")
        } else {
            setMuted(true)
            showTransientNotice("已静音此会话的本地任务提醒")
        }
    }

    private func requestTrash() {
        guard busyAction == nil, actions.trash != nil else { return }
        if let reason = model.trashBlockedReason, !reason.isEmpty {
            HMHaptics.warning()
            actionError = reason
            actionNotice = nil
            return
        }
        HMHaptics.tap()
        showTrashConfirm = true
    }

    private func performTrash() {
        guard !sheetDismissing, model.canTrash, busyAction == nil, !permissionBusy,
              let trash = actions.trash else { return }
        if let reason = model.trashBlockedReason, !reason.isEmpty {
            actionError = reason
            return
        }
        HMHaptics.warning()
        beginAction(.trash)
        Task { @MainActor in
            let outcome = await trash()
            finishAction(outcome, for: .trash)
        }
    }

    private func beginAction(_ action: BusyAction) {
        busyAction = action
        actionError = nil
        actionNoticeToken &+= 1
        actionNotice = nil
    }

    private func finishAction(_ outcome: HMSessionInfoActionOutcome, for action: BusyAction) {
        if busyAction == action { busyAction = nil }
        switch outcome {
        case .success(let notice, let shouldDismiss):
            if let notice, !notice.isEmpty {
                actionNotice = notice
                scheduleActionNoticeAutoClear(notice)
            }
            if shouldDismiss { dismiss() }
        case .failure(let message):
            HMHaptics.error()
            actionError = message.isEmpty ? "操作失败" : message
        }
    }

    /// 成功提示 4 秒后自动消失；错误提示保留到用户操作/刷新。
    private func scheduleActionNoticeAutoClear(_ notice: String) {
        actionNoticeToken &+= 1
        let token = actionNoticeToken
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, token == actionNoticeToken, actionNotice == notice else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { actionNotice = nil }
        }
    }

    /// 占位/禁用提示：卡片内短暂 HMNotice，2 秒消失，同时 VoiceOver 播报。
    private func showTransientNotice(_ text: String) {
        HMHaptics.tap()
        tileNoticeToken &+= 1
        let token = tileNoticeToken
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            tileNotice = text
        }
        UIAccessibility.post(notification: .announcement, argument: text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            guard token == tileNoticeToken else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                if tileNotice == text { tileNotice = nil }
            }
        }
    }
}

/// 参考 OpenCode SessionSheetTile：无底色的安静图标 + 标签（icon 22pt @caption、caption 字阶、选中 semibold）；
/// 禁用 0.55 透明度。
private struct SessionSheetTile: View {
    let title: String
    let systemImage: String
    var isOn = false
    var isBusy = false
    var dimmed = false
    @ScaledMetric(relativeTo: .caption) private var iconSize: CGFloat = 22

    private var opacity: Double {
        dimmed ? 0.55 : 1
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(HMColor.textSecondary)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: iconSize, weight: isOn ? .semibold : .regular))
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(HMColor.textPrimary)
                }
            }
            .frame(height: iconSize + 4)
            Text(title)
                .font(.caption.weight(isOn ? .semibold : .regular))
                .foregroundStyle(isOn ? HMColor.textPrimary : HMColor.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .opacity(opacity)
        .contentShape(Rectangle())
    }
}

private struct HMSessionInfoRunningRing: View {
    let reduceMotion: Bool
    var size: CGFloat = 18
    /// 所在 Sheet 已判定关闭、关闭动画进行中：暂停 30fps 时钟。
    var paused: Bool = false

    var body: some View {
        let scale = size / 18
        return TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion || paused)) { context in
            let angle = reduceMotion
                ? Angle.degrees(0)
                : Angle(radians: context.date.timeIntervalSinceReferenceDate * 2.4)
            Circle()
                .trim(from: 0, to: 0.72)
                .stroke(HMColor.textSecondary, style: StrokeStyle(lineWidth: 1.8 * scale, lineCap: .round))
                .rotationEffect(angle)
        }
        .frame(width: size, height: size)
    }
}
