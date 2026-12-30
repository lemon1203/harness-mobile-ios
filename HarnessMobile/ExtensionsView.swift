import SwiftUI

/// 第 4 个底部 Tab：手机本机 Agent 的扩展入口（搜索/连接器/技能）。
struct ExtensionsView: View {
    @ObservedObject var chat: ConversationStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hmDismissScreenAction) private var dismissScreen
    @State private var summary = ConversationStore.WebSearchSettings()
    @State private var summaryLoaded = false

    var body: some View {
        NavigationStack {
            ZStack {
                HMBackdrop()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("管理手机本机 Agent 的搜索、连接器与技能")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        HMSectionLabel(title: "搜索与获取")

                        NavigationLink {
                            WebSearchSettingsView(chat: chat)
                        } label: {
                            HStack(spacing: 12) {
                                HMIconTile(systemName: "magnifyingglass", tint: HMColor.accent, size: 38, iconSize: 16)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("网页搜索与获取")
                                        .font(.system(size: 15.5, weight: .semibold))
                                        .foregroundStyle(HMColor.textPrimary)
                                    Text(summaryText)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(HMColor.textSecondary)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 6)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(HMColor.textTertiary)
                            }
                            .padding(HMSettingsTokens.horizontalPadding)
                            .hmCard(radius: HMMetrics.radiusL, fill: HMColor.surface, shadow: false)
                            .contentShape(RoundedRectangle(cornerRadius: HMMetrics.radiusL, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("网页搜索与获取，\(summaryText)")

                        Text("连接器、技能等扩展接入后会显示在这里。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(HMColor.textTertiary)
                            .padding(.top, 4)
                    }
                    .padding(.horizontal, HMMetrics.pagePadding)
                    .padding(.top, 10)
                    .padding(.bottom, 28)
                    .frame(maxWidth: 720, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("扩展")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HMSettingsBackButton(action: closeUtility, accessibilityLabel: "返回")
                }
            }
            .hmEnableInteractivePop()
            .task { await refreshSummary() }
            .onAppear { Task { await refreshSummary() } }
        }
        .hmInteractiveDismissOnSwipe()
    }

    private func closeUtility() {
        HMHaptics.tap()
        if let dismissScreen { dismissScreen() } else { dismiss() }
    }

    private var summaryText: String {
        guard summaryLoaded else { return "读取中 / 暂不可用" }
        let search = WebSearchSettingsView.providerLabel(for: summary.searchProvider, kind: .search)
        let fetch = summary.enableFetch ? "开启" : "关闭"
        return "\(search) · 自建引擎 \(summary.configuredEngineCount)/\(ConversationStore.WebSearchSettings.supportedEngineIDs.count) 已配置 · 网页抓取\(fetch)"
    }

    private func refreshSummary() async {
        summary = await chat.loadWebSearchSettings()
        summaryLoaded = true
    }
}
