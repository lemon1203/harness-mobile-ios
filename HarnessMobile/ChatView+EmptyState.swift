import SwiftUI
import UIKit
import PhotosUI
import Combine

extension ChatView {

    private var isChatMode: Bool { store.selectedPreset == "chat" }

    private var showsWelcome: Bool {
        store.capabilities.supportsLocalWorkspaceSetup || store.showsNewSessionWelcome
    }

    /// 空态门控：本机草稿与远程新建草稿共用 `NewSessionWelcome`；既有远程会话保持远程空态。
    @ViewBuilder
    internal var emptyState: some View {
        if showsWelcome {
            localWelcomeState
        } else {
            remoteEmptyState
        }
    }

    private var remoteEmptyState: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 20)
            if !store.isReady {
                ProgressView()
                    .controlSize(.regular)
                    .tint(HMColor.accent)
                Text("正在读取远程会话历史…")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
            } else if store.capabilities.canSend {
                HMStateCard(
                    icon: "bubble.left.and.bubble.right",
                    title: "此会话暂无可见历史消息",
                    message: "发一句开始对话；电脑端的回复会实时显示在这里。",
                    tint: HMColor.textSecondary
                )
            } else {
                HMStateCard(
                    icon: "bubble.left.and.bubble.right",
                    title: "此会话暂无可见历史消息",
                    message: "只读模式 · 电脑端产生新的对话后会自动显示在这里。",
                    tint: HMColor.textSecondary
                )
            }
            Spacer(minLength: 20)
        }
        .padding(.horizontal, HMMetrics.pagePadding)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .padding(.top, 30)
        .accessibilityElement(children: .combine)
    }

    /// 共享欢迎页（冻结规范 3.1.4）：本机与远程草稿只提供真实数据与回调，版式完全一致。
    private var localWelcomeState: some View {
        NewSessionWelcome(config: welcomeConfig)
    }

    private var welcomeConfig: NewSessionWelcomeConfig {
        let local = store.capabilities.supportsLocalWorkspaceSetup
        let presets = store.agentPresets
        let hasStandard = presets.contains { $0.id == "standard" }
        let hasChat = presets.contains { $0.id == "chat" }
        let addWorkspaceAction: (() -> Void)? = (local || onOpenAddWorkspace != nil) ? {
            if let onOpenAddWorkspace {
                HMHaptics.tap()
                onOpenAddWorkspace()
            } else {
                HMHaptics.tap()
                showAddWorkspace = true
            }
        } : nil
        let config = NewSessionWelcomeConfig(
            presetLabel: (!isChatMode && !store.selectedPreset.isEmpty) ? currentPresetLabel : nil,
            presets: presets,
            selectedPreset: store.selectedPreset,
            onSelectPreset: { preset in Task { await store.switchPreset(preset) } },
            workspaceLabel: workspaceTitle,
            workspaces: store.workspaces.map { WelcomeWorkspaceOption(id: $0.id, title: $0.title) },
            selectedWorkspaceID: store.workspaceForNewSession,
            onSelectWorkspace: { workspaceID in
                guard let ws = store.workspaces.first(where: { $0.id == workspaceID }) else { return }
                Task { _ = await store.startNewSession(in: ws) }
            },
            onAddWorkspace: addWorkspaceAction,
            addWorkspaceDisabled: store.isSending,
            showsAgentChatSegment: hasStandard && hasChat,
            isChatMode: isChatMode,
            onSelectMode: { mode in Task { await store.switchPreset(mode.rawValue) } },
            chatModeDescription: "轻量对话模式：即问即答，适合快速问答与日常交流。",
            suggestions: welcomeSuggestions.map { WelcomeSuggestion(id: $0.title, title: $0.title, prompt: $0.prompt) },
            onSuggestion: { prompt in applyWelcomeSuggestion(prompt) },
            controlsDisabled: store.isSending,
            workspaceChoicesDisabled: store.isSending || store.welcomeSelectionLocked || store.welcomeControlsDisabled,
            presetChoicesDisabled: store.isSending || store.welcomeSelectionLocked || !store.capabilities.canSend,
            disabledReason: store.welcomeDisabledReason,
            footerHint: local && store.selectedModel == nil ? "还没有可用模型，点击下方「选择模型」添加提供商。" : nil
        )
        return config
    }

    private var workspaceTitle: String {
        store.workspaces.first(where: { $0.id == store.workspaceForNewSession })?.title
            ?? (store.showsNewSessionWelcome ? "选择工作区" : "默认工作区")
    }

    private var currentPresetLabel: String {
        HMPresetDisplay.name(for: store.selectedPreset,
                             officialName: store.agentPresets.first(where: { $0.id == store.selectedPreset })?.name)
    }

    private var welcomeSuggestions: [(icon: String, title: String, prompt: String)] {
        if store.selectedPreset == "standard" {
            return [
                (icon: "folder.fill", title: "整理工作区", prompt: "帮我看看当前工作区里有哪些文件，并整理出一份结构说明。"),
                (icon: "list.bullet.rectangle", title: "制定分步计划", prompt: "帮我把这个想法拆解成可执行的分步计划："),
                (icon: "doc.text.fill", title: "起草文档", prompt: "帮我起草一份结构清晰、可以直接修改的文档：")
            ]
        }
        return [
            (icon: "lightbulb.fill", title: "解释一个概念", prompt: "用通俗的语言和例子解释一下："),
            (icon: "text.alignleft", title: "润色文字", prompt: "帮我润色下面这段文字，让它更自然、清晰："),
            (icon: "list.bullet", title: "头脑风暴", prompt: "围绕这个主题帮我发散 5 个不同的想法：")
        ]
    }

    private func applyWelcomeSuggestion(_ prompt: String) {
        HMHaptics.select()
        store.setDraftText(prompt, for: draftKey)
        composerFocused = true
    }

    internal func errorBanner(_ text: String) -> some View {
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(HMColor.warning)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(HMColor.danger)
                .lineLimit(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                HMHaptics.tap()
                store.dismissError()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭错误提示")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(HMColor.danger.opacity(0.07), in: RoundedRectangle(cornerRadius: HMMetrics.radiusS, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.bottom, 4)
    }


}
