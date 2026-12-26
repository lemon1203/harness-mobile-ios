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
        !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
                    if apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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
                Text("点开单个模型可设置显示名称、文本 / 图片输入与思考档位；左滑可移除模型。")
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
                FetchModelsView(baseURL: baseURL, apiKey: apiKey, existing: models) { selected in
                    let old = Dictionary(uniqueKeysWithValues: models.map { ($0.id, $0) })
                    models = selected.map { old[$0] ?? ModelConfigDraft(id: $0) }
                }
            }
            .sheet(item: $editingModel) { model in
                NavigationStack {
                    ModelConfigView(model: model) { updated in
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
        if model.reasoningEnabled, !model.efforts.isEmpty {
            parts.append("思考档位 " + model.efforts.joined(separator: "/"))
        } else {
            parts.append("未启用思考档位")
        }
        return parts.joined(separator: " · ")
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
    let baseURL: String
    let apiKey: String
    let existing: [ModelConfigDraft]
    let onConfirm: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var modelIDs: [String] = []
    @State private var selected: Set<String> = []
    @State private var loading = true
    @State private var errorText: String?

    private var allSelected: Bool { !modelIDs.isEmpty && selected.count == modelIDs.count }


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
                    } else if modelIDs.isEmpty {
                        ScrollView {
                            HMStateCard(icon: "tray", title: "没有获取到模型", message: "请检查 Base URL 与 API Key。", tint: HMColor.textSecondary)
                                .padding(16)
                        }
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 8) {
                                ForEach(modelIDs, id: \.self) { id in
                                    modelOption(id)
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
                        selected = allSelected ? [] : Set(modelIDs)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        HMHaptics.tap()
                        onConfirm(modelIDs.filter { selected.contains($0) })
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .disabled(!(!selected.isEmpty))
                    .accessibilityLabel("添加已选模型")
                }
            }
        }
        .task { await fetch() }
    }

    @ViewBuilder
    private func modelOption(_ id: String) -> some View {
        let isSelected = selected.contains(id)
        Button {
            HMHaptics.select()
            toggle(id)
        } label: {
            HStack(spacing: 11) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(isSelected ? HMColor.accent : HMColor.textTertiary)
                Text(id)
                    .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 46)
            .background(isSelected ? HMColor.accentSurface : HMColor.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isSelected ? HMColor.accent.opacity(0.30) : HMColor.hairline, lineWidth: 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .accessibilityLabel("\(id)\(isSelected ? "，已选" : "")")
    }

    private func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    private func fetch() async {
        loading = true; errorText = nil
        defer { loading = false }
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/models") else { errorText = "Base URL 无效"; return }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw WebEngineError(message: "获取失败：HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
            }
            let object = try JSONSerialization.jsonObject(with: data) as? JSONObject ?? [:]
            var rawList: [JSONObject] = []
            if let dataList = object["data"] as? [JSONObject] { rawList = dataList }
            else if let list = object["models"] as? [JSONObject] { rawList = list }
            var ids = rawList.compactMap { $0["id"] as? String }
            for old in existing.map(\.id) where !ids.contains(old) { ids.append(old) }
            modelIDs = Array(NSOrderedSet(array: ids)) as? [String] ?? ids
            selected = Set(modelIDs)
        } catch { errorText = error.localizedDescription }
    }
}

// MARK: - 单个模型设置（文本/图片/思考档位）

struct ModelConfigView: View {
    @State private var model: ModelConfigDraft
    let onSave: (ModelConfigDraft) -> Void
    @Environment(\.dismiss) private var dismiss

    init(model: ModelConfigDraft, onSave: @escaping (ModelConfigDraft) -> Void) {
        self._model = State(initialValue: model)
        self.onSave = onSave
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
                LabeledContent("模型 ID") {
                    Text(model.id)
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                HStack(spacing: 10) {
                    Image(systemName: "textformat")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                        .frame(width: 18)
                    TextField("显示名称", text: $model.name)
                        .font(.system(size: 15))
                }
            } header: {
                sectionHeader("模型")
            }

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

            Section {
                Toggle("思考档位", isOn: Binding(get: { model.reasoningEnabled }, set: { enabled in
                    model.reasoningEnabled = enabled
                    if enabled && model.efforts.isEmpty { model.efforts = ["low", "medium", "high"] }
                }))
                if model.reasoningEnabled {
                    ForEach(model.efforts.indices, id: \.self) { index in
                        HStack(spacing: 10) {
                            Text("\(index + 1)")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HMColor.textTertiary)
                                .frame(width: 20, height: 20)
                                .background(HMColor.fillSoft, in: Circle())
                            TextField("档位名称", text: Binding(
                                get: { index < model.efforts.count ? model.efforts[index] : "" },
                                set: { if index < model.efforts.count { model.efforts[index] = $0 } }
                            ))
                            .font(.system(size: 14, weight: .medium, design: .monospaced))
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button(role: .destructive) {
                                if index < model.efforts.count { model.efforts.remove(at: index) }
                            } label: { Image(systemName: "minus.circle.fill") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("删除档位")
                        }
                    }
                    Button { model.efforts.append(nextEffortName()) } label: {
                        Label("添加档位", systemImage: "plus.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(HMColor.accent)
                    }
                }
            } header: {
                sectionHeader("思考档位")
            } footer: {
                Text("关闭表示模型不支持推理档位；开启默认提供 low / medium / high 三档，可增减和改名。Swift 端会按这些档位显示滑条并提交 reasoningEffort。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textTertiary)
            }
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
                    .accessibilityLabel("保存模型设置")
                }
            }
        }
    }

    private func saveEditedModel() {
        var value = model
        if !value.includeText && !value.includeImage { value.includeText = true }
        value.efforts = value.efforts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if value.reasoningEnabled && value.efforts.isEmpty { value.efforts = ["low", "medium", "high"] }
        HMHaptics.select()
        onSave(value)
        dismiss()
    }

    private func nextEffortName() -> String {
        let candidates = ["minimal", "low", "medium", "high", "xhigh", "max"]
        for name in candidates where !model.efforts.contains(name) { return name }
        return "custom\(model.efforts.count + 1)"
    }
}
