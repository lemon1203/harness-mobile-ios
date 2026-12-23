import SwiftUI

/// 新建工作区：在 App 沙盒里建独立文件夹，再通过官方 workspace/create + workspace/rename 注册。
struct AddWorkspaceView: View {
    @ObservedObject var chat: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var busy = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("工作区名称") {
                    TextField("例如：项目资料 / 写作 / 代码", text: $name)
                    if let errorText { Text(errorText).font(.footnote).foregroundStyle(.red) }
                }
                Section {
                    Text("工作区文件夹会创建在 App 自己的数据目录中，并注册到官方 DSH workspace。每个工作区可单独新建会话，会话按工作区在侧边栏分组。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("新建工作区")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(busy ? "创建中…" : "创建") {
                        busy = true; errorText = nil
                        Task {
                            defer { busy = false }
                            do {
                                _ = try await chat.createWorkspace(title: name)
                                dismiss()
                            } catch { errorText = error.localizedDescription }
                        }
                    }
                    .disabled(busy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
