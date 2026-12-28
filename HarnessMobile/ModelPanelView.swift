import SwiftUI

/// 原生底部 Sheet 中的模型与推理面板：模型行（点开切换供应商/模型）、思考档位滑条（松手才提交）、
/// 智能体团队协作开关。与 `HMSessionInfoSheet` / `PermissionPickerSheet` 共用原生 sheet 表面、
/// 宽度/内边距、自适应 detent 与行胶囊规格（无标题栏 / X / 第二层玻璃背景）。
struct ModelPanelView<Store: ConversationStoreProtocol>: View {
    @ObservedObject var store: Store
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showModelList = false
    @State private var previewIndex: Double = 0
    @State private var selectionError: String?
    @State private var contentHeight: CGFloat = 360

    private var current: ModelChoice? { store.selectedModel }
    private var efforts: [String] { current?.efforts ?? [] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let selectionError, !selectionError.isEmpty {
                    HMNotice(text: selectionError, tone: .error, icon: "exclamationmark.triangle.fill")
                }
                if showModelList {
                    modelList
                } else {
                    menu
                }
            }
            .padding(.horizontal, HMSheetMetrics.horizontalPadding)
            .padding(.top, HMSheetMetrics.topPadding)
            .padding(.bottom, HMSheetMetrics.bottomPadding)
            .frame(maxWidth: HMSheetMetrics.maxWidth)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .scrollContentBackground(.hidden)
        .presentationDetents([.height(contentHeight), .large])
        .presentationDragIndicator(.visible)
        .onAppear { syncPreview(current) }
        .onChange(of: store.selectedModel?.id) { _ in syncPreview(current) }
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                HMHaptics.tap()
                selectionError = nil
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { showModelList = true }
            } label: {
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                    : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    HStack(spacing: 10) {
                        Image(systemName: "cube.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(HMColor.accent)
                            .frame(width: 22, height: 22)
                            .accessibilityHidden(true)
                        Text(current?.name ?? "选择模型")
                            .foregroundStyle(HMColor.textPrimary)
                            .layoutPriority(1)
                    }
                    if !dynamicTypeSize.isAccessibilitySize {
                        Spacer(minLength: 8)
                    }
                    HStack(spacing: 7) {
                        if let provider = current?.providerName, !provider.isEmpty {
                            Text(provider)
                                .font(.footnote)
                                .foregroundStyle(HMColor.textSecondary)
                                .lineLimit(1)
                        }
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(HMColor.textTertiary)
                            .accessibilityHidden(true)
                    }
                }
                .font(.callout)
                .frame(maxWidth: .infinity, minHeight: HMSheetMetrics.rowMinHeight, alignment: .leading)
                .padding(.horizontal, HMSheetMetrics.rowHorizontalPadding)
                .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 10 : 0)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(store.isSending)
            .opacity(store.isSending ? 0.6 : 1)
            .background(HMSheetRowFill(), in: RoundedRectangle(cornerRadius: HMSheetMetrics.rowCornerRadius, style: .continuous))
            .accessibilityLabel("切换模型，当前 \(current?.name ?? "未选择")")
            .accessibilityHint(store.isSending ? "正在生成，停止后可切换模型" : "打开模型列表")

            if let current, !efforts.isEmpty {
                reasoningBox(current)
            }

            if store.capabilities.canManageTeam {
                HStack(spacing: 10) {
                    Image(systemName: "person.2.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(HMColor.textSecondary)
                        .frame(width: 22, height: 22)
                        .accessibilityHidden(true)
                    Text("智能体团队协作")
                        .foregroundStyle(HMColor.textPrimary)
                        .layoutPriority(1)
                    Spacer(minLength: 4)
                    Text(store.teamEnabled ? "已开启" : "关闭")
                        .font(.footnote.weight(.semibold))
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
                .font(.callout)
                .frame(maxWidth: .infinity, minHeight: HMSheetMetrics.rowMinHeight, alignment: .leading)
                .padding(.horizontal, HMSheetMetrics.rowHorizontalPadding)
                .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 10 : 0)
                .background(HMSheetRowFill(), in: RoundedRectangle(cornerRadius: HMSheetMetrics.rowCornerRadius, style: .continuous))
                .opacity(store.isReady ? 1 : 0.6)
            }
        }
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
            HStack(spacing: 10) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                    .frame(width: 22, height: 22)
                    .accessibilityHidden(true)
                Text("推理等级")
                    .foregroundStyle(HMColor.textPrimary)
                    .layoutPriority(1)
                Spacer(minLength: 6)
                Text(currentEffort.uppercased())
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(HMColor.accent)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(HMColor.accentSoft, in: Capsule())
            }
            .font(.callout)
            if efforts.count > 1 {
                // 原生滑条：拖动中只改预览档位（index），松手才调用 onCommit → selectModel。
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
                        .font(.footnote)
                        .foregroundStyle(HMColor.textTertiary)
                    Spacer()
                    Text(efforts.last ?? "")
                        .font(.footnote)
                        .foregroundStyle(HMColor.textTertiary)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: HMSheetMetrics.rowMinHeight, alignment: .leading)
        .padding(.horizontal, HMSheetMetrics.rowHorizontalPadding)
        .padding(.vertical, 10)
        .background(HMSheetRowFill(), in: RoundedRectangle(cornerRadius: HMSheetMetrics.rowCornerRadius, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private var modelList: some View {
        VStack(alignment: .leading, spacing: 16) {
            Button {
                HMHaptics.tap()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { showModelList = false }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.left")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(HMColor.textSecondary)
                        .frame(width: 22, height: 22)
                        .accessibilityHidden(true)
                    Text("选择模型")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    Spacer(minLength: 8)
                }
                .frame(maxWidth: .infinity, minHeight: HMSheetMetrics.rowMinHeight, alignment: .leading)
                .padding(.horizontal, HMSheetMetrics.rowHorizontalPadding)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(HMSheetRowFill(), in: RoundedRectangle(cornerRadius: HMSheetMetrics.rowCornerRadius, style: .continuous))
            .accessibilityLabel("返回模型与推理设置")

            if store.models.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("还没有可用模型")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text(store.capabilities.canSelectModel
                         ? "请到「设置 → 模型」添加供应商并获取模型。"
                         : "电脑端当前未返回可用模型，请确认电脑端模型配置后重试。")
                        .font(.footnote)
                        .foregroundStyle(HMColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, HMSheetMetrics.rowHorizontalPadding)
                .padding(.vertical, 12)
                .background(HMSheetRowFill(), in: RoundedRectangle(cornerRadius: HMSheetMetrics.rowCornerRadius, style: .continuous))
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(groupedModels.indices, id: \.self) { groupIndex in
                        let group = groupedModels[groupIndex]
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.name)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(HMColor.textSecondary)
                                .padding(.leading, HMSheetMetrics.rowHorizontalPadding)
                            VStack(spacing: 8) {
                                ForEach(group.choices) { choice in
                                    modelRow(choice)
                                }
                            }
                        }
                    }
                }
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
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(selected ? HMColor.accent : HMColor.textSecondary)
                    .frame(width: 22, height: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(choice.name)
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    if !choice.efforts.isEmpty {
                        Text("推理档位 " + choice.efforts.joined(separator: " / "))
                            .font(.footnote)
                            .foregroundStyle(HMColor.textTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(HMColor.accent)
                        .accessibilityHidden(true)
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, minHeight: HMSheetMetrics.rowMinHeight, alignment: .leading)
            .padding(.horizontal, HMSheetMetrics.rowHorizontalPadding)
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 10 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.isSending)
        .opacity(store.isSending ? 0.6 : 1)
        .background(HMSheetRowFill(), in: RoundedRectangle(cornerRadius: HMSheetMetrics.rowCornerRadius, style: .continuous))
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
