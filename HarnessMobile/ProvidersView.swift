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
            NavigationStack { content.hmEnableInteractivePop() }
        }
    }

    private var content: some View {
        ZStack {
            HMBackdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if loading && providers.isEmpty {
                        VStack(spacing: 12) {
                            ProgressView().tint(HMColor.accent)
                            Text("正在读取模型供应商…")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(HMColor.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 48)
                    } else if providers.isEmpty {
                        HMStateCard(
                            icon: "shippingbox",
                            title: "还没有模型供应商",
                            message: "添加供应商并获取模型后，即可在聊天页底栏切换。",
                            tint: HMColor.accent,
                            actionTitle: "添加模型供应商",
                            action: { showAdd = true }
                        )
                        .padding(.top, 10)
                    } else {
                        HStack(spacing: 8) {
                            HMSectionLabel(title: "已添加 \(providers.count) 个供应商")
                            Spacer(minLength: 0)
                            Button {
                                HMHaptics.tap()
                                showAdd = true
                            } label: {
                                HMBarIcon(systemName: "plus", size: 30, iconSize: 12)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(HMScaleButtonStyle())
                            .accessibilityLabel("添加模型供应商")
                        }
                        .padding(.top, 2)

                        ForEach(providers) { provider in
                            Button {
                                HMHaptics.tap()
                                editingProvider = provider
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
                        }

                        Text("点开供应商可编辑名称 / 地址 / Key，并管理模型列表；保存后会刷新聊天页的模型目录。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(HMColor.textTertiary)
                            .lineSpacing(2)
                            .padding(.horizontal, 4)
                            .padding(.top, 2)
                    }
                }
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.top, 10)
                .padding(.bottom, 28)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .refreshable { await reload() }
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

    private func sectionHeader(_ title: String) -> some View {
        return Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(HMColor.textSecondary)
            .tracking(0.4)
    }

    var body: some View {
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
                    SecureField(existing == nil ? "API Key" : "API Key（留空表示不修改）", text: $apiKey)
                        .font(.system(size: 15))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
            } header: {
                sectionHeader("供应商")
            }

            Section {
                Button {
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
                Text(existing == nil ? "填写地址和 API Key 后点获取模型，弹窗中勾选要提供的模型。" : "重新获取/调整模型列表需要在上面重新输入 API Key（Key 不会回显）。")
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
        .safeAreaInset(edge: .top, spacing: 0) { editorHeader }
        .toolbar(.hidden, for: .navigationBar)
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

    private var editorCanSave: Bool {
        !saving
            && !displayName.trimmingCharacters(in: .whitespaces).isEmpty
            && !baseURL.trimmingCharacters(in: .whitespaces).isEmpty
            && !models.isEmpty
            && (existing != nil || !apiKey.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    private var editorHeader: some View {
        HStack(spacing: 8) {
            Button {
                HMHaptics.tap()
                dismiss()
            } label: {
                Text("取消")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .frame(width: 60, height: 34)
                    .background(HMColor.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("取消")

            Spacer(minLength: 4)
            Text(existing == nil ? "添加模型供应商" : "编辑模型供应商")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 4)

            Button {
                save()
            } label: {
                Text(saving ? "保存中…" : "保存")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(editorCanSave ? HMColor.accent : HMColor.textTertiary)
                    .frame(width: 68, height: 34)
                    .background(editorCanSave ? HMColor.accentSoft : HMColor.fillSoft, in: Capsule())
                    .overlay(Capsule().strokeBorder(editorCanSave ? HMColor.accent.opacity(0.25) : HMColor.hairline, lineWidth: 0.8))
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .disabled(!editorCanSave)
            .accessibilityLabel(saving ? "正在保存供应商" : "保存供应商")
        }
        .padding(.horizontal, 10)
        .padding(.top, 2)
        .padding(.bottom, 4)
        .background {
            HMHeaderBarBackdrop(fill: HMColor.canvas, hairlineOnBottom: true)
                .ignoresSafeArea(edges: .top)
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
                HMHaptics.success()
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

    private var fetchHeader: some View {
        HStack(spacing: 8) {
            Button {
                HMHaptics.tap()
                dismiss()
            } label: {
                HMBarIcon(systemName: "xmark", size: 36, iconSize: 13)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("取消选择模型")

            Text("选择模型")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button(allSelected ? "取消全选" : "全选") {
                HMHaptics.select()
                selected = allSelected ? [] : Set(modelIDs)
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(HMColor.textSecondary)
            .padding(.horizontal, 8)
            .frame(height: 34)
            .contentShape(Rectangle())

            Button {
                HMHaptics.tap()
                onConfirm(modelIDs.filter { selected.contains($0) })
                dismiss()
            } label: {
                Text("添加(\(selected.count))")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(selected.isEmpty ? HMColor.textTertiary : HMColor.accent)
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(selected.isEmpty ? HMColor.fillSoft : HMColor.accentSoft, in: Capsule())
                    .overlay(Capsule().strokeBorder(selected.isEmpty ? HMColor.hairline : HMColor.accent.opacity(0.25), lineWidth: 0.8))
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .disabled(selected.isEmpty)
            .accessibilityLabel("添加已选模型")
        }
        .padding(.horizontal, 10)
        .padding(.top, 2)
        .padding(.bottom, 4)
        .background {
            HMHeaderBarBackdrop(fill: HMColor.canvas, hairlineOnBottom: true)
                .ignoresSafeArea(edges: .top)
        }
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
            .safeAreaInset(edge: .top, spacing: 0) { fetchHeader }
            .toolbar(.hidden, for: .navigationBar)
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
        .safeAreaInset(edge: .top, spacing: 0) { modelConfigHeader }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var modelConfigHeader: some View {
        HStack(spacing: 8) {
            Button {
                HMHaptics.tap()
                dismiss()
            } label: {
                Text("取消")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .frame(width: 60, height: 34)
                    .background(HMColor.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("取消模型设置")

            Spacer(minLength: 4)
            Text("模型设置")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 4)

            Button {
                saveEditedModel()
            } label: {
                Text("保存")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HMColor.accent)
                    .frame(width: 60, height: 34)
                    .background(HMColor.accentSoft, in: Capsule())
                    .overlay(Capsule().strokeBorder(HMColor.accent.opacity(0.25), lineWidth: 0.8))
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("保存模型设置")
        }
        .padding(.horizontal, 10)
        .padding(.top, 2)
        .padding(.bottom, 4)
        .background {
            HMHeaderBarBackdrop(fill: HMColor.canvas, hairlineOnBottom: true)
                .ignoresSafeArea(edges: .top)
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
