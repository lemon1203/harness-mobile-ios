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
    /// Agent 权限（仅本机；权限目录为空即隐藏该行；远端未接远程权限管理，保持默认空值隐藏）。
    var permissionValue: String = ""
    var permissionName: String = ""
    var permissionOptions: [PermissionOption] = []
    /// 新会话默认权限（仅本机；目录为空即隐藏）。
    var defaultPermissionValue: String = ""
    var defaultPermissionName: String = ""
    var defaultPermissionOptions: [PermissionOption] = []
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
    /// 切换当前会话权限（本机 `permissionPresets/set` 经 ChatStore.setPermission）。
    var setPermission: ((String) async -> HMSessionInfoActionOutcome)?
    /// 修改新会话默认权限（本机 `settings/update permission.defaultPreset` 经 ChatStore.setDefaultPermission）。
    var setDefaultPermission: ((String) async -> HMSessionInfoActionOutcome)?
    var remoteArtifactInfoLoader: ArtifactRemoteInfoLoader?
    var remoteArtifactDownloader: ArtifactRemoteDownloader?
}

/// 权限选择结果（Picker 收起后统一处理：危险值走二次确认，其余直接提交）。
private struct HMSessionInfoPermissionChoice: Equatable {
    let option: PermissionOption
    let isDefault: Bool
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
struct HMSessionInfoSheet: View {
    let model: HMSessionInfoModel
    let actions: HMSessionInfoActions

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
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
    @State private var permissionPickerTarget: PermissionPickerTarget?
    @State private var permissionChoiceBuffer: HMSessionInfoPermissionChoice?
    @State private var pendingPermissionConfirm: HMSessionInfoPermissionChoice?
    @State private var permissionBusy = false

    private enum BusyAction: String {
        case pin
        case fork
        case trash
    }

    private enum PermissionPickerTarget: String, Identifiable {
        case current
        case defaultPermission
        var id: String { rawValue }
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

    /// 六列；辅助功能字号先 3 列、accessibility3 起 2 列（同 OpenCode SessionSheetView）。
    private var tileColumns: [GridItem] {
        let across: Int
        if dynamicTypeSize >= .accessibility3 {
            across = 2
        } else if dynamicTypeSize.isAccessibilitySize {
            across = 3
        } else {
            across = 6
        }
        return Array(repeating: GridItem(.flexible(), spacing: 0, alignment: .top), count: across)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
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
                // Agent 权限 / 默认权限（仅本机且目录非空）：Picker 收起后统一处理；危险值走二次确认。
                permissionRows
                    .confirmationDialog(permissionConfirmTitle,
                                        isPresented: Binding(get: { pendingPermissionConfirm != nil },
                                                             set: { if !$0 { pendingPermissionConfirm = nil } }),
                                        titleVisibility: .visible) {
                        if let pending = pendingPermissionConfirm {
                            Button(pending.isDefault ? "确认将「\(pending.option.name)」设为默认" : "确认切换到「\(pending.option.name)」") {
                                let choice = pending
                                pendingPermissionConfirm = nil
                                HMHaptics.select()
                                applyPermissionChoice(choice)
                            }
                            Button("取消", role: .cancel) { pendingPermissionConfirm = nil }
                        }
                    } message: {
                        Text(pendingPermissionConfirm?.isDefault == true
                             ? "只对之后新建的会话生效，当前会话的权限不变。更高权限可能允许模型修改工作区之外的文件或执行更多操作，请确认。"
                             : "更高权限可能允许模型修改工作区之外的文件或执行更多操作，请确认。")
                    }
                    .sheet(item: $permissionPickerTarget, onDismiss: handlePermissionPickerDismiss) { target in
                        permissionPickerSheet(for: target)
                    }
                if !model.isRemote && model.canTrash {
                    deleteRow
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 28)
            .padding(.bottom, 24)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
            // 内容高度实时回传：detent 贴合内容（错误/成功提示/占位提示出现或消失时跟随），不再用固定屏高比例。
            .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .scrollContentBackground(.hidden)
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
        .sheet(isPresented: $showMedia) {
            SessionMediaSheet(media: model.media,
                              remoteInfoLoader: actions.remoteArtifactInfoLoader,
                              remoteDownloader: actions.remoteArtifactDownloader)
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
            HMSessionInfoRunningRing(reduceMotion: reduceMotion, size: orbSize)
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

    // MARK: - 六个固定图标位

    private var tiles: some View {
        LazyVGrid(columns: tileColumns, spacing: 4) {
            pinTile
            unreadTile
            muteTile
            compactTile
            forkTile
            exportTile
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
        .disabled(!canOpenModelRow)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("模型")
        .accessibilityValue(modelAccessibilityValue)
        .accessibilityHint(canOpenModelRow ? "打开模型与推理设置" : (model.modelBlockedReason ?? "当前不可切换模型"))
        .accessibilityAddTraits(canOpenModelRow ? .isButton : [])
    }

    // MARK: - 媒体行

    private var mediaCard: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 10))
        return Button {
            HMHaptics.tap()
            showMedia = true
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
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(HMColor.textTertiary)
                        .accessibilityHidden(true)
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 10 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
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
            .disabled(!model.canChangeNotification)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 10 : 0)
            .background(cardFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            // 说明在卡片外下方（同 OpenCode alwaysNotifyCard）：footnote secondary、可两行，随内容自适应高度。
            Text(notificationFootnote)
                .font(.footnote)
                .foregroundStyle(HMColor.textSecondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
        }
    }

    // MARK: - Agent 权限 / 默认权限（仅本机且权限目录非空；远端隐藏不造假）

    @ViewBuilder
    private var permissionRows: some View {
        if !model.isRemote, !model.permissionOptions.isEmpty {
            permissionRow(key: "Agent 权限",
                          value: model.permissionName,
                          hint: "打开 Agent 权限选择，切换当前会话的权限") {
                permissionPickerTarget = .current
            }
        }
        if !model.isRemote, !model.defaultPermissionOptions.isEmpty {
            permissionRow(key: "默认权限",
                          value: model.defaultPermissionName,
                          hint: "打开默认权限选择，设置新会话的默认权限") {
                permissionPickerTarget = .defaultPermission
            }
        }
    }

    private func permissionRow(key: String,
                               value: String,
                               hint: String,
                               action: @escaping () -> Void) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 10))
        return Button {
            guard !permissionBusy else { return }
            HMHaptics.tap()
            actionError = nil
            actionNotice = nil
            action()
        } label: {
            layout {
                Text(key)
                    .foregroundStyle(HMColor.textSecondary)
                    .layoutPriority(1)
                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer(minLength: 8)
                }
                HStack(spacing: 7) {
                    Text(value.isEmpty ? "—" : value)
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(HMColor.textTertiary)
                        .accessibilityHidden(true)
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 10 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(permissionBusy)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(key)
        .accessibilityValue(value.isEmpty ? "未设置" : value)
        .accessibilityHint(hint)
        .accessibilityAddTraits(permissionBusy ? [] : .isButton)
    }

    @ViewBuilder
    private func permissionPickerSheet(for target: PermissionPickerTarget) -> some View {
        switch target {
        case .current:
            PermissionPickerSheet(title: "Agent 权限",
                                  subtitle: "当前会话的权限，切换后立即生效（当前：\(model.permissionName)）",
                                  options: model.permissionOptions,
                                  selectedValue: model.permissionValue,
                                  footerNote: "仅影响当前会话；选择「完全访问」或「自动」前会再次确认，失败时保持原权限并提示真实错误。",
                                  onChoose: { option in
                                      permissionChoiceBuffer = HMSessionInfoPermissionChoice(option: option, isDefault: false)
                                  })
        case .defaultPermission:
            PermissionPickerSheet(title: "默认权限",
                                  subtitle: "新会话的默认权限（当前：\(model.defaultPermissionName)）",
                                  options: model.defaultPermissionOptions,
                                  selectedValue: model.defaultPermissionValue,
                                  footerNote: "只对之后新建的会话生效，当前会话的权限不变；选择「完全访问」或「自动」前会再次确认。",
                                  onChoose: { option in
                                      permissionChoiceBuffer = HMSessionInfoPermissionChoice(option: option, isDefault: true)
                                  })
        }
    }

    private var permissionConfirmTitle: String {
        pendingPermissionConfirm?.isDefault == true ? "设置新会话默认权限？" : "切换权限模式？"
    }

    /// Picker 已自行收起后再处理选择：危险值（完全访问 / 自动）进二次确认，其余直接提交。
    private func handlePermissionPickerDismiss() {
        guard let choice = permissionChoiceBuffer else { return }
        permissionChoiceBuffer = nil
        let currentValue = choice.isDefault ? model.defaultPermissionValue : model.permissionValue
        guard choice.option.value != currentValue else { return }
        if choice.option.value == "danger-full-access" || choice.option.value == "auto" {
            pendingPermissionConfirm = choice
        } else {
            applyPermissionChoice(choice)
        }
    }

    private func applyPermissionChoice(_ choice: HMSessionInfoPermissionChoice) {
        guard !permissionBusy else { return }
        if choice.isDefault {
            guard let setDefaultPermission = actions.setDefaultPermission else {
                HMHaptics.error()
                actionError = "当前无法修改默认权限"
                return
            }
            permissionBusy = true
            actionError = nil
            actionNotice = nil
            Task { @MainActor in
                let outcome = await setDefaultPermission(choice.option.value)
                permissionBusy = false
                finishPermissionOutcome(outcome)
            }
        } else {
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
        .disabled(busyAction != nil)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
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

/// 参考 OpenCode SessionSheetTile：无底色的安静图标 + 标签（icon 22pt @caption、caption 字阶、选中 semibold）；
/// 占位仍用 0.42 透明度、禁用 0.55（本仓诚实占位口径，不改）。
private struct SessionSheetTile: View {
    let title: String
    let systemImage: String
    var isOn = false
    var isBusy = false
    var placeholder = false
    var dimmed = false
    @ScaledMetric(relativeTo: .caption) private var iconSize: CGFloat = 22

    private var opacity: Double {
        placeholder ? 0.42 : (dimmed ? 0.55 : 1)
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

    var body: some View {
        let scale = size / 18
        return TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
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
