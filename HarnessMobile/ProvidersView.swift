import SwiftUI

// MARK: - 模型供应商列表（设置 → 模型）

struct ProvidersView: View {
    @ObservedObject var chat: ChatStore
    var embedded: Bool = false
    @State private var providers: [ProviderConfigDraft] = []
    @State private var loading = false
    @State private var editingProvider: ProviderConfigDraft?
    @State private var showAdd = false

    var body: some View {
        if embedded {
            content
        } else {
            NavigationStack { content }
        }
    }

    private var content: some View {
        List {
            if providers.isEmpty {
                Section {
                    VStack(spacing: 14) {
                        Image(systemName: "shippingbox").font(.largeTitle).foregroundStyle(.secondary)
                        Text("还没有模型供应商").font(.headline)
                        Text("添加供应商并获取模型后，即可在聊天页底栏切换。").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button { showAdd = true } label: { Label("添加模型供应商", systemImage: "plus.circle.fill") }
                            .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                }
            } else {
                Section {
                    ForEach(providers) { provider in
                        Button { editingProvider = provider } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "shippingbox.fill").foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(provider.displayName).font(.headline).foregroundStyle(.primary)
                                    Text("\(provider.models.count) 个模型 · \(provider.baseURL)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .navigationTitle("模型")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !providers.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { Button { showAdd = true } label: { Image(systemName: "plus") }.accessibilityLabel("添加模型供应商") }
            }
        }
        .task { await reload() }
        .onAppear { Task { await reload() } }
        .sheet(isPresented: $showAdd, onDismiss: { Task { await reload() } }) {
            NavigationStack { ProviderEditorView(chat: chat, existing: nil) }
        }
        .sheet(item: $editingProvider, onDismiss: { Task { await reload() } }) { provider in
            NavigationStack { ProviderEditorView(chat: chat, existing: provider) }
        }
    }

    private func reload() async {
        loading = true
        providers = await chat.loadProviderConfigs()
        loading = false
    }
}

// MARK: - 供应商编辑（名称/地址/Key → 获取模型 → 勾选 → 单独配置模型 → 保存）

struct ProviderEditorView: View {
    @ObservedObject var chat: ChatStore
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
    @State private var initialized = false

    private var canFetch: Bool {
        !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Form {
            Section("供应商") {
                TextField("供应商名称", text: $displayName)
                TextField("Base URL（如 https://.../v1）", text: $baseURL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                SecureField(existing == nil ? "API Key" : "API Key（留空表示不修改）", text: $apiKey)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }

            Section {
                Button { showFetcher = true } label: {
                    Label("获取模型", systemImage: "arrow.down.circle")
                }
                .disabled(!canFetch || saving)
            } footer: {
                Text(existing == nil ? "填写地址和 API Key 后点获取模型，弹窗中勾选要提供的模型。" : "重新获取/调整模型列表需要在上面重新输入 API Key（Key 不会回显）。")
            }

            Section("模型（\(models.count)）") {
                if models.isEmpty {
                    Text("还没有模型，请先点上方「获取模型」").foregroundStyle(.secondary)
                }
                ForEach(models) { model in
                    Button { editingModel = model } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(model.id).foregroundStyle(.primary).lineLimit(1)
                                Text(summary(of: model)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { models.remove(atOffsets: $0) }
            }

            if let errorText {
                Section { Text(errorText).font(.footnote).foregroundStyle(.red) }
            }
        }
        .navigationTitle(existing == nil ? "添加模型供应商" : "编辑模型供应商")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .topBarTrailing) {
                Button(saving ? "保存中…" : "保存") { save() }
                    .disabled(saving || displayName.trimmingCharacters(in: .whitespaces).isEmpty || baseURL.trimmingCharacters(in: .whitespaces).isEmpty || models.isEmpty || (existing == nil && apiKey.trimmingCharacters(in: .whitespaces).isEmpty))
            }
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            if let existing {
                displayName = existing.displayName
                baseURL = existing.baseURL
                api = existing.api
                models = existing.models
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
        saving = true; errorText = nil
        let identity = ChatStore.providerIdentity(from: displayName)
        let id = existing?.id ?? identity.id
        let keyRef = existing?.keyRef ?? identity.keyRef
        let draft = ProviderConfigDraft(id: id,
                                        displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
                                        api: api.isEmpty ? "openai-completions" : api,
                                        baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
                                        keyRef: keyRef,
                                        models: models)
        Task {
            defer { saving = false }
            do {
                try await chat.saveProviderConfig(draft, apiKey: apiKey.isEmpty ? nil : apiKey)
                dismiss()
            } catch { errorText = error.localizedDescription }
        }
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
            Group {
                if loading {
                    ProgressView("正在获取模型列表…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorText {
                    ContentUnavailableView("获取模型失败", systemImage: "wifi.exclamationmark", description: Text(errorText))
                } else if modelIDs.isEmpty {
                    ContentUnavailableView("没有获取到模型", systemImage: "tray", description: Text("请检查 Base URL 与 API Key。"))
                } else {
                    List(modelIDs, id: \.self) { id in
                        Button { toggle(id) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: selected.contains(id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected.contains(id) ? Color.accentColor : Color.secondary)
                                Text(id).foregroundStyle(.primary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("选择模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("取消")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 14) {
                        Button(allSelected ? "取消全选" : "全选") {
                            selected = allSelected ? [] : Set(modelIDs)
                        }
                        Button("添加(\(selected.count))") {
                            onConfirm(modelIDs.filter { selected.contains($0) })
                            dismiss()
                        }
                        .disabled(selected.isEmpty)
                        .fontWeight(.semibold)
                    }
                }
            }
        }
        .task { await fetch() }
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

    var body: some View {
        Form {
            Section("模型") {
                LabeledContent("模型 ID", value: model.id)
                TextField("显示名称", text: $model.name)
            }
            Section("输入能力") {
                Toggle("文本输入", isOn: $model.includeText)
                Toggle("图片输入", isOn: $model.includeImage)
            }
            Section {
                Toggle("思考档位", isOn: Binding(get: { model.reasoningEnabled }, set: { enabled in
                    model.reasoningEnabled = enabled
                    if enabled && model.efforts.isEmpty { model.efforts = ["low", "medium", "high"] }
                }))
                if model.reasoningEnabled {
                    ForEach(model.efforts.indices, id: \.self) { index in
                        HStack(spacing: 10) {
                            TextField("档位名称", text: Binding(
                                get: { index < model.efforts.count ? model.efforts[index] : "" },
                                set: { if index < model.efforts.count { model.efforts[index] = $0 } }
                            ))
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button(role: .destructive) {
                                if index < model.efforts.count { model.efforts.remove(at: index) }
                            } label: { Image(systemName: "minus.circle.fill") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("删除档位")
                        }
                    }
                    Button { model.efforts.append(nextEffortName()) } label: {
                        Label("添加档位", systemImage: "plus.circle")
                    }
                }
            } header: {
                Text("思考档位")
            } footer: {
                Text("关闭表示模型不支持推理档位；开启默认提供 low / medium / high 三档，可增减和改名。Swift 端会按这些档位显示滑条并提交 reasoningEffort。")
            }
        }
        .navigationTitle("模型设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .topBarTrailing) {
                Button("保存") {
                    var value = model
                    if !value.includeText && !value.includeImage { value.includeText = true }
                    value.efforts = value.efforts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    if value.reasoningEnabled && value.efforts.isEmpty { value.efforts = ["low", "medium", "high"] }
                    onSave(value)
                    dismiss()
                }
                .fontWeight(.semibold)
            }
        }
    }

    private func nextEffortName() -> String {
        let candidates = ["minimal", "low", "medium", "high", "xhigh", "max"]
        for name in candidates where !model.efforts.contains(name) { return name }
        return "custom\(model.efforts.count + 1)"
    }
}
