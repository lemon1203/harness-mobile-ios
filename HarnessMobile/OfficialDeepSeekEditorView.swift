import SwiftUI

// MARK: - DSH 官方内置 DeepSeek（只填官方 API Key）

internal struct OfficialDeepSeekEditorView: View {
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
