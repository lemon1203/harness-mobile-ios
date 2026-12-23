import SwiftUI

/// 设置 Tab：分组入口中心（hub）。首屏只展示真实分组与当前值摘要，点进二级页调整。
/// 原聊天页「⋯」会话显示项已整体迁入「对话与显示」，不再保留桌面端暂缓/占位清单。
struct SettingsView: View {
    @ObservedObject var chat: ChatStore
    @EnvironmentObject private var settings: AppSettings

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(short) (\(build))"
    }

    private var appearanceSummary: String {
        let tab = settings.glassMaterialEnabled ? "液态玻璃 Tab" : "实底 Tab"
        return "\(settings.appearance.title) · \(tab) · 字号\(settings.chatTextSize.title)"
    }

    private var displaySummary: String {
        "\(settings.activityVisibility.title)步骤 · \(settings.usageDetail.title)用量 · 繁忙\(chat.busyEnterMode.shortTitle)"
    }

    private var modelSummary: String {
        if chat.models.isEmpty { return "尚未配置模型" }
        let current = chat.selectedModel?.name ?? "未选择模型"
        return "\(chat.models.count) 个模型 · \(current)"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                HMBackdrop()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header
                        VStack(alignment: .leading, spacing: 8) {
                            HMSectionLabel(title: "设置")
                            groupCard {
                                hubLink(title: "外观",
                                        subtitle: appearanceSummary,
                                        icon: settings.appearance.icon,
                                        tint: HMColor.accent) {
                                    SettingsAppearancePage(chat: chat)
                                        .environmentObject(settings)
                                }
                                HMDivider(leadingInset: 60)
                                hubLink(title: "对话与显示",
                                        subtitle: displaySummary,
                                        icon: "bubble.left.and.bubble.right.fill",
                                        tint: HMColor.accentDeep) {
                                    SettingsConversationPage(chat: chat)
                                        .environmentObject(settings)
                                }
                                HMDivider(leadingInset: 60)
                                hubLink(title: "模型与供应商",
                                        subtitle: modelSummary,
                                        icon: "cpu",
                                        tint: HMColor.accent) {
                                    SettingsModelProvidersPage(chat: chat)
                                }
                            }
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            HMSectionLabel(title: "维护与关于")
                            groupCard {
                                hubLink(title: "诊断与关于",
                                        subtitle: "回收站与归档 · 运行日志 · 版本 \(versionText)",
                                        icon: "wrench.and.screwdriver.fill",
                                        tint: HMColor.textSecondary) {
                                    SettingsDiagnosticsPage(chat: chat)
                                }
                            }
                        }
                        Text("设置按用途分组，点进对应页面调整。所有偏好保存在本机或官方设置中；模型与 API Key 仅保存在本机。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(HMColor.textTertiary)
                            .lineSpacing(2)
                            .padding(.horizontal, 4)
                    }
                    .padding(.horizontal, HMMetrics.pagePadding)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                    .frame(maxWidth: 720, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .onAppear {
            Task { await chat.refreshBusyEnterSetting() }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("设置")
                .font(HMFont.pageTitle)
                .foregroundStyle(HMColor.textPrimary)
            Text("外观、对话与显示、模型与供应商、诊断与关于")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
        }
        .padding(.top, 6)
    }

    private func groupCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        return VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private func hubLink<Destination: View>(title: String,
                                            subtitle: String,
                                            icon: String,
                                            tint: Color,
                                            @ViewBuilder destination: @escaping () -> Destination) -> some View {
        return NavigationLink {
            destination()
        } label: {
            HStack(spacing: 12) {
                HMIconTile(systemName: icon, tint: tint, size: 36, iconSize: 15)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text(subtitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(HMScaleButtonStyle(pressedScale: 0.995))
        .accessibilityLabel("\(title)，\(subtitle)")
    }
}
