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
                                    HMIconTile(systemName: slashCommandSymbol(command.name), tint: HMColor.accent, size: 32, iconSize: 14)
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
        .modifier(HMGlassContainerModifier(cornerRadius: 20))
    }
}

// MARK: - 目标操作底部面板（暂停 / 恢复 / 编辑 / 清除）

struct GoalActionSheet<Store: ConversationStoreProtocol>: View {
    @ObservedObject var store: Store
    /// 模型面板里的记录入口只读，当前目标已清除也可重入；目标条仍走原有操作页。
    var observationsOnly = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editing = false
    @State private var draftObjective = ""
    @State private var busyAction: String?
    @State private var errorText: String?
    @State private var confirmClear = false

    private var phaseText: String {
        GoalBarView.phaseText(for: store.goal?.phase ?? "")
    }

    private var phaseTint: Color {
        switch store.goal?.phase ?? "" {
        case "active": return HMColor.accent
        case "blocked": return HMColor.warning
        default: return HMColor.textSecondary
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: HMSheetMetrics.sectionSpacing) {
                    if !observationsOnly {
                        currentGoalContent
                    }
                    if store.hasObservedGoalHistory {
                        GoalObservationList(entries: store.goalObservations)
                    }
                }
                .padding(.horizontal, HMSheetMetrics.pageHorizontalPadding)
                .padding(.top, HMSheetMetrics.pageTopPadding)
                .padding(.bottom, HMSheetMetrics.pageBottomPadding)
                .frame(maxWidth: HMSheetMetrics.maxWidth)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle(observationsOnly ? "目标观察记录" : "目标")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HMSheetCloseButton(accessibilityLabel: observationsOnly ? "关闭目标观察记录" : "关闭目标") {
                        dismiss()
                    }
                }
            }
        }
        .hmSolidSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .confirmationDialog("清除当前目标？", isPresented: $confirmClear, titleVisibility: .visible) {
            if !observationsOnly && store.capabilities.canEditGoal {
                Button("确认清除目标", role: .destructive) {
                    perform("清除目标", dismissOnSuccess: true) {
                        try await store.clearGoal()
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清除后模型不会继续朝这个目标推进；会话历史会保留。")
        }
    }

    @ViewBuilder
    private var currentGoalContent: some View {
        HStack(spacing: 6) {
            Image(systemName: "scope").font(.system(size: 13, weight: .medium)).foregroundStyle(phaseTint)
            if store.goal != nil {
                Text(phaseText).font(.system(size: 12, weight: .medium)).foregroundStyle(phaseTint)
            }
            Text(store.capabilities.canEditGoal ? "暂停、恢复、编辑或清除当前会话目标" : "查看当前会话目标内容")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(1)
        }
        if let errorText {
            HMNotice(text: errorText, tone: .error, icon: "exclamationmark.triangle.fill")
                .transition(.opacity)
        }
        if !store.capabilities.canEditGoal {
            HMNotice(text: "当前连接不支持修改目标，仅可查看。", tone: .info)
        }
        if let goal = store.goal {
            objectiveCard(goal)
            if store.capabilities.canEditGoal {
                if editing {
                    editCard(goal)
                } else {
                    actionsCard(goal)
                }
                Text("目标由官方 goal 工具/命令持久化；这里的暂停、恢复、编辑、清除直接调用官方 goals 接口，成功后刷新投影，不做本地假更新。")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineSpacing(2)
                    .padding(.horizontal, 4)
            }
        } else {
            VStack(spacing: 12) {
                HMIconTile(systemName: "scope", tint: HMColor.textSecondary, size: 58, iconSize: 24)
                Text("当前会话没有进行中的目标")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                if store.capabilities.canEditGoal {
                    Text("可以在支持目标的模式下让 Agent 用目标工具创建目标；目标出现后，这里可暂停、恢复、编辑或清除。")
                        .font(.system(size: 14))
                        .foregroundStyle(HMColor.textSecondary)
                        .multilineTextAlignment(.center)
                        .lineSpacing(2)
                        .padding(.horizontal, 20)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 26)
            .hmCard(radius: 22, fill: HMColor.surface, shadow: false)
        }
    }

    private func objectiveCard(_ goal: SessionGoal) -> some View {
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("当前目标")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                    .tracking(0.4)
                if let rounds = goal.roundText {
                    Text(rounds)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                }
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
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { editing = true }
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
                        .font(.system(size: 15, weight: .semibold))
                    Text(subtitle)
                        .font(.system(size: 14, weight: .medium))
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
            HStack(spacing: 10) {
                HMIconTile(systemName: "pencil", tint: HMColor.textSecondary, size: 22, iconSize: 15)
                VStack(alignment: .leading, spacing: 2) {
                    Text("编辑目标")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(HMColor.textPrimary)
                    Text("修改完成后点保存；保存失败不会改动当前目标")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            TextField("目标内容", text: $draftObjective, axis: .vertical)
                .lineLimit(3...8)
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(HMColor.textPrimary)
                .tint(HMColor.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(HMColor.field, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .disabled(busyAction != nil)
            HStack(spacing: 10) {
                Button {
                    HMHaptics.tap()
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { editing = false }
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
        guard !observationsOnly, store.capabilities.canEditGoal, busyAction == nil else { return }
        busyAction = busyKey
        errorText = nil
        HMHaptics.select()
        Task {
            defer { busyAction = nil }
            do {
                try await action()
                HMHaptics.success()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    editing = false
                }
                if dismissOnSuccess { dismiss() }
            } catch {
                HMHaptics.error()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    errorText = error.localizedDescription
                }
            }
        }
    }
}

/// 展示观察顺序，不根据收包时间伪造目标变更时间；清除项只引用最后一次看到的正文。
private struct GoalObservationList: View {
    let entries: [GoalObservation]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            Text("本次运行观察到的目标变化")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
                .accessibilityAddTraits(.isHeader)
            Text("仅保留本次打开会话时看到的最近 \(GoalObservationHistory.limit) 条，最新在前。这不是完整历史；重启、切换会话或未打开期间的变化可能缺失。")
                .font(.system(size: 14))
                .foregroundStyle(HMColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(entries) { entry in
                observationCard(entry)
            }
        }
    }

    @ViewBuilder
    private func observationCard(_ entry: GoalObservation) -> some View {
        let goal = entry.goal
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.isClear ? "已清除目标" : GoalBarView.phaseText(for: goal.phase))
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(HMColor.textPrimary)
            Text(goal.objective)
                .font(.system(size: 14))
                .foregroundStyle(HMColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if !entry.isClear {
                if let blocked = goal.blockedMessage, !blocked.isEmpty {
                    Text(blocked)
                        .font(.system(size: 14))
                        .foregroundStyle(HMColor.textSecondary)
                }
                HStack(spacing: 10) {
                    if goal.revision > 0 { Text("修订 \(goal.revision)") }
                    if let rounds = goal.roundText { Text(rounds) }
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
        .accessibilityElement(children: .combine)
    }
}
