import SwiftUI

/// 设置二级页统一骨架：原生 inline 导航标题 + 系统返回/左滑返回 + inset grouped 内容。
struct SettingsDetailScaffold<Content: View>: View {
    let title: String
    let scrolls: Bool
    let content: Content

    init(title: String, scrolls: Bool = true, @ViewBuilder content: () -> Content) {
        self.title = title
        self.scrolls = scrolls
        self.content = content()
    }

    var body: some View {
        Group {
            if scrolls {
                ScrollView {
                    content
                        .padding(.horizontal, HMMetrics.pagePadding)
                        .padding(.top, 14)
                        .padding(.bottom, 32)
                        .frame(maxWidth: 720, alignment: .leading)
                        .frame(maxWidth: .infinity)
                }
            } else {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(HMColor.canvas.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 模型与供应商：复用 ProvidersView 的真实内容（自带滚动与列表），外层用统一实底页头包裹。
struct SettingsModelProvidersPage: View {
    @ObservedObject var chat: ChatStore

    var body: some View {
        SettingsDetailScaffold(title: "模型与供应商", scrolls: false) {
            ProvidersView(chat: chat, embedded: true)
        }
    }
}

// MARK: - 外观（仅主题）

struct SettingsAppearancePage: View {
    @ObservedObject var chat: ChatStore
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SettingsDetailScaffold(title: "外观") {
            VStack(alignment: .leading, spacing: 22) {
                themeGroup
            }
        }
    }

    private var themeGroup: some View {
        HMSettingsGroup(header: "主题模式", footer: "跟随系统时，会随系统的浅色 / 深色外观自动切换。") {
            ForEach(AppAppearance.allCases) { option in
                Button {
                    guard settings.appearance != option else { return }
                    HMHaptics.select()
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                        settings.appearance = option
                    }
                } label: {
                    HStack(spacing: 10) {
                        HMSettingGlyph(systemName: option.icon,
                                       tint: settings.appearance == option ? HMColor.accent : HMColor.textSecondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(option.title)
                                .font(.system(size: 15, weight: .regular))
                                .foregroundStyle(HMColor.textPrimary)
                            Text(option.detail)
                                .font(.system(size: 11.5, weight: .regular))
                                .foregroundStyle(HMColor.textTertiary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        Spacer(minLength: 8)
                        if settings.appearance == option {
                            Image(systemName: "checkmark")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(HMColor.accent)
                                .frame(width: 16, height: 16)
                        } else {
                            Color.clear.frame(width: 16, height: 16)
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 54)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HMScaleButtonStyle(pressedScale: 0.995))
                .accessibilityLabel("\(option.title)，\(option.detail)")
                .accessibilityAddTraits(settings.appearance == option ? [.isSelected] : [])
                if option != AppAppearance.allCases.last {
                    HMDivider(leadingInset: 46)
                }
            }
        }
    }

}

// MARK: - 阅读与字号

struct SettingsReadingPage: View {
    @ObservedObject var chat: ChatStore
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        SettingsDetailScaffold(title: "阅读与字号") {
            VStack(alignment: .leading, spacing: 22) {
                HMSettingsGroup(header: "会话字号", footer: "影响消息正文、行内代码、代码块、过程详情与输入框；不改变设置页和列表字号。") {
                    HMSettingControlBlock(title: "正文字号") {
                        HMSegmentedPicker(
                            options: ChatTextSize.allCases,
                            selection: $settings.chatTextSize,
                            title: { $0.title }
                        )
                    }
                }
                HMSettingsGroup(header: "预览") {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("探索未至之境，让想法一步步落地。")
                            .font(.system(size: 17 * settings.chatFontScale, weight: .medium))
                            .foregroundStyle(HMColor.textPrimary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("助手回复、代码块与输入框都会按这一字号显示。")
                            .font(.system(size: 12.5 * settings.chatFontScale))
                            .foregroundStyle(HMColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

// MARK: - 会话显示（仅过程展示与用量显示）

struct SettingsConversationDisplayPage: View {
    @ObservedObject var chat: ChatStore
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        SettingsDetailScaffold(title: "会话显示") {
            VStack(alignment: .leading, spacing: 22) {
                HMSettingsGroup(header: "工作过程", footer: "过程块隐藏或收起时，最终回复、用时、用量与文件改动卡片仍会正常显示。") {
                    HMSettingControlBlock(title: "工作步骤显示", subtitle: settings.activityVisibility.detail) {
                        HMSegmentedPicker(
                            options: ActivityVisibility.allCases,
                            selection: $settings.activityVisibility,
                            title: { $0.title }
                        )
                    }
                    HMDivider(leadingInset: 14)
                    HMSettingControlBlock(
                        title: "过程展开方式",
                        subtitle: settings.activityVisibility == .full
                            ? settings.activityExpansion.detail
                            : "仅在「工作步骤显示」为完整时可调整。"
                    ) {
                        HMSegmentedPicker(
                            options: ActivityExpansion.allCases,
                            selection: $settings.activityExpansion,
                            title: { $0.title }
                        )
                        .opacity(settings.activityVisibility == .full ? 1 : 0.4)
                        .disabled(settings.activityVisibility != .full)
                    }
                }
                HMSettingsGroup(header: "用量与性能", footer: "简洁：底部只显示轮次、步数与总 token；详细：显示速度、缓存命中、上下文与每轮用量。") {
                    HMSettingControlBlock(title: "底部与每轮显示") {
                        HMSegmentedPicker(
                            options: UsageDetail.allCases,
                            selection: $settings.usageDetail,
                            title: { $0.title }
                        )
                    }
                }
            }
        }
    }
}

// MARK: - 发送行为（仅繁忙时 queue / steer）

struct SettingsSendingPage: View {
    @ObservedObject var chat: ChatStore
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var busyNotice: String?
    @State private var busyError: String?

    private var busySelection: Binding<BusyEnterMode> {
        Binding(get: { chat.busyEnterMode }, set: { mode in
            guard mode != chat.busyEnterMode, !chat.busyEnterSaving else { return }
            Task { await saveBusyEnter(mode) }
        })
    }

    var body: some View {
        SettingsDetailScaffold(title: "发送行为") {
            VStack(alignment: .leading, spacing: 22) {
                HMSettingsGroup(
                    header: "生成中发送",
                    footer: "保存时写入官方 ui-conversation.busyEnter，并回读 settings/describe 确认；失败保留旧值。发送时作为 session/prompt 的 mode 字段。"
                ) {
                    HMSettingControlBlock(title: "默认方式") {
                        HMSegmentedPicker(
                            options: BusyEnterMode.allCases,
                            selection: busySelection,
                            title: { $0.title },
                            icon: { $0.icon }
                        )
                        .disabled(chat.busyEnterSaving)
                        .opacity(chat.busyEnterSaving ? 0.55 : 1)
                    }
                    HMDivider(leadingInset: 14)
                    statusRow
                    if let message = busyError ?? chat.busyEnterError {
                        HMDivider(leadingInset: 14)
                        HMNotice(text: message, tone: .error, icon: "exclamationmark.triangle.fill")
                            .padding(11)
                    }
                    if let busyNotice {
                        HMDivider(leadingInset: 14)
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(HMColor.success)
                                .padding(.top, 1)
                            Text(busyNotice)
                                .font(.system(size: 12.5, weight: .regular))
                                .foregroundStyle(HMColor.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                    }
                }

                HMSettingsGroup(header: "两种方式的区别", footer: "生成中且草稿非空时，输入栏会并排显示本次模式胶囊、发送按钮与停止按钮。默认跟随这里的设置；点胶囊可临时改为相反模式，仅对本次发送生效。") {
                    modeExplainRow(mode: .queue)
                    HMDivider(leadingInset: 46)
                    modeExplainRow(mode: .steer)
                }
            }
        }
        .task { await chat.refreshBusyEnterSetting() }
    }

    private var statusRow: some View {
        return HStack(spacing: 8) {
            if chat.busyEnterSaving {
                ProgressView().controlSize(.mini).tint(HMColor.accent)
                Text("正在保存并回读官方设置…")
            } else {
                Circle()
                    .fill(chat.busyEnterError == nil ? HMColor.success : HMColor.warning)
                    .frame(width: 6, height: 6)
                Text(chat.busyEnterError == nil ? "当前生效：\(chat.busyEnterMode.title)" : "当前仍为：\(chat.busyEnterMode.title)")
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(HMColor.textSecondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func modeExplainRow(mode: BusyEnterMode) -> some View {
        return HStack(alignment: .top, spacing: 10) {
            HMSettingGlyph(systemName: mode.icon, tint: mode == .steer ? HMColor.accent : HMColor.textSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(mode.title)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                Text(mode.detail)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    @MainActor
    private func saveBusyEnter(_ mode: BusyEnterMode) async {
        busyNotice = nil
        busyError = nil
        HMHaptics.select()
        do {
            try await chat.setBusyEnterMode(mode)
            HMHaptics.success()
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                busyNotice = "已保存并回读官方设置：生成中默认「\(mode.title)」"
            }
        } catch {
            HMHaptics.error()
            busyError = error.localizedDescription
        }
    }
}

// MARK: - 默认权限（仅新会话默认权限）

struct SettingsPermissionPage: View {
    @ObservedObject var chat: ChatStore
    @State private var permissionNotice: String?
    @State private var permissionError: String?
    @State private var savingDefaultPermission = false

    private var defaultPermissionTint: Color {
        let value = chat.defaultPermission
        return (value == "danger-full-access" || value == "auto") ? HMColor.warning : HMColor.accent
    }

    private var defaultPermissionOptionsList: [PermissionOption] {
        if !chat.defaultPermissionOptions.isEmpty { return chat.defaultPermissionOptions }
        if !chat.permissionOptions.isEmpty { return chat.permissionOptions }
        return [
            PermissionOption(value: "read-only", name: "只读", description: nil),
            PermissionOption(value: "workspace-write", name: "工作区内修改", description: nil),
            PermissionOption(value: "danger-full-access", name: "完全访问", description: nil)
        ]
    }

    private var currentDefaultPermissionName: String {
        let value = chat.defaultPermission
        if let hit = defaultPermissionOptionsList.first(where: { $0.value == value }) { return hit.name }
        return ChatStore.permissionDisplayName(value: value, fallback: value)
    }

    var body: some View {
        SettingsDetailScaffold(title: "默认权限") {
            VStack(alignment: .leading, spacing: 22) {
                HMSettingsGroup(
                    header: "新会话",
                    footer: "只决定之后新建会话的默认权限，不影响已有会话。当前会话的权限仍在输入栏盾牌按钮里即时切换；选为完全访问或自动前会再次确认。"
                ) {
                    NavigationLink {
                        SettingsDefaultPermissionPickerPage(
                            chat: chat,
                            options: defaultPermissionOptionsList,
                            savingDefaultPermission: $savingDefaultPermission,
                            permissionNotice: $permissionNotice,
                            permissionError: $permissionError
                        )
                    } label: {
                        HStack(spacing: 10) {
                            HMPermissionGlyph(value: chat.defaultPermission, size: 26)
                            Text("新会话默认权限")
                                .font(.system(size: 15, weight: .regular))
                                .foregroundStyle(HMColor.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            if savingDefaultPermission {
                                ProgressView().controlSize(.mini).tint(HMColor.textSecondary)
                            } else {
                                Text(currentDefaultPermissionName)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(defaultPermissionTint)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(HMColor.textTertiary)
                            }
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 54)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(HMScaleButtonStyle(pressedScale: 0.995))
                    .disabled(savingDefaultPermission)
                    .accessibilityLabel("新会话默认权限：\(currentDefaultPermissionName)，轻点进入选择")

                    if let permissionError {
                        HMDivider(leadingInset: 14)
                        HMNotice(text: permissionError, tone: .error, icon: "exclamationmark.triangle.fill")
                            .padding(11)
                    }
                    if let permissionNotice {
                        HMDivider(leadingInset: 14)
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(HMColor.success)
                                .padding(.top, 1)
                            Text(permissionNotice)
                                .font(.system(size: 12.5, weight: .regular))
                                .foregroundStyle(HMColor.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                    }
                }
            }
        }
    }
}

/// 设置 → 默认权限 → 新会话默认权限：原生完整二级选择页（inset grouped 单选行），
/// 不再使用会话页的底部玻璃 sheet。保存状态与上一级页共享，二次确认、保存与失败提示语义不变。
struct SettingsDefaultPermissionPickerPage: View {
    @ObservedObject var chat: ChatStore
    let options: [PermissionOption]
    @Binding var savingDefaultPermission: Bool
    @Binding var permissionNotice: String?
    @Binding var permissionError: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pendingDefaultPermission: PermissionOption?

    var body: some View {
        SettingsDetailScaffold(title: "新会话默认权限") {
            VStack(alignment: .leading, spacing: 14) {
                statusArea

                HMSettingsGroup(
                    header: "选择默认权限",
                    footer: "保存到官方 permission 设置；只对之后新建的会话生效，已有会话保持各自权限。当前会话的权限仍在输入栏盾牌按钮里即时切换。选择「完全访问」或「自动」前会再次确认；保存失败不会改变当前默认值。"
                ) {
                    ForEach(options.indices, id: \.self) { index in
                        optionRow(options[index])
                        if index < options.count - 1 { HMDivider(leadingInset: 55) }
                    }
                }
            }
        }
        .confirmationDialog("设置新会话默认权限？", isPresented: Binding(get: { pendingDefaultPermission != nil }, set: { if !$0 { pendingDefaultPermission = nil } }), titleVisibility: .visible) {
            if let option = pendingDefaultPermission {
                Button("确认将「\(option.name)」设为默认") {
                    let target = option
                    pendingDefaultPermission = nil
                    applyDefaultPermission(target)
                }
                Button("取消", role: .cancel) { pendingDefaultPermission = nil }
            }
        } message: {
            Text("更高权限会应用到之后新建的会话，可能允许模型修改工作区之外的文件或执行更多操作，请确认。")
        }
    }

    @ViewBuilder
    private var statusArea: some View {
        if savingDefaultPermission {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini).tint(HMColor.accent)
                Text("正在保存默认权限…")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
        } else if let permissionError {
            HMNotice(text: permissionError, tone: .error, icon: "exclamationmark.triangle.fill")
        } else if let permissionNotice {
            HMNotice(text: permissionNotice, tone: .success, icon: "checkmark.circle.fill")
        }
    }

    @ViewBuilder
    private func optionRow(_ option: PermissionOption) -> some View {
        let isSelected = option.value == chat.defaultPermission
        let hint = hmPermissionHint(value: option.value, fallback: option.description)
        Button {
            chooseDefaultPermission(option)
        } label: {
            HStack(alignment: .top, spacing: 11) {
                HMPermissionGlyph(value: option.value, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.name)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(HMColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !hint.isEmpty {
                        Text(hint)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineSpacing(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 6)
                Group {
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(HMColor.accent)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 18, height: 18)
                .padding(.top, 1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(HMScaleButtonStyle(pressedScale: 0.995))
        .disabled(savingDefaultPermission)
        .accessibilityLabel("\(option.name)\(isSelected ? "，当前默认" : "")")
        .accessibilityHint(hint.isEmpty ? "" : hint)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func chooseDefaultPermission(_ option: PermissionOption) {
        guard option.value != chat.defaultPermission, !savingDefaultPermission else { return }
        HMHaptics.select()
        if option.value == "danger-full-access" || option.value == "auto" {
            pendingDefaultPermission = option
        } else {
            applyDefaultPermission(option)
        }
    }

    private func applyDefaultPermission(_ option: PermissionOption) {
        guard !savingDefaultPermission else { return }
        savingDefaultPermission = true
        permissionError = nil
        permissionNotice = nil
        HMHaptics.select()
        Task {
            defer { savingDefaultPermission = false }
            do {
                try await chat.setDefaultPermission(option.value)
                HMHaptics.success()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    permissionNotice = "已保存：新会话默认使用「\(option.name)」（当前会话的权限不变）"
                }
            } catch {
                HMHaptics.error()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    permissionError = "保存默认权限失败：\(error.localizedDescription)"
                }
            }
        }
    }
}

// MARK: - 图片与附件（仅发送图片质量）

struct SettingsImageAttachmentsPage: View {
    @ObservedObject var chat: ChatStore
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        SettingsDetailScaffold(title: "图片与附件") {
            VStack(alignment: .leading, spacing: 22) {
                HMSettingsGroup(
                    header: "发送图片质量",
                    footer: "图片在发送前于本机压缩，均不超过官方单图预算（≤2000px、≤720KiB），不提供原图直传。预览、分享与保存使用同一份已压缩数据。"
                ) {
                    HMSettingControlBlock(title: "默认质量", subtitle: settings.imageSendQuality.detail) {
                        HMSegmentedPicker(
                            options: ImageSendQuality.allCases,
                            selection: $settings.imageSendQuality,
                            title: { $0.title }
                        )
                    }
                }
                HMSettingsGroup(header: "规格对照") {
                    specRow(title: "标准", value: "最长边 1600px · 约 ≤420KB")
                    HMDivider(leadingInset: 14)
                    specRow(title: "高质量", value: "最长边 2000px · 约 ≤720KB")
                }
            }
        }
    }

    private func specRow(title: String, value: String) -> some View {
        return HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 14.5, weight: .regular))
                .foregroundStyle(HMColor.textPrimary)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 12.5, weight: .regular).monospacedDigit())
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
    }
}

// MARK: - 存储与会话（回收站与归档入口）

struct SettingsStoragePage: View {
    @ObservedObject var chat: ChatStore
    @State private var showSessionManagement = false

    var body: some View {
        SettingsDetailScaffold(title: "存储与会话") {
            VStack(alignment: .leading, spacing: 22) {
                HMSettingsGroup(
                    header: "会话数据",
                    footer: "移入回收站的会话可恢复到原工作区；彻底删除前会再次确认，且无法恢复。归档会话不再显示在会话列表，可取消归档重新取回。"
                ) {
                    Button {
                        HMHaptics.tap()
                        showSessionManagement = true
                    } label: {
                        HStack(spacing: 10) {
                            HMSettingGlyph(systemName: "archivebox")
                            VStack(alignment: .leading, spacing: 1) {
                                Text("回收站与归档")
                                    .font(.system(size: 15, weight: .regular))
                                    .foregroundStyle(HMColor.textPrimary)
                                Text("恢复或彻底删除回收站条目、取消归档")
                                    .font(.system(size: 11.5, weight: .regular))
                                    .foregroundStyle(HMColor.textTertiary)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(HMColor.textTertiary)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 56)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(HMScaleButtonStyle(pressedScale: 0.995))
                    .accessibilityLabel("回收站与归档")
                }
            }
        }
        .sheet(isPresented: $showSessionManagement) {
            SessionManagementView(chat: chat)
        }
    }
}

// MARK: - 诊断与关于

struct SettingsDiagnosticsPage: View {
    @ObservedObject var chat: ChatStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var notice: String?

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(short) (\(build))"
    }

    var body: some View {
        SettingsDetailScaffold(title: "诊断与关于") {
            VStack(alignment: .leading, spacing: 22) {
                HMSettingsGroup(
                    header: "诊断",
                    footer: "日志包含 node-host 状态与最近 64KB 的 engine.log（已脱敏 token），可能含工作区路径与提示词片段，请只发给可信的人。"
                ) {
                    Button {
                        Diagnostics.copyToPasteboard()
                        HMHaptics.success()
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                            notice = "运行日志已复制到剪贴板，可直接粘贴发出。"
                        }
                    } label: {
                        HStack(spacing: 10) {
                            HMSettingGlyph(systemName: "doc.on.doc")
                            VStack(alignment: .leading, spacing: 1) {
                                Text("复制运行日志")
                                    .font(.system(size: 15, weight: .regular))
                                    .foregroundStyle(HMColor.textPrimary)
                                Text("node-host 状态与最近 64KB engine.log")
                                    .font(.system(size: 11.5, weight: .regular))
                                    .foregroundStyle(HMColor.textTertiary)
                            }
                            Spacer(minLength: 8)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 56)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(HMScaleButtonStyle(pressedScale: 0.995))
                    .accessibilityLabel("复制运行日志")

                    if let notice {
                        HMDivider(leadingInset: 14)
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(HMColor.success)
                                .padding(.top, 1)
                            Text(notice)
                                .font(.system(size: 12.5, weight: .regular))
                                .foregroundStyle(HMColor.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                    }
                }

                HMSettingsGroup(
                    header: "本机",
                    footer: "API Key 保存在本机钥匙串；模型与能力配置写入官方 llm-pi-ai 设置并刷新 models/catalog。"
                ) {
                    infoRow(title: "引擎", value: "官方 DSH Web · 127.0.0.1")
                    HMDivider(leadingInset: 14)
                    infoRow(title: "运行位置", value: "本机 iPhone")
                    HMDivider(leadingInset: 14)
                    infoRow(title: "版本", value: versionText)
                }
            }
        }
    }

    private func infoRow(title: String, value: String) -> some View {
        return HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 14.5, weight: .regular))
                .foregroundStyle(HMColor.textPrimary)
            Spacer(minLength: 10)
            Text(value)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
        .accessibilityElement(children: .combine)
    }
}
