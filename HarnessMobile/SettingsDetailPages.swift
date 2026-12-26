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
    @ObservedObject var chat: ConversationStore

    var body: some View {
        SettingsDetailScaffold(title: "模型与供应商", scrolls: false) {
            ProvidersView(chat: chat, embedded: true)
        }
    }
}

// MARK: - 外观（仅主题）

struct SettingsAppearancePage: View {
    @ObservedObject var chat: ConversationStore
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
    @ObservedObject var chat: ConversationStore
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
    @ObservedObject var chat: ConversationStore
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        SettingsDetailScaffold(title: "会话显示") {
            VStack(alignment: .leading, spacing: 22) {
                scopeGroup
                if settings.activityDisplayScope == .unified {
                    unifiedActivityGroup
                } else {
                    backendActivityGroup(
                        .local,
                        footer: "只影响本机手机上的 DSH 对话；远程电脑使用自己的设置。关闭“显示工作过程”时只保留最终回复；收起时回复保留策略由上方“仅最终回答/全部回复”决定。"
                    )
                    backendActivityGroup(
                        .remote,
                        footer: "只影响远程电脑会话；修改这里不会影响本机手机。远程历史缺少插件顺序字段时会在展开处明确标注确定性近似。"
                    )
                }
                usageGroups
            }
        }
    }

    private var scopeGroup: some View {
        HMSettingsGroup(
            header: "作用范围",
            footer: "统一设置：本机与远程共用同一套“显示工作过程”、四档步骤展示、折叠后回复与用量口径。分开设置：本机手机与远程电脑各存一套，互不影响；未单独改过的一端跟随当前统一配置。切换作用域不会丢掉已保存的独立设置。"
        ) {
            HMSettingControlBlock(title: "会话显示作用域", subtitle: settings.activityDisplayScope.detail) {
                HMSegmentedPicker(
                    options: ActivityDisplayScope.allCases,
                    selection: $settings.activityDisplayScope,
                    title: { $0.title }
                )
            }
        }
    }

    private var unifiedActivityGroup: some View {
        activityGroup(
            header: "工作过程",
            footer: "统一设置：本机与远程会话共用这一套。四档对应官方 Chat：简洁仅组头摘要；标准组头+实时摘要；详细运行中平铺；完全展开无组头且历史过程直接可见。收起只隐藏过程，最终回复及用量与文件卡仍保留。",
            show: Binding(get: { settings.showWorkProcess },
                         set: { value in guard value != settings.showWorkProcess else { return }; settings.showWorkProcess = value }),
            mode: Binding(get: { settings.workStepsMode },
                          set: { value in guard value != settings.workStepsMode else { return }; settings.workStepsMode = value }),
            folded: Binding(get: { settings.foldedReplies },
                            set: { value in guard value != settings.foldedReplies else { return }; settings.foldedReplies = value })
        )
    }

    private func backendActivityGroup(_ backend: ActivityDisplayBackend, footer: String) -> some View {
        return activityGroup(
            header: backend.title,
            footer: footer,
            show: Binding(
                get: { settings.showsWorkProcess(for: backend) },
                set: { newValue in
                    guard newValue != settings.showsWorkProcess(for: backend) else { return }
                    settings.setShowWorkProcess(newValue, for: backend)
                }
            ),
            mode: Binding(
                get: { settings.workStepsMode(for: backend) },
                set: { newValue in
                    guard newValue != settings.workStepsMode(for: backend) else { return }
                    settings.setWorkStepsMode(newValue, for: backend)
                }
            ),
            folded: Binding(
                get: { settings.foldedReplies(for: backend) },
                set: { newValue in
                    guard newValue != settings.foldedReplies(for: backend) else { return }
                    settings.setFoldedReplies(newValue, for: backend)
                }
            )
        )
    }

    private func activityGroup(header: String,
                               footer: String,
                               show: Binding<Bool>,
                               mode: Binding<OfficialWorkStepsMode>,
                               folded: Binding<OfficialFoldedReplies>) -> some View {
        return HMSettingsGroup(header: header, footer: footer) {
            HMSettingControlBlock(title: "显示工作过程", subtitle: show.wrappedValue
                                  ? "显示并可展开工作步骤；关闭后只保留最终回复，标题仍显示官方完成/失败/停止状态。"
                                  : "已关闭：只保留最终回复与状态，不显示思考、工具或重试过程。") {
                HStack {
                    Spacer(minLength: 0)
                    Toggle("", isOn: show)
                        .labelsHidden()
                        .tint(HMColor.textPrimary)
                        .accessibilityLabel("显示工作过程")
                }
            }
            HMDivider(leadingInset: 14)
            HMSettingControlBlock(title: "工作步骤展示", subtitle: modeDescription(mode.wrappedValue)) {
                HMSegmentedPicker(
                    options: OfficialWorkStepsMode.allCases,
                    selection: mode,
                    title: { $0.title }
                )
                .opacity(show.wrappedValue ? 1 : 0.4)
                .disabled(!show.wrappedValue)
            }
            HMDivider(leadingInset: 14)
            HMSettingControlBlock(
                title: "收起后显示的回复",
                subtitle: foldedDescription(folded.wrappedValue)
            ) {
                HMSegmentedPicker(
                    options: OfficialFoldedReplies.allCases,
                    selection: folded,
                    title: { $0.title }
                )
                .opacity(show.wrappedValue ? 1 : 0.4)
                .disabled(!show.wrappedValue)
            }
        }
    }

    private func modeDescription(_ mode: OfficialWorkStepsMode) -> String {
        switch mode {
        case .compact:
            return "显示组头摘要，不显示实时详情与思考预览；组正文手动打开。"
        case .standard:
            return "显示组头摘要与标准模式实时详情、已结算思考首行预览；组正文手动打开。"
        case .detailed:
            return "运行中轮次不显示组头并直接显示过程正文；历史轮次保留组头，正文手动打开。"
        case .verbose:
            return "无组头；运行与历史过程全部直接显示；单独步骤仍需手动打开，不整轮收起。"
        }
    }

    private func foldedDescription(_ folded: OfficialFoldedReplies) -> String {
        switch folded {
        case .final:
            return "收起工作过程时只保留最终回复；阶段回复随过程隐藏，展开后按原位置显示。手机默认。"
        case .all:
            return "官方默认：所有助手回复保持可见，只收起思考、工具、重试与过程组。"
        }
    }

    @ViewBuilder
    private var usageGroups: some View {
        let footer = "详细显示轮次、步数、速度、总 token、缓存命中与上下文占用；简洁只显示速度、缓存命中与上下文占用（每轮详细显示用量、简洁只显示时间）。"
        if settings.activityDisplayScope == .unified {
            usageGroup(header: "用量与性能", footer: footer, selection: $settings.usageDetail)
        } else {
            usageGroup(header: "用量与性能 · 本机手机",
                       footer: footer + "只影响本机手机上的底部统计条、明细与每轮用量；远程电脑使用自己的口径。",
                       selection: usageBinding(for: .local))
            usageGroup(header: "用量与性能 · 远程电脑",
                       footer: footer + "只影响远程电脑会话的底部统计条、明细与每轮用量；修改这里不会影响本机手机。",
                       selection: usageBinding(for: .remote))
        }
    }

    private func usageBinding(for backend: ActivityDisplayBackend) -> Binding<UsageDetail> {
        Binding(
            get: { settings.usageDetail(for: backend) },
            set: { newValue in
                guard newValue != settings.usageDetail(for: backend) else { return }
                settings.setUsageDetail(newValue, for: backend)
            }
        )
    }

    private func usageGroup(header: String,
                            footer: String,
                            selection: Binding<UsageDetail>) -> some View {
        return HMSettingsGroup(header: header, footer: footer) {
            HMSettingControlBlock(title: "底部与每轮显示") {
                HMSegmentedPicker(
                    options: UsageDetail.allCases,
                    selection: selection,
                    title: { $0.title }
                )
            }
        }
    }
}

// MARK: - 发送行为（仅繁忙时 queue / steer）

struct SettingsSendingPage: View {
    @ObservedObject var chat: ConversationStore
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
    @ObservedObject var chat: ConversationStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var permissionNotice: String?
    @State private var permissionError: String?
    @State private var savingDefaultPermission = false
    @State private var pendingDefaultPermission: PermissionOption?

    private var defaultPermissionOptionsList: [PermissionOption] {
        if !chat.defaultPermissionOptions.isEmpty { return chat.defaultPermissionOptions }
        if !chat.permissionOptions.isEmpty { return chat.permissionOptions }
        return [
            PermissionOption(value: "read-only", name: "只读", description: nil),
            PermissionOption(value: "workspace-write", name: "工作区内修改", description: nil),
            PermissionOption(value: "danger-full-access", name: "完全访问", description: nil)
        ]
    }

    var body: some View {
        SettingsDetailScaffold(title: "默认权限") {
            VStack(alignment: .leading, spacing: 14) {
                statusArea

                HMSettingsGroup(
                    header: "选择默认权限",
                    footer: "保存到官方 permission 设置；只对之后新建的会话生效，已有会话保持各自权限。当前会话的权限仍在输入栏盾牌按钮里即时切换。选择「完全访问」或「自动」前会再次确认；保存失败不会改变当前默认值。"
                ) {
                    ForEach(defaultPermissionOptionsList.indices, id: \.self) { index in
                        optionRow(defaultPermissionOptionsList[index])
                        if index < defaultPermissionOptionsList.count - 1 { HMDivider(leadingInset: 55) }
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
    @ObservedObject var chat: ConversationStore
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

// MARK: - 存储与会话（直接嵌入回收站与归档，不再弹抽屉）

struct SettingsStoragePage: View {
    @ObservedObject var chat: ConversationStore

    var body: some View {
        SettingsDetailScaffold(title: "存储与会话", scrolls: false) {
            SessionManagementContent(chat: chat, embedded: true)
        }
    }
}

// MARK: - 诊断与关于

struct SettingsDiagnosticsPage: View {
    @ObservedObject var chat: ConversationStore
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
