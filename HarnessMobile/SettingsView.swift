import SwiftUI

/// 设置 Tab：模型提供商管理与诊断日志。不再有启动强制填 Key 页。
struct SettingsView: View {
    @ObservedObject var chat: ChatStore
    @State private var showProviders = false
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("模型") {
                    Button {
                        showProviders = true
                    } label: {
                        Label("模型提供商与模型能力", systemImage: "cpu")
                    }
                    if chat.models.isEmpty {
                        Text("尚未配置可用模型。聊天页点击「选择模型」也可进入配置。")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        ForEach(chat.models) { model in
                            Text("\(model.providerName) · \(model.name)")
                                .font(.footnote)
                        }
                    }
                }
                Section("诊断") {
                    Button("复制运行日志") {
                        Diagnostics.copyToPasteboard()
                        notice = "运行日志已复制到剪贴板，可直接粘贴发出。"
                    }
                    if let notice {
                        Text(notice).font(.footnote).foregroundStyle(.green)
                    }
                    Text("包含 node-host 状态与最近 64KB 的 engine.log（已脱敏 token），可能含工作区路径和提示词片段，请只发给可信的人。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Text("API Key 与模型提供商配置通过官方 credentials/settings 接口保存在本机 DSH 目录；Base URL 与模型能力在提供商页面编辑。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showProviders) { ProvidersView(store: chat) }
        }
    }
}
