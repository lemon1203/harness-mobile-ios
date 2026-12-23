import SwiftUI

/// 新建工作区：在 App 沙盒里建独立文件夹，再通过官方 workspace/create + workspace/rename 注册。
struct AddWorkspaceView: View {
    @ObservedObject var chat: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var busy = false
    @State private var errorText: String?

    private var canCreate: Bool {
        !busy && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ZStack {
                HMBackdrop()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(alignment: .top, spacing: 12) {
                            HMIconTile(systemName: "folder.badge.plus", tint: HMColor.accent, size: 46, iconSize: 19)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("创建工作区")
                                    .font(.system(size: 20, weight: .bold))
                                    .foregroundStyle(HMColor.textPrimary)
                                Text("为不同项目或主题建立独立的会话分组")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(HMColor.textSecondary)
                            }
                            .padding(.top, 2)
                            Spacer(minLength: 0)
                        }
                        .padding(.top, 6)

                        VStack(alignment: .leading, spacing: 8) {
                            HMSectionLabel(title: "工作区名称")
                            HStack(spacing: 9) {
                                Image(systemName: "folder")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(HMColor.textTertiary)
                                TextField("例如：项目资料 / 写作 / 代码", text: $name)
                                    .font(.system(size: 15))
                                    .foregroundStyle(HMColor.textPrimary)
                                    .tint(HMColor.accent)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .submitLabel(.done)
                                    .onSubmit { create() }
                                    .disabled(busy)
                            }
                            .padding(.horizontal, 13)
                            .frame(height: 50)
                            .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 15, style: .continuous)
                                    .strokeBorder(name.isEmpty ? HMColor.hairline : HMColor.accent.opacity(0.35), lineWidth: 1)
                            )

                            if let errorText {
                                HMNotice(text: errorText, tone: .error)
                                    .padding(.top, 2)
                            }
                        }

                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(HMColor.textTertiary)
                                .padding(.top, 1)
                            Text("工作区文件夹会创建在 App 自己的数据目录中，并注册到官方 DSH workspace。每个工作区可单独新建会话，会话按工作区在侧边栏分组。")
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
            }
            .navigationTitle("新建工作区")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbarBackground(HMColor.canvas, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(busy ? "创建中…" : "创建") { create() }
                        .fontWeight(.semibold)
                        .disabled(!canCreate)
                }
            }
        }
        .tint(HMColor.accent)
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
