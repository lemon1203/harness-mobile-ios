import SwiftUI

struct SessionTagEditorTarget: Identifiable, Equatable {
    let id = UUID()
    let sessionID: String
    let title: String
    let scope: String
}

/// 本地会话标签编辑 sheet：原生 NavStack + 输入 + 说明 + 校验错误 + 取消/保存。
struct SessionTagEditorSheet: View {
    let target: SessionTagEditorTarget
    let onSave: ([String]) -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var input: String
    @State private var saveError: String? = nil
    @FocusState private var inputFocused: Bool

    init(target: SessionTagEditorTarget,
         initialTags: [String],
         onSave: @escaping ([String]) -> Bool) {
        self.target = target
        self.onSave = onSave
        _input = State(initialValue: initialTags.joined(separator: ", "))
    }

    private var parsedTags: [String] {
        SessionTagRules.parse(input)
    }

    private var exceedsLimit: Bool {
        parsedTags.count > SessionTagRules.maxCount
    }

    private var displayTitle: String {
        let trimmed = target.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名会话" : trimmed
    }

    private var validationMessage: String? {
        if exceedsLimit {
            return "最多只能保存 \(SessionTagRules.maxCount) 个标签，当前输入了 \(parsedTags.count) 个；请删减后再保存。"
        }
        return saveError
    }

    private var scopeHelpText: String {
        if target.scope == SessionLocalScope.local {
            return "标签仅保存在本机，不会发送到服务器；根页会话行不显示标签。可在搜索框输入普通词匹配，或输入 #标签 精确筛选（多个 #标签 需同时满足）。"
        }
        return "标签仅保存在本机此电脑档案下，不会写入远程电脑或服务器。可在搜索框输入普通词匹配，或输入 #标签 精确筛选（多个 #标签 需同时满足）。"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("为「\(displayTitle)」设置本地标签")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    VStack(alignment: .leading, spacing: 8) {
                        HMSectionLabel(title: "标签")
                        HStack(spacing: 9) {
                            Image(systemName: "tag")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(HMColor.textTertiary)
                            TextField("例如：工作, 设计 #待跟进", text: $input)
                                .font(.system(size: 15))
                                .foregroundStyle(HMColor.textPrimary)
                                .tint(HMColor.accent)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.done)
                                .focused($inputFocused)
                                .onSubmit { save() }
                        }
                        .padding(.horizontal, 13)
                        .frame(height: 50)
                        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))

                        HStack(alignment: .top, spacing: 8) {
                            Text("用逗号或空格分隔，最多 \(SessionTagRules.maxCount) 个；留空保存会清除该会话的标签。")
                                .font(.system(size: 12.5))
                                .foregroundStyle(HMColor.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 6)
                            Text("\(parsedTags.count)/\(SessionTagRules.maxCount)")
                                .font(.system(size: 12.5, weight: exceedsLimit ? .semibold : .regular).monospacedDigit())
                                .foregroundStyle(exceedsLimit ? HMColor.warning : HMColor.textTertiary)
                        }

                        if let message = validationMessage {
                            HMNotice(text: message, tone: .error, icon: "exclamationmark.triangle.fill")
                        }
                    }

                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(HMColor.textTertiary)
                            .padding(.top, 1)
                        Text(scopeHelpText)
                            .font(.system(size: 12.5))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(13)
                    .hmCard(radius: 16, fill: HMColor.surface, shadow: false)
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 24)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("会话标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        HMHaptics.tap()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        save()
                    }
                    .fontWeight(.semibold)
                    .disabled(exceedsLimit)
                }
            }
        }
        .tint(HMColor.accent)
        .hmSolidSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onChange(of: input) { _, _ in
            if saveError != nil { saveError = nil }
        }
        .onAppear {
            inputFocused = true
        }
    }

    private func save() {
        let tags = parsedTags
        guard tags.count <= SessionTagRules.maxCount else {
            HMHaptics.warning()
            return
        }
        guard onSave(tags) else {
            HMHaptics.error()
            saveError = "标签保存失败，请检查数量（最多 \(SessionTagRules.maxCount) 个）后重试。"
            return
        }
        HMHaptics.success()
        dismiss()
    }
}
