import SwiftUI

/// 目标级「任务提醒」Sheet：工作区或会话的三类提醒覆盖（仅本地偏好，不写远程）。
struct TaskNotificationSettingsSheet: View {
    let context: TaskNotificationTargetContext
    @ObservedObject var preferences: TaskNotificationPreferences
    @State private var values: TaskNotificationCategoryValues
    @Environment(\.dismiss) private var dismiss

    init(context: TaskNotificationTargetContext,
         preferences: TaskNotificationPreferences,
         initialValues: TaskNotificationCategoryValues) {
        self.context = context
        _preferences = ObservedObject(wrappedValue: preferences)
        _values = State(initialValue: initialValues)
    }

    private var hasOverride: Bool {
        preferences.hasOverride(scope: context.scope, target: context.target)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    targetHeader

                    if !preferences.masterEnabled {
                        HMNotice(
                            text: "「任务提醒」总开关当前关闭；这里的设置会保存，待你在「设置 → 通知」开启总开关后生效。",
                            tone: .info,
                            icon: "bell.slash"
                        )
                    }

                    HMSettingsGroup(header: "提醒类型", footer: footerText) {
                        toggleRow(.completion)
                        HMDivider(leadingInset: 14)
                        toggleRow(.failure)
                        HMDivider(leadingInset: 14)
                        toggleRow(.attention)
                    }

                    restoreButton
                }
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.top, 12)
                .padding(.bottom, 24)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("任务提醒")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        HMHaptics.tap()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        save()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .tint(HMColor.accent)
        .hmSolidSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var targetIconName: String {
        if case .workspace = context.target { return "folder.fill" }
        return "bubble.left.fill"
    }

    private var targetHeader: some View {
        HStack(alignment: .center, spacing: 11) {
            HMIconTile(systemName: targetIconName,
                       tint: HMColor.textSecondary,
                       size: 34,
                       iconSize: 13)
            VStack(alignment: .leading, spacing: 2) {
                Text(context.targetKindLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(HMColor.textTertiary)
                Text(context.displayTitle)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
        .accessibilityElement(children: .combine)
    }

    private var footerText: String {
        let base: String
        switch context.target {
        case .workspace:
            base = "未单独设置时跟随全局默认；保存后只覆盖这个工作区的三类提醒。"
        case .session:
            base = "未单独设置时先跟随所在工作区的覆盖，再回退全局默认；保存后只覆盖这个会话的三类提醒。"
        }
        return base + " 仅保存在本机，不写入远程电脑或服务器；总开关关闭时全部不弹。"
    }

    private func toggleRow(_ category: TaskNotificationCategory) -> some View {
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(category.title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                Text(category.detail)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(HMColor.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(
                get: { values[category] },
                set: { newValue in
                    HMHaptics.select()
                    values[category] = newValue
                }
            ))
            .labelsHidden()
            .tint(HMColor.accent)
            .accessibilityLabel(category.title)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(minHeight: 56)
    }

    private var restoreButton: some View {
        Button {
            HMHaptics.tap()
            preferences.clearOverride(scope: context.scope, target: context.target)
            dismiss()
        } label: {
            HStack(alignment: .center, spacing: 10) {
                HMSettingGlyph(systemName: "arrow.uturn.backward", tint: HMColor.textSecondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("恢复跟随全局")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(hasOverride ? HMColor.textPrimary : HMColor.textTertiary)
                    Text("清除此目标的单独设置，按工作区 / 全局默认生效")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(HMColor.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(minHeight: 52)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!hasOverride)
        .opacity(hasOverride ? 1 : 0.6)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
        .accessibilityLabel("恢复跟随全局")
        .accessibilityHint(hasOverride ? "清除此目标的单独提醒设置" : "当前已跟随全局默认")
    }

    private func save() {
        HMHaptics.tap()
        preferences.saveOverride(values, scope: context.scope, target: context.target)
        HMHaptics.success()
        dismiss()
    }
}
