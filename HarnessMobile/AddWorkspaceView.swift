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
                HMSheetSurface()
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
            .safeAreaInset(edge: .top, spacing: 0) { customHeader }
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(HMColor.accent)
        .hmSolidSheet()
    }

    private var customHeader: some View {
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
            .accessibilityLabel("取消新建工作区")

            Spacer(minLength: 4)
            Text("新建工作区")
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 4)

            Button {
                create()
            } label: {
                Text(busy ? "创建中…" : "创建")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(canCreate ? HMColor.accent : HMColor.textTertiary)
                    .frame(width: 64, height: 34)
                    .background(canCreate ? HMColor.accentSoft : HMColor.fillSoft, in: Capsule())
                    .overlay(Capsule().strokeBorder(canCreate ? HMColor.accent.opacity(0.25) : HMColor.hairline, lineWidth: 0.8))
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .disabled(!canCreate)
            .accessibilityLabel(busy ? "正在创建" : "创建工作区")
        }
        .padding(.horizontal, 10)
        .padding(.top, 2)
        .padding(.bottom, 4)
        .background {
            HMHeaderBarBackdrop(fill: HMColor.canvas, hairlineOnBottom: true)
                .ignoresSafeArea(edges: .top)
        }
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
