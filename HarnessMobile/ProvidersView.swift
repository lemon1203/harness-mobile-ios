import SwiftUI

struct ProvidersView: View {
    @ObservedObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var providerID = ""
    @State private var displayName = ""
    @State private var api = "openai-completions"
    @State private var baseURL = ""
    @State private var apiKey = ""
    @State private var modelIDs = ""
    @State private var includeImages = false
    @State private var reasoningLevels = ""
    @State private var message: String?
    @State private var errorText: String?
    @State private var saving = false
    @State private var availableModels: [String] = []
    @State private var fetching = false
    @State private var fetchMessage: String?

    private let protocols = ["openai-completions", "anthropic-messages", "openai-responses", "google-generative-ai"]

    var body: some View {
        NavigationStack {
            Form {
                Section("添加 / 更新模型提供商") {
                    TextField("提供商 ID（如 agent2api）", text: $providerID).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("显示名（可选）", text: $displayName)
                    Picker("协议", selection: $api) {
                        ForEach(protocols, id: \.self) { Text($0).tag($0) }
                    }
                    TextField("Base URL（如 https://.../v1）", text: $baseURL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("API Key（通过官方 credentials 保存）", text: $apiKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("模型 ID（多个用逗号分隔）", text: $modelIDs).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button(fetching ? "获取中…" : "从 /models 获取模型列表") { fetchModels() }
                        .disabled(fetching || baseURL.trimmingCharacters(in: .whitespaces).isEmpty)
                    if let fetchMessage { Text(fetchMessage).font(.footnote).foregroundStyle(.secondary) }
                    ForEach(availableModels, id: \.self) { id in
                        Button {
                            var ids = modelIDs.split(whereSeparator: { ",，\n".contains($0) }).map { String($0).trimmingCharacters(in: .whitespaces) }
                            if !ids.contains(id) { ids.append(id); modelIDs = ids.joined(separator: ", ") }
                        } label: {
                            Label(id, systemImage: modelIDs.contains(id) ? "checkmark.circle.fill" : "plus.circle")
                        }
                    }
                    Toggle("支持图片输入（input: text,image）", isOn: $includeImages)
                    TextField("推理档位（逗号分隔，如 low,medium,high；留空=不支持推理）", text: $reasoningLevels).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if let message { Text(message).font(.footnote).foregroundStyle(.green) }
                    if let errorText { Text(errorText).font(.footnote).foregroundStyle(.red) }
                    Button(saving ? "保存中…" : "保存到官方设置") { save() }
                        .disabled(saving || providerID.trimmingCharacters(in: .whitespaces).isEmpty || modelIDs.trimmingCharacters(in: .whitespaces).isEmpty || baseURL.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Section {
                    Text("保存调用官方 credentials/set（额外自定义 provider 的 Key 环境引用）与 settings/update(llm-pi-ai)，随后重新读取 models/catalog 并更新聊天模型菜单。当前启动时自动写入的 agent2api 走的是环境变量。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("已配置提供商") {
                    ForEach(store.models.map { $0.providerName }, id: \.self) { name in
                        Text(name)
                    }
                }
            }
            .navigationTitle("模型提供商")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("返回") { dismiss() } } }
        }
    }

    private func save() {
        saving = true; message = nil; errorText = nil
        let ids = modelIDs.split(whereSeparator: { ",，\n".contains($0) }).map { String($0).trimmingCharacters(in: .whitespaces) }
        let levels = reasoningLevels.split(whereSeparator: { ",，\n".contains($0) }).map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        Task {
            defer { saving = false }
            do {
                try await store.saveProvider(id: providerID, displayName: displayName, api: api, baseURL: baseURL, apiKey: apiKey, modelIDs: ids, includeImages: includeImages, reasoningLevels: levels)
                message = "已保存；模型目录已刷新。"
                apiKey = ""
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    private func fetchModels() {
        fetching = true; fetchMessage = nil; availableModels = []
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/models") else {
            fetching = false; fetchMessage = "Base URL 无效"; return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        if !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        Task {
            defer { fetching = false }
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw WebEngineError(message: "获取失败：HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
                }
                let object = try JSONSerialization.jsonObject(with: data) as? JSONObject ?? [:]
                var rawList: [JSONObject] = []
                if let dataList = object["data"] as? [JSONObject] { rawList = dataList }
                else if let modelList = object["models"] as? [JSONObject] { rawList = modelList }
                let list = rawList.compactMap { $0["id"] as? String }
                availableModels = list
                fetchMessage = list.isEmpty ? "网关没有返回模型 id" : "获取到 \(list.count) 个模型，点选加入下方模型 ID。"
            } catch {
                fetchMessage = error.localizedDescription
            }
        }
    }
}
