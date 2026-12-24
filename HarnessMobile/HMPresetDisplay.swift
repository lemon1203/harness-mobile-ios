import Foundation
import SwiftUI

/// 预设中文显示名与说明：内部 id 保留官方值，UI 不出现英文原始 id。
enum HMPresetDisplay {
    static func name(for id: String, officialName: String? = nil) -> String {
        switch id {
        case "standard": return "标准模式"
        case "chat": return "聊天模式"
        case "ptc": return "PTC 模式"
        case "minimal": return "极简模式"
        case "cordis", "creative": return "创造模式"
        default:
            if let officialName, !officialName.isEmpty,
               officialName != id, !officialName.contains("_"), !officialName.contains("/") {
                return officialName
            }
            return "\(id) 模式"
        }
    }

    static func detail(for id: String, officialDescription: String? = nil) -> String {
        switch id {
        case "standard": return "多步任务 · 工具调用 · 文件读写"
        case "chat": return "轻量对话 · 快速问答 · 即问即答"
        case "ptc": return "PTC 预设 · 专项任务协作"
        case "minimal": return "极简预设 · 精简输出"
        case "cordis", "creative": return "创造预设 · 创意写作与配置创作"
        default:
            let trimmed = officialDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? "自定义工作模式" : trimmed
        }
    }
}

/// 共用单层玻璃模式 sheet：标题「模式」+ 圆玻璃 ×，平铺非聊天预设中文名/说明 + 当前 ✓，不叠白卡。
struct HMPresetModeSheet: View {
    @ObservedObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss

    private var presets: [AgentPresetOption] {
        let all = store.agentPresets.filter { $0.id != "chat" }
        if all.isEmpty {
            return [AgentPresetOption(id: "standard", name: "standard", description: nil, isDefault: true, broken: nil)]
        }
        return all
    }

    var body: some View {
        ZStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ZStack {
                        Text("模式").font(.system(size: 17, weight: .semibold)).foregroundStyle(HMColor.textPrimary)
                        HStack {
                            Spacer(minLength: 8)
                            HMGlassChromeButton(systemName: "xmark", label: "关闭模式选择") {
                                HMHaptics.tap()
                                dismiss()
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 8)
                    ForEach(presets) { preset in
                        Button {
                            guard preset.id != store.selectedPreset, preset.broken == nil else { return }
                            HMHaptics.select()
                            Task { await store.switchPreset(preset.id) }
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(HMPresetDisplay.name(for: preset.id, officialName: preset.name))
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(HMColor.textPrimary)
                                    Text(HMPresetDisplay.detail(for: preset.id, officialDescription: preset.description))
                                        .font(.system(size: 12, weight: .regular))
                                        .foregroundStyle(HMColor.textSecondary)
                                        .lineLimit(2)
                                }
                                Spacer(minLength: 6)
                                if preset.id == store.selectedPreset {
                                    Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(HMColor.accent)
                                }
                            }
                            .padding(.horizontal, 16)
                            .frame(minHeight: 56)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(preset.broken != nil || store.isSending)
                        if preset.id != presets.last?.id { HMDivider(leadingInset: 16) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .modifier(HMGlassContainerModifier(cornerRadius: 32))
        .presentationBackground(.clear)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .task { await store.refreshAgentPresets() }
    }
}
