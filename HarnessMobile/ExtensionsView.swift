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
                    VStack(alignment: .leading, spacing: HMSettingsTokens.sectionSpacing) {
                        Text("管理手机本机 Agent 的搜索、连接器与技能")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        HMSettingsGroup(header: "搜索与获取", footer: "连接器、技能等扩展接入后会显示在这里。") {
                            NavigationLink {
                                WebSearchSettingsView(chat: chat)
                            } label: {
                                HMSettingsHeroCard(icon: "magnifyingglass",
                                                   color: HMIconPalette.color(for: "magnifyingglass"),
                                                   title: "网页搜索与获取",
                                                   subtitle: summaryLoaded ? nil : summaryText,
                                                   metrics: heroMetrics)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("网页搜索与获取，\(summaryText)")
                        }
                    }
                    .padding(.horizontal, HMMetrics.pagePadding)
                    .padding(.top, HMSettingsTokens.topPadding)
                    .padding(.bottom, HMSettingsTokens.bottomPadding)
                    .frame(maxWidth: HMSettingsTokens.maxContentWidth, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("扩展")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HMSettingsBackButton(action: closeUtility, accessibilityLabel: "返回")
                }
                .sharedBackgroundVisibility(.hidden)
            }
            .hmEnableInteractivePop()
            .task { await refreshSummary() }
            .onAppear { Task { await refreshSummary() } }
        }
        .hmInteractiveDismissOnSwipe()
    }

    private var heroMetrics: [HMSettingsHeroCard.Metric] {
        guard summaryLoaded else { return [] }
        return [
            HMSettingsHeroCard.Metric(
                title: "搜索引擎",
                value: WebSearchSettingsView.providerLabel(for: summary.searchProvider, kind: .search)
            ),
            HMSettingsHeroCard.Metric(
                title: "自建引擎",
                value: "\(summary.configuredEngineCount)/\(ConversationStore.WebSearchSettings.supportedEngineIDs.count) 已配置"
            ),
            HMSettingsHeroCard.Metric(
                title: "网页抓取",
                value: summary.enableFetch ? "已开启" : "已关闭",
                isEnabled: summary.enableFetch
            )
        ]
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
