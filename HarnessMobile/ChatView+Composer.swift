import SwiftUI
import UIKit
import PhotosUI
import Combine

extension ChatView {

    // MARK: - 输入栏（多行输入 + 附件 / 权限 / 模型 / 发送停止工具栏）

    @ViewBuilder
    internal var composer: some View {
        if store.capabilities.canSend {
            writableComposer
        } else {
            remoteReadOnlyBar
        }
    }

    /// 只读后端底栏：不渲染 TextField、附件、发送/停止、模型/权限等任何可写入口。
    private var remoteReadOnlyBar: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "lock.shield")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(HMColor.textSecondary)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(store.showsNewSessionWelcome ? "当前无法新建会话" : "只读历史 · 来自电脑端会话")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                Text(store.showsNewSessionWelcome
                     ? (store.welcomeDisabledReason ?? "连接恢复或获得写入权限后即可开始新会话。")
                     : "不支持在此发送、审批或编辑；电脑端继续对话后，这里会自动更新。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(HMColor.hairline, lineWidth: 0.8)
        )
        .padding(.horizontal, 13)
        .padding(.top, 6)
        .padding(.bottom, showsSessionStatsBar ? 0 : (isKeyboardVisible ? 6 : 12))
        .accessibilityElement(children: .combine)
    }

    private var writableComposer: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.capabilities.supportsComposerAttachments, let candidate = screenshotCoordinator.candidate {
                recentScreenshotChip(candidate)
                    .padding(.bottom, 6)
            }
            if store.capabilities.supportsComposerAttachments, !pendingImages.isEmpty {
                attachmentTray
                    .padding(.bottom, 6)
            }
            if store.capabilities.supportsFileAttachments, !pendingFiles.isEmpty {
                fileTray
                    .padding(.bottom, 6)
            }
            if store.capabilities.supportsComposerAttachments, let imageError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(HMColor.warning)
                    Text(imageError)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HMColor.danger)
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 6)
            }

            // 整块输入栏只一层玻璃；外层固定三子视图（输入 / leading / trailing），
            // 控件不按 composerActive 条件增删，聚焦与光标在折叠↔展开间保持稳定。
            VStack(alignment: .leading, spacing: 0) {
                HMComposerMorphLayout(progress: composerActive ? 1 : 0) {
                    ZStack(alignment: .topLeading) {
                        if draft.isEmpty {
                            Text(composerActive
                                 ? composerPlaceholderText
                                 : "发消息")
                                 .font(.system(size: 16 * settings.chatFontScale))
                                 .foregroundStyle(HMColor.textTertiary)
                                .lineLimit(1)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        TextField("", text: draftBinding, axis: .vertical)
                            .lineLimit(1...6)
                            .textFieldStyle(.plain)
                            .font(.system(size: 16 * settings.chatFontScale))
                            .foregroundStyle(HMColor.textPrimary)
                            .tint(HMColor.accent)
                            .disabled(!store.isReady)
                            .focused($composerFocused)
                            .accessibilityLabel("消息输入")
                    }
                    .background(
                        // 折叠态把输入区可点高度扩到 44pt；背景在 TextField 之下，不阻挡点击/光标。
                        Color.clear
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                guard !composerFocused, store.isReady else { return }
                                composerFocused = true
                            }
                    )
                    HStack(spacing: 2) {
                        attachButton
                        // 折叠态不渲染新 chips：44pt 单排仅 + / 占位文字 / mic / send，绝不盖住或拦截输入。
                        if composerActive {
                            agentChip
                        }
                        if !store.hidesModelChip {
                            modelChip
                        }
                        if composerActive {
                            if !store.hidesPermissionChip {
                                permissionChip
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 2) {
                        if canSendBusy {
                            // 忙发时优先保证模式胶囊 / Stop / 忙发三枚 44×44 控件不挤压；隐藏未接入的占位 mic。
                            busyModeChip
                            if store.capabilities.canStop {
                                stopButton
                            }
                        } else {
                            micButton
                        }
                        sendOrStopButton
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, composerActive ? 0 : 6)
            .padding(.bottom, 6)
            .modifier(HMGlassContainerModifier(cornerRadius: 28))
            .animation(composerMorphAnimation, value: composerActive)
            .padding(.horizontal, 13)
            // 根视图已忽略 container 底部安全区：有统计条时由统计条紧接并负责底部显式留白；
            // 无统计条且键盘隐藏保留 12pt；键盘可见保留 6pt，不贴死键盘。
            .padding(.bottom, showsSessionStatsBar ? 0 : (isKeyboardVisible ? 6 : 12))
            .padding(.top, 4)
        }
    }

    private var attachButton: some View {
        let attachEnabled = store.isReady && (!store.isSending || store.capabilities.supportsBusySend) && !store.busySendInFlight
        return Button {
            HMHaptics.tap()
            if store.capabilities.supportsComposerAttachments {
                showAttachmentMenu = true
            } else {
                showComposerPlaceholder("远程附件与命令入口待接入")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 17, weight: .medium))
                .imageScale(.large)
                .foregroundStyle(HMColor.textPrimary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!attachEnabled)
        .opacity(attachEnabled ? 1 : 0.4)
        .accessibilityLabel(attachButtonAccessibilityLabel)
    }

    /// 展开态输入栏占位按能力区分：本机保持原长文案；仅图片能力提示图片；无附件能力保持诚实占位。
    private var composerPlaceholderText: String {
        if store.capabilities.supportsFileAttachments && store.capabilities.supportsLocalFileUpload {
            return "发消息或创建任务，/ 调用指令，@ 文件或对话"
        }
        if store.capabilities.supportsFileAttachments {
            return "发消息、添加图片或文件…"
        }
        if store.capabilities.supportsComposerAttachments {
            return "发消息或添加图片…"
        }
        return "发消息给远程 Agent…"
    }

    private var attachButtonAccessibilityLabel: String {
        if store.capabilities.supportsFileAttachments && store.capabilities.supportsLocalFileUpload {
            return "添加图片、拍照、文件或斜杠命令"
        }
        if store.capabilities.supportsFileAttachments {
            return "添加图片、拍照或文件"
        }
        if store.capabilities.supportsComposerAttachments {
            return "添加图片或拍照"
        }
        return "远程附件与命令入口待接入"
    }

    /// Agent/模式 chip（规范 3.1.2）：仅 host 实际返回 presets 时显示，远程未接入时隐藏，不放假按钮。
    /// 只有聊天预设（无可切换的非 chat 预设）时同样隐藏，避免点开后退回硬编码「标准模式」的假入口。
    @ViewBuilder
    private var agentChip: some View {
        if !store.hidesAgentChip,
           store.agentPresets.contains(where: { $0.id != "chat" && $0.broken == nil }) {
            Button {
                HMHaptics.tap()
                if let openModePanel = onOpenModePanel {
                    openModePanel()
                } else {
                    showModeSheet = true
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10, weight: .semibold))
                    // 窄屏降级为图标，保证 modelChip/mic/send 不被挤压。
                    if horizontalSizeClass != .compact {
                        Text(HMPresetDisplay.name(for: store.selectedPreset,
                                                  officialName: store.agentPresets.first(where: { $0.id == store.selectedPreset })?.name))
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(HMColor.textSecondary)
                .frame(minWidth: horizontalSizeClass == .compact ? 44 : nil, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .disabled(store.isSending || !store.isReady)
            .opacity(store.isSending || !store.isReady ? 0.55 : 1)
            .accessibilityLabel("切换 Agent 模式")
        }
    }

    /// 权限 chip（规范 3.1.2）：本机/远程统一弹 `PermissionPickerSheet`（危险档位仍走二次确认）。
    private var permissionChip: some View {
        let info = permissionInfoProvider?()
        let rawValue = info != nil ? (info?.loaded == true ? (info?.value ?? "") : "read-only") : store.currentPermission
        let displayName = info?.name ?? store.currentPermissionDisplayName
        let glyphValue = hmPermissionChipGlyphValue(rawValue)
        let danger = glyphValue == "danger-full-access" || glyphValue == "auto"
        return Button {
            HMHaptics.tap()
            // 远程按需重试：打开面板时若 options 仍空，立即再尝试加载（门控/在途由回调侧记录与调度）。
            onPermissionPanelOpened?()
            showPermissionPicker = true
        } label: {
            HStack(spacing: 4) {
                HMPermissionGlyph(value: glyphValue, size: 22)
                if horizontalSizeClass != .compact {
                    Text(displayName)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(danger ? HMColor.warning : HMColor.textSecondary)
            .frame(minWidth: horizontalSizeClass == .compact ? 44 : nil, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(!store.isReady)
        .opacity(store.isReady ? 1 : 0.55)
        .accessibilityLabel("Agent 权限：\(displayName)，轻点查看或切换")
    }

    /// 把远端/旧版权限值映射到 HMPermissionStyle 已知档位，避免 readonly 落到未知 ellipsis 图标。
    private func hmPermissionChipGlyphValue(_ value: String) -> String {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "read-only", "readonly": return "read-only"
        case "workspace-write": return "workspace-write"
        case "danger-full-access": return "danger-full-access"
        case "auto": return "auto"
        case "custom": return "custom"
        default: return "custom"
        }
    }

    private var modelChip: some View {
        Button {
            HMHaptics.tap()
            if let openModelPanel = onOpenModelPanel {
                openModelPanel()
            } else {
                toggleModelPanel()
            }
        } label: {
            HStack(spacing: 5) {
                Text(store.selectedModel?.name ?? "选择模型")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let current = store.selectedModel, !current.efforts.isEmpty {
                    let effort = store.selectedEffort ?? current.defaultEffort ?? ""
                    if !effort.isEmpty {
                        Text(effort.uppercased())
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(HMColor.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(HMColor.accentSoft, in: Capsule())
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .frame(height: 44)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!composerActive || !store.isReady)
        .opacity(composerActive ? (store.isReady ? 1 : 0.55) : 0)
        .offset(y: composerActive ? 0 : 6)
        .blur(radius: composerActive ? 0 : 3)
        .allowsHitTesting(composerActive)
        .accessibilityHidden(!composerActive)
        .layoutPriority(1)
        .accessibilityLabel("模型：\(store.selectedModel?.name ?? "未选择")，轻点切换模型")
    }

    private var micButton: some View {
        Button {
            HMHaptics.tap()
            showComposerPlaceholder("语音输入暂未接入")
        } label: {
            Image(systemName: "mic")
                .font(.system(size: 17, weight: .medium))
                .imageScale(.large)
                .foregroundStyle(HMColor.textSecondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("语音输入暂未接入")
    }

    private func showComposerPlaceholder(_ text: String) {
        onShowNotice?(text, .info)
    }

    /// 权限选择 sheet 完全收起后再处理选择：危险权限继续走原有 confirmationDialog 二次确认，其余直接调用原 setPermission。
    internal func handlePendingPermissionChoice() {
        guard let option = pendingPermissionChoice else { return }
        pendingPermissionChoice = nil
        if option.value == "danger-full-access" || option.value == "auto" {
            pendingPermission = option
        } else {
            Task { await applyPermissionChange(option.value) }
        }
    }

    /// 统一执行权限切换并给出可见失败提示：本机读 store.errorText，远程经 provider 读 remotePermissionErrorText。
    @MainActor
    internal func applyPermissionChange(_ value: String) async {
        await store.setPermission(value)
        let info = permissionInfoProvider?()
        let message = info != nil ? info?.errorMessage : store.errorText
        if let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            onShowNotice?("切换权限失败：\(message)", .warning)
        }
    }

    @ViewBuilder
    internal var pendingBusyStrip: some View {
        if showsPendingBusyStrip {
            HMBusyQueueStrip(store: store, localItems: pendingForCurrentSession)
        }
    }

    /// bottomColumn 第 6 槽门控（ChatView.swift 唯一调用点）：能力位 + 真实数据（本地乐观项或权威排队项）。
    internal var showsPendingBusyStrip: Bool {
        guard store.capabilities.supportsBusySend else { return false }
        return !pendingForCurrentSession.isEmpty || !store.queuedBusyItems.isEmpty
    }

    private var busyModeChip: some View {
        let mode = effectiveBusyMode
        return Button {
            HMHaptics.select()
            let next = mode.opposite
            busyModeOverride = (next == store.busyEnterMode) ? nil : next
        } label: {
            HStack(spacing: 4) {
                Image(systemName: mode.icon)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(mode.shortTitle)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 8, weight: .bold))
                    .opacity(0.65)
            }
            .foregroundStyle(busyModeOverride == nil ? HMColor.textSecondary : HMColor.accent)
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(HMColor.fillSoft, in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(store.busySendInFlight)
        .opacity(store.busySendInFlight ? 0.5 : 1)
        .accessibilityLabel("本次繁忙发送方式：\(mode.title)")
        .accessibilityHint("当前默认：\(store.busyEnterMode.title)；轻点切换为\(mode.opposite.title)")
    }

    private var stopButton: some View {
        Button {
            HMHaptics.press()
            store.cancelCurrentTurn()
        } label: {
            ZStack {
                Circle()
                    .fill(HMColor.ink)
                    .frame(width: 34, height: 34)
                Image(systemName: "stop.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(HMColor.onInk)
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: store.showsNewSessionWelcome ? "取消首次发送（保留草稿）" : "停止生成"))
    }

    private func sendCircle(enabled: Bool) -> some View {
        return ZStack {
            Circle()
                .fill(HMColor.ink)
                .frame(width: 34, height: 34)
            Image(systemName: "arrow.up")
                .font(.system(size: 17, weight: .medium))
                .imageScale(.medium)
                .foregroundStyle(HMColor.onInk)
        }
        .compositingGroup()
        .opacity(enabled ? 1 : 0.3)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var sendOrStopButton: some View {
        // 忙时发送在途（含当前回复已结束、回执未落定的窗口）优先占用主按钮：Stop（当前回复仍在生成）或进度占位，
        // 不落到普通发送按钮，避免回执落定前重复发送同一份草稿。
        if !isRunningCommand && store.busySendInFlight {
            if store.isSending && store.capabilities.canStop {
                // 忙时发送上传/等待回执期间仍保留“停止生成”按钮：大图/文件上传时也能停止当前回复。
                stopButton
            } else {
                ZStack {
                    Circle()
                        .fill(HMColor.ink)
                        .frame(width: 34, height: 34)
                    ProgressView()
                        .controlSize(.mini)
                        .tint(HMColor.onInk)
                }
                .frame(width: 44, height: 44)
                .accessibilityLabel("正在发送当前草稿")
            }
        } else if store.isSending && store.capabilities.supportsBusySend && !isRunningCommand && canSendBusy {
            Button {
                sendBusyDraft()
            } label: {
                sendCircle(enabled: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("以\(effectiveBusyMode.title)方式发送当前草稿")
        } else if store.isSending && store.capabilities.canStop {
            stopButton
        } else if isRunningCommand {
            ProgressView()
                .controlSize(.small)
                .tint(HMColor.textSecondary)
                .frame(width: 44, height: 44)
                .accessibilityLabel("正在执行命令")
        } else {
            Button {
                sendDraft()
            } label: {
                sendCircle(enabled: canSend)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("发送")
        }
    }

    private func toggleModelPanel() {
        withAnimation(panelAnimation) { showModelPanel.toggle() }
    }

    private func closeModelPanel() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { showModelPanel = false }
    }

    private func sendDraft() {
        guard canSend else { return }
        let files = pendingFiles
        let rawDraft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let images = pendingImages.map(\.data)
        let text = store.capabilities.supportsLocalFileUpload
            ? composedPromptText(base: draft, files: files)
            : draft
        if let command = matchedSlashCommand(in: rawDraft) {
            guard !isRunningCommand else { return }
            if !files.isEmpty {
                HMHaptics.warning()
                showCommandNotice("斜杠命令暂不支持附带文件，请先移除文件再执行。", isError: true, autoDismiss: false)
                return
            }
            if !images.isEmpty, !command.allowsAttachments {
                HMHaptics.warning()
                showCommandNotice("「/\(command.name)」不支持附带图片，请先移除图片再执行。", isError: true, autoDismiss: false)
                return
            }
            store.clearDraft(for: draftKey)
            imageError = nil
            HMHaptics.tap()
            closeModelPanel()
            isRunningCommand = true
            Task {
                let result = await store.executeSlashCommand(rawDraft, images: images)
                isRunningCommand = false
                presentCommandResult(result, commandName: command.name)
            }
            return
        }
        imageError = nil
        HMHaptics.tap()
        closeModelPanel()
        followBottom = true
        scrollRequest &+= 1
        commandNotice = nil
        // 草稿由 ConversationStore.send 在确认接受后清空；session/prompt 失败时自动还原到原会话草稿。
        store.send(text, images: images, busyMode: nil)
    }

    private func sendBusyDraft() {
        guard canSendBusy else { return }
        let files = pendingFiles
        let images = pendingImages.map(\.data)
        let text = store.capabilities.supportsLocalFileUpload
            ? composedPromptText(base: draft, files: files)
            : draft
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && images.isEmpty && files.isEmpty { return }
        if matchedSlashCommand(in: draft.trimmingCharacters(in: .whitespacesAndNewlines)) != nil {
            HMHaptics.warning()
            showCommandNotice("生成中暂不能执行斜杠命令，请先停止或等当前回复完成后再发送。", isError: true, autoDismiss: false)
            return
        }
        HMHaptics.tap()
        closeModelPanel()
        followBottom = true
        scrollRequest &+= 1
        store.send(text, images: images, busyMode: effectiveBusyMode)
    }


}

// MARK: - 输入栏折叠 / 展开可动画布局（参考 OpenCode `ComposerLayout`）

/// 三个稳定子视图（输入、leading(+ 与模型 chip)、trailing(mic 与发送/停止)）只改变位置/尺寸，
/// 不替换身份，聚焦与光标在折叠↔展开之间保持一致；mic 永远在 trailing，modelChip 常驻 leading。
/// - collapsed：整体 44pt，文本垂直居中、x≈52，+ 在左、mic + 发送/停止在右；
/// - expanded：inputHeight + topInset(12) + rowGap(8) + 控件行 44，inputY = minY + 12，
///   控件顶 = maxY - 44（文本底↔控件 8pt gap），文本左对齐到 x≈11。
private struct HMComposerMorphLayout: Layout, Animatable {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private static let collapsedHeight: CGFloat = 44
    private static let expandedTopInset: CGFloat = 12
    private static let expandedRowGap: CGFloat = 8
    private static let controlsHeight: CGFloat = 44
    private static let collapsedTextX: CGFloat = 52
    private static let expandedTextX: CGFloat = 11
    private static let expandedRightInset: CGFloat = 4

    private func textWidth(width: CGFloat, trailingWidth: CGFloat, progress p: CGFloat) -> CGFloat {
        let collapsed = width - Self.collapsedTextX - trailingWidth - 8
        let expanded = width - Self.expandedTextX - Self.expandedRightInset
        return max(40, collapsed + (expanded - collapsed) * p)
    }

    private func measuredInputHeight(_ subview: LayoutSubviews.Element, width: CGFloat) -> CGFloat {
        // TextField 实测高度，不设 6*24 硬上限，适配 chatFontScale 与动态大字。
        max(24, subview.sizeThatFits(.init(width: width, height: nil)).height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        let p = min(max(progress, 0), 1)
        let trailingWidth = subviews[2].sizeThatFits(.init(width: nil, height: Self.controlsHeight)).width
        let inputHeight = measuredInputHeight(subviews[0],
                                              width: textWidth(width: width, trailingWidth: trailingWidth, progress: p))
        let collapsed = max(Self.collapsedHeight, inputHeight)
        let expanded = inputHeight + Self.expandedTopInset + Self.expandedRowGap + Self.controlsHeight
        return CGSize(width: width, height: collapsed + (expanded - collapsed) * p)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let p = min(max(progress, 0), 1)
        let width = bounds.width
        let trailingWidth = subviews[2].sizeThatFits(.init(width: nil, height: Self.controlsHeight)).width
        let textX = Self.collapsedTextX + (Self.expandedTextX - Self.collapsedTextX) * p
        let textW = textWidth(width: width, trailingWidth: trailingWidth, progress: p)
        let inputHeight = measuredInputHeight(subviews[0], width: textW)
        let collapsedHeight = max(Self.collapsedHeight, inputHeight)
        let expandedHeight = inputHeight + Self.expandedTopInset + Self.expandedRowGap + Self.controlsHeight
        let totalHeight = collapsedHeight + (expandedHeight - collapsedHeight) * p
        let collapsedInputTop = bounds.minY + (collapsedHeight - inputHeight) / 2
        let expandedInputTop = bounds.minY + Self.expandedTopInset
        let inputTop = collapsedInputTop + (expandedInputTop - collapsedInputTop) * p
        let controlsTop = bounds.minY + totalHeight - Self.controlsHeight
        subviews[0].place(
            at: CGPoint(x: bounds.minX + textX, y: inputTop),
            proposal: .init(width: textW, height: inputHeight)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: controlsTop),
            proposal: .init(width: max(44, width - trailingWidth), height: Self.controlsHeight)
        )
        subviews[2].place(
            at: CGPoint(x: bounds.maxX - trailingWidth, y: controlsTop),
            proposal: .init(width: trailingWidth, height: Self.controlsHeight)
        )
    }
}
