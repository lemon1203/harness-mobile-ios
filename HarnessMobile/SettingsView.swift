import SwiftUI

/// 设置中心（hub）：按用户意图拆成语义单一的入口，使用 grouped inset 列表而不是大卡片模板。
/// 每个入口只通往一类设置；聊天页「⋯」已删除，全部全局项在这里可查。
struct SettingsView: View {
    @ObservedObject var chat: ChatStore
    @EnvironmentObject private var settings: AppSettings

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
        return ChatStore.permissionDisplayName(value: value, fallback: value)
    }

    private var modelValue: String {
        if chat.models.isEmpty { return "未配置" }
        return "\(chat.models.count) 个模型"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                HMBackdrop()
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        Text("设置")
                            .font(HMFont.pageTitle)
                            .foregroundStyle(HMColor.textPrimary)
                            .padding(.top, 6)

                        HMSettingsGroup(header: "外观与阅读") {
                            hubLink(title: "外观",
                                    value: "\(settings.appearance.title) · \(settings.glassMaterialEnabled ? "液态玻璃" : "实底") Tab",
                                    icon: "circle.lefthalf.filled") {
                                SettingsAppearancePage(chat: chat)
                                    .environmentObject(settings)
                            }
                            HMDivider(leadingInset: 46)
                            hubLink(title: "阅读与字号",
                                    value: settings.chatTextSize.title,
                                    icon: "textformat.size") {
                                SettingsReadingPage(chat: chat)
                                    .environmentObject(settings)
                            }
                        }

                        HMSettingsGroup(header: "对话") {
                            hubLink(title: "会话显示",
                                    value: "\(settings.activityVisibility.title) · \(settings.usageDetail.title)",
                                    icon: "list.bullet.rectangle") {
                                SettingsConversationDisplayPage(chat: chat)
                                    .environmentObject(settings)
                            }
                            HMDivider(leadingInset: 46)
                            hubLink(title: "发送行为",
                                    value: chat.busyEnterMode.title,
                                    icon: "paperplane") {
                                SettingsSendingPage(chat: chat)
                                    .environmentObject(settings)
                            }
                            HMDivider(leadingInset: 46)
                            hubLink(title: "默认权限",
                                    value: currentDefaultPermissionName,
                                    icon: "checkmark.shield") {
                                SettingsPermissionPage(chat: chat)
                                    .environmentObject(settings)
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
                                SettingsImageAttachmentsPage(chat: chat)
                                    .environmentObject(settings)
                            }
                        }

                        HMSettingsGroup(header: "数据") {
                            hubLink(title: "存储与会话",
                                    value: "回收站 · 归档",
                                    icon: "archivebox") {
                                SettingsStoragePage(chat: chat)
                            }
                        }

                        HMSettingsGroup(header: "系统") {
                            hubLink(title: "诊断与关于",
                                    value: versionText,
                                    icon: "info.circle") {
                                SettingsDiagnosticsPage(chat: chat)
                            }
                        }

                        Text("偏好保存在本机；外观、字号等即时生效，会话与权限相关项以官方 DSH 设置为准。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(HMColor.textTertiary)
                            .lineSpacing(2)
                            .padding(.horizontal, 4)
                            .padding(.top, 2)
                    }
                    .padding(.horizontal, HMMetrics.pagePadding)
                    .padding(.top, 4)
                    .padding(.bottom, 28)
                    .frame(maxWidth: 720, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
            .hmEnableInteractivePop()
            .toolbar(.hidden, for: .navigationBar)
        }
        .onAppear {
            Task { await chat.refreshBusyEnterSetting() }
        }
    }

    private func hubLink<Destination: View>(title: String,
                                            value: String,
                                            icon: String,
                                            @ViewBuilder destination: @escaping () -> Destination) -> some View {
        return NavigationLink {
            destination()
        } label: {
            HStack(spacing: 10) {
                HMSettingGlyph(systemName: icon)
                Text(title)
                    .font(.system(size: 15.5, weight: .regular))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 10)
                Text(value)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .multilineTextAlignment(.trailing)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(HMScaleButtonStyle(pressedScale: 0.995))
        .accessibilityLabel("\(title)，当前\(value)")
    }
}
