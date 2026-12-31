import SwiftUI

/// 设置中心：统一 HM 卡片分组 + Large Title + 统一行组件，全部语义单一入口保持可达。
struct SettingsView: View {
    @ObservedObject var chat: ConversationStore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var taskNotificationPreferences: TaskNotificationPreferences
    @EnvironmentObject private var taskNotifications: TaskNotificationCoordinator
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hmDismissScreenAction) private var dismissScreen
    @State private var teaRoomEnabled = UserDefaults.standard.bool(forKey: "harness-mobile.tea-room.enabled.v1")

    private var notificationSummary: String {
        guard taskNotificationPreferences.masterEnabled else { return "未开启" }
        switch taskNotifications.permission {
        case .denied: return "系统已关闭"
        case .notDetermined: return "待授权"
        case .authorized, .provisional, .ephemeral: return "已开启"
        }
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(short) (\(build))"
    }

    private var currentDefaultPermissionName: String {
        let value = chat.defaultPermission
        if let hit = chat.defaultPermissionOptions.first(where: { $0.value == value }) { return hit.name }
        if let hit = chat.permissionOptions.first(where: { $0.value == value }) { return hit.name }
        return ConversationStore.permissionDisplayName(value: value, fallback: value)
    }

    private var modelValue: String {
        if chat.models.isEmpty { return "未配置" }
        return "\(chat.models.count) 个模型"
    }

    /// 首页仅展示短摘要，完整本机/远程过程状态留在「会话显示」详情页。
    private var conversationDisplaySummary: String {
        if settings.activityDisplayScope == .separate { return "分开设置" }
        return "\(settings.showWorkProcess ? settings.workStepsMode.title : "过程关闭") · \(settings.usageDetail.title)"
    }

    private var chatFailureText: String? {
        guard !chat.isReady else { return nil }
        let trimmed = chat.errorText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 设置页顶部引擎状态卡：真实连接错误 + 重试按钮（仅本机引擎未就绪时可见），不重启 Node。
    private var engineStatusCard: some View {
        let retryAction: (() -> Void)? = chat.isReady ? nil : {
            HMHaptics.tap()
            if let launchURL = NodeHost.shared.launchURL {
                chat.retryConfigure(launchURL: launchURL)
            }
        }
        return HMSettingsStatusCard(
            isReady: chat.isReady,
            title: chat.isReady ? "引擎运行中" : (chatFailureText == nil ? "正在连接引擎" : "连接本机引擎失败"),
            detail: chat.isReady ? "本机 DSH 服务可用" : (chatFailureText ?? "等待本机引擎就绪"),
            actionTitle: chat.isReady ? nil : "重试连接",
            action: retryAction,
            actionDisabled: NodeHost.shared.launchURL == nil,
            actionAccessibilityLabel: "重试连接本机引擎"
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: HMSettingsTokens.sectionSpacing) {
                    engineStatusCard

                    HMSettingsGroup(header: "模型与连接") {
                        hubLink(title: "模型与供应商",
                                value: modelValue,
                                icon: "cpu") {
                            SettingsModelProvidersPage(chat: chat)
                        }
                        HMSettingsDivider(inset: .hub)
                        hubLink(title: "茶话间",
                                value: teaRoomEnabled ? "已启用" : "未启用",
                                icon: "cup.and.saucer") {
                            SettingsTeaRoomPage()
                        }
                    }

                    HMSettingsGroup(header: "外观与阅读") {
                        hubLink(title: "外观",
                                value: settings.appearance.title,
                                icon: "circle.lefthalf.filled") {
                            SettingsAppearancePage(chat: chat).environmentObject(settings)
                        }
                        HMSettingsDivider(inset: .hub)
                        hubLink(title: "阅读与字号",
                                value: settings.chatTextSize.title,
                                icon: "textformat.size") {
                            SettingsReadingPage(chat: chat).environmentObject(settings)
                        }
                        HMSettingsDivider(inset: .hub)
                        hubLink(title: "运行中图案",
                                value: settings.runningGlyphSummary,
                                icon: "sparkles") {
                            SettingsRunningGlyphPage().environmentObject(settings)
                        }
                    }

                    HMSettingsGroup(header: "对话与权限") {
                        hubLink(title: "会话显示",
                                value: conversationDisplaySummary,
                                icon: "list.bullet.rectangle") {
                            SettingsConversationDisplayPage(chat: chat).environmentObject(settings)
                        }
                        HMSettingsDivider(inset: .hub)
                        hubLink(title: "发送行为",
                                value: sendingBehaviorSummary,
                                icon: "paperplane") {
                            SettingsSendingPage(chat: chat).environmentObject(settings)
                        }
                        HMSettingsDivider(inset: .hub)
                        hubLink(title: "默认权限",
                                value: currentDefaultPermissionName,
                                icon: "checkmark.shield") {
                            SettingsPermissionPage(chat: chat).environmentObject(settings)
                        }
                    }

                    HMSettingsGroup(header: "内容与附件") {
                        hubLink(title: "图片与附件",
                                value: settings.imageSendQuality.title,
                                icon: "photo.on.rectangle.angled") {
                            SettingsImageAttachmentsPage(chat: chat).environmentObject(settings)
                        }
                    }

                    HMSettingsGroup(header: "数据与存储") {
                        hubLink(title: "存储与会话",
                                value: "回收站 · 归档",
                                icon: "archivebox") {
                            SettingsStoragePage(chat: chat)
                        }
                    }

                    HMSettingsGroup(header: "系统", footer: "偏好保存在本机；会话与权限相关项以官方 DSH 设置为准。") {
                        hubLink(title: "通知",
                                value: notificationSummary,
                                icon: "bell") {
                            SettingsNotificationsPage()
                                .environmentObject(taskNotificationPreferences)
                                .environmentObject(taskNotifications)
                        }
                        HMSettingsDivider(inset: .hub)
                        hubLink(title: "诊断与关于",
                                value: versionText,
                                icon: "info.circle") {
                            SettingsDiagnosticsPage(chat: chat)
                        }
                    }
                }
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.top, HMSettingsTokens.topPadding)
                .padding(.bottom, HMSettingsTokens.bottomPadding)
                .frame(maxWidth: HMSettingsTokens.maxContentWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(HMColor.canvas.ignoresSafeArea())
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HMSettingsBackButton(action: closeUtility, accessibilityLabel: "返回")
                }
                .sharedBackgroundVisibility(.hidden)
            }
            .hmEnableInteractivePop()
        }
        .hmInteractiveDismissOnSwipe()
        .onAppear {
            Task { await chat.refreshBusyEnterSetting() }
            Task { @MainActor in await taskNotifications.refreshPermission() }
            teaRoomEnabled = UserDefaults.standard.bool(forKey: "harness-mobile.tea-room.enabled.v1")
        }
    }

    private func closeUtility() {
        HMHaptics.tap()
        if let dismissScreen { dismissScreen() } else { dismiss() }
    }

    /// 设置首页「发送行为」摘要：统一显示本机引擎值；分开显示「本机 排队 · 远程 插话」（短标题避免长值被截断）。
    private var sendingBehaviorSummary: String {
        if settings.sendingBehaviorScope == .unified {
            return chat.busyEnterMode.title
        }
        return "本机 \(chat.busyEnterMode.shortTitle) · 远程 \(settings.effectiveRemoteBusyEnterMode.shortTitle)"
    }

    private func hubLink<Destination: View>(title: String,
                                            value: String,
                                            icon: String,
                                            @ViewBuilder destination: @escaping () -> Destination) -> some View {
        return NavigationLink {
            destination()
        } label: {
            HMSettingsHubRow(title: title, value: value, icon: icon)
        }
    }
}
