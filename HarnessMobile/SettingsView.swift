import SwiftUI

/// 首次启动、Keychain 里还没有 API Key 时显示。
struct SetupView: View {
    let onSaved: () -> Void
    @State private var apiKey = ""
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "key.fill")
                .font(.system(size: 40))
                .foregroundStyle(.tint)
            Text("配置 API Key")
                .font(.title.bold())
            Text("Harness Mobile 在本机运行 DSH 引擎，模型请求发往 \(EngineConfig.baseURL)，模型为 \(EngineConfig.model)。Key 只保存在本机 Keychain，不写入仓库或日志。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            SecureField("粘贴 agent2api 的 API Key", text: $apiKey)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textContentType(.password)
            if let errorText {
                Text(errorText)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            Button {
                save()
            } label: {
                Text("保存并启动引擎")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func save() {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        do {
            try KeychainStore.saveAPIKey(key)
            apiKey = ""
            errorText = nil
            onSaved()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

/// 设置页：查看固定网关 / 模型，替换或清除 API Key。
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var chat: ChatStore
    @State private var newKey = ""
    @State private var hasSavedKey: Bool = KeychainStore.readAPIKey() != nil
    @State private var notice: String?
    @State private var errorText: String?

    private var trimmedKey: String {
        newKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("模型服务") {
                    LabeledContent("Base URL") {
                        Text(EngineConfig.baseURL)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                    }
                    LabeledContent("模型", value: EngineConfig.model)
                }
                Section("API Key") {
                    SecureField(hasSavedKey ? "已保存；输入新的 Key 可替换" : "粘贴 API Key", text: $newKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.password)
                    if let notice {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(.green)
                    }
                    if let errorText {
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    Button("保存 API Key") {
                        saveKey()
                    }
                    .disabled(trimmedKey.isEmpty)
                    if hasSavedKey {
                        Button("清除已保存的 Key", role: .destructive) {
                            clearKey()
                        }
                    }
                }
                Section("诊断") {
                    Button("复制运行日志") {
                        Diagnostics.copyToPasteboard()
                        notice = "运行日志已复制到剪贴板，可直接粘贴发出。"
                        errorText = nil
                    }
                    Text("包含 node-host 状态与最近 64KB 的 engine.log（已脱敏 token），可能含工作区路径和提示词片段，请只发给可信的人。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Text("Key 只存在本机 Keychain，并在 App 启动时通过环境变量交给本机 Node 进程。修改 Key 后需要退出并重新打开 App 才会对已启动的引擎生效。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func saveKey() {
        let key = trimmedKey
        guard !key.isEmpty else { return }
        do {
            try KeychainStore.saveAPIKey(key)
            hasSavedKey = true
            newKey = ""
            errorText = nil
            notice = "已保存到本机 Keychain。退出并重新打开 App 后生效。"
            chat.refreshAPIKeyState()
        } catch {
            errorText = error.localizedDescription
            notice = nil
        }
    }

    private func clearKey() {
        KeychainStore.deleteAPIKey()
        hasSavedKey = false
        newKey = ""
        errorText = nil
        notice = "已清除。退出并重新打开 App 后生效。"
        chat.refreshAPIKeyState()
    }
}
