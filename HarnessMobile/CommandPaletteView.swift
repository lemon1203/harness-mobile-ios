import SwiftUI

// MARK: - 共享模型 / 图标

/// 聊天页底部命令反馈条的数据（/compact、/goal 等官方命令返回的文本）。
struct HMChatCommandNotice: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let isError: Bool
}

/// 按官方命令名选择 SF Symbol（只影响图标；命令名称、说明、参数提示全部来自官方 commands/list）。
func slashCommandSymbol(_ name: String) -> String {
    switch name.lowercased() {
    case "compact": return "arrow.down.right.and.arrow.up.left"
    case "goal": return "scope"
    case "plan": return "list.bullet.rectangle"
    case "feedback": return "exclamationmark.bubble"
    case "export": return "square.and.arrow.up"
    case "permission", "permissions": return "checkmark.shield"
    default: return "terminal"
    }
}

// MARK: - 输入 / 触发的斜杠命令候选面板

/// 输入框以 `/` 开头时浮在输入栏上方的命令候选（数据来自官方 commands/list）。
struct SlashCommandPanel: View {
    let commands: [SlashCommandOption]
    let query: String
    let onSelect: (SlashCommandOption) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "terminal")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HMColor.accent)
                Text("斜杠命令")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                if !query.isEmpty {
                    Text("/\(query)")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HMColor.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(HMColor.accentSoft, in: Capsule())
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Text("点选填入 · 发送即执行")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(HMColor.textTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)

            HMDivider(leadingInset: 12)

            if commands.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                    Text("没有匹配「/\(query)」的命令")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(commands) { command in
                            Button {
                                onSelect(command)
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    HMIconTile(systemName: slashCommandSymbol(command.name), tint: HMColor.accent, size: 30, iconSize: 12)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text("/\(command.name)")
                                                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(HMColor.textPrimary)
                                                .lineLimit(1)
                                            if command.allowsAttachments {
                                                Image(systemName: "paperclip")
                                                    .font(.system(size: 9.5, weight: .semibold))
                                                    .foregroundStyle(HMColor.textTertiary)
                                                    .accessibilityLabel("可附带图片")
                                            }
                                            Spacer(minLength: 4)
                                            if let hint = command.hint, !hint.isEmpty {
                                                Text(hint)
                                                    .font(.system(size: 10.5, weight: .medium))
                                                    .foregroundStyle(HMColor.textTertiary)
                                                    .lineLimit(1)
                                                    .truncationMode(.tail)
                                            }
                                        }
                                        if !command.description.isEmpty {
                                            Text(command.description)
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(HMColor.textSecondary)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(HMScaleButtonStyle(pressedScale: 0.99))
                            .accessibilityLabel("/\(command.name)，\(command.description)")
                            .accessibilityHint("填入输入框，发送后由官方命令系统直接执行，不经过模型")
                        }
                    }
                    .padding(.vertical, 3)
                }
                .frame(maxHeight: 236)
            }
        }
        .frame(maxWidth: 640, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(HMColor.composerTint))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(HMColor.composerStroke, lineWidth: 0.9)
        )
        .shadow(color: HMColor.shadow, radius: 16, x: 0, y: 8)
    }
}

// MARK: - Agent 预设底部选择面板（官方 agentPresets/list）

struct PresetPickerSheet: View {
    @ObservedObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var busyPresetID: String?
    @State private var loading = false

    var body: some View {
        ZStack {
            HMBackdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header

                    if let error = store.agentPresetError {
                        VStack(alignment: .leading, spacing: 9) {
                            HMNotice(text: error, tone: .error, icon: "exclamationmark.triangle.fill")
                            Button {
                                HMHaptics.tap()
                                Task { await reload() }
                            } label: {
                                Label("重新读取预设列表", systemImage: "arrow.clockwise")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(HMButtonStyle(kind: .secondary, height: 42))
                        }
                    }

                    if store.agentPresets.isEmpty {
                        VStack(spacing: 10) {
                            if loading || store.agentPresetError == nil {
                                ProgressView().tint(HMColor.accent)
                                Text("正在读取官方预设列表…")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(HMColor.textSecondary)
                            } else {
                                Text("没有可用的预设")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(HMColor.textSecondary)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(store.agentPresets) { preset in
                                presetRow(preset)
                            }
                        }
                    }

                    Text("预设列表与名称、说明均由官方引擎返回，App 不硬编码、不改写任何预设的提示词或技能。选择某个预设会用它在后台新建一个空白会话（等价于官方「新建会话时指定 agentPreset」）；带「不可用」标记的预设无法组合，不会提供选择。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.textTertiary)
                        .lineSpacing(2)
                        .padding(.horizontal, 4)
                        .padding(.bottom, 10)
                }
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.top, 10)
                .padding(.bottom, 20)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task { await reload() }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 11) {
            HMIconTile(systemName: "square.stack", tint: HMColor.accent, size: 38, iconSize: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text("Agent 预设")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(HMColor.textPrimary)
                Text("选择后将用该预设新建空白会话 · 当前：\(currentName)")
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

    private var currentName: String {
        if let match = store.agentPresets.first(where: { $0.id == store.selectedPreset }) { return match.name }
        return store.selectedPreset
    }

    private func presetIcon(_ preset: AgentPresetOption) -> String {
        if preset.broken != nil { return "exclamationmark.triangle" }
        switch preset.id {
        case "standard": return "cpu"
        case "chat": return "bubble.left.fill"
        default: return "square.stack"
        }
    }

    @ViewBuilder
    private func presetRow(_ preset: AgentPresetOption) -> some View {
        let isCurrent = preset.id == store.selectedPreset
        let isBroken = preset.broken != nil
        let isBusy = busyPresetID == preset.id
        let disabled = isBroken || isCurrent || busyPresetID != nil || store.isSending
        Button {
            select(preset)
        } label: {
            HStack(alignment: .top, spacing: 11) {
                HMIconTile(systemName: presetIcon(preset), tint: isBroken ? HMColor.warning : (isCurrent ? HMColor.accent : HMColor.textSecondary), size: 34, iconSize: 14)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(preset.name)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                            .lineLimit(1)
                        if isCurrent { HMBadge(text: "当前", tint: HMColor.accent) }
                        if preset.isDefault { HMBadge(text: "默认", tint: HMColor.textSecondary) }
                        if isBroken { HMBadge(text: "不可用", tint: HMColor.warning) }
                        Spacer(minLength: 4)
                    }
                    if preset.name != preset.id {
                        Text(preset.id)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(HMColor.textTertiary)
                            .lineLimit(1)
                    }
                    if let description = preset.description, !description.isEmpty {
                        Text(description)
                            .font(.system(size: 12, weight: .medium))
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
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if isBusy {
                    ProgressView().controlSize(.small).tint(HMColor.accent).padding(.top, 3)
                } else if isCurrent {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(HMColor.accent)
                        .frame(width: 22, height: 22)
                        .background(HMColor.accentSoft, in: Circle())
                        .padding(.top, 2)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isCurrent ? HMColor.accentSurface : HMColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(isCurrent ? HMColor.accent.opacity(0.28) : HMColor.hairline, lineWidth: 0.8)
            )
            .opacity(disabled && !isCurrent ? 0.55 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(disabled)
        .accessibilityLabel("\(preset.name)\(preset.isDefault ? "，默认预设" : "")\(isCurrent ? "，当前预设" : "")\(isBroken ? "，不可用" : "")")
        .accessibilityHint(isCurrent ? "当前已在使用" : (isBroken ? "该预设无法组合，不能选择" : "轻点后用该预设新建空白会话"))
    }

    private func reload() async {
        loading = true
        await store.refreshAgentPresets()
        loading = false
    }

    private func select(_ preset: AgentPresetOption) {
        guard preset.broken == nil, preset.id != store.selectedPreset, busyPresetID == nil, !store.isSending else { return }
        HMHaptics.select()
        busyPresetID = preset.id
        Task {
            await store.switchPreset(preset.id)
            busyPresetID = nil
            if store.selectedPreset == preset.id {
                HMHaptics.success()
                dismiss()
            }
        }
    }
}

// MARK: - 目标操作底部面板（暂停 / 恢复 / 编辑 / 清除）

struct GoalActionSheet: View {
    @ObservedObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var draftObjective = ""
    @State private var busyAction: String?
    @State private var errorText: String?
    @State private var confirmClear = false

    private var phaseText: String {
        switch store.goal?.phase ?? "" {
        case "active": return "进行中"
        case "paused": return "已暂停"
        case "blocked": return "已阻塞"
        default: return "已结束"
        }
    }

    private var phaseTint: Color {
        switch store.goal?.phase ?? "" {
        case "active": return HMColor.accent
        case "blocked": return HMColor.warning
        default: return HMColor.textSecondary
        }
    }

    var body: some View {
        ZStack {
            HMBackdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header

                    if let errorText {
                        HMNotice(text: errorText, tone: .error, icon: "exclamationmark.triangle.fill")
                            .transition(.opacity)
                    }

                    if let goal = store.goal {
                        objectiveCard(goal)
                        if editing {
                            editCard(goal)
                        } else {
                            actionsCard(goal)
                        }
                        Text("目标由官方 goal 工具/命令持久化；这里的暂停、恢复、编辑、清除直接调用官方 goals 接口，成功后刷新投影，不做本地假更新。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(HMColor.textTertiary)
                            .lineSpacing(2)
                            .padding(.horizontal, 4)
                    } else {
                        VStack(spacing: 12) {
                            HMIconTile(systemName: "scope", tint: HMColor.textSecondary, size: 52, iconSize: 22)
                            Text("当前会话没有进行中的目标")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(HMColor.textPrimary)
                            Text("可以在支持目标的模式下让 Agent 用目标工具创建目标；目标出现后，这里可暂停、恢复、编辑或清除。")
                                .font(.system(size: 12.5))
                                .foregroundStyle(HMColor.textSecondary)
                                .multilineTextAlignment(.center)
                                .lineSpacing(2)
                                .padding(.horizontal, 20)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 26)
                        .hmCard(radius: 20, fill: HMColor.surface, shadow: false)
                    }
                }
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.top, 10)
                .padding(.bottom, 20)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .confirmationDialog("清除当前目标？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("确认清除目标", role: .destructive) {
                perform("清除目标", dismissOnSuccess: true) {
                    try await store.clearGoal()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清除后模型不会继续朝这个目标推进；会话历史会保留。")
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 11) {
            HMIconTile(systemName: "scope", tint: phaseTint, size: 38, iconSize: 16)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text("目标")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(HMColor.textPrimary)
                    if store.goal != nil {
                        Text(phaseText)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(phaseTint)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(phaseTint.opacity(0.12), in: Capsule())
                    }
                }
                Text("暂停、恢复、编辑或清除当前会话目标")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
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

    private func objectiveCard(_ goal: SessionGoal) -> some View {
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("当前目标")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                    .tracking(0.4)
                Spacer(minLength: 4)
                Text("修订 \(goal.revision)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(HMColor.textTertiary)
            }
            Text(goal.objective)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(HMColor.textPrimary)
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let blocked = goal.blockedMessage, !blocked.isEmpty {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HMColor.warning)
                        .padding(.top, 1)
                    Text(blocked)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private func actionsCard(_ goal: SessionGoal) -> some View {
        return VStack(spacing: 10) {
            if goal.phase == "active" {
                actionButton(title: "暂停目标", subtitle: "暂停后 Agent 不再自动继续推进，可随时恢复", icon: "pause.fill", kind: .primary, busyKey: "暂停目标") {
                    perform("暂停目标", dismissOnSuccess: false) {
                        try await store.pauseGoal()
                    }
                }
            } else {
                actionButton(title: "恢复目标", subtitle: "重新激活并让 Agent 继续朝目标推进", icon: "play.fill", kind: .primary, busyKey: "恢复目标") {
                    perform("恢复目标", dismissOnSuccess: false) {
                        try await store.resumeGoal()
                    }
                }
            }
            actionButton(title: "编辑目标", subtitle: "修改目标内容，阶段与轮次上限保持不变", icon: "pencil", kind: .secondary, busyKey: "编辑目标") {
                HMHaptics.tap()
                errorText = nil
                draftObjective = goal.objective
                withAnimation(.easeOut(duration: 0.18)) { editing = true }
            }
            actionButton(title: "清除目标", subtitle: "移除当前目标，保留会话历史", icon: "xmark.circle", kind: .destructive, busyKey: "清除目标") {
                HMHaptics.tap()
                confirmClear = true
            }
        }
    }

    private func actionButton(title: String, subtitle: String, icon: String, kind: HMButtonStyle.Kind, busyKey: String, action: @escaping () -> Void) -> some View {
        let busy = busyAction == busyKey
        let disabled = busyAction != nil || store.isSending
        return Button {
            action()
        } label: {
            HStack(spacing: 11) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .semibold))
                    Text(subtitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .opacity(0.78)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 6)
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .opacity(0.55)
                }
            }
        }
        .buttonStyle(HMButtonStyle(kind: kind, height: 54))
        .disabled(disabled)
        .opacity(disabled && !busy ? 0.5 : 1)
        .accessibilityLabel(title)
        .accessibilityHint(subtitle)
    }

    private func editCard(_ goal: SessionGoal) -> some View {
        return VStack(alignment: .leading, spacing: 10) {
            HMSettingRowHeader(icon: "pencil", title: "编辑目标", subtitle: "修改完成后点保存；保存失败不会改动当前目标")
            TextField("目标内容", text: $draftObjective, axis: .vertical)
                .lineLimit(3...8)
                .font(.system(size: 15))
                .foregroundStyle(HMColor.textPrimary)
                .tint(HMColor.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.9))
                .disabled(busyAction != nil)
            HStack(spacing: 10) {
                Button {
                    HMHaptics.tap()
                    withAnimation(.easeOut(duration: 0.18)) { editing = false }
                } label: {
                    Text("取消")
                }
                .buttonStyle(HMButtonStyle(kind: .secondary, height: 44, fullWidth: false))
                .disabled(busyAction != nil)

                Button {
                    perform("编辑目标", dismissOnSuccess: false) {
                        try await store.editGoal(objective: draftObjective)
                    }
                } label: {
                    HStack(spacing: 6) {
                        if busyAction == "编辑目标" { ProgressView().controlSize(.small).tint(HMColor.onInk) }
                        Text("保存目标")
                    }
                }
                .buttonStyle(HMButtonStyle(kind: .primary, height: 44))
                .disabled(busyAction != nil || draftObjective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draftObjective.trimmingCharacters(in: .whitespacesAndNewlines) == goal.objective)
            }
        }
        .padding(13)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private func perform(_ busyKey: String, dismissOnSuccess: Bool, action: @escaping () async throws -> Void) {
        guard busyAction == nil else { return }
        busyAction = busyKey
        errorText = nil
        HMHaptics.select()
        Task {
            defer { busyAction = nil }
            do {
                try await action()
                HMHaptics.success()
                withAnimation(.easeOut(duration: 0.18)) {
                    editing = false
                }
                if dismissOnSuccess { dismiss() }
            } catch {
                HMHaptics.error()
                withAnimation(.easeOut(duration: 0.18)) {
                    errorText = error.localizedDescription
                }
            }
        }
    }
}
