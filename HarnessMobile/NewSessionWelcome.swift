import SwiftUI

/// 新建会话共享欢迎页的配置：本机草稿与远程草稿只提供真实数据/回调，
/// 版式、胶囊、分段、建议任务与禁用说明完全由 `NewSessionWelcome` 统一渲染。
internal struct WelcomeWorkspaceOption: Identifiable, Equatable {
    let id: String
    let title: String
}

internal struct WelcomeSuggestion: Identifiable, Equatable {
    let id: String
    let title: String
    let prompt: String
}

internal struct NewSessionWelcomeConfig {
    /// nil 表示 host 未提供任何真实预设 → 隐藏模式胶囊，不造假。
    var presetLabel: String? = nil
    var presets: [AgentPresetOption] = []
    var selectedPreset: String = ""
    var onSelectPreset: ((String) -> Void)? = nil

    var workspaceLabel: String = "选择工作区"
    var workspaces: [WelcomeWorkspaceOption] = []
    var selectedWorkspaceID: String? = nil
    var onSelectWorkspace: ((String) -> Void)? = nil
    var onAddWorkspace: (() -> Void)? = nil
    var addWorkspaceDisabled: Bool = false

    /// 仅当 host 实际提供 standard 与 chat 两个预设时才显示 Agent|聊天 分段。
    var showsAgentChatSegment: Bool = false
    var isChatMode: Bool = false
    var onSelectMode: ((ChatEmptyStateMode) -> Void)? = nil
    var chatModeDescription: String? = nil

    var suggestions: [WelcomeSuggestion] = []
    var onSuggestion: ((String) -> Void)? = nil

    /// 只读/离线/零工作区/旧宿主等同版式诚实禁用与原因。
    var controlsDisabled: Bool = false
    /// 连接受限/只读时禁用模式与工作区选项，但保留工作区胶囊以查看「添加工作区」入口与原因。
    var workspaceChoicesDisabled: Bool = false
    /// 仅禁用模式/预设选择（发送中/草稿已发起创建/只读）；与工作区是否为零解耦，避免零工作区误伤预设胶囊。
    var presetChoicesDisabled: Bool = false
    var disabledReason: String? = nil
    var footerHint: String? = nil
}

/// 单一共享欢迎页（冻结规范 3.1.4）：Harness 大标题 + 今天想做点什么？+
/// 模式/预设胶囊 + 工作区胶囊 + Agent|聊天 分段 + 建议任务 chips。
/// Composer 由外层 `ChatView` 统一提供，双端共用同一套输入能力。
struct NewSessionWelcome: View {
    let config: NewSessionWelcomeConfig

    private enum WelcomePicker: Equatable {
        case preset
        case workspace
    }

    @State private var activePicker: WelcomePicker?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var controlsDisabled: Bool { config.controlsDisabled }

    private func pickerIsDisabled(_ picker: WelcomePicker) -> Bool {
        switch picker {
        case .preset:
            return controlsDisabled || config.presetChoicesDisabled || config.onSelectPreset == nil
        case .workspace:
            return controlsDisabled || config.workspaceChoicesDisabled
        }
    }

    var body: some View {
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

                capsuleRow
                pickerCard

                if config.showsAgentChatSegment {
                    HMSegmentedPicker(
                        options: ChatEmptyStateMode.allCases,
                        selection: Binding(
                            get: { config.isChatMode ? .chat : .standard },
                            set: { mode in config.onSelectMode?(mode) }
                        ),
                        title: { $0.title }
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .accessibilityLabel("工作方式：Agent 或聊天")
                }

                if config.isChatMode, let description = config.chatModeDescription {
                    Text(description)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                }

                if let reason = config.disabledReason {
                    Text(reason)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(HMColor.warning)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 24)
                        .padding(.top, 8)
                }
            }
            .frame(maxWidth: 560)

            if !config.suggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(config.suggestions) { suggestion in
                            Button {
                                HMHaptics.select()
                                config.onSuggestion?(suggestion.prompt)
                            } label: {
                                Text(suggestion.title)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(HMColor.textPrimary)
                                    .padding(.horizontal, 16)
                                    .frame(height: 44)
                                    .modifier(HMGlassCapsuleModifier(interactive: true))
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(HMScaleButtonStyle())
                            .disabled(config.controlsDisabled || config.workspaceChoicesDisabled)
                            .opacity(config.controlsDisabled || config.workspaceChoicesDisabled ? 0.4 : 1)
                            .accessibilityLabel("建议任务：\(suggestion.title)")
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.top, 28)
                .frame(maxWidth: .infinity)
            }

            if let hint = config.footerHint {
                Text(hint)
                    .font(.system(size: 14, weight: .regular))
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

    @ViewBuilder
    private var capsuleRow: some View {
        HStack(spacing: 8) {
            if let label = config.presetLabel {
                Button {
                    HMHaptics.tap()
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                        activePicker = activePicker == .preset ? nil : .preset
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(label).font(.system(size: 14, weight: .medium)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(HMColor.textPrimary)
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .modifier(HMGlassCapsuleModifier(interactive: true))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(pickerIsDisabled(.preset))
                .accessibilityLabel("切换模式，当前 \(label)")
            }

            Button {
                HMHaptics.tap()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                    activePicker = activePicker == .workspace ? nil : .workspace
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "folder").font(.system(size: 13, weight: .medium))
                    Text(config.workspaceLabel).font(.system(size: 14, weight: .medium)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(HMColor.textPrimary)
                .padding(.horizontal, 14)
                .frame(height: 44)
                .modifier(HMGlassCapsuleModifier(interactive: true))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(controlsDisabled || (config.onSelectWorkspace == nil && config.onAddWorkspace == nil))
            .accessibilityLabel("当前工作区：\(config.workspaceLabel)，轻点切换工作区")
        }
        .padding(.top, 6)
    }

    @ViewBuilder
    private var pickerCard: some View {
        if let picker = activePicker {
            VStack(alignment: .leading, spacing: 0) {
                if picker == .preset {
                    Text("模式 / 预设")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                        .padding(.bottom, 4)
                    if config.presets.isEmpty {
                        Text("当前电脑未返回可用预设")
                            .font(.system(size: 14))
                            .foregroundStyle(HMColor.textSecondary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                    } else {
                        ForEach(config.presets) { preset in
                            let active = config.selectedPreset == preset.id
                            Button {
                                HMHaptics.select()
                                activePicker = nil
                                config.onSelectPreset?(preset.id)
                            } label: {
                                HStack(spacing: 10) {
                                    Text(HMPresetDisplay.name(for: preset.id, officialName: preset.name))
                                        .font(.system(size: 16.5, weight: .medium))
                                        .foregroundStyle(HMColor.textPrimary)
                                        .lineLimit(1)
                                    Spacer(minLength: 6)
                                    if active {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(HMColor.accent)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .frame(height: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(preset.broken != nil || controlsDisabled || config.presetChoicesDisabled)
                            .opacity(preset.broken == nil ? 1 : 0.55)
                            .accessibilityLabel("切换到 \(HMPresetDisplay.name(for: preset.id, officialName: preset.name))")
                        }
                    }
                } else {
                    if let onAdd = config.onAddWorkspace {
                        Button {
                            HMHaptics.tap()
                            activePicker = nil
                            onAdd()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "folder.badge.plus")
                                    .font(.system(size: 16, weight: .medium))
                                    .frame(width: 20)
                                Text("添加工作区")
                                    .font(.system(size: 16.5, weight: .medium))
                                    .foregroundStyle(HMColor.textPrimary)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16)
                            .frame(height: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(config.addWorkspaceDisabled)
                        .accessibilityLabel("添加工作区")

                        HMDivider(leadingInset: 16)
                    }
                    Text("工作区")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 4)

                    if config.workspaces.isEmpty {
                        Text(config.onAddWorkspace == nil ? "暂无工作区" : "暂无工作区，点上方添加")
                            .font(.system(size: 14))
                            .foregroundStyle(HMColor.textSecondary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                    } else {
                        ForEach(config.workspaces) { ws in
                            let active = config.selectedWorkspaceID == ws.id
                            Button {
                                guard !controlsDisabled else { return }
                                HMHaptics.select()
                                activePicker = nil
                                config.onSelectWorkspace?(ws.id)
                            } label: {
                                HStack(spacing: 10) {
                                    Text(ws.title)
                                        .font(.system(size: 16.5, weight: .medium))
                                        .foregroundStyle(HMColor.textPrimary)
                                        .lineLimit(1)
                                    Spacer(minLength: 6)
                                    if active {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(HMColor.accent)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .frame(height: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(config.controlsDisabled || config.workspaceChoicesDisabled || config.onSelectWorkspace == nil)
                            .accessibilityLabel("切换到工作区 \(ws.title)")
                        }
                    }
                }
            }
            .padding(.vertical, 8)
            .padding(.bottom, 4)
            .frame(maxWidth: 300)
            .modifier(HMGlassContainerModifier(cornerRadius: HMMetrics.radiusL))
            .shadow(color: HMColor.shadow, radius: 12, x: 0, y: 8)
            .padding(.top, 8)
        }
    }
}
