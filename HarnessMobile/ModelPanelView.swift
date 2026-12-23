import SwiftUI

/// 底栏模型面板：模型行、推理等级列表 + 离散滑条。
/// 交互参考 dsh-codex-effort-slider：拖动只预览，松手才提交。
struct ModelPanelView: View {
    @ObservedObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var showProviders = false
    @State private var previewIndex: Double = 0

    private var current: ModelChoice? { store.selectedModel }
    private var efforts: [String] { current?.efforts ?? [] }

    var body: some View {
        NavigationStack {
            Form {
                Section("模型") {
                    if store.models.isEmpty {
                        Text("尚未配置可用模型").foregroundStyle(.secondary)
                    }
                    ForEach(store.models) { choice in
                        Button {
                            Task {
                                await store.selectModel(choice, effort: choice.defaultEffort)
                                let idx = choice.efforts.firstIndex(of: store.selectedEffort ?? "") ?? 0
                                previewIndex = Double(idx)
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(choice.name).foregroundStyle(.primary)
                                    Text(choice.providerName).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if current?.id == choice.id {
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                }
                            }
                        }
                        .disabled(store.isSending)
                    }
                }

                if let current, !efforts.isEmpty {
                    Section("推理等级") {
                        if efforts.count > 1 {
                            VStack(spacing: 8) {
                                HStack {
                                    Text(efforts[0])
                                    Spacer()
                                    Text(efforts[min(max(Int(previewIndex.rounded()), 0), efforts.count - 1)])
                                        .font(.footnote.monospaced()).foregroundStyle(.secondary)
                                    Spacer()
                                    Text(efforts[efforts.count - 1])
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                Slider(
                                    value: Binding(
                                        get: { previewIndex },
                                        set: { previewIndex = $0.rounded() }
                                    ),
                                    in: 0...Double(efforts.count - 1),
                                    step: 1
                                ) { editing in
                                    if !editing {
                                        let index = min(max(Int(previewIndex.rounded()), 0), efforts.count - 1)
                                        let effort = efforts[index]
                                        Task { await store.selectModel(current, effort: effort) }
                                    }
                                }
                            }
                        }
                        ForEach(efforts, id: \.self) { effort in
                            Button {
                                Task { await store.selectModel(current, effort: effort) }
                            } label: {
                                HStack {
                                    Text(effort)
                                    Spacer()
                                    if store.selectedEffort == effort {
                                        Image(systemName: "checkmark").foregroundStyle(.tint)
                                    }
                                }
                            }
                        }
                    }
                    .onAppear {
                        let idx = efforts.firstIndex(of: store.selectedEffort ?? "") ?? 0
                        previewIndex = Double(idx)
                    }
                }

                Section {
                    Toggle("智能体团队协作", isOn: Binding(
                        get: { store.teamEnabled },
                        set: { value in Task { await store.setTeamEnabled(value) } }
                    ))
                    .disabled(store.isSending || !store.isReady)
                } footer: {
                    Text("通过官方 agentTeams/setEnabled 切换当前会话的团队协作模式。")
                }

                Section {
                    Button("管理模型与提供商") { showProviders = true }
                    if let current, !current.efforts.isEmpty {
                        Text("当前模型档位：\(store.selectedEffort ?? current.defaultEffort ?? "默认")")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } }
            }
            .sheet(isPresented: $showProviders) {
                ProvidersView(store: store)
            }
        }
    }
}
