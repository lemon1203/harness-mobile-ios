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

    var body: some View {
        NavigationStack {
            SettingsDetailScaffold(title: "DeepSeek 官方") {
                VStack(alignment: .leading, spacing: HMSettingsTokens.sectionSpacing) {
                    heroGroup
                    keyGroup
                    if let errorText {
                        HMNotice(text: errorText, tone: .error)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    HMSheetCloseButton(accessibilityLabel: "取消") {
                        dismiss()
                    }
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

    // MARK: - 分区

    private var heroGroup: some View {
        HMSettingsGroup(footer: "DeepSeek 官方是 DSH 内置的提供商，只需填写 DeepSeek API Key；模型由官方目录随 Key 自动列出，无需填写 Base URL 或手动勾选模型。") {
            HStack(spacing: 14) {
                HMSettingsIconTile(symbol: "sparkles",
                                   color: HMIconPalette.deepseek,
                                   size: 34,
                                   iconSize: 16,
                                   cornerRadius: 9)
                VStack(alignment: .leading, spacing: 3) {
                    Text("DeepSeek 官方")
                        .font(.system(size: 17.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text("\(OfficialDeepSeekProvider.displayName) · 官方内置 Messages provider")
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, HMSettingsTokens.horizontalPadding)
            .padding(.vertical, 14)
        }
    }

    private var keyGroup: some View {
        HMSettingsGroup(
            header: "官方 API Key",
            footer: "已保存时会自动填入并默认遮挡，可点眼睛临时查看。保存时写入 DSH 官方凭据（\(OfficialDeepSeekProvider.keyRef)），并记住在 Keychain。"
        ) {
            HMSettingControlBlock(title: "DeepSeek API Key") {
                keyFieldRow
            }
        }
    }

    private var keyFieldRow: some View {
        HStack(spacing: 8) {
            Group {
                if revealKey {
                    HMSettingsTextField(placeholder: "DeepSeek API Key", text: $apiKey)
                } else {
                    HMSettingsSecureField(placeholder: "DeepSeek API Key", text: $apiKey)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .textContentType(.password)
            .disabled(saving)
            if !apiKey.isEmpty {
                Button {
                    revealKey.toggle()
                    HMHaptics.tap()
                } label: {
                    Image(systemName: revealKey ? "eye.slash" : "eye")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(revealKey ? "隐藏 API Key" : "显示 API Key")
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
