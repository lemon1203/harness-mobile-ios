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
                        micButton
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

    private var attachmentTray: some View {
        ZStack(alignment: .topLeading) {
            ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(pendingImages) { item in
                    ZStack(alignment: .topTrailing) {
                        Button {
                            HMHaptics.tap()
                            imagePreview.present(data: item.data, name: item.name)
                        } label: {
                            Group {
                                if let image = HMAttachmentThumbnail.image(for: item.data) {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                } else {
                                    Rectangle()
                                        .fill(HMColor.surfaceMuted)
                                        .overlay(
                                            Image(systemName: "photo")
                                                .font(.system(size: 18, weight: .medium))
                                                .foregroundStyle(HMColor.textTertiary)
                                        )
                                }
                            }
                            .frame(width: 68, height: 68)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
                            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(HMScaleButtonStyle())
                        .accessibilityLabel("预览待发送图片 \(item.name)")

                        Button {
                            HMHaptics.tap()
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                                store.removeDraftImage(id: item.id, for: draftKey)
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .heavy))
                                .foregroundStyle(Color.white)
                                .frame(width: 24, height: 24)
                                .background(Color.black.opacity(0.82), in: Circle())
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.7))
                                .contentShape(Circle())
                        }
                        .buttonStyle(HMScaleButtonStyle())
                        .offset(x: 7, y: -7)
                        .accessibilityLabel("移除图片 \(item.name)")
                    }
                    .padding(.top, 7)
                    .padding(.trailing, 7)
                }
            }
            .padding(.horizontal, 4)
            }
            if pendingImages.count > 1 {
                Text("\(pendingImages.count) 张")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .padding(.horizontal, 7)
                    .frame(height: 18)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.7))
                    .padding(.leading, 4)
                    .allowsHitTesting(false)
            }
        }
        .frame(height: 80)
    }

    /// 聊天输入区左上角的新截屏提示：点击导入草稿，X 忽略；未点击不读取原图、不上传。
    private func recentScreenshotChip(_ candidate: RecentScreenshotCandidate) -> some View {
        return HStack(spacing: 8) {
            Button {
                HMHaptics.tap()
                addRecentScreenshot()
            } label: {
                HStack(spacing: 8) {
                    Group {
                        if let thumbnail = candidate.thumbnail {
                            Image(uiImage: thumbnail)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Rectangle()
                                .fill(HMColor.surfaceMuted)
                                .overlay(
                                    Image(systemName: "photo")
                                        .font(.system(size: 14))
                                        .foregroundStyle(HMColor.textTertiary)
                                )
                        }
                    }
                    .frame(width: 38, height: 38)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("新截屏")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Text("点按添加到草稿")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(HMColor.accent.opacity(0.35), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("添加最新截屏到草稿")

            Button {
                HMHaptics.tap()
                screenshotCoordinator.ignore()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(HMColor.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(HMColor.fillSoft, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("忽略最新截屏")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var fileTray: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(pendingFiles) { file in
                    HStack(spacing: 6) {
                        Image(systemName: "doc.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(HMColor.accent)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(file.name)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(HMColor.textPrimary)
                                .lineLimit(1)
                            Text(hmFileSizeText(file.byteCount))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(HMColor.textTertiary)
                        }
                        .frame(maxWidth: 160, alignment: .leading)
                        Button {
                            HMHaptics.tap()
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                                store.removeDraftFile(id: file.id, for: draftKey)
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .heavy))
                                .foregroundStyle(HMColor.textSecondary)
                                .frame(width: 20, height: 20)
                                .background(HMColor.fillSoft, in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(HMScaleButtonStyle())
                        .accessibilityLabel("移除文件 \(file.name)")
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(HMColor.fillSoft.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 44)
    }

    private var attachButton: some View {
        Button {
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
        .disabled(!store.isReady || store.isSending)
        .opacity((!store.isReady || store.isSending) ? 0.4 : 1)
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
            showPermissionPicker = true
        } label: {
            HStack(spacing: 4) {
                HMPermissionGlyph(value: glyphValue, size: 18)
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
        .disabled(store.isSending || !store.isReady)
        .opacity(store.isSending || !store.isReady ? 0.55 : 1)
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
        .disabled(store.isSending || !composerActive)
        .opacity(composerActive ? (store.isSending ? 0.55 : 1) : 0)
        .offset(y: composerActive ? 0 : 6)
        .blur(radius: composerActive ? 0 : 3)
        .allowsHitTesting(composerActive && !store.isSending)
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

    private var permissionControl: some View {
        Button {
            HMHaptics.tap()
            showPermissionPicker = true
        } label: {
            HStack(spacing: 5) {
                HMPermissionGlyph(value: store.currentPermission, size: 24)
                Text(store.currentPermissionDisplayName)
                    .font(.system(size: 12.5, weight: .regular))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
            }
            .foregroundStyle(isDangerPermission ? HMColor.warning : HMColor.textSecondary)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(store.isSending || !store.isReady)
        .opacity(store.isSending || !store.isReady ? 0.55 : 1)
        .accessibilityLabel("Agent 权限：\(store.currentPermissionDisplayName)，轻点切换")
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

    internal var pendingBusyStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(pendingForCurrentSession) { item in
                HStack(spacing: 8) {
                    Image(systemName: item.mode == .steer ? "bolt.fill" : "hourglass")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HMColor.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.mode == .steer ? "已请求立即插话 · 等待引擎中断当前回复" : "已排队 · 当前回复结束后发送")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Text(item.previewText)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: item.mode == .steer ? "arrow.down.right" : "clock")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 4)
    }

    private var busyModeChip: some View {
        let mode = effectiveBusyMode
        return Button {
            HMHaptics.select()
            busyModeOverride = mode.opposite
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
            .frame(minHeight: 24)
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
        // 仅当确实有草稿可忙发送或忙发送在途时才占用主按钮；否则空闲生成要让位给 Stop。
        if store.isSending && store.capabilities.supportsBusySend && !isRunningCommand
            && (canSendBusy || store.busySendInFlight) {
            if store.busySendInFlight {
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
            } else if canSendBusy {
                Button {
                    sendBusyDraft()
                } label: {
                    sendCircle(enabled: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("以\(effectiveBusyMode.title)方式发送当前草稿")
            } else {
                sendCircle(enabled: false)
                    .accessibilityLabel("当前不可发送")
                    .accessibilityAddTraits(.isButton)
            }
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

    @MainActor
    internal func loadPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        let key = draftKey
        imageError = nil
        let capacity = max(0, maxDraftImages - store.draftImages(for: key).count)
        guard capacity > 0 else {
            imageError = "每条消息最多附带 \(maxDraftImages) 张图片，请先移除部分图片"
            photoItems = []
            return
        }
        var loaded: [PendingImageAttachment] = []
        for item in items.prefix(capacity) {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let jpeg = ImageAttachmentPreparer.jpeg(from: data, quality: settings.imageSendQuality) else { continue }
            loaded.append(PendingImageAttachment(data: jpeg, mediaType: "image/jpeg", name: "photo-\(store.draftImages(for: key).count + loaded.count + 1).jpg"))
        }
        if items.count > capacity {
            imageError = "每条消息最多附带 \(maxDraftImages) 张图片，已按选择顺序添加前 \(capacity) 张"
        }
        if loaded.isEmpty {
            if imageError == nil { imageError = "无法读取所选图片" }
        } else {
            HMHaptics.select()
        }
        store.appendDraftImages(loaded, for: key)
        photoItems = []
    }

    internal func handleCameraImage(_ data: Data) {
        let key = draftKey
        guard store.draftImages(for: key).count < maxDraftImages else {
            imageError = "每条消息最多附带 \(maxDraftImages) 张图片，请先移除部分图片"
            return
        }
        guard let jpeg = ImageAttachmentPreparer.jpeg(from: data, quality: settings.imageSendQuality) else {
            imageError = "无法处理拍摄的照片"
            return
        }
        let name = "camera-\(store.draftImages(for: key).count + 1).jpg"
        store.appendDraftImages(
            [PendingImageAttachment(data: jpeg, mediaType: "image/jpeg", name: name)],
            for: key
        )
        imageError = nil
        HMHaptics.select()
    }

    private func addRecentScreenshot() {
        let key = draftKey
        guard store.draftImages(for: key).count < maxDraftImages else {
            imageError = "每条消息最多附带 \(maxDraftImages) 张图片，请先移除部分图片"
            screenshotCoordinator.ignore()
            return
        }
        screenshotCoordinator.importCandidate { data in
            guard let data else { return }
            guard let jpeg = ImageAttachmentPreparer.jpeg(from: data, quality: settings.imageSendQuality) else {
                imageError = "无法读取最新截屏"
                return
            }
            let name = "screenshot-\(store.draftImages(for: key).count + 1).jpg"
            store.appendDraftImages(
                [PendingImageAttachment(data: jpeg, mediaType: "image/jpeg", name: name)],
                for: key
            )
            imageError = nil
            HMHaptics.select()
        }
    }

    /// 当前会话用 read/文件工具时的工作区根目录：优先会话 cwd，回退默认工作区。
    private func currentWorkspaceRoot() -> URL {
        let fm = FileManager.default
        let fallback = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("harness-mobile/workspace", isDirectory: true)
        guard let sid = store.currentSessionID,
              let cwd = store.sessions.first(where: { $0.id == sid })?.cwd else { return fallback }
        let normalized = ConversationStore.normalizedSessionPath(cwd)
        guard !normalized.isEmpty else { return fallback }
        return URL(fileURLWithPath: normalized, isDirectory: true).resolvingSymlinksInPath()
    }

    /// 把 UIDocumentPicker 返回的副本异步复制到当前工作区 `uploads/`，在草稿中保留相对路径与大小；
    /// 复制成功才加入草稿，失败在 composer 显示清晰中文原因，不乐观添加；大文件不阻塞主线程。
    internal func importFiles(from urls: [URL]) {
        guard !urls.isEmpty else { return }
        if !store.capabilities.supportsLocalFileUpload {
            importRemoteFiles(from: urls)
            return
        }
        let key = draftKey
        imageError = nil
        let uploadsDir = currentWorkspaceRoot().appendingPathComponent("uploads", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: uploadsDir, withIntermediateDirectories: true)
        } catch {
            imageError = "无法创建工作区 uploads 目录：\(error.localizedDescription)"
            return
        }
        // 主线程先完成路径安全净化与冲突序号规划；后台闭包只做纯文件复制，不触碰 self 的实例方法。
        var plan: [(source: URL, dest: URL, originalName: String)] = []
        var reserved: Set<String> = []
        for url in urls {
            let originalName = url.lastPathComponent.isEmpty ? "file" : url.lastPathComponent
            let dest = hmUniqueFileURL(for: hmSanitizedFileName(originalName), in: uploadsDir, reserved: reserved)
            reserved.insert(dest.path)
            plan.append((url, dest, originalName))
        }
        let store = self.store
        DispatchQueue.global(qos: .userInitiated).async {
            var imported: [PendingFileAttachment] = []
            var failures: [(name: String, reason: String)] = []
            for item in plan {
                let accessed = item.source.startAccessingSecurityScopedResource()
                defer {
                    if accessed { item.source.stopAccessingSecurityScopedResource() }
                }
                do {
                    try FileManager.default.copyItem(at: item.source, to: item.dest)
                    let size = (try? item.dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    let name = item.dest.lastPathComponent
                    imported.append(PendingFileAttachment(
                        relativePath: "uploads/\(name)",
                        name: name,
                        byteCount: Int64(size)
                    ))
                } catch {
                    failures.append((item.originalName, error.localizedDescription))
                }
            }
            DispatchQueue.main.async {
                if !imported.isEmpty {
                    store.appendDraftFiles(imported, for: key)
                    HMHaptics.select()
                }
                if !failures.isEmpty {
                    let shown = failures.prefix(2).map { "\($0.name)（\($0.reason)）" }.joined(separator: "、")
                    imageError = "以下文件复制失败：\(shown)\(failures.count > 2 ? "等 \(failures.count) 个" : "")"
                }
            }
        }
    }

    /// 远程附件：只把系统选择器给的临时文件复制到 App 自己的暂存目录；发送时再由远程 store
    /// 分片上传到电脑端本会话收件箱，不在手机上伪造工作区路径。
    private func importRemoteFiles(from urls: [URL]) {
        guard !urls.isEmpty else { return }
        let key = draftKey
        imageError = nil
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            imageError = "无法创建附件暂存目录。"
            return
        }
        let outbox = caches.appendingPathComponent("HarnessMobileRemoteOutbox", isDirectory: true)
        do {
            try fm.createDirectory(at: outbox, withIntermediateDirectories: true)
        } catch {
            imageError = "无法创建附件暂存目录：\(error.localizedDescription)"
            return
        }
        var plan: [(source: URL, dest: URL, originalName: String)] = []
        var reserved: Set<String> = []
        for url in urls {
            let originalName = url.lastPathComponent.isEmpty ? "file" : url.lastPathComponent
            let dest = hmUniqueFileURL(for: hmSanitizedFileName(originalName), in: outbox, reserved: reserved)
            reserved.insert(dest.path)
            plan.append((url, dest, originalName))
        }
        let store = self.store
        DispatchQueue.global(qos: .userInitiated).async {
            var imported: [PendingFileAttachment] = []
            var failures: [(name: String, reason: String)] = []
            for item in plan {
                let accessed = item.source.startAccessingSecurityScopedResource()
                defer {
                    if accessed { item.source.stopAccessingSecurityScopedResource() }
                }
                do {
                    try FileManager.default.copyItem(at: item.source, to: item.dest)
                    let size = (try? item.dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    let name = item.dest.lastPathComponent
                    imported.append(PendingFileAttachment(
                        relativePath: "",
                        name: name,
                        byteCount: Int64(size),
                        localFileURL: item.dest
                    ))
                } catch {
                    failures.append((item.originalName, error.localizedDescription))
                }
            }
            DispatchQueue.main.async {
                if !imported.isEmpty {
                    store.appendDraftFiles(imported, for: key)
                    HMHaptics.select()
                }
                if !failures.isEmpty {
                    let shown = failures.prefix(2).map { "\($0.name)（\($0.reason)）" }.joined(separator: "、")
                    imageError = "以下文件处理失败：\(shown)\(failures.count > 2 ? "等 \(failures.count) 个" : "")"
                }
            }
        }
    }

    private func hmSanitizedFileName(_ raw: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "._-")
        var cleaned = raw.components(separatedBy: allowed.inverted).joined(separator: "_")
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "._"))
        if cleaned.isEmpty { cleaned = "file" }
        if cleaned.count > 80 { cleaned = String(cleaned.prefix(80)) }
        return cleaned
    }

    private func hmUniqueFileURL(for name: String, in directory: URL, reserved: Set<String> = []) -> URL {
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        let candidate = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: candidate.path) || reserved.contains(candidate.path) else { return candidate }
        for index in 1...999 {
            let suffix = ext.isEmpty ? "-\(index)" : "-\(index).\(ext)"
            let next = directory.appendingPathComponent(stem + suffix)
            if !FileManager.default.fileExists(atPath: next.path), !reserved.contains(next.path) { return next }
        }
        return directory.appendingPathComponent("\(UUID().uuidString)\(ext.isEmpty ? "" : "." + ext)")
    }

    private func hmFileSizeText(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024.0) }
        return String(format: "%.1f MB", Double(bytes) / (1024.0 * 1024.0))
    }

    /// 在用户正文后附带已复制到工作区的文件相对路径，便于 Agent 用 read / 文件工具读取；仅文件无文本也可发送。
    private func composedPromptText(base: String, files: [PendingFileAttachment]) -> String {
        guard !files.isEmpty else { return base }
        let header = "已上传文件（相对工作区路径，可用 read / 文件工具读取）："
        let lines = files.map { "- \($0.relativePath)（\($0.name)，\(hmFileSizeText($0.byteCount))）" }
        let note = header + "\n" + lines.joined(separator: "\n")
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? note : trimmed + "\n\n" + note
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
