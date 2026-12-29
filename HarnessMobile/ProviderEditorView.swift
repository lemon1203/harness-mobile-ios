import SwiftUI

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
