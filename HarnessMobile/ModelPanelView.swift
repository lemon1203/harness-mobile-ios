import SwiftUI

/// 聊天页底栏的小型悬浮模型面板（不占整页）：
/// 模型行（点开切换供应商/模型）、思考档位滑条（松手才提交）、智能体团队协作开关。
struct ModelPanelView<Store: ConversationStoreProtocol>: View {
    @ObservedObject var store: Store
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showModelList = false
    @State private var previewIndex: Double = 0
    @State private var selectionError: String?

    private var current: ModelChoice? { store.selectedModel }
    private var efforts: [String] { current?.efforts ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let selectionError, !selectionError.isEmpty {
                errorNotice(selectionError)
            }
            if showModelList {
                modelList
            } else {
                menu
            }
        }
        .padding(14)
        .frame(width: 340, alignment: .leading)
        .modifier(HMGlassContainerModifier(cornerRadius: 24))
        .onAppear { syncPreview(current) }
        .onChange(of: store.selectedModel?.id) { _ in syncPreview(current) }
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("模型与推理")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                    .tracking(0.6)
                Spacer(minLength: 6)
                Button {
                    HMHaptics.tap()
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("关闭模型面板")
            }

            Button {
                HMHaptics.tap()
                selectionError = nil
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { showModelList = true }
            } label: {
                HStack(spacing: 11) {
                    HMIconTile(systemName: "cube.fill", tint: HMColor.accent, size: 36, iconSize: 15)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(current?.name ?? "选择模型")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                            .lineLimit(1)
                        Text(current.map { "\($0.providerName) · 点按切换" } ?? "还没有选择模型")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(HMColor.textTertiary)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 10)
                .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(HMScaleButtonStyle())
            .disabled(store.isSending)
            .opacity(store.isSending ? 0.6 : 1)
            .accessibilityLabel("切换模型，当前 \(current?.name ?? "未选择")")

            if let current, !efforts.isEmpty {
                reasoningBox(current)
            }

            if store.capabilities.canManageTeam {
                HStack(spacing: 10) {
                    HMIconTile(systemName: "person.2.fill", tint: HMColor.textSecondary, size: 32, iconSize: 12)
                    Text("智能体团队协作")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(store.teamEnabled ? "已开启" : "关闭")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(store.teamEnabled ? HMColor.accent : HMColor.textTertiary)
                    Toggle("", isOn: Binding(
                        get: { store.teamEnabled },
                        set: { value in
                            HMHaptics.select()
                            Task { await store.setTeamEnabled(value) }
                        }
                    ))
                    .labelsHidden()
                    .tint(HMColor.accent)
                    .disabled(store.isSending || !store.isReady)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(HMColor.fillSoft.opacity(0.6), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
                .opacity(store.isReady ? 1 : 0.6)
            }
        }
    }

    private func errorNotice(_ text: String) -> some View {
        return HStack(alignment: .top, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HMColor.warning)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(HMColor.textPrimary)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func normalizedErrorText() -> String? {
        guard let text = store.errorText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }

    @ViewBuilder
    private func reasoningBox(_ model: ModelChoice) -> some View {
        let index = min(max(Int(previewIndex.rounded()), 0), max(efforts.count - 1, 0))
        let currentEffort = efforts.isEmpty ? "" : efforts[index]
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                Text("推理等级")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                Spacer(minLength: 6)
                Text(currentEffort.uppercased())
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(HMColor.accent)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(HMColor.accentSoft, in: Capsule())
            }
            if efforts.count > 1 {
                // 原生星尘滑条：拖动中只改预览档位（index），松手才调用 onCommit → selectModel。
                // 手势被系统中断时 HMEffortSlider 会自行把预览恢复到已提交档位，不会误提交。
                HMEffortSlider(
                    efforts: efforts,
                    index: $previewIndex,
                    committedIndex: committedEffortIndex(for: model),
                    onCommit: { step in
                        let idx = min(max(step, 0), efforts.count - 1)
                        let effort = efforts[idx]
                        if store.isSending {
                            selectionError = "正在生成，停止后可切换推理等级。"
                            return
                        }
                        HMHaptics.select()
                        selectionError = nil
                        Task { @MainActor in
                            await store.selectModel(model, effort: effort)
                            if store.selectedEffort == effort {
                                selectionError = nil
                            } else if let errorAfter = normalizedErrorText() {
                                selectionError = errorAfter
                            } else {
                                selectionError = "切换推理等级失败，请稍后重试。"
                            }
                        }
                    }
                )
                HStack {
                    Text(efforts.first ?? "")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(HMColor.textTertiary)
                    Spacer()
                    Text(efforts.last ?? "")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(HMColor.textTertiary)
                }
            }
        }
        .padding(12)
        .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
        .accessibilityElement(children: .contain)
    }

    private var modelList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    HMHaptics.tap()
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { showModelList = false }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(HMColor.textPrimary)
                        .frame(width: 30, height: 30)
                        .background(HMColor.fillSoft, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(HMScaleButtonStyle())
                .accessibilityLabel("返回")

                Text("选择模型")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                Spacer(minLength: 6)
                Button {
                    HMHaptics.tap()
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("关闭模型面板")
            }

            if store.models.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("还没有可用模型")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text("请到「设置 → 模型」添加供应商并获取模型。")
                        .font(.system(size: 12))
                        .foregroundStyle(HMColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(groupedModels.indices, id: \.self) { groupIndex in
                            let group = groupedModels[groupIndex]
                            VStack(alignment: .leading, spacing: 6) {
                                Text(group.name)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(HMColor.textTertiary)
                                    .tracking(0.4)
                                    .padding(.leading, 2)
                                VStack(spacing: 6) {
                                    ForEach(group.choices) { choice in
                                        modelRow(choice)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 300)
            }
        }
    }

    private var groupedModels: [(name: String, choices: [ModelChoice])] {
        var order: [String] = []
        var buckets: [String: [ModelChoice]] = [:]
        for choice in store.models {
            if buckets[choice.providerName] == nil {
                order.append(choice.providerName)
                buckets[choice.providerName] = []
            }
            buckets[choice.providerName]?.append(choice)
        }
        return order.map { (name: $0, choices: buckets[$0] ?? []) }
    }

    @ViewBuilder
    private func modelRow(_ choice: ModelChoice) -> some View {
        let selected = current?.id == choice.id
        Button {
            HMHaptics.select()
            selectionError = nil
            let errorBefore = normalizedErrorText()
            Task { @MainActor in
                await store.selectModel(choice, effort: choice.defaultEffort)
                let errorAfter = normalizedErrorText()
                if let errorAfter, errorAfter != errorBefore {
                    selectionError = errorAfter
                    return
                }
                guard store.selectedModel?.id == choice.id else {
                    selectionError = errorAfter ?? "切换模型失败，请稍后重试。"
                    return
                }
                syncPreview(store.selectedModel ?? choice)
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { showModelList = false }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "cube.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(selected ? HMColor.accent : HMColor.textSecondary)
                    .frame(width: 28, height: 28)
                    .background(selected ? HMColor.accentSoft : HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(choice.name)
                        .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    if !choice.efforts.isEmpty {
                        Text("推理档位 " + choice.efforts.joined(separator: " / "))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(HMColor.textTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9.5, weight: .heavy))
                        .foregroundStyle(HMColor.accent)
                        .frame(width: 20, height: 20)
                        .background(HMColor.accentSoft, in: Circle())
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .background(selected ? HMColor.accentSurface : HMColor.fillSoft.opacity(0.55), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(selected ? HMColor.accent.opacity(0.28) : Color.clear, lineWidth: 0.9)
            )
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(store.isSending)
        .accessibilityLabel("\(choice.name)，\(choice.providerName)\(selected ? "，当前已选" : "")")
    }

    private func syncPreview(_ choice: ModelChoice?) {
        guard let choice else { previewIndex = 0; return }
        let selected = store.selectedEffort ?? choice.defaultEffort ?? ""
        previewIndex = Double(choice.efforts.firstIndex(of: selected) ?? 0)
    }

    /// 已提交/已应用的档位索引（手势中断时滑条回退到这里；不在 efforts 中时回退到 0，与现有逻辑一致）。
    private func committedEffortIndex(for model: ModelChoice) -> Int {
        guard !model.efforts.isEmpty else { return 0 }
        let selected = store.selectedEffort ?? model.defaultEffort ?? ""
        return min(max(model.efforts.firstIndex(of: selected) ?? 0, 0), model.efforts.count - 1)
    }
}
