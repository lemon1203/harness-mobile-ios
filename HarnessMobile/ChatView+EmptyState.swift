import SwiftUI
import UIKit
import PhotosUI
import Combine

extension ChatView {

    private var isChatMode: Bool { store.selectedPreset == "chat" }

    /// 空态门控：只有本机能力才显示欢迎/工作区/模式入口；远程（只读或可写）只显示远程空态，不暴露本机入口。
    @ViewBuilder
    internal var emptyState: some View {
        if store.capabilities.supportsLocalWorkspaceSetup {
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

    /// 本机空态：大标题/引导/工作区胶囊 + Agent|聊天 分段；聊天隐藏模式胶囊并显示说明，Agent 显示真实模式胶囊。
    private var localWelcomeState: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .center, spacing: 14) {
                Text("Harness")
                    .font(.system(size: 44, weight: .bold))
                    .tracking(-2)
                    .foregroundStyle(HMColor.textPrimary)
                Text("今天想做点什么？")
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)

                HStack(spacing: 8) {
                    if !isChatMode {
                        Button {
                            HMHaptics.tap()
                            if let openModePanel = onOpenModePanel {
                                openModePanel()
                            } else {
                                showModeSheet = true
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(currentPresetLabel).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                            }
                            .foregroundStyle(HMColor.textPrimary)
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .modifier(HMGlassCapsuleModifier())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isSending)
                        .accessibilityLabel("切换模式，当前 \(currentPresetLabel)")
                    }

                    Button {
                        HMHaptics.tap()
                        withAnimation(.easeOut(duration: 0.16)) { showWorkspaceCard.toggle() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "folder").font(.system(size: 12, weight: .medium))
                            Text(workspaceTitle).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(HMColor.textPrimary)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .modifier(HMGlassCapsuleModifier())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("当前工作区：\(workspaceTitle)，轻点切换工作区")
                }
                .padding(.top, 6)

                HMSegmentedPicker(
                    options: ChatEmptyStateMode.allCases,
                    selection: Binding(get: { isChatMode ? ChatEmptyStateMode.chat : ChatEmptyStateMode.standard },
                                       set: { mode in
                                           Task { await store.switchPreset(mode.rawValue) }
                                       }),
                    title: { $0.title }
                )
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .accessibilityLabel("工作方式：Agent 或聊天")

                if isChatMode {
                    Text("轻量对话模式：即问即答，适合快速问答与日常交流。")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: 560)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(welcomeSuggestions.indices, id: \.self) { index in
                        let suggestion = welcomeSuggestions[index]
                        Button {
                            applyWelcomeSuggestion(suggestion.prompt)
                        } label: {
                            Text(suggestion.title)
                                .font(.system(size: 14, weight: .regular))
                                .foregroundStyle(HMColor.textPrimary)
                                .padding(.horizontal, 16)
                                .frame(height: 40)
                                .background(HMColor.control.opacity(0.45), in: Capsule())
                                .overlay(Capsule().strokeBorder(HMColor.control, lineWidth: 1))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(HMScaleButtonStyle())
                        .disabled(store.isSending)
                        .accessibilityLabel("建议任务：\(suggestion.title)")
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.top, 28)
            .frame(maxWidth: .infinity)

            if store.selectedModel == nil {
                Text("还没有可用模型，点击下方「选择模型」添加提供商。")
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 12)
                    .padding(.horizontal, 24)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .padding(.bottom, 12)
    }

    private var workspaceTitle: String {
        store.workspaces.first(where: { $0.id == store.workspaceForNewSession })?.title ?? "默认工作区"
    }

    private var currentPresetLabel: String {
        HMPresetDisplay.name(for: store.selectedPreset,
                             officialName: store.agentPresets.first(where: { $0.id == store.selectedPreset })?.name)
    }

    /// 单层玻璃工作区选择卡片：首行添加工作区，分隔线 + 真实 store.workspaces，当前 ✓。
    internal var workspaceCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                HMHaptics.tap()
                showWorkspaceCard = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { showAddWorkspace = true }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "folder.badge.plus").font(.system(size: 14, weight: .medium)).frame(width: 20)
                    Text("添加工作区").font(.system(size: 14, weight: .medium))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(HMColor.textPrimary)
                .padding(.horizontal, 16)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("添加工作区")

            HMDivider(leadingInset: 16)
            Text("工作区")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 4)

            if store.workspaces.isEmpty {
                Text("暂无工作区，点上方添加")
                    .font(.system(size: 13))
                    .foregroundStyle(HMColor.textTertiary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
            } else {
                ForEach(store.workspaces) { ws in
                    let active = store.workspaceForNewSession == ws.id
                    Button {
                        guard !store.isSending else { return }
                        HMHaptics.select()
                        showWorkspaceCard = false
                        Task { _ = await store.startNewSession(in: ws) }
                    } label: {
                        HStack(spacing: 10) {
                            Text(ws.title)
                                .font(.system(size: 14, weight: .regular))
                                .foregroundStyle(HMColor.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            if active {
                                Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(HMColor.accent)
                            }
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 42)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isSending)
                    .accessibilityLabel("切换到工作区 \(ws.title)")
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.bottom, 4)
        .frame(maxWidth: 280)
        .modifier(HMGlassContainerModifier(cornerRadius: 20))
        .shadow(color: HMColor.shadow, radius: 12, x: 0, y: 8)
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
