import SwiftUI

/// 聊天页标题胶囊锚定的浮层类型；`nil` 表示当前收起。
enum HMChatHeaderPanel: Equatable {
    case menu
    case mode
    case model
    case permission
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

/// 标题胶囊下方的紧凑权限浮层：完整展示权限选项/说明与当前选择，自然高度、不使用 sheet。
/// 仅回传选择；关闭后由 ChatDetailView 复用 pendingPermissionChoice → handlePendingPermissionChoice 与二次确认链路。
struct HMChatPermissionPanel: View {
    let options: [PermissionOption]
    let selectedValue: String
    let currentName: String
    let onSelect: (PermissionOption) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Agent 权限")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                Spacer(minLength: 6)
                HMChatPanelCloseButton(label: "关闭权限选择", action: onClose)
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.top, 8)
            .padding(.bottom, 6)

            HStack(alignment: .center, spacing: 10) {
                HMPermissionGlyph(value: selectedValue, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("当前权限：\(currentName)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("切换后立即生效，仅影响当前会话。")
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)

            HMDivider(leadingInset: 16)

            if options.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("暂未获取到权限选项")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text("请确认引擎已就绪后重试；当前不会修改任何权限设置。")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            } else {
                ForEach(options.indices, id: \.self) { index in
                    let option = options[index]
                    optionRow(option)
                    if index < options.count - 1 {
                        HMDivider(leadingInset: 56)
                    }
                }
            }

            HMDivider(leadingInset: 16)
            Text("权限只影响当前会话；新会话默认权限在「设置 → 默认权限」中配置。选择完全访问或自动前会再次确认。")
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .frame(maxWidth: 320, alignment: .leading)
        .modifier(HMGlassContainerModifier(cornerRadius: 22))
        .shadow(color: HMColor.shadow, radius: 12, x: 0, y: 8)
    }

    @ViewBuilder
    private func optionRow(_ option: PermissionOption) -> some View {
        let isSelected = option.value == selectedValue
        let hint = hmPermissionHint(value: option.value, fallback: option.description)
        Button {
            HMHaptics.select()
            if isSelected {
                onClose()
            } else {
                onSelect(option)
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                HMPermissionGlyph(value: option.value, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.name)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if !hint.isEmpty {
                        Text(hint)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineSpacing(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 6)
                Group {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(HMColor.accent)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 22, height: 22)
                .padding(.top, 4)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(option.name)\(isSelected ? "，当前已选" : "")")
        .accessibilityHint(hint.isEmpty ? "" : hint)
    }
}
