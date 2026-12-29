import SwiftUI

// MARK: - 获取并勾选模型（弹窗页面）

struct FetchModelsView: View {
    @ObservedObject var chat: ConversationStore
    let provider: String?
    let baseURL: String
    let api: String
    let apiKey: String
    /// 预计算已存在模型 id，候选行/全选/确认都用 O(1) 查找，避免每行线性扫描。
    let existingIDs: Set<String>
    let onConfirm: ([DiscoveredModel]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var candidates: [DiscoveredModel] = []
    @State private var selected: Set<String> = []
    @State private var loading = true
    @State private var errorText: String?

    init(chat: ConversationStore,
         provider: String?,
         baseURL: String,
         api: String,
         apiKey: String,
         existing: [ModelConfigDraft],
         onConfirm: @escaping ([DiscoveredModel]) -> Void) {
        _chat = ObservedObject(wrappedValue: chat)
        self.provider = provider
        self.baseURL = baseURL
        self.api = api
        self.apiKey = apiKey
        self.existingIDs = Set(existing.map(\.id))
        self.onConfirm = onConfirm
    }

    /// 本次可新增的候选（已存在行不参与全选/确认）。
    private var selectableCandidates: [DiscoveredModel] {
        candidates.filter { !existingIDs.contains($0.id) }
    }

    private var allSelected: Bool {
        let selectable = selectableCandidates
        return !selectable.isEmpty && selectable.allSatisfy { selected.contains($0.id) }
    }

    private var selectedNewCandidates: [DiscoveredModel] {
        candidates.filter { !existingIDs.contains($0.id) && selected.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                HMBackdrop()
                Group {
                    if loading {
                        VStack(spacing: 12) {
                            ProgressView().tint(HMColor.accent)
                            Text("正在获取模型列表…")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(HMColor.textSecondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let errorText {
                        ScrollView {
                            HMStateCard(icon: "wifi.exclamationmark", title: "获取模型失败", message: errorText, tint: HMColor.danger)
                                .padding(16)
                        }
                    } else if candidates.isEmpty {
                        ScrollView {
                            HMStateCard(icon: "tray", title: "没有获取到模型", message: "该提供商没有列出任何模型，请检查 API 地址、协议与 API Key 后重试。", tint: HMColor.textSecondary)
                                .padding(16)
                        }
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                Text("以下是模型提供商的可用模型，勾选要添加的模型；已存在的模型保留你当前的设置，不可重复选择。")
                                    .font(.system(size: 12))
                                    .foregroundStyle(HMColor.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.bottom, 2)
                                ForEach(candidates) { model in
                                    modelOption(model)
                                }
                            }
                            .padding(.horizontal, HMMetrics.pagePadding)
                            .padding(.top, 10)
                            .padding(.bottom, 24)
                            .frame(maxWidth: 720)
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .tint(HMColor.accent)
            .navigationTitle("选择模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        HMHaptics.tap()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("取消选择模型")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(allSelected ? "取消全选" : "全选") {
                        HMHaptics.select()
                        selected = allSelected ? [] : Set(selectableCandidates.map(\.id))
                    }
                    .disabled(selectableCandidates.isEmpty)
                    .accessibilityLabel(allSelected ? "取消全选可添加模型" : "全选可添加模型")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        let picked = selectedNewCandidates
                        guard !picked.isEmpty else { return }
                        HMHaptics.tap()
                        onConfirm(picked)
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .disabled(selectedNewCandidates.isEmpty)
                    .accessibilityLabel("添加已选模型")
                }
            }
        }
        .task { await fetch() }
    }

    @ViewBuilder
    private func modelOption(_ model: DiscoveredModel) -> some View {
        let isSelected = selected.contains(model.id)
        let badges = capacityBadges(for: model)
        if existingIDs.contains(model.id) {
            // 已添加行不可选、不可点击，也不显示可勾圆圈；只保留信息与“已添加”标记。
            candidateRowContent(model, badges: badges, isSelected: false, showsSelectionMark: false, isKnown: true)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accessibilityLabel(for: model,
                                                       badges: badges,
                                                       isSelected: false,
                                                       isKnown: true))
        } else {
            Button {
                HMHaptics.select()
                toggle(model.id)
            } label: {
                candidateRowContent(model,
                                    badges: badges,
                                    isSelected: isSelected,
                                    showsSelectionMark: true,
                                    isKnown: false)
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel(accessibilityLabel(for: model,
                                                   badges: badges,
                                                   isSelected: isSelected,
                                                   isKnown: false))
        }
    }

    private func candidateRowContent(_ model: DiscoveredModel,
                                     badges: [String],
                                     isSelected: Bool,
                                     showsSelectionMark: Bool,
                                     isKnown: Bool) -> some View {
        return HStack(alignment: .top, spacing: 11) {
            if showsSelectionMark {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(isSelected ? HMColor.accent : HMColor.textTertiary)
                    .padding(.top, 1)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(model.id)
                    .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let displayName = model.displayName.flatMap({ $0 == model.id ? nil : $0 }) {
                    Text(displayName)
                        .font(.system(size: 12))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                }
                if !badges.isEmpty {
                    HStack(spacing: 5) {
                        ForEach(badges, id: \.self) { badge in
                            HMBadge(text: badge, tint: HMColor.textSecondary)
                        }
                    }
                }
            }
            Spacer(minLength: 4)
            if isKnown {
                Text("已添加")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(HMColor.textTertiary)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(minHeight: 46, alignment: .leading)
        .background(isSelected ? HMColor.accentSurface : HMColor.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isSelected ? HMColor.accent.opacity(0.30) : HMColor.hairline, lineWidth: 0.8)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func capacityBadges(for model: DiscoveredModel) -> [String] {
        var badges: [String] = []
        if let contextWindow = model.contextWindow {
            badges.append("上下文 \(ModelCapacity.format(contextWindow))")
        }
        if let maxTokens = model.maxTokens {
            badges.append("输出 \(ModelCapacity.format(maxTokens))")
        }
        return badges
    }

    private func accessibilityLabel(for model: DiscoveredModel,
                                    badges: [String],
                                    isSelected: Bool,
                                    isKnown: Bool) -> String {
        var parts = [model.id]
        if let name = model.displayName, name != model.id { parts.append(name) }
        parts.append(contentsOf: badges)
        if isKnown {
            parts.append("已添加，不可重复选择")
        } else if isSelected {
            parts.append("已选")
        }
        return parts.joined(separator: "，")
    }

    private func toggle(_ id: String) {
        guard !existingIDs.contains(id) else { return }
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    @MainActor
    private func fetch() async {
        loading = true; errorText = nil
        defer { loading = false }
        do {
            let found = try await chat.discoverModels(provider: provider,
                                                      baseURL: baseURL,
                                                      api: api,
                                                      apiKey: apiKey)
            guard !Task.isCancelled else { return }
            candidates = found
            // 初始只勾选尚未添加的模型；已存在行不可选，也不会覆盖用户当前值。
            selected = Set(found.compactMap { existingIDs.contains($0.id) ? nil : $0.id })
        } catch {
            guard !Task.isCancelled else { return }
            errorText = error.localizedDescription
        }
    }
}
