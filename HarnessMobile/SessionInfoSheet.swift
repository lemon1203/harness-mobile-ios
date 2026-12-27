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
    var media: SessionMediaSnapshot = .empty
}

enum HMSessionInfoActionOutcome: Equatable {
    case success(notice: String?, dismiss: Bool)
    case failure(String)
}

struct HMSessionInfoActions {
    var openModel: (() -> Void)?
    var togglePin: (() async -> HMSessionInfoActionOutcome)?
    var fork: (() async -> HMSessionInfoActionOutcome)?
    var setMuted: ((Bool) -> Void)?
    var setAlwaysNotify: ((Bool) -> Void)?
    var trash: (() async -> HMSessionInfoActionOutcome)?
    var remoteArtifactInfoLoader: ArtifactRemoteInfoLoader?
    var remoteArtifactDownloader: ArtifactRemoteDownloader?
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

/// 本机/远程共用的会话信息 Sheet（标题胶囊点击）：紧凑半高真玻璃卡片。
/// 默认 detent 不超过屏幕约 56%；内容超高在卡片内滚动，可上拉全屏；无顶部标题/X/状态文字/只读长说明。
struct HMSessionInfoSheet: View {
    let model: HMSessionInfoModel
    let actions: HMSessionInfoActions

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var busyAction: BusyAction?
    @State private var actionError: String?
    @State private var actionNotice: String?
    @State private var tileNotice: String?
    @State private var tileNoticeToken = 0
    @State private var actionNoticeToken = 0
    @State private var showTrashConfirm = false
    @State private var showMedia = false

    private enum BusyAction: String {
        case pin
        case fork
        case trash
    }

    // MARK: - 材质与尺寸

    /// 低 alpha 半透明卡片底，与 sheet 真玻璃背景叠加，避免不透明实底。
    private var cardFill: AnyShapeStyle {
        switch (colorScheme, colorSchemeContrast) {
        case (.dark, .increased): return AnyShapeStyle(Color.white.opacity(0.16))
        case (.dark, _): return AnyShapeStyle(Color.white.opacity(0.085))
        case (_, .increased): return AnyShapeStyle(Color.black.opacity(0.11))
        default: return AnyShapeStyle(Color.black.opacity(0.055))
        }
    }

    /// 固定紧凑 detent：iPhone 竖屏 54%，iPad 56%，横屏 compact 72%；不随内容量高跳变。
    private var compactSheetHeight: CGFloat {
        let screen = UIScreen.main.bounds
        let fraction: CGFloat
        if verticalSizeClass == .compact {
            fraction = 0.72
        } else if UIDevice.current.userInterfaceIdiom == .pad {
            fraction = 0.56
        } else {
            fraction = 0.54
        }
        return max(240, min(screen.height * fraction, screen.height - 96))
    }

    private var canOpenModelRow: Bool {
        model.canOpenModel && actions.openModel != nil
    }

    private var modelAccessibilityValue: String {
        if canOpenModelRow { return model.modelTitle }
        if let reason = model.modelBlockedReason, !reason.isEmpty {
            return "\(model.modelTitle)，\(reason)"
        }
        return model.modelTitle
    }

    private var tileColumns: [GridItem] {
        let across = dynamicTypeSize.isAccessibilitySize ? 3 : 6
        return Array(repeating: GridItem(.flexible(), spacing: 0, alignment: .top), count: across)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                hero

                if let actionError, !actionError.isEmpty {
                    HMNotice(text: actionError, tone: .error, icon: "exclamationmark.triangle.fill")
                }
                if let actionNotice, !actionNotice.isEmpty {
                    HMNotice(text: actionNotice, tone: .success, icon: "checkmark.circle.fill")
                }

                tiles

                detailsCard
                mediaCard
                notificationCard
                if !model.isRemote && model.canTrash {
                    deleteRow
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 14)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .scrollContentBackground(.hidden)
        .background { HMSheetGlassBackground() }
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
        .presentationDetents([.height(compactSheetHeight), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(.clear)
        .confirmationDialog("移入回收站？", isPresented: $showTrashConfirm, titleVisibility: .visible) {
            Button("移入回收站", role: .destructive) { performTrash() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("「\(model.title)」将移入本机回收站，可在会话管理中恢复。")
        }
        .sheet(isPresented: $showMedia) {
            SessionMediaSheet(media: model.media,
                              remoteInfoLoader: actions.remoteArtifactInfoLoader,
                              remoteDownloader: actions.remoteArtifactDownloader)
        }
    }

    // MARK: - 头部：状态点 / 大号标题 / 工作区+真实路径

    private var hero: some View {
        HStack(alignment: .top, spacing: 10) {
            statusIndicator
                .padding(.top, 3)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.title)
                    .font(.system(size: 23, weight: .bold))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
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
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            if !path.isEmpty {
                Text(path)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(HMColor.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(0)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("位置：\(location.title)\(path.isEmpty ? "" : "，\(path)")")
    }

    @ViewBuilder
    private var statusIndicator: some View {
        switch model.status {
        case .attention:
            Circle()
                .fill(HMColor.warning)
                .frame(width: 9, height: 9)
                .frame(width: 18, height: 18)
                .accessibilityLabel("状态")
                .accessibilityValue(model.status.label)
        case .running:
            HMSessionInfoRunningRing(reduceMotion: reduceMotion)
                .accessibilityLabel("状态")
                .accessibilityValue(model.status.label)
        case .idle:
            Circle()
                .strokeBorder(HMColor.textTertiary.opacity(0.7), lineWidth: 1.6)
                .frame(width: 10, height: 10)
                .frame(width: 18, height: 18)
                .accessibilityLabel("状态")
                .accessibilityValue(model.status.label)
        }
    }

    // MARK: - 六个固定图标位

    private var tiles: some View {
        LazyVGrid(columns: tileColumns, spacing: 2) {
            pinTile
            unreadTile
            muteTile
            compactTile
            forkTile
            exportTile
        }
        .padding(.horizontal, -4)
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
        .disabled(busyAction != nil)
        .accessibilityLabel("置顶")
        .accessibilityValue(model.isPinned ? "已置顶" : "未置顶")
        .accessibilityHint(model.canPin ? (model.isPinned ? "取消置顶" : "置顶该会话") : (model.pinBlockedReason ?? "当前不可置顶"))
    }

    private var unreadTile: some View {
        Button {
            showTransientNotice("未读暂未接入")
        } label: {
            SessionSheetTile(title: "未读",
                             systemImage: "envelope.open",
                             placeholder: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("未读")
        .accessibilityValue("暂未接入")
        .accessibilityHint("未读状态暂未接入，不会修改会话状态")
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
        .disabled(!model.canChangeNotification)
        .accessibilityLabel("静音")
        .accessibilityValue(model.isMuted ? "已静音" : "未静音")
        .accessibilityHint(model.isMuted ? "取消静音并恢复跟随全局默认" : "静音该会话的本地任务提醒")
    }

    private var compactTile: some View {
        Button {
            showTransientNotice("压缩暂未接入")
        } label: {
            SessionSheetTile(title: "压缩",
                             systemImage: "rectangle.compress.vertical",
                             placeholder: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("压缩")
        .accessibilityValue("暂未接入")
        .accessibilityHint("压缩暂未接入")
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
        .disabled(busyAction != nil)
        .accessibilityLabel("分叉")
        .accessibilityValue(model.canFork ? "可用" : "不可用")
        .accessibilityHint(model.canFork ? "创建分叉并打开新会话" : (model.forkBlockedReason ?? "当前不可分叉"))
    }

    private var exportTile: some View {
        Button {
            showTransientNotice("分享暂未接入")
        } label: {
            SessionSheetTile(title: "分享",
                             systemImage: "square.and.arrow.up",
                             placeholder: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("分享")
        .accessibilityValue("暂未接入")
        .accessibilityHint("分享暂未接入，不会导出不完整内容")
    }

    // MARK: - 详情卡：仅「模型」

    private var detailsCard: some View {
        Button {
            openModel()
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 10) {
                    Text("模型")
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(HMColor.textPrimary)
                    Spacer(minLength: 8)
                    Text(model.modelTitle)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(canOpenModelRow ? HMColor.textSecondary : HMColor.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(HMColor.textTertiary)
                        .accessibilityHidden(true)
                }
                if !canOpenModelRow, let reason = model.modelBlockedReason, !reason.isEmpty {
                    Text(reason)
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(HMColor.textTertiary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canOpenModelRow)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("模型")
        .accessibilityValue(modelAccessibilityValue)
        .accessibilityHint(canOpenModelRow ? "打开模型与推理设置" : (model.modelBlockedReason ?? "当前不可切换模型"))
        .accessibilityAddTraits(canOpenModelRow ? .isButton : [])
    }

    // MARK: - 媒体行

    private var mediaCard: some View {
        Button {
            HMHaptics.tap()
            showMedia = true
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Text("媒体")
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                Spacer(minLength: 8)
                Text("文件与链接")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(HMColor.textTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("媒体")
        .accessibilityValue(mediaAccessibilityValue)
        .accessibilityHint("打开已加载消息中的媒体、文件与链接")
        .accessibilityAddTraits(.isButton)
    }

    private var mediaAccessibilityValue: String {
        var parts: [String] = []
        if !model.media.images.isEmpty { parts.append("\(model.media.images.count) 张图片") }
        if !model.media.files.isEmpty { parts.append("\(model.media.files.count) 个文件") }
        if !model.media.links.isEmpty { parts.append("\(model.media.links.count) 个链接") }
        return parts.isEmpty ? "文件与链接，暂无已加载内容" : parts.joined(separator: "，")
    }

    // MARK: - 任务提醒卡（绑定当前会话本地覆盖）

    private var notificationFootnote: String {
        model.notificationMasterEnabled
            ? "仅 App 存活且收到状态时提醒；后台推送未接入，开关见设置→通知"
            : "总开关已关闭（设置→通知）；仅 App 存活且收到状态时提醒"
    }

    private var notificationCard: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .center, spacing: 10) {
                Text("任务提醒")
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(
                    get: { model.alwaysNotify },
                    set: { newValue in
                        guard model.canChangeNotification else { return }
                        HMHaptics.select()
                        actionError = nil
                        actionNotice = nil
                        actions.setAlwaysNotify?(newValue)
                    }
                ))
                .labelsHidden()
                .tint(HMColor.accent)
                .disabled(!model.canChangeNotification)
                .accessibilityLabel("任务提醒")
                .accessibilityValue(model.alwaysNotify ? "始终提醒" : "跟随全局默认")
            }
            if model.canChangeNotification {
                Text(notificationFootnote)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(HMColor.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .allowsTightening(true)
            } else {
                Text("当前会话没有可用的本地任务提醒设置。")
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(HMColor.textTertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - 删除行（仅本机；远程隐藏整行）

    private var deleteRow: some View {
        Button(role: .destructive) {
            requestTrash()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "trash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HMColor.danger)
                    .frame(width: 22, alignment: .center)
                Text("移入回收站")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(HMColor.danger)
                Spacer(minLength: 8)
                if busyAction == .trash {
                    ProgressView()
                        .controlSize(.small)
                        .tint(HMColor.textSecondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 10 : 0)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busyAction != nil)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityLabel("移入回收站")
        .accessibilityValue(model.trashBlockedReason ?? "可用")
        .accessibilityHint(model.trashBlockedReason ?? "移入本机回收站，可在会话管理中恢复")
    }

    // MARK: - 动作执行

    private func openModel() {
        guard canOpenModelRow, let openModel = actions.openModel else { return }
        HMHaptics.tap()
        actionError = nil
        actionNotice = nil
        openModel()
        dismiss()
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
        guard busyAction == nil, let trash = actions.trash else { return }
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

/// 参考 SessionSheetTile：无底色的安静图标 + 标签；选中实心加粗；占位 0.42 透明度、禁用 0.55。
private struct SessionSheetTile: View {
    let title: String
    let systemImage: String
    var isOn = false
    var isBusy = false
    var placeholder = false
    var dimmed = false

    private var opacity: Double {
        placeholder ? 0.42 : (dimmed ? 0.55 : 1)
    }

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(HMColor.textSecondary)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 20, weight: isOn ? .semibold : .regular))
                        .foregroundStyle(isOn ? HMColor.textPrimary : HMColor.textSecondary)
                        .frame(height: 22)
                }
            }
            .frame(height: 22)
            Text(title)
                .font(.system(size: 11, weight: isOn ? .semibold : .medium))
                .foregroundStyle(isOn ? HMColor.textPrimary : HMColor.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
        }
        .frame(maxWidth: .infinity, minHeight: 48)
        .opacity(opacity)
        .contentShape(Rectangle())
    }
}

private struct HMSessionInfoRunningRing: View {
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
            let angle = reduceMotion
                ? Angle.degrees(0)
                : Angle(radians: context.date.timeIntervalSinceReferenceDate * 2.4)
            Circle()
                .trim(from: 0, to: 0.72)
                .stroke(HMColor.textSecondary, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                .rotationEffect(angle)
        }
        .frame(width: 18, height: 18)
    }
}
