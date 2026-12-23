import SwiftUI

/// 聊天页底栏的小型悬浮模型面板（不占整页）：
/// 模型行（点开切换供应商/模型）、思考档位滑条（松手才提交）、智能体团队协作开关。
struct ModelPanelView: View {
    @ObservedObject var store: ChatStore
    let onClose: () -> Void
    @State private var showModelList = false
    @State private var previewIndex: Double = 0

    private var current: ModelChoice? { store.selectedModel }
    private var efforts: [String] { current?.efforts ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showModelList {
                modelList
            } else {
                menu
            }
        }
        .padding(14)
        .frame(width: 340, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.18), radius: 18, y: 6)
        .onAppear { syncPreview(current) }
        .onChange(of: store.selectedModel?.id) { _ in syncPreview(current) }
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                showModelList = true
            } label: {
                HStack(spacing: 8) {
                    Text("模型").font(.headline)
                    Spacer(minLength: 8)
                    Text(current.map { "\($0.providerName) · \($0.name)" } ?? "选择模型")
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(store.isSending)

            if let current, !efforts.isEmpty {
                reasoningBox(current)
            }

            HStack(spacing: 8) {
                Text("智能体团队协作").font(.subheadline.weight(.medium))
                Spacer()
                Text(store.teamEnabled ? "开启" : "关闭").font(.footnote).foregroundStyle(.secondary)
                Toggle("", isOn: Binding(
                    get: { store.teamEnabled },
                    set: { value in Task { await store.setTeamEnabled(value) } }
                ))
                .labelsHidden()
                .disabled(store.isSending || !store.isReady)
            }
        }
    }

    @ViewBuilder
    private func reasoningBox(_ model: ModelChoice) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("推理等级").font(.subheadline.weight(.medium))
                Spacer()
                Text(efforts[min(max(Int(previewIndex.rounded()), 0), efforts.count - 1)])
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tint)
            }
            if efforts.count > 1 {
                Slider(
                    value: Binding(get: { previewIndex }, set: { previewIndex = $0.rounded() }),
                    in: 0...Double(efforts.count - 1),
                    step: 1
                ) { editing in
                    if !editing {
                        let index = min(max(Int(previewIndex.rounded()), 0), efforts.count - 1)
                        let effort = efforts[index]
                        Task { await store.selectModel(model, effort: effort) }
                    }
                }
                .tint(.accentColor)
                HStack {
                    Text(efforts.first ?? "").font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    Text(efforts.last ?? "").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.accentColor.opacity(0.18)))
    }

    private var modelList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button { showModelList = false } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("返回")
                Text("选择模型").font(.headline)
                Spacer()
                Button("完成") { onClose() }.font(.footnote)
            }
            if store.models.isEmpty {
                Text("还没有可用模型。\n请到「设置 → 模型」添加供应商并获取模型。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.vertical, 18)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(store.models) { choice in
                            Button {
                                Task {
                                    await store.selectModel(choice, effort: choice.defaultEffort)
                                    syncPreview(store.selectedModel ?? choice)
                                    showModelList = false
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(choice.name).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                                        Text(choice.providerName).font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 4)
                                    if current?.id == choice.id {
                                        Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.tint)
                                    }
                                }
                                .padding(.horizontal, 8).padding(.vertical, 7)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(store.isSending)
                        }
                    }
                }
                .frame(maxHeight: 300)
            }
        }
    }

    private func syncPreview(_ choice: ModelChoice?) {
        guard let choice else { previewIndex = 0; return }
        let selected = store.selectedEffort ?? choice.defaultEffort ?? ""
        previewIndex = Double(choice.efforts.firstIndex(of: selected) ?? 0)
    }
}
