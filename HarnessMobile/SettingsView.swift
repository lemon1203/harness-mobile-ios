import SwiftUI

/// 设置中心：iOS 原生 Large Title + inset grouped 列表，全部语义单一入口保持可达。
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

    private var chatFailureText: String? {
        guard !chat.isReady else { return nil }
        let trimmed = chat.errorText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 设置页顶部引擎状态卡：真实连接错误 + 重试按钮（仅本机引擎未就绪时可见），不重启 Node。
    private var engineStatusCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Circle()
                .fill(chat.isReady ? HMColor.success : HMColor.warning)
                .frame(width: 8, height: 8)
                .padding(.top, 6)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(chat.isReady ? "引擎运行中" : (chatFailureText == nil ? "正在连接引擎" : "连接本机引擎失败"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                if let failure = chatFailureText {
                    Text(failure)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(chat.isReady ? "本机 DSH 服务可用" : "等待本机引擎就绪")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                }
            }
            Spacer(minLength: 4)
            if !chat.isReady {
                Button("重试连接") {
                    HMHaptics.tap()
                    if let launchURL = NodeHost.shared.launchURL {
                        chat.retryConfigure(launchURL: launchURL)
                    }
                }
                .buttonStyle(HMButtonStyle(kind: .secondary, height: 36, fullWidth: false))
                .disabled(NodeHost.shared.launchURL == nil)
                .accessibilityLabel("重试连接本机引擎")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: HMMetrics.radiusL, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    engineStatusCard
                    HMSettingsGroup(header: "外观与阅读") {
                        hubLink(title: "外观",
                                value: settings.appearance.title,
                                icon: "circle.lefthalf.filled") {
                            SettingsAppearancePage(chat: chat).environmentObject(settings)
                        }
                        HMDivider(leadingInset: 46)
                        hubLink(title: "阅读与字号",
                                value: settings.chatTextSize.title,
                                icon: "textformat.size") {
                            SettingsReadingPage(chat: chat).environmentObject(settings)
                        }
                    }

                    HMSettingsGroup(header: "对话") {
                        hubLink(title: "会话显示",
                                value: settings.activityDisplayScope == .separate
                                    ? "分开 · 手机\(settings.showsWorkProcess(for: .local) ? settings.workStepsMode(for: .local).title : "过程关")/\(settings.usageDetail(for: .local).title) · 远程\(settings.showsWorkProcess(for: .remote) ? settings.workStepsMode(for: .remote).title : "过程关")/\(settings.usageDetail(for: .remote).title)"
                                    : "\(settings.showWorkProcess ? settings.workStepsMode.title : "过程关闭") · \(settings.usageDetail.title)",
                                icon: "list.bullet.rectangle") {
                            SettingsConversationDisplayPage(chat: chat).environmentObject(settings)
                        }
                        HMDivider(leadingInset: 46)
                        hubLink(title: "发送行为",
                                value: chat.busyEnterMode.title,
                                icon: "paperplane") {
                            SettingsSendingPage(chat: chat).environmentObject(settings)
                        }
                        HMDivider(leadingInset: 46)
                        hubLink(title: "默认权限",
                                value: currentDefaultPermissionName,
                                icon: "checkmark.shield") {
                            SettingsPermissionPage(chat: chat).environmentObject(settings)
                        }
                    }

                    HMSettingsGroup(header: "模型与内容") {
                        hubLink(title: "模型与供应商",
                                value: modelValue,
                                icon: "cpu") {
                            SettingsModelProvidersPage(chat: chat)
                        }
                        HMDivider(leadingInset: 46)
                        hubLink(title: "图片与附件",
                                value: settings.imageSendQuality.title,
                                icon: "photo.on.rectangle.angled") {
                            SettingsImageAttachmentsPage(chat: chat).environmentObject(settings)
                        }
                    }

                    HMSettingsGroup(header: "数据") {
                        hubLink(title: "存储与会话",
                                value: "回收站 · 归档",
                                icon: "archivebox") {
                            SettingsStoragePage(chat: chat)
                        }
                    }

                    HMSettingsGroup(header: "连接") {
                        hubLink(title: "茶话间",
                                value: teaRoomEnabled ? "已启用" : "未启用",
                                icon: "cup.and.saucer") {
                            SettingsTeaRoomPage()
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
                        HMDivider(leadingInset: 46)
                        hubLink(title: "诊断与关于",
                                value: versionText,
                                icon: "info.circle") {
                            SettingsDiagnosticsPage(chat: chat)
                        }
                    }
                }
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.top, 8)
                .padding(.bottom, 28)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(HMColor.canvas.ignoresSafeArea())
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("返回", systemImage: "chevron.backward") { closeUtility() }
                        .accessibilityLabel("返回")
                }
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

    private func hubLink<Destination: View>(title: String,
                                            value: String,
                                            icon: String,
                                            @ViewBuilder destination: @escaping () -> Destination) -> some View {
        return NavigationLink {
            destination()
        } label: {
            HStack(spacing: 10) {
                HMSettingGlyph(systemName: icon, tint: HMColor.textSecondary)
                Text(title)
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 10)
                Text(value)
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .multilineTextAlignment(.trailing)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("\(title)，当前\(value)")
    }
}
