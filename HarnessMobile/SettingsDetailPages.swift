import SwiftUI

/// 设置二级页统一骨架：固定实底页头（返回 + 居中标题）+ 纯色画布滚动内容；不使用系统玻璃导航条。
struct SettingsDetailScaffold<Content: View>: View {
    let title: String
    let scrolls: Bool
    let content: Content
    @Environment(\.dismiss) private var dismiss

    init(title: String, scrolls: Bool = true, @ViewBuilder content: () -> Content) {
        self.title = title
        self.scrolls = scrolls
        self.content = content()
    }

    var body: some View {
        ZStack {
            HMBackdrop()
            VStack(spacing: 0) {
                ZStack {
                    Text(title)
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    HStack {
                        Button {
                            HMHaptics.tap()
                            dismiss()
                        } label: {
                            HMBarIcon(systemName: "chevron.left", size: 36, iconSize: 15)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(HMScaleButtonStyle())
                        .accessibilityLabel("返回设置")
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 2)
                .padding(.bottom, 4)
                .background {
                    HMHeaderBarBackdrop(fill: HMColor.canvas, hairlineOnBottom: true)
                        .ignoresSafeArea(edges: .top)
                }

                if scrolls {
                    ScrollView {
                        content
                            .padding(.horizontal, HMMetrics.pagePadding)
                            .padding(.top, 14)
                            .padding(.bottom, 28)
                            .frame(maxWidth: 720, alignment: .leading)
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    content
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// 模型与供应商：复用 ProvidersView 的真实内容（其自带滚动与卡片），外层用统一实底页头包裹。
struct SettingsModelProvidersPage: View {
    @ObservedObject var chat: ChatStore

    var body: some View {
        SettingsDetailScaffold(title: "模型与供应商", scrolls: false) {
            ProvidersView(chat: chat, embedded: true)
        }
    }
}

// MARK: - 外观

struct SettingsAppearancePage: View {
    @ObservedObject var chat: ChatStore
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        SettingsDetailScaffold(title: "外观") {
            VStack(alignment: .leading, spacing: 16) {
                themeCard
                glassTabCard
                fontCard
            }
        }
    }

    private var themeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HMSettingRowHeader(icon: settings.appearance.icon,
                               title: "主题外观",
                               subtitle: settings.appearance.detail,
                               tint: HMColor.accent)
            HMSegmentedPicker(
                options: AppAppearance.allCases,
                selection: $settings.appearance,
                title: { $0.title },
                icon: { $0.icon }
            )
            Text("立即应用到整个 App（背景、卡片、文字与弹层），保存在本机，下次启动继续生效。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private var glassTabCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 11) {
                HMIconTile(systemName: "rectangle.on.rectangle", tint: HMColor.accent, size: 34, iconSize: 14)
                VStack(alignment: .leading, spacing: 2) {
                    Text("液态玻璃 Tab")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text(settings.glassMaterialEnabled
                         ? "底部 Tab 使用系统原生 Liquid Glass（iOS 26+）"
                         : "底部 Tab 固定为不透明实底")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                Toggle("", isOn: $settings.glassMaterialEnabled)
                    .labelsHidden()
                    .tint(HMColor.accent)
                    .accessibilityLabel("液态玻璃 Tab")
                    .accessibilityValue(settings.glassMaterialEnabled ? "已开启" : "已关闭")
            }
            Text("只作用于底部 Tab：开启使用系统原生 Tab 栏（iOS 26+ 的 Liquid Glass，旧系统为系统默认样式）；关闭后固定为不透明实底。其余页头、输入栏、面板与弹层统一实底卡片，不使用 Material 假玻璃。系统开启「降低透明度」或「增强对比度」时会自动回退实底 Tab。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private var fontCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HMSettingRowHeader(icon: "textformat.size",
                               title: "会话字号",
                               subtitle: "调整消息正文、行内代码、代码块、过程详情与输入框的字号",
                               tint: HMColor.accent)
            HMSegmentedPicker(
                options: ChatTextSize.allCases,
                selection: $settings.chatTextSize,
                title: { $0.title }
            )
            Text("预览：探索未至之境，让想法一步步落地。")
                .font(.system(size: 17 * settings.chatFontScale, weight: .medium))
                .foregroundStyle(HMColor.textPrimary)
                .lineLimit(2)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text("工作步骤显示、过程展开方式、用量详细度与繁忙发送行为在「对话与显示」中调整。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }
}

// MARK: - 对话与显示（原会话显示面板的全部全局项已迁入）

struct SettingsConversationPage: View {
    @ObservedObject var chat: ChatStore
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var permissionNotice: String?
    @State private var permissionError: String?
    @State private var savingDefaultPermission = false
    @State private var pendingDefaultPermission: PermissionOption?
    @State private var showDefaultPermissionPicker = false
    @State private var pendingDefaultPickerChoice: PermissionOption?
    @State private var busyNotice: String?
    @State private var busyError: String?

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

    private var busySelection: Binding<BusyEnterMode> {
        Binding(get: { chat.busyEnterMode }, set: { mode in
            guard mode != chat.busyEnterMode, !chat.busyEnterSaving else { return }
            Task { await saveBusyEnter(mode) }
        })
    }

    var body: some View {
        SettingsDetailScaffold(title: "对话与显示") {
            VStack(alignment: .leading, spacing: 16) {
                stepsCard
                expansionCard
                usageCard
                busyCard
                permissionCard
                imageQualityCard
                Text("以上偏好保存在本机或官方设置并立即生效；主题外观、液态玻璃 Tab 与会话字号在「外观」中调整。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textTertiary)
                    .lineSpacing(2)
                    .padding(.horizontal, 4)
            }
        }
        .task { await chat.refreshBusyEnterSetting() }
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
        .sheet(isPresented: $showDefaultPermissionPicker, onDismiss: { handlePendingDefaultPermission() }) {
            PermissionPickerSheet(
                title: "新会话默认权限",
                subtitle: "保存到官方 permission 设置；只对之后新建的会话生效，已有会话保持各自权限。",
                options: defaultPermissionOptionsList,
                selectedValue: chat.defaultPermission,
                footerNote: "当前会话的权限仍在输入栏的权限菜单里切换。选择「完全访问」等较高权限前会再次确认；保存失败不会改变当前默认值。",
                onChoose: { option in pendingDefaultPickerChoice = option }
            )
            .environmentObject(settings)
        }
    }

    private var stepsCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HMSettingRowHeader(icon: "list.bullet.rectangle",
                               title: "工作步骤显示",
                               subtitle: settings.activityVisibility.detail,
                               tint: HMColor.textSecondary)
            HMSegmentedPicker(
                options: ActivityVisibility.allCases,
                selection: $settings.activityVisibility,
                title: { $0.title }
            )
            Text("无论过程如何收起或隐藏，最终回复始终显示在下方；用时、用量与文件改动卡片不受影响。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private var expansionCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HMSettingRowHeader(icon: "chevron.up.chevron.down",
                               title: "过程展开方式",
                               subtitle: settings.activityExpansion.detail,
                               tint: HMColor.textSecondary)
            HMSegmentedPicker(
                options: ActivityExpansion.allCases,
                selection: $settings.activityExpansion,
                title: { $0.title }
            )
            .opacity(settings.activityVisibility == .full ? 1 : 0.42)
            .disabled(settings.activityVisibility != .full)
            Text(settings.activityVisibility != .full
                 ? "仅在「工作步骤显示 = 完整」时可展开；当前只保留一行状态摘要，或不显示过程块。"
                 : "自动收起：生成中自动展开，完成后自动收起；仍可轻点过程标题行手动覆盖。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private var usageCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HMSettingRowHeader(icon: "chart.bar.fill",
                               title: "用量与性能显示",
                               subtitle: settings.usageDetail.detail,
                               tint: HMColor.textSecondary)
            HMSegmentedPicker(
                options: UsageDetail.allCases,
                selection: $settings.usageDetail,
                title: { $0.title }
            )
        }
        .padding(13)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private var busyCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HMSettingRowHeader(icon: "paperplane.fill",
                               title: "繁忙时发送行为",
                               subtitle: "生成中发送：排队发送，或由官方引擎立即插话",
                               tint: HMColor.accent)
            HMSegmentedPicker(
                options: BusyEnterMode.allCases,
                selection: busySelection,
                title: { $0.title },
                icon: { $0.icon }
            )
            .disabled(chat.busyEnterSaving)
            .opacity(chat.busyEnterSaving ? 0.55 : 1)

            HStack(spacing: 7) {
                if chat.busyEnterSaving {
                    ProgressView().controlSize(.mini).tint(HMColor.accent)
                    Text("正在保存并回读官方设置…")
                } else {
                    Text("当前生效：\(chat.busyEnterMode.title)")
                }
                Spacer(minLength: 4)
                HMBadge(text: "官方 ui-conversation.busyEnter", tint: HMColor.textSecondary)
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(HMColor.textSecondary)

            Text(chat.busyEnterMode.detail + " 发送时写入 session/prompt 的 mode 字段（queue / steer）；保存后回读官方 settings/describe 确认，失败保留旧值。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            if let message = busyError ?? chat.busyEnterError {
                HMNotice(text: message, tone: .error, icon: "exclamationmark.triangle.fill")
                    .transition(.opacity)
            }
            if let busyNotice {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(HMColor.success)
                        .padding(.top, 1)
                    Text(busyNotice)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(HMColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(HMColor.success.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(HMColor.success.opacity(0.18), lineWidth: 0.8))
                .transition(.opacity)
            }

            Text("生成中，输入栏右侧会并排显示本次发送方式胶囊（排队/插话，点按可临时反选）、发送按钮与停止按钮；默认方式跟随此处设置。发送回执 accepted=true 前保留草稿，失败恢复原文与图片，不打断当前回复。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private var permissionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 11) {
                HMIconTile(systemName: "checkmark.shield.fill", tint: defaultPermissionTint, size: 34, iconSize: 14)
                VStack(alignment: .leading, spacing: 2) {
                    Text("新会话默认权限")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text("保存到官方 permission 设置；只对之后新建的会话生效，已有会话保持各自权限。")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                defaultPermissionMenu
            }
            Text("当前会话的权限仍在输入栏的盾牌菜单里即点即切；这里只决定新会话的默认值。选为「完全访问」等较高权限前会再次确认。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            if let permissionError {
                HMNotice(text: permissionError, tone: .error, icon: "exclamationmark.triangle.fill")
                    .transition(.opacity)
            }
            if let permissionNotice {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(HMColor.success)
                        .padding(.top, 1)
                    Text(permissionNotice)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(HMColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(HMColor.success.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(HMColor.success.opacity(0.18), lineWidth: 0.8))
                .transition(.opacity)
            }
        }
        .padding(13)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private var imageQualityCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HMSettingRowHeader(icon: "photo.on.rectangle.angled",
                               title: "图片发送质量",
                               subtitle: settings.imageSendQuality.detail,
                               tint: HMColor.accent)
            HMSegmentedPicker(
                options: ImageSendQuality.allCases,
                selection: $settings.imageSendQuality,
                title: { $0.title }
            )
            Text("都在官方单图预算内（≤2000px、≤720KiB），只影响发送前的本地压缩，不提供原图直传。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private var defaultPermissionMenu: some View {
        return Button {
            HMHaptics.tap()
            showDefaultPermissionPicker = true
        } label: {
            HStack(spacing: 5) {
                HMPermissionGlyph(value: chat.defaultPermission, size: 24)
                Text(currentDefaultPermissionName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                if savingDefaultPermission {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                }
            }
            .foregroundStyle(defaultPermissionTint)
            .padding(.leading, 5)
            .padding(.trailing, 10)
            .frame(height: 32)
            .background(defaultPermissionTint.opacity(0.11), in: Capsule())
            .overlay(Capsule().strokeBorder(defaultPermissionTint.opacity(0.24), lineWidth: 0.8))
            .contentShape(Capsule())
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(savingDefaultPermission)
        .accessibilityLabel("新会话默认权限：\(currentDefaultPermissionName)，轻点切换")
    }

    private func handlePendingDefaultPermission() {
        guard let option = pendingDefaultPickerChoice else { return }
        pendingDefaultPickerChoice = nil
        chooseDefaultPermission(option)
    }

    private func chooseDefaultPermission(_ option: PermissionOption) {
        guard option.value != chat.defaultPermission, !savingDefaultPermission else { return }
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

// MARK: - 诊断与关于

struct SettingsDiagnosticsPage: View {
    @ObservedObject var chat: ChatStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var notice: String?
    @State private var showSessionManagement = false

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(short) (\(build))"
    }

    var body: some View {
        SettingsDetailScaffold(title: "诊断与关于") {
            VStack(alignment: .leading, spacing: 16) {
                HMSectionLabel(title: "会话数据")
                manageCard
                HMSectionLabel(title: "诊断")
                diagnosticsCard
                HMNotice(text: "包含 node-host 状态与最近 64KB 的 engine.log（已脱敏 token），可能含工作区路径和提示词片段，请只发给可信的人。", tone: .info, icon: "lock.shield")
                HMSectionLabel(title: "本机")
                aboutCard
                HMNotice(text: "API Key 通过官方 credentials/set 保存在本机；模型与能力配置写入官方 llm-pi-ai 设置并刷新 models/catalog。", tone: .info, icon: "key.fill")
            }
        }
        .sheet(isPresented: $showSessionManagement) {
            SessionManagementView(chat: chat)
        }
    }

    private var manageCard: some View {
        Button {
            HMHaptics.tap()
            showSessionManagement = true
        } label: {
            HStack(spacing: 12) {
                HMIconTile(systemName: "archivebox.fill", tint: HMColor.accent, size: 36, iconSize: 15)
                VStack(alignment: .leading, spacing: 2) {
                    Text("回收站与归档")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text("恢复误删会话、取消归档、彻底删除回收站条目")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .padding(13)
            .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .accessibilityLabel("回收站与归档")
    }

    private var diagnosticsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                Diagnostics.copyToPasteboard()
                HMHaptics.success()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    notice = "运行日志已复制到剪贴板，可直接粘贴发出。"
                }
            } label: {
                HStack(spacing: 12) {
                    HMIconTile(systemName: "doc.on.doc", tint: HMColor.textSecondary, size: 36, iconSize: 15)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("复制运行日志")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Text("node-host 状态与最近 64KB 的 engine.log")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(HMColor.textTertiary)
                }
                .padding(13)
                .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())

            if let notice {
                HMDivider(leadingInset: 13)
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(HMColor.success)
                        .padding(.top, 1)
                    Text(notice)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(HMColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 11)
                .transition(.opacity)
            }
        }
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private var aboutCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            aboutRow(icon: "internaldrive.fill", title: "引擎", value: "官方 DSH Web · 127.0.0.1")
            HMDivider(leadingInset: 50)
            aboutRow(icon: "iphone", title: "运行位置", value: "本机 iPhone")
            HMDivider(leadingInset: 50)
            aboutRow(icon: "number", title: "版本", value: versionText)
        }
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private func aboutRow(icon: String, title: String, value: String) -> some View {
        return HStack(spacing: 11) {
            HMIconTile(systemName: icon, tint: HMColor.textSecondary, size: 28, iconSize: 11)
            Text(title)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                .foregroundStyle(HMColor.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}
