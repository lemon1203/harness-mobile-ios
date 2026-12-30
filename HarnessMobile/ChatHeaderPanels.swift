import SwiftUI

/// 聊天页标题胶囊锚定的浮层类型；`nil` 表示当前收起。
enum HMChatHeaderPanel: Equatable {
    case mode
}

/// 锚定浮层标题栏共用的轻量关闭按钮（纯 SF 图标，避免在玻璃上再叠一层玻璃）。
private struct HMChatPanelCloseButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button {
            HMHaptics.tap()
            action()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(HMColor.textSecondary)
                .frame(width: 36, height: 36)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// 标题胶囊下方的紧凑模式浮层：官方非聊天预设中文名 + 完整说明（自然换行、行高随内容），当前项 ✓。
/// 不使用 sheet / presentationDetents / 固定高度滚动区；由 ChatDetailView 放在根 ZStack 上层并负责锚定。
struct HMChatModePanel<Store: ConversationStoreProtocol>: View {
    @ObservedObject var store: Store
    let onClose: () -> Void

    private var presets: [AgentPresetOption] {
        let all = store.agentPresets.filter { $0.id != "chat" }
        if all.isEmpty {
            return [AgentPresetOption(id: "standard", name: "standard", description: nil, isDefault: true, broken: nil)]
        }
        return all
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("模式")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                Spacer(minLength: 6)
                HMChatPanelCloseButton(label: "关闭模式选择", action: onClose)
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.top, 8)
            .padding(.bottom, 4)

            ForEach(presets) { preset in
                presetRow(preset)
                if preset.id != presets.last?.id {
                    HMDivider(leadingInset: 16)
                }
            }
        }
        .frame(maxWidth: 320, alignment: .leading)
        .modifier(HMGlassContainerModifier(cornerRadius: 22))
        .shadow(color: HMColor.shadow, radius: 12, x: 0, y: 8)
        .task { await store.refreshAgentPresets() }
    }

    @ViewBuilder
    private func presetRow(_ preset: AgentPresetOption) -> some View {
        let isSelected = preset.id == store.selectedPreset
        let isBroken = preset.broken != nil
        let displayName = HMPresetDisplay.name(for: preset.id, officialName: preset.name)
        let detail = HMPresetDisplay.detail(for: preset.id, officialDescription: preset.description)
        Button {
            guard preset.id != store.selectedPreset, preset.broken == nil, !store.isSending else { return }
            HMHaptics.select()
            onClose()
            Task { await store.switchPreset(preset.id) }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(displayName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineSpacing(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let broken = preset.broken, !broken.isEmpty {
                        Text("无法组合：\(broken)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(HMColor.warning)
                            .lineSpacing(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 6)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(HMColor.accent)
                        .padding(.top, 2)
                } else if isBroken {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(HMColor.warning)
                        .padding(.top, 3)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(preset.broken != nil || store.isSending)
        .opacity(preset.broken != nil ? 0.55 : 1)
        .accessibilityLabel("\(displayName)\(isSelected ? "，当前已选" : "")\(isBroken ? "，不可用" : "")")
        .accessibilityHint(isBroken ? "该预设无法组合，不能选择" : (isSelected ? "当前已在使用" : "轻点切换模式"))
    }
}
