import SwiftUI

/// 设置二级页统一骨架：原生 inline 导航标题 + 系统返回/左滑返回 + 统一 HM 卡片分组内容。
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
                        .padding(.top, HMSettingsTokens.topPadding)
                        .padding(.bottom, HMSettingsTokens.bottomPadding)
                        .frame(maxWidth: HMSettingsTokens.maxContentWidth, alignment: .leading)
                        .frame(maxWidth: .infinity)
                }
            } else {
                content
                    .frame(maxWidth: HMSettingsTokens.maxContentWidth, alignment: .leading)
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
            VStack(alignment: .leading, spacing: HMSettingsTokens.sectionSpacing) {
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
                    HMSettingsOptionRow(
                        title: option.title,
                        detail: option.detail,
                        icon: option.icon,
                        isSelected: settings.appearance == option
                    )
                }
                .buttonStyle(HMScaleButtonStyle(pressedScale: 0.995))
                .accessibilityLabel("\(option.title)，\(option.detail)")
                .accessibilityAddTraits(settings.appearance == option ? [.isSelected] : [])
                if option != AppAppearance.allCases.last {
                    HMSettingsDivider()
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
            VStack(alignment: .leading, spacing: HMSettingsTokens.sectionSpacing) {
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
            VStack(alignment: .leading, spacing: HMSettingsTokens.sectionSpacing) {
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
                linkGroup
                typewriterGroup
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
            footer: "统一设置：本机与远程会话共用这一套。四档对应官方 Chat：简洁仅组头摘要（无实时详情、无思考首行预览）；标准组头+运行中实时详情+已结算思考首行预览；详细运行中与最近完成轮次平铺、历史轮次分组；完全展开无组头全平铺+已结算思考首行预览且不整轮收起。收起只隐藏过程，最终回复及用量与文件卡仍保留。",
            show: Binding(get: { settings.showWorkProcess },
                         set: { value in guard value != settings.showWorkProcess else { return }; settings.showWorkProcess = value }),
            mode: Binding(get: { settings.workStepsMode },
                          set: { value in guard value != settings.workStepsMode else { return }; settings.workStepsMode = value }),
            collapse: Binding(get: { settings.collapseTiming },
                              set: { value in guard value != settings.collapseTiming else { return }; settings.collapseTiming = value }),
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
            collapse: Binding(
                get: { settings.collapseTiming(for: backend) },
                set: { newValue in
                    guard newValue != settings.collapseTiming(for: backend) else { return }
                    settings.setCollapseTiming(newValue, for: backend)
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
                               collapse: Binding<OfficialCollapseTiming>,
                               folded: Binding<OfficialFoldedReplies>) -> some View {
        return HMSettingsGroup(header: header, footer: footer) {
            HMSettingsToggleRow(
                title: "显示工作过程",
                subtitle: show.wrappedValue
                    ? "显示并可展开工作步骤；关闭后只保留最终回复，标题仍显示官方完成/失败/停止状态。"
                    : "已关闭：只保留最终回复与状态，不显示思考、工具或重试过程。",
                isOn: show
            )
            HMSettingsDivider(inset: .control)
            HMSettingControlBlock(title: "工作步骤展示",
                                  subtitle: "选择希望看到多少工具调用细节 · " + modeDescription(mode.wrappedValue)) {
                HMSegmentedPicker(
                    options: OfficialWorkStepsMode.allCases,
                    selection: mode,
                    title: { $0.title }
                )
                .opacity(show.wrappedValue ? 1 : 0.4)
                .disabled(!show.wrappedValue)
            }
            HMSettingsDivider(inset: .control)
            HMSettingControlBlock(title: "工作步骤收起时机", subtitle: "选择何时自动收起工作步骤") {
                HMSegmentedPicker(
                    options: OfficialCollapseTiming.allCases,
                    selection: collapse,
                    title: { $0.title }
                )
                .opacity(show.wrappedValue ? 1 : 0.4)
                .disabled(!show.wrappedValue)
            }
            // 官方 TranscriptViewRow：verbose 永不折叠整轮，隐藏「收起后显示的回复」行。
            if mode.wrappedValue != .verbose {
                HMSettingsDivider(inset: .control)
                HMSettingControlBlock(
                    title: "收起后显示的回复",
                    subtitle: "工作步骤收起后，保留哪些助手回复 · " + foldedDescription(folded.wrappedValue)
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
    }

    private func modeDescription(_ mode: OfficialWorkStepsMode) -> String {
        switch mode {
        case .compact:
            return "仅组头摘要；无实时详情、无思考首行预览，组正文手动打开。"
        case .standard:
            return "组头摘要 + 运行中实时详情 + 已结算思考首行预览；组正文手动打开。"
        case .detailed:
            return "运行中与最近完成轮次平铺（无组头）；历史轮次分组，正文手动打开。"
        case .verbose:
            return "无组头全平铺；运行与历史过程直接显示、不整轮收起；已结算思考显示首行预览。"
        }
    }

    private func foldedDescription(_ folded: OfficialFoldedReplies) -> String {
        switch folded {
        case .final:
            return "收起工作过程时只保留最终回复；阶段回复随过程隐藏，展开后按原位置显示。"
        case .all:
            return "官方默认：所有助手回复保持可见，只收起思考、工具、重试与过程组。"
        }
    }

    @ViewBuilder
    private var usageGroups: some View {
        let footer = "选择性能与用量信息展示的详细程度。详细显示轮次、步数、速度、总 token、缓存命中与上下文占用；简洁只显示速度、缓存命中与上下文占用（每轮详细显示用量、简洁只显示时间）。"
        if settings.activityDisplayScope == .unified {
            usageGroup(header: "性能与用量", footer: footer, selection: $settings.usageDetail)
        } else {
            usageGroup(header: "性能与用量 · 本机手机",
                       footer: footer + "只影响本机手机上的底部统计条、明细与每轮用量；远程电脑使用自己的口径。",
                       selection: usageBinding(for: .local))
            usageGroup(header: "性能与用量 · 远程电脑",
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
            HMSettingControlBlock(title: "底部与每轮显示",
                                  subtitle: "选择性能与用量信息展示的详细程度") {
                HMSegmentedPicker(
                    options: UsageDetail.allCases,
                    selection: selection,
                    title: { $0.title }
                )
            }
        }
    }

    /// 官方「网页链接默认打开方式」（位于性能与用量之后）：只影响本机 App 内 Markdown 对话链接的点击去向。
    private var linkGroup: some View {
        HMSettingsGroup(
            header: "网页链接",
            footer: "仅影响对话内 Markdown 网页链接（本机与远程共用，不改电脑端 DSH 设置）：应用内侧边栏在应用内打开网页、可随时关闭返回对话；默认浏览器交给系统默认浏览器打开。"
        ) {
            HMSettingControlBlock(title: "网页链接默认打开方式",
                                  subtitle: "对话中网页链接的打开位置") {
                HMSegmentedPicker(
                    options: LinkOpenMode.allCases,
                    selection: $settings.linkOpenMode,
                    title: { $0.title }
                )
            }
        }
    }

    /// 打字机速度（build 135，位于「网页链接」分组之后）：仅影响流式回复的逐字显示；全局设置（本机 / 远程共用）。
    private var typewriterGroup: some View {
        HMSettingsGroup(
            header: "回复显示",
            footer: "仅影响流式回复的逐字显示；开启“减弱动态效果”时始终直接显示；修改立即生效。本机与远程共用，不修改电脑端 DSH 设置。"
        ) {
            HMSettingControlBlock(title: "打字机速度",
                                  subtitle: "对话流式回复的逐字显示速度") {
                HMSegmentedPicker(
                    options: TypewriterSpeed.allCases,
                    selection: $settings.typewriterSpeed,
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

    private var scopeSelection: Binding<SendingBehaviorScope> {
        Binding(get: { settings.sendingBehaviorScope }, set: { scope in
            guard scope != settings.sendingBehaviorScope else { return }
            settings.sendingBehaviorScope = scope
            if scope == .unified {
                // separate → unified：统一以本机 DSH 引擎值为准；分开态远程偏好（separateRemoteBusyEnterMode）原样保留，不写入。
                settings.remoteBusyEnterMode = chat.busyEnterMode
                busyNotice = nil
                busyError = nil
            } else {
                // unified → separate：恢复用户之前分开态保存的远程偏好（不沿用统一态镜像值）。
                settings.remoteBusyEnterMode = settings.separateRemoteBusyEnterMode
                busyNotice = nil
                busyError = nil
            }
        })
    }

    private var remoteBusySelection: Binding<BusyEnterMode> {
        Binding(get: { settings.separateRemoteBusyEnterMode }, set: { mode in
            guard mode != settings.separateRemoteBusyEnterMode else { return }
            // 分开态偏好单独持久化；同时同步有效值，供 RemoteChatView / 设置首页摘要读取。
            settings.separateRemoteBusyEnterMode = mode
            if settings.remoteBusyEnterMode != mode { settings.remoteBusyEnterMode = mode }
            busyNotice = nil
            busyError = nil
        })
    }

    var body: some View {
        SettingsDetailScaffold(title: "发送行为") {
            VStack(alignment: .leading, spacing: HMSettingsTokens.sectionSpacing) {
                scopeGroup
                if settings.sendingBehaviorScope == .unified {
                    busyEnterGroup(
                        header: "生成中发送",
                        footer: "保存时写入官方 ui-conversation.busyEnter，并回读 settings/describe 确认；失败保留旧值。发送时作为 mode 字段（本机 session/prompt、远程 session/send）；本机与远程会话共用这一设置（远程宿主需支持忙时发送，宿主不支持时按其默认语义处理）。",
                        selection: busySelection
                    )
                } else {
                    busyEnterGroup(
                        header: "本机",
                        footer: "只影响本机手机上的 DSH 对话：保存时写入官方 ui-conversation.busyEnter，并回读 settings/describe 确认；失败保留旧值。远程电脑使用下方自己的设置。",
                        selection: busySelection
                    )
                    remoteBusyGroup
                }
                differenceGroup
            }
        }
        .task {
            await chat.refreshBusyEnterSetting()
            if settings.sendingBehaviorScope == .unified {
                if settings.remoteBusyEnterMode != chat.busyEnterMode {
                    settings.remoteBusyEnterMode = chat.busyEnterMode
                }
            } else if settings.remoteBusyEnterMode != settings.separateRemoteBusyEnterMode {
                // 分开态：有效值与独立偏好保持一致（只修有效值，不改分开态偏好）。
                settings.remoteBusyEnterMode = settings.separateRemoteBusyEnterMode
            }
        }
    }

    private var scopeGroup: some View {
        HMSettingsGroup(
            header: "作用范围",
            footer: "统一设置：本机与远程共用同一套生成中发送方式，远程默认跟随本机 DSH 引擎的 ui-conversation.busyEnter。分开设置：本机仍用 DSH 引擎设置，远程单独保存一套；分开态的远程偏好独立保存，切回统一再切到分开仍会恢复。远程偏好保存在本机 App、随每次远程发送下发，不修改电脑端 DSH 设置。仅对支持忙时发送（queue/steer）的远程宿主生效：宿主不支持时不会自动隐藏入口，可能提示发送失败，或由宿主按自己的默认方式（通常为排队）处理。"
        ) {
            HMSettingControlBlock(title: "发送行为作用域", subtitle: settings.sendingBehaviorScope.detail) {
                HMSegmentedPicker(
                    options: SendingBehaviorScope.allCases,
                    selection: scopeSelection,
                    title: { $0.title }
                )
            }
        }
    }

    private func busyEnterGroup(header: String,
                                footer: String,
                                selection: Binding<BusyEnterMode>) -> some View {
        return HMSettingsGroup(header: header, footer: footer) {
            HMSettingControlBlock(title: "默认方式") {
                HMSegmentedPicker(
                    options: BusyEnterMode.allCases,
                    selection: selection,
                    title: { $0.title },
                    icon: { $0.icon }
                )
                .disabled(chat.busyEnterSaving)
                .opacity(chat.busyEnterSaving ? 0.55 : 1)
            }
            HMSettingsDivider(inset: .control)
            statusArea
        }
    }

    private var remoteBusyGroup: some View {
        HMSettingsGroup(
            header: "远程",
            footer: "远程偏好保存在本机 App，每次远端生成中发送以 mode 下发；不修改电脑端 DSH 设置。仅对支持忙时发送（queue/steer）的远程宿主生效：宿主不支持时不会自动隐藏入口，可能提示发送失败，或由宿主按自己的默认方式（通常为排队）处理。"
        ) {
            HMSettingControlBlock(title: "默认方式") {
                HMSegmentedPicker(
                    options: BusyEnterMode.allCases,
                    selection: remoteBusySelection,
                    title: { $0.title },
                    icon: { $0.icon }
                )
            }
            HMSettingsDivider(inset: .control)
            HStack(spacing: 8) {
                Circle()
                    .fill(HMColor.success)
                    .frame(width: 6, height: 6)
                Text("当前生效：远程默认「\(settings.separateRemoteBusyEnterMode.title)」")
                Spacer(minLength: 0)
            }
            .font(.system(size: 14, weight: .regular))
            .foregroundStyle(HMColor.textSecondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private var differenceGroup: some View {
        HMSettingsGroup(header: "两种方式的区别", footer: "生成中且草稿非空时，输入栏会并排显示本次模式胶囊、发送按钮与停止按钮。默认跟随这里的设置；点胶囊可临时改为相反模式，仅对本次发送生效。") {
            modeExplainRow(mode: .queue)
            HMSettingsDivider()
            modeExplainRow(mode: .steer)
        }
    }

    /// 单槽位状态反馈：错误优先于成功，无终态反馈时显示当前生效行（含保存中进度）。
    @ViewBuilder
    private var statusArea: some View {
        if let message = busyError ?? chat.busyEnterError {
            HMSettingsStatusNotice(text: message, tone: .error, icon: "exclamationmark.triangle.fill")
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
        } else if let busyNotice {
            HMSettingsStatusNotice(text: busyNotice, tone: .success, icon: "checkmark.circle.fill")
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
        } else {
            statusRow
        }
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
        .font(.system(size: 14, weight: .regular))
        .foregroundStyle(HMColor.textSecondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func modeExplainRow(mode: BusyEnterMode) -> some View {
        return HStack(alignment: .top, spacing: 10) {
            HMSettingGlyph(systemName: mode.icon, tint: mode == .steer ? HMColor.accent : HMColor.textSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(mode.title)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                Text(mode.detail)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, HMSettingsTokens.horizontalPadding)
        .padding(.vertical, 11)
    }

    @MainActor
    private func saveBusyEnter(_ mode: BusyEnterMode) async {
        busyNotice = nil
        busyError = nil
        HMHaptics.select()
        do {
            try await chat.setBusyEnterMode(mode)
            if settings.sendingBehaviorScope == .unified {
                // 统一作用域：保存成功后把已回读确认的引擎值镜像为远程默认。
                settings.remoteBusyEnterMode = chat.busyEnterMode
            }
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
            VStack(alignment: .leading, spacing: HMSettingsTokens.sectionSpacing) {
                statusArea

                HMSettingsGroup(
                    header: "选择默认权限",
                    footer: "保存到官方 permission 设置；只对之后新建的会话生效，已有会话保持各自权限。当前会话的权限仍在输入栏盾牌按钮里即时切换。选择「完全访问」或「自动」前会再次确认；保存失败不会改变当前默认值。"
                ) {
                    ForEach(defaultPermissionOptionsList.indices, id: \.self) { index in
                        optionRow(defaultPermissionOptionsList[index])
                        if index < defaultPermissionOptionsList.count - 1 { HMSettingsDivider() }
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
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
        } else if let permissionError {
            HMSettingsStatusNotice(text: permissionError, tone: .error, icon: "exclamationmark.triangle.fill")
        } else if let permissionNotice {
            HMSettingsStatusNotice(text: permissionNotice, tone: .success, icon: "checkmark.circle.fill")
        }
    }

    @ViewBuilder
    private func optionRow(_ option: PermissionOption) -> some View {
        let isSelected = option.value == chat.defaultPermission
        let hint = hmPermissionHint(value: option.value, fallback: option.description)
        Button {
            chooseDefaultPermission(option)
        } label: {
            HMSettingsOptionRow(
                title: option.name,
                detail: hint,
                isSelected: isSelected,
                customIcon: AnyView(HMPermissionGlyph(value: option.value, size: 16)),
                detailWraps: true
            )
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
            VStack(alignment: .leading, spacing: HMSettingsTokens.sectionSpacing) {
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
                    HMSettingsDivider(inset: .control)
                    specRow(title: "高质量", value: "最长边 2000px · 约 ≤720KB")
                }
            }
        }
    }

    private func specRow(title: String, value: String) -> some View {
        return HMSettingsInfoRow(title: title, value: value, monospacedValue: true)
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
            VStack(alignment: .leading, spacing: HMSettingsTokens.sectionSpacing) {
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
                                    .font(.system(size: 17, weight: .regular))
                                    .foregroundStyle(HMColor.textPrimary)
                                Text("node-host 状态与最近 64KB engine.log")
                                    .font(.system(size: 14, weight: .regular))
                                    .foregroundStyle(HMColor.textSecondary)
                            }
                            Spacer(minLength: 8)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 60)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(HMScaleButtonStyle(pressedScale: 0.995))
                    .accessibilityLabel("复制运行日志")

                    if let notice {
                        HMSettingsDivider(inset: .control)
                        HMSettingsStatusNotice(text: notice, tone: .success, icon: "checkmark.circle.fill")
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                    }
                }

                HMSettingsGroup(
                    header: "本机",
                    footer: "API Key 保存在本机钥匙串；模型与能力配置写入官方 llm-pi-ai 设置并刷新 models/catalog。"
                ) {
                    infoRow(title: "引擎", value: "官方 DSH Web · 127.0.0.1")
                    HMSettingsDivider(inset: .control)
                    infoRow(title: "运行位置", value: "本机 iPhone")
                    HMSettingsDivider(inset: .control)
                    infoRow(title: "版本", value: versionText)
                }
            }
        }
    }

    private func infoRow(title: String, value: String) -> some View {
        return HMSettingsInfoRow(title: title, value: value)
    }
}
