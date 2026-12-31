import SwiftUI

// MARK: - 模型供应商列表（设置 → 模型）

private struct ProviderEditorRoute: Identifiable {
    enum Kind {
        case officialDeepSeek
        case custom(ProviderConfigDraft?)
    }

    let id = UUID()
    let kind: Kind
}

struct ProvidersView: View {
    /// `.insetGrouped` 的分组容器自带系统水平边距；行内再留 4pt，自绘卡片外缘即距屏约 16–20pt。
    /// 若在此叠 `HMMetrics.pagePadding`(16)，卡片会被推到距屏约 32pt 并让 swipeActions 出现宽缝。
    private static let listRowHorizontalInset: CGFloat = 4

    @ObservedObject var chat: ConversationStore
    var embedded: Bool = false
    @State private var providers: [ProviderConfigDraft] = []
    @State private var loading = false
    @State private var editorRoute: ProviderEditorRoute?
    @State private var pendingDelete: ProviderConfigDraft?
    @State private var deletingProviderID: String?
    @State private var noticeText: String?
    @State private var showNotice = false
    @State private var noticeIsError = false
    @State private var noticeGeneration = 0

    var body: some View {
        if embedded {
            content
        } else {
            NavigationStack { content.hmEnableInteractivePop() }
        }
    }

    private var content: some View {
        ZStack {
            HMBackdrop()
            providerList
        }
        .task { await reload() }
        .onAppear { Task { await reload() } }
        .sheet(item: $editorRoute, onDismiss: { Task { await reload() } }) { route in
            Group {
                switch route.kind {
                case .officialDeepSeek:
                    OfficialDeepSeekEditorView(chat: chat)
                        .id(route.id)
                case .custom(let existing):
                    ProviderEditorView(chat: chat, existing: existing)
                        .id(route.id)
                }
            }
        }
        .confirmationDialog("删除供应商？", isPresented: bindingForPendingDelete, titleVisibility: .visible) {
            if let pendingDelete {
                Button("删除供应商", role: .destructive) {
                    confirmDelete(pendingDelete)
                }
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            if let pendingDelete {
                Text(deleteConfirmationMessage(pendingDelete))
            }
        }
    }

    private var bindingForPendingDelete: Binding<Bool> {
        Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
    }

    private var providerList: some View {
        VStack(spacing: 0) {
            if showNotice, let noticeText {
                HMNotice(text: noticeText,
                         tone: noticeIsError ? .error : .success,
                         onClose: {
                             self.noticeText = nil
                             showNotice = false
                         })
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }

            List {
                Section {
                    officialDeepSeekCard
                        .listRowInsets(EdgeInsets(top: 6, leading: Self.listRowHorizontalInset, bottom: 6, trailing: Self.listRowHorizontalInset))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } footer: {
                    Text("DeepSeek 官方是 DSH 内置提供商，不可删除；在卡片内管理官方 API Key。")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                }

                Section {
                    HStack(spacing: 8) {
                        Text("已添加 \(providers.count) 个供应商")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 0)
                        HMGlassChromeButton(systemName: "plus", label: "添加模型供应商", size: 44) {
                            HMHaptics.tap()
                            openEditor(nil)
                        }
                    }
                    .padding(.vertical, 2)
                    .listRowInsets(EdgeInsets(top: 4, leading: Self.listRowHorizontalInset, bottom: 4, trailing: Self.listRowHorizontalInset))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                    if loading && providers.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView().tint(HMColor.accent)
                            Text("正在读取手动添加的供应商…")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(HMColor.textSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 12)
                        .listRowInsets(EdgeInsets(top: 0, leading: Self.listRowHorizontalInset, bottom: 0, trailing: Self.listRowHorizontalInset))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    } else if providers.isEmpty {
                        Text("其余供应商可点＋手动添加")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .padding(.vertical, 4)
                            .listRowInsets(EdgeInsets(top: 0, leading: Self.listRowHorizontalInset, bottom: 0, trailing: Self.listRowHorizontalInset))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    } else {
                        ForEach(providers) { provider in
                            providerRow(provider)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        HMHaptics.tap()
                                        pendingDelete = provider
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                    .disabled(deletingProviderID != nil)
                                    .accessibilityLabel("删除\(provider.displayName)")
                                }
                        }
                    }
                } footer: {
                    Text("点开手动添加的供应商可编辑名称 / 地址 / Key，并管理模型列表；保存后会刷新聊天页的模型目录。滑动自定义供应商可删除配置并清理本机 Key；官方 DeepSeek 在卡片内管理。")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineSpacing(2)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .listRowBackground(HMColor.surface)
            .listRowSeparatorTint(HMColor.hairline)
            .refreshable { await reload() }
        }
    }

    private func providerRow(_ provider: ProviderConfigDraft) -> some View {
        return Button {
            HMHaptics.tap()
            openEditor(provider)
        } label: {
            HStack(spacing: 12) {
                HMSettingsIconTile(symbol: "shippingbox.fill",
                                   color: HMIconPalette.providerColor(for: provider.displayName),
                                   size: 34,
                                   iconSize: 16,
                                   cornerRadius: 9)
                VStack(alignment: .leading, spacing: 3) {
                    Text(provider.displayName)
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    Text("\(provider.models.count) 个模型 · \(provider.baseURL)")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .padding(16)
            .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .listRowInsets(EdgeInsets(top: 4, leading: Self.listRowHorizontalInset, bottom: 4, trailing: Self.listRowHorizontalInset))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .accessibilityLabel("\(provider.displayName)，\(provider.models.count) 个模型，点击编辑")
    }

    private func deleteConfirmationMessage(_ provider: ProviderConfigDraft) -> String {
        return "将删除「\(provider.displayName)」（\(provider.models.count) 个模型）：从电脑 DSH 的模型与供应商配置中移除，并清理已保存的 API Key。若当前会话仍使用该供应商，需要重新选择模型。此操作不可撤销。"
    }

    private func confirmDelete(_ provider: ProviderConfigDraft) {
        guard deletingProviderID == nil, provider.id != OfficialDeepSeekProvider.id else { return }
        deletingProviderID = provider.id
        pendingDelete = nil
        Task {
            defer { deletingProviderID = nil }
            do {
                let warning = try await chat.deleteProviderConfig(provider)
                await reload()
                HMHaptics.success()
                presentNotice(text: warning ?? "已删除供应商「\(provider.displayName)」。", isError: false)
            } catch {
                HMHaptics.error()
                presentNotice(text: error.localizedDescription, isError: true)
                await reload()
            }
        }
    }

    private func presentNotice(text: String, isError: Bool) {
        noticeText = text
        noticeIsError = isError
        showNotice = true
        noticeGeneration &+= 1
        guard !isError else { return }
        let generation = noticeGeneration
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, generation == noticeGeneration, !noticeIsError, showNotice else { return }
            showNotice = false
            noticeText = nil
        }
    }

    private var officialDeepSeekCard: some View {
        let configured = chat.hasOfficialDeepSeekKey
        let modelCount = chat.officialDeepSeekModels.count
        let subtitle = configured
            ? "\(OfficialDeepSeekProvider.displayName) · 已保存官方 Key · \(modelCount) 个模型"
            : "\(OfficialDeepSeekProvider.displayName) · 点击填写 DeepSeek API Key"
        return Button {
            HMHaptics.tap()
            openOfficialDeepSeekEditor()
        } label: {
            HStack(spacing: 12) {
                HMSettingsIconTile(symbol: "sparkles",
                                   color: HMIconPalette.deepseek,
                                   size: 34,
                                   iconSize: 16,
                                   cornerRadius: 9)
                VStack(alignment: .leading, spacing: 3) {
                    Text("DeepSeek 官方")
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                HMBadge(text: configured ? "\(modelCount)" : "未配置",
                        tint: configured ? HMColor.accent : HMColor.textSecondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .padding(16)
            .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .accessibilityLabel(configured ? "DeepSeek 官方，已保存官方 Key，\(modelCount) 个模型" : "DeepSeek 官方，点击填写 DeepSeek API Key")
    }

    private func openEditor(_ existing: ProviderConfigDraft?) {
        editorRoute = ProviderEditorRoute(kind: .custom(existing))
    }

    private func openOfficialDeepSeekEditor() {
        editorRoute = ProviderEditorRoute(kind: .officialDeepSeek)
    }

    private func reload() async {
        loading = true
        providers = await chat.loadProviderConfigs()
        loading = false
    }
}
