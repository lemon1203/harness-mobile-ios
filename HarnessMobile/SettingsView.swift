import SwiftUI

/// 设置 Tab（全局面板）：外观主题、会话字号、新会话默认权限、模型供应商、诊断与本机信息。
/// 只放“全局项”；当前会话的工作步骤显示、用量详细度与发送行为在聊天页右上角「⋯」的会话显示面板中调整。
struct SettingsView: View {
    @ObservedObject var chat: ChatStore
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var notice: String?
    @State private var permissionNotice: String?
    @State private var permissionError: String?
    @State private var savingDefaultPermission = false
    @State private var pendingDefaultPermission: PermissionOption?
    @State private var showDefaultPermissionPicker = false
    @State private var pendingDefaultPickerChoice: PermissionOption?
    @State private var showAdvanced = false

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(short) (\(build))"
    }

    private var modelCountTint: Color {
        chat.models.isEmpty ? HMColor.warning : HMColor.accent
    }

    private var defaultPermissionTint: Color {
        let value = chat.defaultPermission
        return (value == "danger-full-access" || value == "auto") ? HMColor.warning : HMColor.accent
    }

    /// 官方 catalog 的 defaultOptions 优先；未返回时退回当前会话权限选项，最后退回内置中文名称，保证菜单可用。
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

    private var advancedRows: [(title: String, detail: String, badge: String)] {
        [
            (title: "界面语言", detail: "当前界面为简体中文；多语言切换暂未接入。", badge: "暂缓"),
            (title: "网页链接打开方式", detail: "回复中的链接沿用系统默认打开方式；应用内浏览器 / 指定浏览器暂未接入。", badge: "暂缓"),
            (title: "会话日志上传（Session Log）", detail: "官方桌面端的 Session Log 上传开关，App 暂未接入。", badge: "暂缓"),
            (title: "导入 DeepSeek 会话", detail: "从桌面端或其他客户端导入历史会话，App 暂未接入。", badge: "暂缓"),
            (title: "更新渠道", detail: "当前随 App 安装渠道更新；渠道切换与检查更新暂未接入。", badge: "暂缓"),
            (title: "键盘快捷键", detail: "移动端以触控为主，桌面端快捷键不适用。", badge: "不适用")
        ]
    }

    var body: some View {
        NavigationStack {
            ZStack {
                HMBackdrop()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        appearanceSection
                        fontSection
                        permissionSection
                        modelSection
                        diagnosticsSection
                        aboutSection
                        advancedSection
                    }
                    .padding(.horizontal, HMMetrics.pagePadding)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                    .frame(maxWidth: 720, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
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
    }

    // MARK: - 顶部

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("设置")
                .font(HMFont.pageTitle)
                .foregroundStyle(HMColor.textPrimary)
            Text("外观、字号、默认权限、模型与本机信息")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
        }
        .padding(.top, 6)
    }

    // MARK: - 外观（全局主题）

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HMSectionLabel(title: "外观")
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 11) {
                    HMIconTile(systemName: settings.appearance.icon, tint: HMColor.accent, size: 34, iconSize: 14)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("主题外观")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Text(settings.appearance.detail)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                    }
                    Spacer(minLength: 6)
                    HMBadge(text: settings.appearance.title, tint: HMColor.accent)
                }
                HMSegmentedPicker(
                    options: AppAppearance.allCases,
                    selection: $settings.appearance,
                    title: { $0.title },
                    icon: { $0.icon }
                )
                Text("立即应用到整个 App（背景、卡片、弹层、输入栏与底部 Tab），保存在本机，下次启动继续生效。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textTertiary)
                    .lineSpacing(2)
                HMDivider()
                    .padding(.vertical, 2)
                HStack(spacing: 11) {
                    HMIconTile(systemName: "rectangle.on.rectangle", tint: HMColor.accent, size: 34, iconSize: 14)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("玻璃材质")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Text(settings.glassMaterialEnabled
                             ? "通透毛玻璃：标签栏、导航头、悬浮输入栏、模型面板与弹层统一材质"
                             : "纯色卡片：所有 chrome 与弹层使用干净不透明实底")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Toggle("", isOn: $settings.glassMaterialEnabled)
                        .labelsHidden()
                        .tint(HMColor.accent)
                        .accessibilityLabel("玻璃材质")
                        .accessibilityValue(settings.glassMaterialEnabled ? "已开启" : "已关闭")
                }
                Text("默认开启并保存在本机。关闭后 Tab、页头、输入栏、模型面板与 Sheet 全部统一切换为纯色实底；系统开启「降低透明度」或「增强对比度」时也会自动回退纯色。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textTertiary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(13)
            .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
        }
    }

    // MARK: - 会话字号（全局）

    private var fontSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HMSectionLabel(title: "会话阅读")
            VStack(alignment: .leading, spacing: 12) {
                HMSettingRowHeader(icon: "textformat.size", title: "会话字号", subtitle: "调整消息正文、行内代码、代码块、过程详情与输入框的字号")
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
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                        .padding(.top, 1)
                    Text("工作步骤怎么显示、过程是否展开、用量详细度与繁忙时发送行为，可在聊天页右上角「⋯」里随时调整，无需回到设置。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.textTertiary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(13)
            .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
        }
    }

    // MARK: - 权限（新会话默认权限）

    private var permissionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HMSectionLabel(title: "权限")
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
                    ProgressView()
                        .controlSize(.mini)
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

    /// sheet 完全收起后再处理选择，避免危险权限的确认弹窗与 sheet 收起动画冲突。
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

    // MARK: - 模型

    private var modelSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HMSectionLabel(title: "模型")
            modelCard
            Text("进入后显示已添加的模型供应商；点开供应商管理模型列表，再点单个模型设置文本/图片输入和思考档位。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .padding(.horizontal, 4)
        }
    }

    private var modelCard: some View {
        NavigationLink {
            ProvidersView(chat: chat, embedded: true)
        } label: {
            HStack(spacing: 12) {
                HMIconTile(systemName: "cpu", tint: HMColor.accent, size: 38, iconSize: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text("模型供应商")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text("管理 API Key、模型列表、输入能力与思考档位")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 6)
                Text(chat.models.isEmpty ? "未配置" : "\(chat.models.count) 个模型")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(modelCountTint)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(modelCountTint.opacity(0.11), in: Capsule())
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .padding(13)
            .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
    }

    // MARK: - 诊断

    private var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HMSectionLabel(title: "诊断")
            diagnosticsCard
            HMNotice(text: "包含 node-host 状态与最近 64KB 的 engine.log（已脱敏 token），可能含工作区路径和提示词片段，请只发给可信的人。", tone: .info, icon: "lock.shield")
        }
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
                    HMIconTile(systemName: "doc.on.doc", tint: HMColor.textSecondary, size: 38, iconSize: 15)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("复制运行日志")
                            .font(.system(size: 15.5, weight: .semibold))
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

    // MARK: - 本机

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HMSectionLabel(title: "本机")
            aboutCard
            HMNotice(text: "API Key 通过官方 credentials/set 保存在本机；模型与能力配置写入官方 llm-pi-ai 设置并刷新 models/catalog。", tone: .info, icon: "key.fill")
        }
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

    // MARK: - 更多桌面端设置（折叠的暂缓清单，明确不提供假开关）

    private var advancedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HMSectionLabel(title: "更多桌面端设置")
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    HMHaptics.tap()
                    withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                        showAdvanced.toggle()
                    }
                } label: {
                    HStack(spacing: 11) {
                        HMIconTile(systemName: "wrench.and.screwdriver", tint: HMColor.textSecondary, size: 32, iconSize: 13)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("桌面端专属能力")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(HMColor.textPrimary)
                            Text("语言、链接打开、日志上传、导入、更新渠道、快捷键")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(HMColor.textSecondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        Spacer(minLength: 6)
                        Text("\(advancedRows.count) 项")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(HMColor.textTertiary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(HMColor.fillSoft, in: Capsule())
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(HMColor.textTertiary)
                            .rotationEffect(.degrees(showAdvanced ? 180 : 0))
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(showAdvanced ? "轻点收起清单" : "轻点查看暂未接入的桌面端能力清单")

                if showAdvanced {
                    HMDivider(leadingInset: 13)
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(advancedRows.indices, id: \.self) { index in
                            let row = advancedRows[index]
                            HStack(alignment: .top, spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.title)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(HMColor.textPrimary)
                                    Text(row.detail)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(HMColor.textSecondary)
                                        .lineSpacing(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 6)
                                HMBadge(text: row.badge, tint: HMColor.textTertiary)
                            }
                            .padding(.horizontal, 13)
                            .padding(.vertical, 10)
                            if index < advancedRows.count - 1 {
                                HMDivider(leadingInset: 13)
                            }
                        }
                    }
                    .transition(.opacity)
                    HMDivider(leadingInset: 13)
                    Text("以上为官方桌面端或后续版本能力，当前 App 暂未接入，仅作清单说明，不影响上方已生效的设置。")
                        .font(.system(size: 11))
                        .foregroundStyle(HMColor.textTertiary)
                        .lineSpacing(2)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
        }
    }
}
