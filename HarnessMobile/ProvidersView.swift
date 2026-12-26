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
    @ObservedObject var chat: ConversationStore
    var embedded: Bool = false
    @State private var providers: [ProviderConfigDraft] = []
    @State private var loading = false
    @State private var editorRoute: ProviderEditorRoute?
    @State private var pendingDelete: ProviderConfigDraft?
    @State private var deletingProviderID: String?
    @State private var noticeText: String?
    @State private var showNotice = false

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
                    NavigationStack {
                        ProviderEditorView(chat: chat, existing: existing)
                            .id(route.id)
                    }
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
        .alert("删除结果", isPresented: $showNotice) {
            Button("好") { noticeText = nil }
        } message: {
            Text(noticeText ?? "")
        }
    }

    private var bindingForPendingDelete: Binding<Bool> {
        Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
    }

    private var providerList: some View {
        List {
            Section {
                officialDeepSeekCard
                    .listRowInsets(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4))
                    .listRowBackground(Color.clear)
            } footer: {
                Text("DeepSeek 官方是 DSH 内置提供商，不可删除；在卡片内管理官方 API Key。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textTertiary)
            }

            Section {
                HStack(spacing: 8) {
                    HMSectionLabel(title: "已添加 \(providers.count) 个供应商")
                    Spacer(minLength: 0)
                    Button {
                        HMHaptics.tap()
                        openEditor(nil)
                    } label: {
                        HMBarIcon(systemName: "plus", size: 30, iconSize: 12)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(HMScaleButtonStyle())
                    .accessibilityLabel("添加模型供应商")
                }
                .padding(.vertical, 2)
                .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
                .listRowBackground(Color.clear)

                if loading && providers.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView().tint(HMColor.accent)
                        Text("正在读取手动添加的供应商…")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
                    .listRowBackground(Color.clear)
                } else if providers.isEmpty {
                    Text("其余供应商可点＋手动添加")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .padding(.vertical, 4)
                        .listRowBackground(Color.clear)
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
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textTertiary)
                    .lineSpacing(2)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listRowBackground(HMColor.surface)
        .listRowSeparatorTint(HMColor.hairline)
        .refreshable { await reload() }
    }

    private func providerRow(_ provider: ProviderConfigDraft) -> some View {
        return Button {
            HMHaptics.tap()
            openEditor(provider)
        } label: {
            HStack(spacing: 12) {
                HMIconTile(systemName: "shippingbox.fill", tint: HMColor.accent, size: 38, iconSize: 16)
                VStack(alignment: .leading, spacing: 3) {
                    Text(provider.displayName)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    Text("\(provider.models.count) 个模型 · \(provider.baseURL)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 6)
                HMBadge(text: "\(provider.models.count)", tint: HMColor.accent)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .padding(13)
            .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
        .listRowBackground(Color.clear)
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
                noticeText = warning ?? "已删除供应商「\(provider.displayName)」。"
                showNotice = true
            } catch {
                HMHaptics.error()
                noticeText = error.localizedDescription
                showNotice = true
                await reload()
            }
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
                HMIconTile(systemName: "sparkles", tint: HMColor.accent, size: 38, iconSize: 16)
                VStack(alignment: .leading, spacing: 3) {
                    Text("DeepSeek 官方")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                HMBadge(text: configured ? "\(modelCount)" : "未配置",
                        tint: configured ? HMColor.accent : HMColor.textSecondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .padding(13)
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

// MARK: - DSH 官方内置 DeepSeek（只填官方 API Key）

private struct OfficialDeepSeekEditorView: View {
    @ObservedObject var chat: ConversationStore
    @Environment(\.dismiss) private var dismiss
    @State private var apiKey = ""
    @State private var revealKey = false
    @State private var saving = false
    @State private var errorText: String?

    init(chat: ConversationStore) {
        self.chat = chat
        let saved = KeychainStore.readProviderKey(ref: OfficialDeepSeekProvider.keyRef) ?? ""
        _apiKey = State(initialValue: saved)
    }

    private var canSave: Bool {
        !saving && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func sectionHeader(_ title: String) -> some View {
        return Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(HMColor.textSecondary)
            .tracking(0.4)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        HMIconTile(systemName: "sparkles", tint: HMColor.accent, size: 38, iconSize: 16)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("DeepSeek 官方")
                                .font(.system(size: 15.5, weight: .semibold))
                                .foregroundStyle(HMColor.textPrimary)
                            Text("\(OfficialDeepSeekProvider.displayName) · 官方内置 Messages provider")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(HMColor.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 3)
                } footer: {
                    Text("DeepSeek 官方是 DSH 内置的提供商，只需填写 DeepSeek API Key；模型由官方目录随 Key 自动列出，无需填写 Base URL 或手动勾选模型。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "key.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(HMColor.textTertiary)
                            .frame(width: 18)
                        Group {
                            if revealKey {
                                TextField("DeepSeek API Key", text: $apiKey)
                            } else {
                                SecureField("DeepSeek API Key", text: $apiKey)
                            }
                        }
                        .font(.system(size: 15))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textContentType(.password)
                        .disabled(saving)
                        if !apiKey.isEmpty {
                            Button {
                                revealKey.toggle()
                                HMHaptics.tap()
                            } label: {
                                Image(systemName: revealKey ? "eye.slash" : "eye")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(HMColor.textSecondary)
                                    .frame(width: 32, height: 32)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(revealKey ? "隐藏 API Key" : "显示 API Key")
                        }
                    }
                } header: {
                    sectionHeader("官方 API Key")
                } footer: {
                    Text("已保存时会自动填入并默认遮挡，可点眼睛临时查看。保存时写入 DSH 官方凭据（\(OfficialDeepSeekProvider.keyRef)），并记住在 Keychain。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let errorText {
                    Section {
                        HMNotice(text: errorText, tone: .error)
                            .listRowInsets(EdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6))
                    }
                }
            }
            .hmFormBackground()
            .navigationTitle("DeepSeek 官方")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        HMHaptics.tap()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("取消")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        save()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .disabled(!canSave)
                    .accessibilityLabel(saving ? "正在保存官方 API Key" : "保存官方 API Key")
                }
            }
        }
    }

    private func save() {
        guard !saving else { return }
        let submittedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !submittedKey.isEmpty else {
            errorText = "请输入 DeepSeek API Key"
            HMHaptics.warning()
            return
        }
        saving = true
        errorText = nil
        Task {
            defer { saving = false }
            do {
                try await chat.saveOfficialDeepSeekKey(submittedKey)
                apiKey = submittedKey
                revealKey = false
                HMHaptics.success()
                dismiss()
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}

// MARK: - 供应商编辑（名称/地址/Key → 获取模型 → 勾选 → 单独配置模型 → 保存）

struct ProviderEditorView: View {
    @ObservedObject var chat: ConversationStore
    let existing: ProviderConfigDraft?
    @Environment(\.dismiss) private var dismiss
    @State private var displayName = ""
    @State private var baseURL = ""
    @State private var apiKey = ""
    @State private var api = "openai-completions"
    @State private var models: [ModelConfigDraft] = []
    @State private var showFetcher = false
    @State private var editingModel: ModelConfigDraft?
    @State private var saving = false
    @State private var errorText: String?
    @State private var revealKey = false
    @State private var keyNotice: String?
    @State private var providerID = ""
    @State private var keyRef = ""

    init(chat: ConversationStore, existing: ProviderConfigDraft?) {
        self.chat = chat
        self.existing = existing
        if let existing {
            let saved = KeychainStore.readProviderKey(ref: existing.keyRef) ?? ""
            _providerID = State(initialValue: existing.id)
            _keyRef = State(initialValue: existing.keyRef)
            _apiKey = State(initialValue: saved)
            _keyNotice = State<String?>(initialValue: saved.isEmpty
                ? "未在本机保存 API Key：重新输入一次后以后自动记住；留空保存则保持服务端原 Key 不变。"
                : "已自动填入本机保存的 API Key（默认遮挡，可点眼睛临时查看）。")
        } else {
            let identity = ConversationStore.newProviderIdentity()
            _providerID = State(initialValue: identity.id)
            _keyRef = State(initialValue: identity.keyRef)
            _apiKey = State(initialValue: "")
            _keyNotice = State(initialValue: "保存后本机记住 API Key，下次编辑无需重新输入。")
        }
        _displayName = State(initialValue: existing?.displayName ?? "")
        _baseURL = State(initialValue: existing?.baseURL ?? "")
        let existingAPI = existing?.api ?? ""
        _api = State(initialValue: existingAPI.isEmpty ? "openai-completions" : existingAPI)
        _models = State(initialValue: existing?.models ?? [])
    }

    private var canFetch: Bool {
        let hasBaseURL = !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasKey = !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // 新供应商必须填 Key；编辑已有供应商可留空，让引擎用已存 Key（provider=existing.id）获取模型。
        return hasBaseURL && (hasKey || existing != nil)
    }

    private func sectionHeader(_ title: String) -> some View {
        return Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(HMColor.textSecondary)
            .tracking(0.4)
    }

    var body: some View {
        NavigationStack {
            Form {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "tag.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                        .frame(width: 18)
                    TextField("供应商名称", text: $displayName)
                        .font(.system(size: 15))
                }
                HStack(spacing: 10) {
                    Image(systemName: "link")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                        .frame(width: 18)
                    TextField("Base URL（如 https://.../v1）", text: $baseURL)
                        .font(.system(size: 15))
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                }
                HStack(spacing: 10) {
                    Image(systemName: "key.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                        .frame(width: 18)
                    Group {
                        if revealKey {
                            TextField(keyPlaceholder, text: $apiKey)
                        } else {
                            SecureField(keyPlaceholder, text: $apiKey)
                        }
                    }
                    .font(.system(size: 15))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .textContentType(.password)
                    if !apiKey.isEmpty {
                        Button {
                            revealKey.toggle()
                            HMHaptics.tap()
                        } label: {
                            Image(systemName: revealKey ? "eye.slash" : "eye")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(HMColor.textSecondary)
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(revealKey ? "隐藏 API Key" : "显示 API Key")
                    }
                }
            } header: {
                sectionHeader("供应商")
            } footer: {
                if let keyNotice {
                    Text(keyNotice)
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section {
                Button {
                    if existing == nil,
                       apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        errorText = "请输入 API Key（仅首次需要；保存后会记住）"
                        HMHaptics.warning()
                        return
                    }
                    HMHaptics.tap()
                    showFetcher = true
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 15, weight: .semibold))
                        Text("获取模型")
                            .font(.system(size: 15, weight: .semibold))
                        Spacer(minLength: 6)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(HMColor.textTertiary)
                    }
                    .foregroundStyle(canFetch && !saving ? HMColor.accent : HMColor.textTertiary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canFetch || saving)
            } header: {
                sectionHeader("模型目录")
            } footer: {
                Text(existing == nil
                     ? "填写地址和 API Key 后点获取模型，弹窗中勾选要提供的模型；保存后本机记住 Key。"
                     : "已保存的 Key 会自动填入并用 ••• 遮挡，可直接获取/调整模型；只有未在本机记住时才需重新输入。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textTertiary)
            }

            Section {
                if models.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "cube")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(HMColor.textTertiary)
                        Text("还没有模型，请先点上方「获取模型」")
                            .font(.system(size: 13))
                            .foregroundStyle(HMColor.textTertiary)
                    }
                    .padding(.vertical, 3)
                }
                ForEach(models) { model in
                    Button {
                        HMHaptics.tap()
                        editingModel = model
                    } label: {
                        HStack(spacing: 10) {
                            HMIconTile(systemName: "cube.fill", tint: HMColor.accent, size: 30, iconSize: 12)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.name)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(HMColor.textPrimary)
                                    .lineLimit(1)
                                Text(model.id == model.name ? summary(of: model) : "\(model.id) · \(summary(of: model))")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(HMColor.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(HMColor.textTertiary)
                        }
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { models.remove(atOffsets: $0) }
            } header: {
                sectionHeader("模型（\(models.count)）")
            } footer: {
                Text("点开单个模型可设置显示名称、上下文窗口、最大输出 token 数、输入能力与思考档位；左滑可移除模型。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textTertiary)
            }

            if let errorText {
                Section {
                    HMNotice(text: errorText, tone: .error)
                        .listRowInsets(EdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6))
                }
            }
            }
            .hmFormBackground()
            .navigationTitle(existing == nil ? "添加模型供应商" : "编辑模型供应商")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        HMHaptics.tap()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("取消")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        save()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .disabled(!(editorCanSave))
                    .accessibilityLabel(saving ? "正在保存供应商" : "保存供应商")
                }
            }
            .sheet(isPresented: $showFetcher) {
                FetchModelsView(chat: chat,
                                provider: existing?.id,
                                baseURL: baseURL,
                                api: api,
                                apiKey: apiKey,
                                existing: models) { discovered in
                    adoptDiscoveredModels(discovered)
                }
            }
            .sheet(item: $editingModel) { model in
                NavigationStack {
                    ModelConfigView(chat: chat, model: model, api: api) { updated in
                        if let index = models.firstIndex(where: { $0.id == updated.id }) { models[index] = updated }
                    }
                }
            }
        }
    }

    private var editorCanSave: Bool {
        !saving
            && !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !models.isEmpty
            && (existing != nil || !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func summary(of model: ModelConfigDraft) -> String {
        var parts: [String] = []
        if model.includeText { parts.append("文本") }
        if model.includeImage { parts.append("图片") }
        if let contextWindow = model.contextWindow {
            parts.append("上下文 \(ModelCapacity.format(contextWindow))")
        }
        if let maxTokens = model.maxTokens {
            parts.append("输出 \(ModelCapacity.format(maxTokens))")
        }
        if model.reasoningEnabled {
            let levels = model.efforts.map(\.level).filter { !$0.isEmpty }
            parts.append(levels.isEmpty ? "思考档位待配置" : "思考档位 " + levels.joined(separator: "/"))
        } else {
            parts.append("未启用思考档位")
        }
        return parts.joined(separator: " · ")
    }

    /// 合并官方发现结果：只追加新 id；已存在模型（含用户改过的显示名/容量/思考配置）完全保留；
    /// 本次未返回的原列表模型也不丢（models 为基底，仅追加）。
    private func adoptDiscoveredModels(_ found: [DiscoveredModel]) {
        var updated = models
        var known = Set(updated.map(\.id))
        var seen = Set<String>()
        for candidate in found where seen.insert(candidate.id).inserted {
            guard !known.contains(candidate.id) else { continue }
            let modalities = candidate.inputModalities
            let hasText = modalities?.contains("text") ?? false
            let hasImage = modalities?.contains("image") ?? false
            updated.append(ModelConfigDraft(
                id: candidate.id,
                name: candidate.displayName ?? candidate.id,
                includeText: hasText || !hasImage,
                includeImage: hasImage,
                contextWindow: candidate.contextWindow,
                maxTokens: candidate.maxTokens,
                reasoningEnabled: false,
                efforts: []
            ))
            known.insert(candidate.id)
        }
        models = updated
    }

    private func save() {
        guard !saving else { return }
        saving = true; errorText = nil
        let draftID = providerID
        let draftKeyRef = keyRef
        let isNew = existing == nil
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAPI = api.trimmingCharacters(in: .whitespacesAndNewlines)
        let submittedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = ProviderConfigDraft(id: draftID,
                                        displayName: trimmedName,
                                        api: trimmedAPI.isEmpty ? "openai-completions" : trimmedAPI,
                                        baseURL: trimmedBaseURL,
                                        keyRef: draftKeyRef,
                                        models: models)
        Task {
            defer { saving = false }
            do {
                try await chat.saveProviderConfig(draft,
                                                  apiKey: submittedKey.isEmpty ? nil : submittedKey,
                                                  isNew: isNew)
            } catch {
                errorText = error.localizedDescription
                return
            }
            // 引擎写入成功后才记忆本机 Key：预检、冲突或网络失败不会提前覆盖/留下孤儿 Keychain 项。
            if !submittedKey.isEmpty {
                do {
                    try KeychainStore.saveProviderKey(submittedKey, ref: draftKeyRef)
                } catch {
                    let retryHint = isNew
                        ? "请关闭本页，从列表重新打开该供应商并输入 Key 保存（服务端配置已保留）。"
                        : "请再次点保存重试本机记忆，或重新打开供应商输入 Key。"
                    errorText = "供应商配置已保存到引擎，但本机 Keychain 保存失败：\(error.localizedDescription)。\(retryHint)"
                    return
                }
            }
            apiKey = submittedKey
            revealKey = false
            HMHaptics.success()
            dismiss()
        }
    }

    private var keyPlaceholder: String {
        if existing == nil { return "API Key" }
        return KeychainStore.readProviderKey(ref: keyRef).map { _ in "API Key（已保存）" }
            ?? "API Key（未在本机保存，留空保持服务端原 Key）"
    }
}

// MARK: - 获取并勾选模型（弹窗页面）

struct FetchModelsView: View {
    @ObservedObject var chat: ConversationStore
    let provider: String?
    let baseURL: String
    let api: String
    let apiKey: String
    /// 预计算已存在模型 id，候选行/全选/确认都用 O(1) 查找，避免每行线性扫描。
    let existingIDs: Set<String>
    let onConfirm: ([DiscoveredModel]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var candidates: [DiscoveredModel] = []
    @State private var selected: Set<String> = []
    @State private var loading = true
    @State private var errorText: String?

    init(chat: ConversationStore,
         provider: String?,
         baseURL: String,
         api: String,
         apiKey: String,
         existing: [ModelConfigDraft],
         onConfirm: @escaping ([DiscoveredModel]) -> Void) {
        _chat = ObservedObject(wrappedValue: chat)
        self.provider = provider
        self.baseURL = baseURL
        self.api = api
        self.apiKey = apiKey
        self.existingIDs = Set(existing.map(\.id))
        self.onConfirm = onConfirm
    }

    /// 本次可新增的候选（已存在行不参与全选/确认）。
    private var selectableCandidates: [DiscoveredModel] {
        candidates.filter { !existingIDs.contains($0.id) }
    }

    private var allSelected: Bool {
        let selectable = selectableCandidates
        return !selectable.isEmpty && selectable.allSatisfy { selected.contains($0.id) }
    }

    private var selectedNewCandidates: [DiscoveredModel] {
        candidates.filter { !existingIDs.contains($0.id) && selected.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                HMBackdrop()
                Group {
                    if loading {
                        VStack(spacing: 12) {
                            ProgressView().tint(HMColor.accent)
                            Text("正在获取模型列表…")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(HMColor.textSecondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let errorText {
                        ScrollView {
                            HMStateCard(icon: "wifi.exclamationmark", title: "获取模型失败", message: errorText, tint: HMColor.danger)
                                .padding(16)
                        }
                    } else if candidates.isEmpty {
                        ScrollView {
                            HMStateCard(icon: "tray", title: "没有获取到模型", message: "该提供商没有列出任何模型，请检查 API 地址、协议与 API Key 后重试。", tint: HMColor.textSecondary)
                                .padding(16)
                        }
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                Text("以下是模型提供商的可用模型，勾选要添加的模型；已存在的模型保留你当前的设置，不可重复选择。")
                                    .font(.system(size: 12))
                                    .foregroundStyle(HMColor.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.bottom, 2)
                                ForEach(candidates) { model in
                                    modelOption(model)
                                }
                            }
                            .padding(.horizontal, HMMetrics.pagePadding)
                            .padding(.top, 10)
                            .padding(.bottom, 24)
                            .frame(maxWidth: 720)
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .tint(HMColor.accent)
            .navigationTitle("选择模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        HMHaptics.tap()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("取消选择模型")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(allSelected ? "取消全选" : "全选") {
                        HMHaptics.select()
                        selected = allSelected ? [] : Set(selectableCandidates.map(\.id))
                    }
                    .disabled(selectableCandidates.isEmpty)
                    .accessibilityLabel(allSelected ? "取消全选可添加模型" : "全选可添加模型")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        let picked = selectedNewCandidates
                        guard !picked.isEmpty else { return }
                        HMHaptics.tap()
                        onConfirm(picked)
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .disabled(selectedNewCandidates.isEmpty)
                    .accessibilityLabel("添加已选模型")
                }
            }
        }
        .task { await fetch() }
    }

    @ViewBuilder
    private func modelOption(_ model: DiscoveredModel) -> some View {
        let isSelected = selected.contains(model.id)
        let badges = capacityBadges(for: model)
        if existingIDs.contains(model.id) {
            // 已添加行不可选、不可点击，也不显示可勾圆圈；只保留信息与“已添加”标记。
            candidateRowContent(model, badges: badges, isSelected: false, showsSelectionMark: false, isKnown: true)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accessibilityLabel(for: model,
                                                       badges: badges,
                                                       isSelected: false,
                                                       isKnown: true))
        } else {
            Button {
                HMHaptics.select()
                toggle(model.id)
            } label: {
                candidateRowContent(model,
                                    badges: badges,
                                    isSelected: isSelected,
                                    showsSelectionMark: true,
                                    isKnown: false)
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel(accessibilityLabel(for: model,
                                                   badges: badges,
                                                   isSelected: isSelected,
                                                   isKnown: false))
        }
    }

    private func candidateRowContent(_ model: DiscoveredModel,
                                     badges: [String],
                                     isSelected: Bool,
                                     showsSelectionMark: Bool,
                                     isKnown: Bool) -> some View {
        return HStack(alignment: .top, spacing: 11) {
            if showsSelectionMark {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(isSelected ? HMColor.accent : HMColor.textTertiary)
                    .padding(.top, 1)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(model.id)
                    .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let displayName = model.displayName.flatMap({ $0 == model.id ? nil : $0 }) {
                    Text(displayName)
                        .font(.system(size: 12))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                }
                if !badges.isEmpty {
                    HStack(spacing: 5) {
                        ForEach(badges, id: \.self) { badge in
                            HMBadge(text: badge, tint: HMColor.textSecondary)
                        }
                    }
                }
            }
            Spacer(minLength: 4)
            if isKnown {
                Text("已添加")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(HMColor.textTertiary)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(minHeight: 46, alignment: .leading)
        .background(isSelected ? HMColor.accentSurface : HMColor.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isSelected ? HMColor.accent.opacity(0.30) : HMColor.hairline, lineWidth: 0.8)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func capacityBadges(for model: DiscoveredModel) -> [String] {
        var badges: [String] = []
        if let contextWindow = model.contextWindow {
            badges.append("上下文 \(ModelCapacity.format(contextWindow))")
        }
        if let maxTokens = model.maxTokens {
            badges.append("输出 \(ModelCapacity.format(maxTokens))")
        }
        return badges
    }

    private func accessibilityLabel(for model: DiscoveredModel,
                                    badges: [String],
                                    isSelected: Bool,
                                    isKnown: Bool) -> String {
        var parts = [model.id]
        if let name = model.displayName, name != model.id { parts.append(name) }
        parts.append(contentsOf: badges)
        if isKnown {
            parts.append("已添加，不可重复选择")
        } else if isSelected {
            parts.append("已选")
        }
        return parts.joined(separator: "，")
    }

    private func toggle(_ id: String) {
        guard !existingIDs.contains(id) else { return }
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    @MainActor
    private func fetch() async {
        loading = true; errorText = nil
        defer { loading = false }
        do {
            let found = try await chat.discoverModels(provider: provider,
                                                      baseURL: baseURL,
                                                      api: api,
                                                      apiKey: apiKey)
            guard !Task.isCancelled else { return }
            candidates = found
            // 初始只勾选尚未添加的模型；已存在行不可选，也不会覆盖用户当前值。
            selected = Set(found.compactMap { existingIDs.contains($0.id) ? nil : $0.id })
        } catch {
            guard !Task.isCancelled else { return }
            errorText = error.localizedDescription
        }
    }
}

// MARK: - 单个模型设置（显示名称/容量/文本图片/推理等级）

struct ModelConfigView: View {
    @ObservedObject var chat: ConversationStore
    @State private var model: ModelConfigDraft
    let api: String
    let onSave: (ModelConfigDraft) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var contextText: String
    @State private var tokensText: String

    init(chat: ConversationStore, model: ModelConfigDraft, api: String, onSave: @escaping (ModelConfigDraft) -> Void) {
        _chat = ObservedObject(wrappedValue: chat)
        self.api = api
        self.onSave = onSave
        _model = State(initialValue: model)
        _contextText = State(initialValue: model.contextWindow.map { ModelCapacity.format($0) } ?? "")
        _tokensText = State(initialValue: model.maxTokens.map { ModelCapacity.format($0) } ?? "")
    }

    private func sectionHeader(_ title: String) -> some View {
        return Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(HMColor.textSecondary)
            .tracking(0.4)
    }

    private var contextParse: ModelCapacity.ParseResult { ModelCapacity.parse(contextText) }
    private var tokensParse: ModelCapacity.ParseResult { ModelCapacity.parse(tokensText) }

    private var contextError: String? {
        guard contextParse == .invalid else { return nil }
        return "上下文窗口必须是正数，例如 131072、256K 或 1M。"
    }

    private var tokensError: String? {
        guard tokensParse == .invalid else { return nil }
        return "最大输出 token 数必须是正数，例如 8192、64K 或 1M。"
    }

    private var reasoningLimits: (levels: [String], only: Bool) {
        let schemaLevels = chat.providerReasoningLevels.isEmpty
            ? ProviderModelSchema.fallbackReasoningLevels
            : chat.providerReasoningLevels
        return ModelProviderSupport.protocolReasoning(api: api, levels: schemaLevels)
    }

    private var allowedEfforts: [String] { reasoningLimits.levels }
    private var reasoningLevelsOnly: Bool { reasoningLimits.only }

    private var reasoningError: String? {
        ModelProviderSupport.reasoningError(api: api, efforts: model.efforts, enabled: model.reasoningEnabled)
    }

    private var hasValidationError: Bool {
        contextError != nil || tokensError != nil || reasoningError != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                modelSection
                capacitySection
                inputSection
                reasoningSection
            }
            .hmFormBackground()
            .navigationTitle("模型设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        HMHaptics.tap()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("取消模型设置")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        saveEditedModel()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .disabled(hasValidationError)
                    .accessibilityLabel("保存模型设置")
                }
            }
        }
    }

    // MARK: Sections

    private var modelSection: some View {
        Section {
            LabeledContent("模型 ID") {
                Text(model.id)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("显示名称")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                TextField("留空时使用模型 ID", text: $model.name)
                    .font(.system(size: 15))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("显示名称")
            }
            .padding(.vertical, 2)
        } header: {
            sectionHeader("模型")
        } footer: {
            Text("显示名称用于模型列表与模型切换器；留空保存时回退为模型 ID。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
        }
    }

    private var capacitySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("上下文窗口")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                TextField("留空使用默认（如 131072、256K、1M）", text: $contextText)
                    .font(.system(size: 15, design: .monospaced))
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("上下文窗口")
                if let contextError {
                    Text(contextError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text("最大输出 token 数")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                TextField("留空使用默认（如 8192、64K、1M）", text: $tokensText)
                    .font(.system(size: 15, design: .monospaced))
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("最大输出 token 数")
                if let tokensError {
                    Text(tokensError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 2)
        } header: {
            sectionHeader("上下文与输出")
        } footer: {
            Text("留空表示不覆盖引擎默认值；支持纯数字或 K / M 简写（K=1000，M=1,000,000），须为正数。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
        }
    }

    private var inputSection: some View {
        Section {
            Toggle("文本输入", isOn: $model.includeText)
            Toggle("图片输入", isOn: $model.includeImage)
        } header: {
            sectionHeader("输入能力")
        } footer: {
            Text("关闭表示模型不支持对应输入。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
        }
    }

    private var reasoningSection: some View {
        Section {
            Toggle("启用推理等级", isOn: Binding(get: { model.reasoningEnabled }, set: { enabled in
                model.reasoningEnabled = enabled
                if enabled {
                    if model.efforts.isEmpty { model.efforts = initialEfforts() }
                } else {
                    model.efforts = []
                }
            }))
            .accessibilityLabel("启用推理等级")

            if model.reasoningEnabled {
                ForEach(model.efforts.indices, id: \.self) { index in
                    if index < model.efforts.count {
                        effortRow(index: index, entry: model.efforts[index])
                    }
                }
                if nextEffortLevel() != nil {
                    Button {
                        HMHaptics.tap()
                        addEffort()
                    } label: {
                        Label("添加档位", systemImage: "plus.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(HMColor.accent)
                            .frame(minHeight: 36, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("添加推理档位")
                }
            }
        } header: {
            sectionHeader("思考档位 / 推理等级")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("参数值写入请求的推理强度，默认与档位名相同；Off 表示关闭思考（API 参数值禁用）。可选档位来自当前 DSH schema。")
                if model.reasoningEnabled && reasoningLevelsOnly {
                    Text("当前为 Gemini 协议：仅允许 minimal、low、medium、high，API 参数值须与档位名相同，不支持 Off。")
                }
                if let reasoningError {
                    Text(reasoningError)
                        .foregroundStyle(HMColor.danger)
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(HMColor.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func effortRow(index: Int, entry: ReasoningEffortDraft) -> some View {
        return HStack(spacing: 6) {
            Picker("档位", selection: levelBinding(at: index)) {
                ForEach(choicesForEffort(at: index), id: \.self) { level in
                    Text(level).tag(level)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(width: 108, alignment: .leading)
            .accessibilityLabel("第 \(index + 1) 行档位，当前 \(entry.level)")

            TextField(apiPlaceholder(for: entry), text: apiValueBinding(at: index))
                .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(entry.level == "off" || reasoningLevelsOnly)
                .frame(minWidth: 64, maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(entry.level == "off" ? "关闭思考，API 参数值不可编辑" : "\(entry.level) 的 API 参数值")

            Button {
                HMHaptics.tap()
                removeEffort(at: index)
            } label: {
                Image(systemName: "minus.circle.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(HMColor.danger)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除档位 \(entry.level)")
        }
    }

    // MARK: Reasoning helpers

    private func initialEfforts() -> [ReasoningEffortDraft] {
        ["off", "low", "medium", "high"]
            .filter { allowedEfforts.contains($0) }
            .map { level in
                ReasoningEffortDraft(level: level, apiValue: level == "off" ? nil : level)
            }
    }

    private func usedEffortLevels() -> Set<String> {
        Set(model.efforts.map(\.level))
    }

    private func choicesForEffort(at index: Int) -> [String] {
        guard model.efforts.indices.contains(index) else { return allowedEfforts }
        let current = model.efforts[index].level
        let used = usedEffortLevels()
        let preserved: [String] = allowedEfforts.contains(current) ? [] : [current]
        return preserved + allowedEfforts.filter { $0 == current || !used.contains($0) }
    }

    /// 官方添加规则：优先比已用最高档位更高的下一个未用档位；否则取第一个未用档位。
    private func nextEffortLevel() -> String? {
        let used = usedEffortLevels()
        let unused = allowedEfforts.enumerated().filter { !used.contains($0.element) }
        guard !unused.isEmpty else { return nil }
        let highest = model.efforts.compactMap { allowedEfforts.firstIndex(of: $0.level) }.max() ?? -1
        return unused.first(where: { $0.offset > highest })?.element ?? unused.first?.element
    }

    private func addEffort() {
        guard let level = nextEffortLevel() else { return }
        model.efforts.append(ReasoningEffortDraft(level: level, apiValue: level == "off" ? nil : level))
    }

    private func removeEffort(at index: Int) {
        guard model.efforts.indices.contains(index) else { return }
        model.efforts.remove(at: index)
    }

    private func levelBinding(at index: Int) -> Binding<String> {
        Binding(
            get: { model.efforts.indices.contains(index) ? model.efforts[index].level : "" },
            set: { newLevel in
                updateEffortLevel(at: index, to: newLevel)
            }
        )
    }

    private func apiValueBinding(at index: Int) -> Binding<String> {
        Binding(
            get: {
                guard model.efforts.indices.contains(index) else { return "" }
                let entry = model.efforts[index]
                return entry.level == "off" ? "" : (entry.apiValue ?? "")
            },
            set: { newValue in
                guard model.efforts.indices.contains(index), model.efforts[index].level != "off" else { return }
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                model.efforts[index].apiValue = trimmed.isEmpty ? nil : newValue
            }
        )
    }

    private func updateEffortLevel(at index: Int, to newLevel: String) {
        guard model.efforts.indices.contains(index) else { return }
        let oldLevel = model.efforts[index].level
        guard oldLevel != newLevel else { return }
        let oldWire = model.efforts[index].apiValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        if newLevel == "off" {
            model.efforts[index].apiValue = nil
        } else if oldLevel == "off" || reasoningLevelsOnly {
            model.efforts[index].apiValue = newLevel
        } else if let oldWire, !oldWire.isEmpty, oldWire != oldLevel {
            model.efforts[index].apiValue = oldWire
        } else {
            model.efforts[index].apiValue = newLevel
        }
        model.efforts[index].level = newLevel
    }

    private func apiPlaceholder(for entry: ReasoningEffortDraft) -> String {
        if entry.level == "off" { return "关闭思考" }
        if reasoningLevelsOnly { return entry.level }
        return "API 参数值"
    }

    // MARK: Save

    private func saveEditedModel() {
        guard !hasValidationError else {
            HMHaptics.warning()
            return
        }
        var value = model
        let trimmedName = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
        value.name = trimmedName.isEmpty ? value.id : trimmedName
        if !value.includeText && !value.includeImage { value.includeText = true }
        value.contextWindow = contextParse.value
        value.maxTokens = tokensParse.value
        if value.reasoningEnabled {
            value.efforts = value.efforts.map { entry in
                let level = entry.level.trimmingCharacters(in: .whitespacesAndNewlines)
                if level == "off" {
                    return ReasoningEffortDraft(id: entry.id, level: "off", apiValue: nil)
                }
                let wire = (entry.apiValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let resolved = reasoningLevelsOnly ? level : (wire.isEmpty ? level : wire)
                return ReasoningEffortDraft(id: entry.id, level: level, apiValue: resolved)
            }
        } else {
            value.efforts = []
        }
        HMHaptics.select()
        onSave(value)
        dismiss()
    }
}
