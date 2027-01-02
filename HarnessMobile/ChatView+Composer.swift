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
        let key = draftKey
        let inputID = HMComposerInputID(store: store, key: key)
        let text = store.draftText(for: key)
        let capabilities = store.capabilities
        let images = capabilities.supportsComposerAttachments ? store.draftImages(for: key) : []
        let files = capabilities.supportsFileAttachments ? store.draftFiles(for: key) : []
        let active = composerActive
        let importing = HMComposerImports.shared.current(for: key)
        let limitError = attachmentLimitError(imageCount: images.count, files: files)
        let sendBlock = importing == nil ? limitError : "正在处理附件"
        // canSend / canSendBusy 都会遍历草稿去空白；只求当前发送模式一次，点击时仍实时复核。
        let busy = store.isSending && !store.busySendInFlight && canSendBusy
        return VStack(alignment: .leading, spacing: 0) {
            if capabilities.supportsComposerAttachments, let candidate = screenshotCoordinator.candidate {
                recentScreenshotChip(candidate, key: key, atLimit: images.count >= maxDraftImages)
                    .padding(.bottom, 6)
            }
            if !images.isEmpty {
                HMComposerImageTray(store: store, key: key, images: images, imagePreview: imagePreview,
                                    removable: store.composerCanRemoveAttachments)
                    .padding(.bottom, 6)
            }
            if !files.isEmpty {
                HMComposerFileTray(store: store, key: key, files: files, removable: store.composerCanRemoveAttachments)
                    .padding(.bottom, 6)
            }
            if capabilities.supportsComposerAttachments || capabilities.supportsFileAttachments, let message = limitError ?? imageError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(HMColor.warning)
                        .accessibilityHidden(true)
                    Text(message)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HMColor.danger)
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 6)
            }

            // 整块输入栏只一层玻璃；外层固定三子视图（输入 / leading / trailing），
            // 控件不按 composerActive 条件增删，聚焦与光标在折叠↔展开间保持稳定。
            VStack(alignment: .leading, spacing: 0) {
                HMComposerMorphLayout(progress: active ? 1 : 0) {
                    HMComposerDraftField(
                        store: store, inputID: inputID, text: text,
                        placeholder: active && text.isEmpty ? composerPlaceholderText : "发消息",
                        fontSize: 16 * settings.chatFontScale, ready: store.isReady,
                        focus: $composerFocused, retainFocus: retainComposerFocus
                    )
                    HStack(spacing: 2) {
                        attachButton(key: key, importing: importing)
                        // 折叠态不渲染新 chips：44pt 单排仅 + / 占位文字 / mic / send，绝不盖住或拦截输入。
                        if active {
                            agentChip
                        }
                        if !store.hidesModelChip {
                            modelChip(active: active)
                        }
                        if active {
                            if !store.hidesPermissionChip {
                                permissionChip
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 2) {
                        if busy {
                            // 忙发时优先保证模式胶囊 / Stop / 忙发三枚 44×44 控件不挤压；隐藏未接入的占位 mic。
                            busyModeChip
                            if store.capabilities.canStop {
                                stopButton
                            }
                        } else {
                            micButton
                        }
                        sendOrStopButton(busy: busy, attachmentBlock: sendBlock, key: key)
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, active ? 0 : 6)
            .padding(.bottom, 6)
            .modifier(HMGlassContainerModifier(cornerRadius: 28))
            .animation(composerMorphAnimation, value: active)
            .padding(.horizontal, 13)
            // 根视图已忽略 container 底部安全区：有统计条时由统计条紧接并负责底部显式留白；
            // 无统计条且键盘隐藏保留 12pt；键盘可见保留 6pt，不贴死键盘。
            .padding(.bottom, showsSessionStatsBar ? 0 : (isKeyboardVisible ? 6 : 12))
            .padding(.top, 4)
        }
    }

    @ViewBuilder
    private func attachButton(key: String, importing: HMComposerImports.Lease?) -> some View {
        let attachEnabled = importing != nil || store.composerCanAddAttachments
        Button {
            guard draftKey == key else { return }
            if let importing {
                guard HMComposerImports.shared.owns(importing) else { return }
                HMComposerImports.shared.cancel(for: key)
                imageError = "附件导入已取消"
                return
            }
            guard store.composerCanAddAttachments else { return }
            HMHaptics.tap()
            showAttachmentMenu = true
        } label: {
            Group {
                if importing != nil {
                    ZStack {
                        ProgressView().tint(HMColor.textSecondary)
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                            .foregroundStyle(HMColor.textPrimary)
                    }
                } else {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .medium))
                        .imageScale(.large)
                        .foregroundStyle(HMColor.textPrimary)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!attachEnabled)
        .opacity(attachEnabled ? 1 : 0.4)
        .accessibilityLabel(importing != nil ? "取消附件导入" : attachButtonAccessibilityLabel)
        .accessibilityValue(importing != nil ? "正在处理附件" : "")
    }

    /// 展开态输入栏占位按能力区分：本机保持原长文案；仅图片能力提示图片；无附件能力保持诚实占位。
    private var composerPlaceholderText: String {
        if store.capabilities.supportsFileAttachments && store.capabilities.supportsLocalFileUpload {
            return "发消息或创建任务，/ 调用指令，@ 文件或对话"
        }
        if store.capabilities.supportsFileAttachments {
            return store.capabilities.supportsComposerAttachments ? "发消息、添加图片或文件…" : "发消息或添加文件…"
        }
        if store.capabilities.supportsComposerAttachments {
            return "发消息或添加图片…"
        }
        return "发消息给远程 Agent…"
    }

    private var attachButtonAccessibilityLabel: String {
        if store.capabilities.supportsFileAttachments && !store.capabilities.supportsComposerAttachments {
            return "添加文件"
        }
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

    private func modelChip(active: Bool) -> some View {
        return Button {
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
        .disabled(!active || !store.isReady)
        .opacity(active ? (store.isReady ? 1 : 0.55) : 0)
        .offset(y: active ? 0 : 6)
        .blur(radius: active ? 0 : 3)
        .allowsHitTesting(active)
        .accessibilityHidden(!active)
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
        .disabled(onShowNotice == nil)
        .accessibilityLabel("语音输入暂未接入")
    }

    private func showComposerPlaceholder(_ text: String) {
        onShowNotice?(text, .info)
    }

    /// 本机多次导航复用一个 store，A → B → A 仅凭相同 sessionID 无法识别旧请求。
    private var permissionNavigation: (sessionID: String?, generation: Int?) {
        (store.currentSessionID, (store as? ConversationStore)?.localNavigationGeneration)
    }

    /// 权限选择 sheet 完全收起后再处理选择：危险权限继续走原有 confirmationDialog 二次确认，其余直接调用原 setPermission。
    internal func handlePendingPermissionChoice() {
        guard let option = pendingPermissionChoice else { return }
        pendingPermissionChoice = nil
        if option.value == "danger-full-access" || option.value == "auto" {
            pendingPermission = option
        } else {
            let key = draftKey
            let navigation = permissionNavigation
            Task { @MainActor in
                guard draftKey == key, permissionNavigation == navigation, !Task.isCancelled else { return }
                await applyPermissionChange(option.value)
            }
        }
    }

    /// 统一执行权限切换并给出可见失败提示：本机读 store.errorText，远程经 provider 读 remotePermissionErrorText。
    @MainActor
    internal func applyPermissionChange(_ value: String) async {
        let key = draftKey
        let navigation = permissionNavigation
        await store.setPermission(value)
        guard draftKey == key, permissionNavigation == navigation, !Task.isCancelled else { return }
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
        let key = draftKey
        return Button {
            guard draftKey == key, store.isSending, store.capabilities.canStop else { return }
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
    private func sendOrStopButton(busy: Bool, attachmentBlock: String?, key: String) -> some View {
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
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("正在发送当前草稿")
            }
        } else if busy {
            Button {
                guard draftKey == key else { return }
                sendBusyDraft()
            } label: {
                sendCircle(enabled: attachmentBlock == nil)
            }
            .buttonStyle(.plain)
            .disabled(attachmentBlock != nil)
            .accessibilityLabel("以\(effectiveBusyMode.title)方式发送当前草稿")
            .accessibilityValue(attachmentBlock ?? "")
        } else if store.isSending && store.capabilities.canStop {
            stopButton
        } else if isRunningCommand {
            ProgressView()
                .controlSize(.small)
                .tint(HMColor.textSecondary)
                .frame(width: 44, height: 44)
                .accessibilityLabel("正在执行命令")
        } else {
            let enabled = attachmentBlock == nil && !store.isSending && canSend
            Button {
                guard draftKey == key else { return }
                sendDraft()
            } label: {
                sendCircle(enabled: enabled)
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .accessibilityLabel("发送")
            .accessibilityValue(attachmentBlock ?? "")
        }
    }

    private func toggleModelPanel() {
        withAnimation(panelAnimation) { showModelPanel.toggle() }
    }

    private func closeModelPanel() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { showModelPanel = false }
    }

    /// 旧发送失败可能在新附件入稿之后才回填。保留两批供用户取舍，移除到限额内即解除门禁。
    private func attachmentLimitError(imageCount: Int, files: [PendingFileAttachment]) -> String? {
        if imageCount > maxDraftImages { return "每条消息最多附带 \(maxDraftImages) 张图片，请先移除部分图片" }
        return HMComposerFileLimits.violation(files.lazy.map(\.byteCount))
    }

    private func sendDraft() {
        guard !store.composerIsPreparingAttachments, canSend else { return }
        let files = pendingFiles
        let attachments = pendingImages
        guard attachmentLimitError(imageCount: attachments.count, files: files) == nil else { return }
        let base = draft
        let rawDraft = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let images = attachments.map(\.data)
        let text = store.capabilities.supportsLocalFileUpload
            ? composedPromptText(base: base, files: files)
            : base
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
        guard !store.composerIsPreparingAttachments, canSendBusy else { return }
        let base = draft
        let files = pendingFiles
        let attachments = pendingImages
        guard attachmentLimitError(imageCount: attachments.count, files: files) == nil else { return }
        let images = attachments.map(\.data)
        let text = store.capabilities.supportsLocalFileUpload
            ? composedPromptText(base: base, files: files)
            : base
        if matchedSlashCommand(in: base.trimmingCharacters(in: .whitespacesAndNewlines)) != nil {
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

/// 身份取自父视图的快照，不能在迟到的 Binding 回写时才读取最新代次。
private struct HMComposerInputID: Hashable {
    let storeID: ObjectIdentifier
    let key: String
    let navigation: Int?
    let generation: UInt64

    @MainActor init<Store: ConversationStoreProtocol>(store: Store, key: String) {
        storeID = ObjectIdentifier(store)
        self.key = key
        navigation = (store as? ConversationStore)?.localNavigationGeneration
        generation = store.draftInputGeneration(for: key)
    }

    @MainActor func matches<Store: ConversationStoreProtocol>(_ store: Store) -> Bool {
        store.currentDraftKey == key && self == Self(store: store, key: key)
    }
}

/// 远程页面各持有一个固定 key 的 store；离场后即使重开同一会话，旧控件也无权再写共享草稿。
@MainActor private final class HMComposerInputMount {
    var active = true
}

/// 同一展示代内不替换控件，保留系统多行输入框的选区和输入法组合态。
private struct HMComposerDraftField<Store: ConversationStoreProtocol>: View {
    let store: Store
    let inputID: HMComposerInputID
    let text: String
    let placeholder: String
    let fontSize: CGFloat
    let ready: Bool
    let focus: FocusState<Bool>.Binding
    let retainFocus: Bool
    @State private var mount = HMComposerInputMount()

    private var binding: Binding<String> {
        let owner = mount
        return Binding(get: {
            owner.active && inputID.matches(store) ? store.draftText(for: inputID.key) : text
        }, set: { value in
            guard owner.active, inputID.matches(store) else { return }
            let old = store.draftText(for: inputID.key)
            guard old.utf8.count != value.utf8.count || !old.utf8.elementsEqual(value.utf8) else { return }
            store.editDraftText(value, for: inputID.key)
        })
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.system(size: fontSize))
                    .foregroundStyle(HMColor.textTertiary)
                    .lineLimit(1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            TextField("", text: binding, axis: .vertical)
                .lineLimit(1...6)
                .textFieldStyle(.plain)
                .font(.system(size: fontSize))
                .foregroundStyle(HMColor.textPrimary)
                .tint(HMColor.accent)
                .disabled(!ready)
                // 只重建原生输入控件，焦点绑定留在身份边界外。
                .id(inputID)
                .focused(focus)
                .accessibilityLabel("消息输入")
        }
        .onAppear { if !mount.active { mount = HMComposerInputMount() } }
        .onDisappear { mount.active = false }
        .onChange(of: inputID) { old, new in
            guard old.storeID == new.storeID, old.key == new.key, old.navigation == new.navigation, retainFocus,
                  mount.active, new.matches(store), store.isReady else { return }
            focus.wrappedValue = true
        }
        .background {
            // 背景扩展到 44pt，不拦截输入区的选词/光标手势。
            Color.clear
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .onTapGesture {
                    guard !focus.wrappedValue, mount.active, inputID.matches(store), store.isReady else { return }
                    focus.wrappedValue = true
                }
                .accessibilityHidden(true)
        }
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

    struct Measurement {
        let size: CGSize
        let progress: CGFloat
        let trailingWidth: CGFloat
        let inputHeight: CGFloat
    }

    func makeCache(subviews: Subviews) -> Measurement? { nil }

    private func measure(_ subviews: Subviews, width: CGFloat, progress p: CGFloat) -> Measurement {
        let trailingWidth = subviews[2].sizeThatFits(.init(width: nil, height: Self.controlsHeight)).width
        let inputHeight = measuredInputHeight(subviews[0],
                                              width: textWidth(width: width, trailingWidth: trailingWidth, progress: p))
        let collapsed = max(Self.collapsedHeight, inputHeight)
        let expanded = inputHeight + Self.expandedTopInset + Self.expandedRowGap + Self.controlsHeight
        return Measurement(size: CGSize(width: width, height: collapsed + (expanded - collapsed) * p),
                           progress: p, trailingWidth: trailingWidth, inputHeight: inputHeight)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Measurement?) -> CGSize {
        // 每次询问都重新实测；只把本次命中的结果交给紧随其后的 place，绝不跨输入变化复用高度。
        let result = measure(subviews, width: proposal.width ?? 320, progress: min(max(progress, 0), 1))
        cache = result
        return result.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Measurement?) {
        let p = min(max(progress, 0), 1)
        let width = bounds.width
        let measured: Measurement
        if let cached = cache, cached.progress == p, cached.size == bounds.size {
            measured = cached
        } else {
            measured = measure(subviews, width: width, progress: p)
        }
        cache = nil
        let trailingWidth = measured.trailingWidth
        let textX = Self.collapsedTextX + (Self.expandedTextX - Self.collapsedTextX) * p
        let textW = textWidth(width: width, trailingWidth: trailingWidth, progress: p)
        let inputHeight = measured.inputHeight
        let collapsedHeight = max(Self.collapsedHeight, inputHeight)
        let collapsedInputTop = bounds.minY + (collapsedHeight - inputHeight) / 2
        let expandedInputTop = bounds.minY + Self.expandedTopInset
        let inputTop = collapsedInputTop + (expandedInputTop - collapsedInputTop) * p
        let controlsTop = bounds.minY + measured.size.height - Self.controlsHeight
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
