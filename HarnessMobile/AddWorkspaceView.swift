import SwiftUI

/// 新建工作区：在 App 沙盒里建独立文件夹，再通过官方 workspace/create + workspace/rename 注册。
struct AddWorkspaceView<Store: ConversationStoreProtocol>: View {
    @ObservedObject var chat: Store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var busy = false
    @State private var errorText: String?

    private var canCreate: Bool {
        !busy && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: HMSheetMetrics.sectionSpacing) {
                    Text("为不同项目或主题建立独立的会话分组")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("工作区名称")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .padding(.horizontal, 4)
                            .accessibilityAddTraits(.isHeader)
                        HMSettingsTextField(placeholder: "例如：项目资料 / 写作 / 代码", text: $name)
                            .foregroundStyle(HMColor.textPrimary)
                            .tint(HMColor.accent)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit { create() }
                            .disabled(busy)
                            .accessibilityLabel("工作区名称")

                        if let errorText {
                            HMNotice(text: errorText, tone: .error)
                                .padding(.top, 2)
                        }
                    }

                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(HMColor.textTertiary)
                            .padding(.top, 1)
                        Text("工作区文件夹会创建在 App 自己的数据目录中，并注册到官方 DSH workspace。每个工作区可单独新建会话，会话按工作区在侧边栏分组。")
                            .font(.system(size: 14))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                    .hmCard(radius: HMMetrics.radiusM, fill: HMColor.surface, shadow: false)
                }
                .padding(.horizontal, HMSheetMetrics.pageHorizontalPadding)
                .padding(.top, HMSheetMetrics.pageTopPadding)
                .padding(.bottom, HMSheetMetrics.pageBottomPadding)
                .frame(maxWidth: HMSheetMetrics.maxWidth)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("新建工作区")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HMSheetCloseButton(accessibilityLabel: "取消新建工作区") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        create()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .disabled(!(canCreate))
                    .accessibilityLabel(busy ? "正在创建" : "创建工作区")
                }
            }
        }
        .tint(HMColor.accent)
        .hmSolidSheet()
    }

    private func create() {
        guard canCreate else { return }
        HMHaptics.tap()
        busy = true
        errorText = nil
        Task {
            defer { busy = false }
            do {
                _ = try await chat.createWorkspace(title: name)
                HMHaptics.success()
                dismiss()
            } catch {
                HMHaptics.error()
                errorText = error.localizedDescription
            }
        }
    }
}
