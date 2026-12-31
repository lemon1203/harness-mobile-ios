import SwiftUI

/// 双端统一模式/预设选择原生 sheet（视觉批 5）：系统 sheet 表面 + inline 居中标题 +
/// leading 44pt `HMSheetCloseButton`（系统 toolbar chrome，不叠第二层玻璃）。
/// 列表为 r22 `HMSettingsGroup`：30/15/r8 彩色 tile + 16.5 medium 标题 + 14 regular 副行 +
/// 右侧唯一 ✓（14 semibold accent）；行高 ≥56，`HMSettingsDivider(inset: .hub)` 对齐 56pt 文字起点。
/// 数据与切换语义：仅展示 host 返回的非 chat 预设（不硬编码假预设，空目录给诚实加载/空态）、`.task` 拉取官方名册、
/// 选中后先收起 sheet 再 `store.switchPreset`；本机与远程草稿各自 store 实现决定落地方式。
struct HMPresetPicker<Store: ConversationStoreProtocol>: View {
    @ObservedObject var store: Store
    var title: String = "模式"
    @Environment(\.dismiss) private var dismiss
    @State private var loadingPresets = true

    private var presets: [AgentPresetOption] {
        store.agentPresets.filter { $0.id != "chat" }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                HMSettingsGroup {
                    if presets.isEmpty {
                        emptyState
                    } else {
                        ForEach(presets) { preset in
                            presetRow(preset)
                            if preset.id != presets.last?.id {
                                HMSettingsDivider(inset: .hub)
                            }
                        }
                    }
                }
                .padding(.horizontal, HMSheetMetrics.pageHorizontalPadding)
                .padding(.top, HMSheetMetrics.pageTopPadding)
                .padding(.bottom, HMSheetMetrics.pageBottomPadding)
                .frame(maxWidth: HMSheetMetrics.maxWidth)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollContentBackground(.hidden)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HMSheetCloseButton(accessibilityLabel: "关闭模式选择") {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task { await reloadPresets() }
    }

    private var emptyState: some View {
        HStack(spacing: 10) {
            if loadingPresets {
                ProgressView().controlSize(.small).tint(HMColor.accent)
            }
            Text(loadingPresets ? "正在读取模式列表…" : (store.agentPresetError ?? "当前未返回可用模式"))
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(!loadingPresets && store.agentPresetError != nil ? HMColor.warning : HMColor.textSecondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, HMSettingsTokens.horizontalPadding)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func presetRow(_ preset: AgentPresetOption) -> some View {
        let isSelected = preset.id == store.selectedPreset
        let isBroken = preset.broken != nil
        let displayName = HMPresetDisplay.name(for: preset.id, officialName: preset.name)
        let detail = HMPresetDisplay.detail(for: preset.id, officialDescription: preset.description)
        let style = Self.iconStyle(for: preset.id)
        Button {
            guard preset.id != store.selectedPreset, preset.broken == nil, !store.isSending else { return }
            HMHaptics.select()
            dismiss()
            Task { await store.switchPreset(preset.id) }
        } label: {
            HStack(alignment: .center, spacing: 12) {
                HMSettingsIconTile(symbol: style.symbol, color: style.color)
                VStack(alignment: .leading, spacing: 3) {
                    Text(displayName)
                        .font(.system(size: 16.5, weight: .medium))
                        .foregroundStyle(HMColor.textPrimary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineSpacing(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let broken = preset.broken, !broken.isEmpty {
                        Text("无法组合：\(broken)")
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(HMColor.warning)
                            .lineSpacing(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    if isBroken {
                        HMBadge(text: "不可用", tint: HMColor.warning)
                    }
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(HMColor.accent)
                    }
                }
                // 徽标在左、✓ 固定在最右槽位：同时选中且 broken 时两者共存，✓ 仍与其他行右缘对齐。
            }
            // 文字起点 = 14（行左右内距）+ 30（tile）+ 12（间距）= 56pt，与 `.hub` 分隔线公式一致。
            .padding(.horizontal, HMSettingsTokens.horizontalPadding)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(preset.broken != nil || store.isSending)
        .opacity(isBroken ? 0.55 : 1)
        .accessibilityLabel("\(displayName)\(isSelected ? "，当前已选" : "")\(isBroken ? "，不可用" : "")")
        .accessibilityHint(isBroken ? "该预设无法组合，不能选择" : (isSelected ? "当前已在使用" : "轻点切换模式"))
    }

    private func reloadPresets() async {
        loadingPresets = true
        defer { loadingPresets = false }
        await store.refreshAgentPresets()
    }

    /// 预设语义图标与彩色 tile 色（均取 `HMIconPalette`；未知自定义预设按 id FNV 稳定取色，跨启动不变色）。
    private static func iconStyle(for id: String) -> (symbol: String, color: Color) {
        switch id {
        case "standard": return ("cpu", HMIconPalette.blue)
        case "chat": return ("bubble.left.fill", HMIconPalette.cyan)
        case "ptc": return ("square.3.layers.3d", HMIconPalette.purple)
        case "minimal": return ("minus.circle.fill", HMIconPalette.teal)
        case "cordis", "creative": return ("sparkles", HMIconPalette.pink)
        case "plan": return ("list.bullet.rectangle", HMIconPalette.green)
        case "auto": return ("bolt.fill", HMIconPalette.orange)
        default: return ("square.stack", HMIconPalette.providerColor(for: id))
        }
    }
}
