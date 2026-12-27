import SwiftUI

/// 设置 → 通知：真实系统权限 + 任务提醒总开关/默认类型 + 诚实的本地通知限制说明。
struct SettingsNotificationsPage: View {
    @EnvironmentObject private var preferences: TaskNotificationPreferences
    @EnvironmentObject private var notifications: TaskNotificationCoordinator
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        SettingsDetailScaffold(title: "通知") {
            VStack(alignment: .leading, spacing: 22) {
                permissionGroup
                taskGroup
                categoryGroup
                limitationsGroup
            }
        }
        .task {
            await notifications.refreshPermission()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { @MainActor in await notifications.refreshPermission() }
            }
        }
    }

    // MARK: - 系统通知权限

    private var permissionGroup: some View {
        HMSettingsGroup(header: "系统通知权限", footer: permissionFooter) {
            HStack(spacing: 10) {
                HMSettingGlyph(systemName: "bell", tint: permissionTint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("通知权限")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(HMColor.textPrimary)
                    Text(notifications.permission.title)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(HMColor.textTertiary)
                }
                Spacer(minLength: 8)
                Text(permissionBadgeText)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(permissionTint)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 56)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("系统通知权限，\(notifications.permission.title)")

            if notifications.permission == .notDetermined {
                HMDivider(leadingInset: 14)
                HStack {
                    Spacer(minLength: 0)
                    Button {
                        HMHaptics.tap()
                        Task { @MainActor in await notifications.requestPermission() }
                    } label: {
                        HStack(spacing: 6) {
                            if notifications.isRequestingPermission {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(HMColor.textPrimary)
                            }
                            Text(notifications.isRequestingPermission ? "正在请求…" : "允许通知")
                        }
                    }
                    .buttonStyle(HMButtonStyle(kind: .secondary, height: 42, fullWidth: false))
                    .disabled(notifications.isRequestingPermission)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 10)
            } else if notifications.permission == .denied {
                HMDivider(leadingInset: 14)
                HStack {
                    Spacer(minLength: 0)
                    Button("前往系统设置") {
                        HMHaptics.tap()
                        notifications.openSystemSettings()
                    }
                    .buttonStyle(HMButtonStyle(kind: .secondary, height: 42, fullWidth: false))
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 10)
            }

            if let error = notifications.permissionError {
                HMDivider(leadingInset: 14)
                HMNotice(text: error, tone: .error, icon: "exclamationmark.triangle.fill")
                    .padding(11)
            }
        }
    }

    private var permissionTint: Color {
        switch notifications.permission {
        case .authorized, .provisional, .ephemeral: return HMColor.success
        case .denied: return HMColor.warning
        case .notDetermined: return HMColor.textSecondary
        }
    }

    private var permissionBadgeText: String {
        switch notifications.permission {
        case .authorized, .provisional, .ephemeral: return "系统已允许"
        case .denied: return "系统已关闭"
        case .notDetermined: return "待授权"
        }
    }

    private var permissionFooter: String {
        switch notifications.permission {
        case .notDetermined:
            return "只有你主动点击「允许通知」或打开「任务提醒」总开关时，系统才会询问是否允许通知。"
        case .denied:
            return "系统已关闭本 App 的通知权限。请在系统设置中允许通知；本 App 不会绕过系统设置，也不会伪造通知。"
        case .authorized, .provisional, .ephemeral:
            return "系统通知权限已允许；实际是否弹出还取决于「任务提醒」总开关与目标级设置。"
        }
    }

    // MARK: - 任务提醒总开关

    private var taskGroup: some View {
        HMSettingsGroup(header: "任务提醒", footer: "默认关闭；只有用户主动开启后才发送本地任务提醒。") {
            toggleRow(title: "开启任务提醒",
                      subtitle: preferences.masterEnabled
                        ? "已开启；仅在系统允许且 App 进程仍在并真实收到状态变化时发送"
                        : "默认关闭；打开时请求系统通知权限",
                      isOn: masterBinding)
            if preferences.masterEnabled && !notifications.permission.allowsDelivery {
                HMDivider(leadingInset: 14)
                HMNotice(
                    text: notifications.permission == .denied
                        ? "系统通知权限已关闭，任务提醒不会弹出；请在上方前往系统设置允许通知。"
                        : "尚未允许系统通知；请在上方点击「允许通知」或在系统弹窗中选择允许。",
                    tone: .warning,
                    icon: "exclamationmark.triangle.fill"
                )
                .padding(11)
            }
        }
    }

    private var masterBinding: Binding<Bool> {
        Binding(get: { preferences.masterEnabled },
                set: { newValue in
                    guard preferences.masterEnabled != newValue else { return }
                    HMHaptics.select()
                    preferences.setMasterEnabled(newValue)
                    if newValue, notifications.permission == .notDetermined {
                        Task { @MainActor in await notifications.requestPermission() }
                    }
                })
    }

    // MARK: - 提醒类型（默认）

    private var categoryGroup: some View {
        HMSettingsGroup(
            header: "提醒类型",
            footer: "三类默认都开启，仅总开关开启时生效。可在单个工作区或会话的「任务提醒…」中单独覆盖；会话覆盖优先于所在工作区覆盖，再回退全局默认。"
        ) {
            categoryRow(.completion)
            HMDivider(leadingInset: 14)
            categoryRow(.failure)
            HMDivider(leadingInset: 14)
            categoryRow(.attention)
        }
    }

    private func categoryRow(_ category: TaskNotificationCategory) -> some View {
        return toggleRow(title: category.title,
                  subtitle: category.detail,
                  isOn: Binding(
                    get: { preferences.defaultEnabled(category) },
                    set: { newValue in
                        HMHaptics.select()
                        preferences.setDefaultEnabled(newValue, for: category)
                    }
                  ))
    }

    // MARK: - 限制说明

    private var limitationsGroup: some View {
        HMSettingsGroup(header: "范围与限制") {
            infoRow(icon: "iphone",
                    text: "当前仅支持本地通知：App 进程仍在运行并真实收到状态变化时才会提醒；进程被系统挂起或结束后不会提醒，启动时也不会扫描补发历史事件。")
            HMDivider(leadingInset: 46)
            infoRow(icon: "lock.shield",
                    text: "锁屏/后台稳定推送（APNs）尚未接入；本页不需要网络请求，也不会上传或写入远程电脑。")
            HMDivider(leadingInset: 46)
            infoRow(icon: "bell.slash",
                    text: "不承诺未读/已读或角标，不修改远程会话状态，也不会伪造通知或补发旧事件。")
            HMDivider(leadingInset: 46)
            infoRow(icon: "desktopcomputer",
                    text: "远程会话的完成/失败提醒仅在该远程会话页面打开并收到实时流时触发；远程「需要处理」来自手机刷新远程列表时电脑端返回的真实 pendingInteraction，未打开/未刷新时收不到属于当前限制。")
        }
    }

    private func toggleRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(HMColor.textPrimary)
                Text(subtitle)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(HMColor.textTertiary)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(HMColor.accent)
                .accessibilityLabel(title)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(minHeight: 54)
    }

    private func infoRow(icon: String, text: String) -> some View {
        return HStack(alignment: .top, spacing: 10) {
            HMSettingGlyph(systemName: icon, tint: HMColor.textSecondary)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}
