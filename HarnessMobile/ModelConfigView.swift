import SwiftUI

// MARK: - 单个模型设置（显示名称/容量/文本图片/推理等级）

struct ModelConfigView: View {
    @ObservedObject var chat: ConversationStore
    @State private var model: ModelConfigDraft
    let api: String
    let onSave: (ModelConfigDraft) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var contextText: String
    @State private var tokensText: String

    init(chat: ConversationStore, model: ModelConfigDraft, api: String, onSave: @escaping (ModelConfigDraft) -> Void) {
        _chat = ObservedObject(wrappedValue: chat)
        self.api = api
        self.onSave = onSave
        _model = State(initialValue: model)
        _contextText = State(initialValue: model.contextWindow.map { ModelCapacity.format($0) } ?? "")
        _tokensText = State(initialValue: model.maxTokens.map { ModelCapacity.format($0) } ?? "")
    }

    private func sectionHeader(_ title: String) -> some View {
        return Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(HMColor.textSecondary)
            .tracking(0.4)
    }

    private var contextParse: ModelCapacity.ParseResult { ModelCapacity.parse(contextText) }
    private var tokensParse: ModelCapacity.ParseResult { ModelCapacity.parse(tokensText) }

    private var contextError: String? {
        guard contextParse == .invalid else { return nil }
        return "上下文窗口必须是正数，例如 131072、256K 或 1M。"
    }

    private var tokensError: String? {
        guard tokensParse == .invalid else { return nil }
        return "最大输出 token 数必须是正数，例如 8192、64K 或 1M。"
    }

    private var reasoningLimits: (levels: [String], only: Bool) {
        let schemaLevels = chat.providerReasoningLevels.isEmpty
            ? ProviderModelSchema.fallbackReasoningLevels
            : chat.providerReasoningLevels
        return ModelProviderSupport.protocolReasoning(api: api, levels: schemaLevels)
    }

    private var allowedEfforts: [String] { reasoningLimits.levels }
    private var reasoningLevelsOnly: Bool { reasoningLimits.only }

    private var reasoningError: String? {
        ModelProviderSupport.reasoningError(api: api, efforts: model.efforts, enabled: model.reasoningEnabled)
    }

    private var hasValidationError: Bool {
        contextError != nil || tokensError != nil || reasoningError != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                modelSection
                capacitySection
                inputSection
                reasoningSection
            }
            .hmFormBackground()
            .navigationTitle("模型设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        HMHaptics.tap()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("取消模型设置")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        saveEditedModel()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .disabled(hasValidationError)
                    .accessibilityLabel("保存模型设置")
                }
            }
        }
    }

    // MARK: Sections

    private var modelSection: some View {
        Section {
            LabeledContent("模型 ID") {
                Text(model.id)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("显示名称")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                TextField("留空时使用模型 ID", text: $model.name)
                    .font(.system(size: 15))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("显示名称")
            }
            .padding(.vertical, 2)
        } header: {
            sectionHeader("模型")
        } footer: {
            Text("显示名称用于模型列表与模型切换器；留空保存时回退为模型 ID。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
        }
    }

    private var capacitySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("上下文窗口")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                TextField("留空使用默认（如 131072、256K、1M）", text: $contextText)
                    .font(.system(size: 15, design: .monospaced))
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("上下文窗口")
                if let contextError {
                    Text(contextError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text("最大输出 token 数")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                TextField("留空使用默认（如 8192、64K、1M）", text: $tokensText)
                    .font(.system(size: 15, design: .monospaced))
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("最大输出 token 数")
                if let tokensError {
                    Text(tokensError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 2)
        } header: {
            sectionHeader("上下文与输出")
        } footer: {
            Text("留空表示不覆盖引擎默认值；支持纯数字或 K / M 简写（K=1000，M=1,000,000），须为正数。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
        }
    }

    private var inputSection: some View {
        Section {
            Toggle("文本输入", isOn: $model.includeText)
            Toggle("图片输入", isOn: $model.includeImage)
        } header: {
            sectionHeader("输入能力")
        } footer: {
            Text("关闭表示模型不支持对应输入。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
        }
    }

    private var reasoningSection: some View {
        Section {
            Toggle("启用推理等级", isOn: Binding(get: { model.reasoningEnabled }, set: { enabled in
                model.reasoningEnabled = enabled
                if enabled {
                    if model.efforts.isEmpty { model.efforts = initialEfforts() }
                } else {
                    model.efforts = []
                }
            }))
            .accessibilityLabel("启用推理等级")

            if model.reasoningEnabled {
                ForEach(model.efforts.indices, id: \.self) { index in
                    if index < model.efforts.count {
                        effortRow(index: index, entry: model.efforts[index])
                    }
                }
                if nextEffortLevel() != nil {
                    Button {
                        HMHaptics.tap()
                        addEffort()
                    } label: {
                        Label("添加档位", systemImage: "plus.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(HMColor.accent)
                            .frame(minHeight: 36, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("添加推理档位")
                }
            }
        } header: {
            sectionHeader("思考档位 / 推理等级")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("参数值写入请求的推理强度，默认与档位名相同；Off 表示关闭思考（API 参数值禁用）。可选档位来自当前 DSH schema。")
                if model.reasoningEnabled && reasoningLevelsOnly {
                    Text("当前为 Gemini 协议：仅允许 minimal、low、medium、high，API 参数值须与档位名相同，不支持 Off。")
                }
                if let reasoningError {
                    Text(reasoningError)
                        .foregroundStyle(HMColor.danger)
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(HMColor.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func effortRow(index: Int, entry: ReasoningEffortDraft) -> some View {
        return HStack(spacing: 6) {
            Picker("档位", selection: levelBinding(at: index)) {
                ForEach(choicesForEffort(at: index), id: \.self) { level in
                    Text(level).tag(level)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(width: 108, alignment: .leading)
            .accessibilityLabel("第 \(index + 1) 行档位，当前 \(entry.level)")

            TextField(apiPlaceholder(for: entry), text: apiValueBinding(at: index))
                .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(entry.level == "off" || reasoningLevelsOnly)
                .frame(minWidth: 64, maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(entry.level == "off" ? "关闭思考，API 参数值不可编辑" : "\(entry.level) 的 API 参数值")

            Button {
                HMHaptics.tap()
                removeEffort(at: index)
            } label: {
                Image(systemName: "minus.circle.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(HMColor.danger)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除档位 \(entry.level)")
        }
    }

    // MARK: Reasoning helpers

    private func initialEfforts() -> [ReasoningEffortDraft] {
        ["off", "low", "medium", "high"]
            .filter { allowedEfforts.contains($0) }
            .map { level in
                ReasoningEffortDraft(level: level, apiValue: level == "off" ? nil : level)
            }
    }

    private func usedEffortLevels() -> Set<String> {
        Set(model.efforts.map(\.level))
    }

    private func choicesForEffort(at index: Int) -> [String] {
        guard model.efforts.indices.contains(index) else { return allowedEfforts }
        let current = model.efforts[index].level
        let used = usedEffortLevels()
        let preserved: [String] = allowedEfforts.contains(current) ? [] : [current]
        return preserved + allowedEfforts.filter { $0 == current || !used.contains($0) }
    }

    /// 官方添加规则：优先比已用最高档位更高的下一个未用档位；否则取第一个未用档位。
    private func nextEffortLevel() -> String? {
        let used = usedEffortLevels()
        let unused = allowedEfforts.enumerated().filter { !used.contains($0.element) }
        guard !unused.isEmpty else { return nil }
        let highest = model.efforts.compactMap { allowedEfforts.firstIndex(of: $0.level) }.max() ?? -1
        return unused.first(where: { $0.offset > highest })?.element ?? unused.first?.element
    }

    private func addEffort() {
        guard let level = nextEffortLevel() else { return }
        model.efforts.append(ReasoningEffortDraft(level: level, apiValue: level == "off" ? nil : level))
    }

    private func removeEffort(at index: Int) {
        guard model.efforts.indices.contains(index) else { return }
        model.efforts.remove(at: index)
    }

    private func levelBinding(at index: Int) -> Binding<String> {
        Binding(
            get: { model.efforts.indices.contains(index) ? model.efforts[index].level : "" },
            set: { newLevel in
                updateEffortLevel(at: index, to: newLevel)
            }
        )
    }

    private func apiValueBinding(at index: Int) -> Binding<String> {
        Binding(
            get: {
                guard model.efforts.indices.contains(index) else { return "" }
                let entry = model.efforts[index]
                return entry.level == "off" ? "" : (entry.apiValue ?? "")
            },
            set: { newValue in
                guard model.efforts.indices.contains(index), model.efforts[index].level != "off" else { return }
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                model.efforts[index].apiValue = trimmed.isEmpty ? nil : newValue
            }
        )
    }

    private func updateEffortLevel(at index: Int, to newLevel: String) {
        guard model.efforts.indices.contains(index) else { return }
        let oldLevel = model.efforts[index].level
        guard oldLevel != newLevel else { return }
        let oldWire = model.efforts[index].apiValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        if newLevel == "off" {
            model.efforts[index].apiValue = nil
        } else if oldLevel == "off" || reasoningLevelsOnly {
            model.efforts[index].apiValue = newLevel
        } else if let oldWire, !oldWire.isEmpty, oldWire != oldLevel {
            model.efforts[index].apiValue = oldWire
        } else {
            model.efforts[index].apiValue = newLevel
        }
        model.efforts[index].level = newLevel
    }

    private func apiPlaceholder(for entry: ReasoningEffortDraft) -> String {
        if entry.level == "off" { return "关闭思考" }
        if reasoningLevelsOnly { return entry.level }
        return "API 参数值"
    }

    // MARK: Save

    private func saveEditedModel() {
        guard !hasValidationError else {
            HMHaptics.warning()
            return
        }
        var value = model
        let trimmedName = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
        value.name = trimmedName.isEmpty ? value.id : trimmedName
        if !value.includeText && !value.includeImage { value.includeText = true }
        value.contextWindow = contextParse.value
        value.maxTokens = tokensParse.value
        if value.reasoningEnabled {
            value.efforts = value.efforts.map { entry in
                let level = entry.level.trimmingCharacters(in: .whitespacesAndNewlines)
                if level == "off" {
                    return ReasoningEffortDraft(id: entry.id, level: "off", apiValue: nil)
                }
                let wire = (entry.apiValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let resolved = reasoningLevelsOnly ? level : (wire.isEmpty ? level : wire)
                return ReasoningEffortDraft(id: entry.id, level: level, apiValue: resolved)
            }
        } else {
            value.efforts = []
        }
        HMHaptics.select()
        onSave(value)
        dismiss()
    }
}
