import SwiftUI

/// 聊天页右上角「⋯」打开的会话显示面板（底部 sheet）。
/// 手机场景里，工作步骤怎么显示、是否展开、用量多详细、繁忙时怎么发，都属于“当前会话体验”，
/// 放在聊天页随手可调；主题外观、字号、默认权限与模型供应商等全局项才放在「设置」。
struct SessionDisplaySheet: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            HMSheetBackdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header

                    VStack(alignment: .leading, spacing: 12) {
                        HMSettingRowHeader(icon: "list.bullet.rectangle", title: "工作步骤显示", subtitle: settings.activityVisibility.detail)
                        HMSegmentedPicker(
                            options: ActivityVisibility.allCases,
                            selection: $settings.activityVisibility,
                            title: { $0.title }
                        )
                        Text("无论过程如何收起或隐藏，最终回复始终显示在下方；用时、用量与文件改动卡片不受影响。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(HMColor.textTertiary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(13)
                    .hmCard(radius: 18, fill: HMColor.surface, shadow: false)

                    VStack(alignment: .leading, spacing: 12) {
                        HMSettingRowHeader(icon: "chevron.up.chevron.down", title: "过程展开方式", subtitle: settings.activityExpansion.detail)
                        HMSegmentedPicker(
                            options: ActivityExpansion.allCases,
                            selection: $settings.activityExpansion,
                            title: { $0.title }
                        )
                        .opacity(settings.activityVisibility == .full ? 1 : 0.42)
                        .disabled(settings.activityVisibility != .full)
                        if settings.activityVisibility != .full {
                            Text("仅在「工作步骤显示 = 完整」时可展开；当前只保留一行状态摘要，或不显示过程块。")
                                .font(.system(size: 11.5))
                                .foregroundStyle(HMColor.textTertiary)
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("自动收起：生成中自动展开，完成后自动收起；仍可轻点过程标题行手动覆盖。")
                                .font(.system(size: 11.5))
                                .foregroundStyle(HMColor.textTertiary)
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(13)
                    .hmCard(radius: 18, fill: HMColor.surface, shadow: false)

                    VStack(alignment: .leading, spacing: 12) {
                        HMSettingRowHeader(icon: "chart.bar.fill", title: "用量与性能显示", subtitle: settings.usageDetail.detail)
                        HMSegmentedPicker(
                            options: UsageDetail.allCases,
                            selection: $settings.usageDetail,
                            title: { $0.title }
                        )
                    }
                    .padding(13)
                    .hmCard(radius: 18, fill: HMColor.surface, shadow: false)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 11) {
                            HMIconTile(systemName: "paperplane.fill", tint: HMColor.textSecondary, size: 32, iconSize: 13)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("繁忙时发送行为")
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(HMColor.textPrimary)
                                Text("生成过程中，输入栏右侧按钮切换为停止；当前不会在生成中继续发送。")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(HMColor.textSecondary)
                                    .lineSpacing(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 6)
                            HMBadge(text: "排队（固定）", tint: HMColor.textSecondary)
                        }
                        HStack(spacing: 8) {
                            busyModeChip(title: "排队发送", selected: true)
                            busyModeChip(title: "立即插话 steer", selected: false)
                            HMBadge(text: "暂缓接入", tint: HMColor.textTertiary)
                            Spacer(minLength: 0)
                        }
                        Text("生成中继续发送（排队 / 立即插话）需要扩展发送链路，后续版本接入；此处仅说明当前行为，不提供未接入的开关。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(HMColor.textTertiary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(13)
                    .hmCard(radius: 18, fill: HMColor.surface, shadow: false)

                    Text("以上偏好保存在本机并立即生效；主题外观、会话字号、新会话默认权限与模型供应商在「设置」中调整。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.textTertiary)
                        .lineSpacing(2)
                        .padding(.horizontal, 4)
                        .padding(.bottom, 8)
                }
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.top, 10)
                .padding(.bottom, 20)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
        }
        .hmSheetChrome()
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 11) {
            HMIconTile(systemName: "slider.horizontal.3", tint: HMColor.accent, size: 38, iconSize: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text("会话显示")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(HMColor.textPrimary)
                Text("工作步骤、用量与发送 · 对本机所有会话生效")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Spacer(minLength: 6)
            Button {
                HMHaptics.tap()
                dismiss()
            } label: {
                Text("完成")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(HMColor.fillSoft, in: Capsule())
                    .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .contentShape(Capsule())
            }
            .buttonStyle(HMScaleButtonStyle())
        }
        .padding(.top, 4)
    }

    private func busyModeChip(title: String, selected: Bool) -> some View {
        return HStack(spacing: 5) {
            Image(systemName: selected ? "checkmark.circle.fill" : "xmark.circle")
                .font(.system(size: 11, weight: .semibold))
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(selected ? HMColor.textPrimary : HMColor.textTertiary)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(selected ? HMColor.fillSoft : Color.clear, in: Capsule())
        .overlay(Capsule().strokeBorder(selected ? HMColor.stroke.opacity(0.8) : HMColor.hairline.opacity(0.6), lineWidth: 0.8))
        .opacity(selected ? 1 : 0.7)
        .accessibilityLabel(selected ? "\(title)，当前行为" : "\(title)，暂缓接入")
    }
}
