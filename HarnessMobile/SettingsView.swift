import SwiftUI

/// 设置 Tab：模型入口（供应商 → 模型列表 → 单模型能力）与诊断日志。没有启动强制填 Key 页。
struct SettingsView: View {
    @ObservedObject var chat: ChatStore
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        ProvidersView(chat: chat, embedded: true)
                    } label: {
                        HStack {
                            Label("模型", systemImage: "cpu")
                            Spacer()
                            Text(chat.models.isEmpty ? "未配置" : "\(chat.models.count) 个模型")
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("模型")
                } footer: {
                    Text("进入后显示已添加的模型供应商；点开供应商管理模型列表，再点单个模型设置文本/图片输入和思考档位。")
                }

                Section("诊断") {
                    Button("复制运行日志") {
                        Diagnostics.copyToPasteboard()
                        notice = "运行日志已复制到剪贴板，可直接粘贴发出。"
                    }
                    if let notice { Text(notice).font(.footnote).foregroundStyle(.green) }
                    Text("包含 node-host 状态与最近 64KB 的 engine.log（已脱敏 token），可能含工作区路径和提示词片段，请只发给可信的人。")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Section {
                    Text("API Key 通过官方 credentials/set 保存在本机；模型与能力配置写入官方 llm-pi-ai 设置并刷新 models/catalog。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
