import SwiftUI
import UIKit
import PhotosUI

struct PendingImageAttachment: Identifiable, Equatable {
    let id = UUID()
    let data: Data
    let mediaType: String
    let name: String
}

struct ChatView: View {
    @ObservedObject var store: ChatStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draft = ""
    @State private var showModelPanel = false
    @State private var pendingImages: [PendingImageAttachment] = []
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var imageError: String?
    @State private var pendingPermission: PermissionOption?

    private var canSend: Bool {
        (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingImages.isEmpty)
            && !store.isSending && store.isReady && store.selectedModel != nil
    }

    private var lastAssistantID: UUID? {
        store.messages.last(where: { $0.role == .assistant })?.id
    }

    private var approvalBinding: Binding<ApprovalInfo?> {
        Binding(
            get: { store.pendingApproval },
            set: { _ in }
        )
    }

    private var panelAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86)
    }

    private var isDangerPermission: Bool {
        store.currentPermission == "danger-full-access" || store.currentPermission == "auto"
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            HMBackdrop()

            VStack(spacing: 0) {
                messagesArea

                if let errorText = store.errorText, !errorText.isEmpty {
                    errorBanner(errorText)
                }
                if let goal = store.goal {
                    GoalBarView(goal: goal)
                }
                if !store.todos.isEmpty {
                    TodoPanelView(todos: store.todos)
                }
                composer
                if store.sessionStats.hasVisibleStats {
                    SessionStatsBar(stats: store.sessionStats)
                }
            }

            if showModelPanel {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .onTapGesture { closeModelPanel() }
                    .zIndex(1)
                ModelPanelView(store: store) {
                    closeModelPanel()
                }
                .padding(.horizontal, 14)
                .padding(.bottom, floatingPanelBottomPadding)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
                .zIndex(2)
            }
        }
        .tint(HMColor.accent)
        .sheet(item: approvalBinding) { approval in
            ApprovalSheet(approval: approval, isBusy: store.isRespondingApproval) { allow in
                store.respondApproval(allow: allow)
            }
            .interactiveDismissDisabled(true)
        }
        .photosPicker(isPresented: $showPhotoPicker,
                      selection: Binding(get: { photoItems }, set: { items in
                          photoItems = items
                          Task { await loadPhotos(items) }
                      }),
                      maxSelectionCount: 4, matching: .images)
        .confirmationDialog("切换权限模式？", isPresented: Binding(get: { pendingPermission != nil }, set: { if !$0 { pendingPermission = nil } }), titleVisibility: .visible) {
            if let option = pendingPermission {
                Button("确认切换到「\(option.name)」") {
                    let value = option.value
                    pendingPermission = nil
                    Task { await store.setPermission(value) }
                }
                Button("取消", role: .cancel) { pendingPermission = nil }
            }
        } message: {
            Text("更高权限可能允许模型修改工作区之外的文件或执行更多操作，请确认。")
        }
    }

    private var floatingPanelBottomPadding: CGFloat {
        var padding: CGFloat = store.sessionStats.hasVisibleStats ? 164 : 140
        if store.goal != nil { padding += 52 }
        if !store.todos.isEmpty { padding += 50 }
        return padding
    }

    // MARK: - 消息区域

    private var messagesArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if store.messages.isEmpty && !store.isSending {
                        emptyState
                    }

                    ForEach(store.messages) { message in
                        if message.role != .tool {
                            if message.role == .assistant,
                               message.id == lastAssistantID,
                               store.turnStartedAt != nil {
                                ActivityBlock(store: store)
                                    .id("activity-\(message.id.uuidString)")
                            }
                            MessageBubble(
                                message: message,
                                isStreaming: store.isSending && message.role == .assistant && message.id == lastAssistantID
                            )
                            .id(message.id)
                        }
                    }

                    if store.turnStartedAt != nil, store.messages.last?.role != .assistant {
                        ActivityBlock(store: store)
                            .id("activity-live")
                    }
                }
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.top, 12)
                .padding(.bottom, 20)
                .frame(maxWidth: HMMetrics.readableWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: store.messages.count) { _ in
                scrollToBottom(proxy, animated: true)
            }
            .onChange(of: store.isSending) { _ in
                scrollToBottom(proxy, animated: true)
            }
            .onChange(of: store.messages.last?.text) { _ in
                if store.isSending { scrollToBottom(proxy, animated: false) }
            }
            .onChange(of: store.messages.last?.changedFiles) { _ in
                scrollToBottom(proxy, animated: true)
            }
            .onChange(of: store.turnStartedAt) { _ in
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: store.activityItems.count) { _ in
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: store.todos) { _ in
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: store.goal) { _ in
                scrollToBottom(proxy, animated: false)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 0) {
            HMBrandMark(size: 66, iconSize: 28)
                .shadow(color: HMColor.accent.opacity(0.32), radius: 22, x: 0, y: 10)
                .padding(.top, 50)
                .padding(.bottom, 22)

            Text("探索未至之境")
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(HMColor.textPrimary)
                .tracking(0.6)

            Text("说出想法，交给 Harness 一步步推进")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
                .padding(.top, 10)

            presetSwitch
                .padding(.top, 28)

            HStack(spacing: 8) {
                infoChip(icon: "folder.fill", title: workspaceTitle)
                infoChip(icon: store.selectedPreset == "standard" ? "cpu" : "bubble.left.fill", title: store.selectedPreset == "standard" ? "Agent 模式" : "聊天模式")
            }
            .padding(.top, 14)

            if store.selectedModel == nil {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "cube")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(HMColor.warning)
                        .padding(.top, 1)
                    Text("还没有可用模型，点击下方「选择模型」添加提供商。")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
                .background(HMColor.warning.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(HMColor.warning.opacity(0.18), lineWidth: 0.8))
                .padding(.top, 22)
                .padding(.horizontal, 12)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 12)
    }

    private var workspaceTitle: String {
        store.workspaces.first(where: { $0.id == store.workspaceForNewSession })?.title ?? "默认工作区"
    }

    private var presetSwitch: some View {
        HStack(spacing: 4) {
            presetSegment(title: "Agent", icon: "sparkles", preset: "standard")
            presetSegment(title: "聊天", icon: "bubble.left.fill", preset: "chat")
        }
        .padding(4)
        .background(HMColor.surfaceMuted.opacity(0.85), in: Capsule())
        .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
        .disabled(store.isSending)
        .opacity(store.isSending ? 0.6 : 1)
    }

    @ViewBuilder
    private func presetSegment(title: String, icon: String, preset: String) -> some View {
        let active = store.selectedPreset == preset
        Button {
            guard store.selectedPreset != preset else { return }
            HMHaptics.select()
            Task { await store.switchPreset(preset) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
            }
            .foregroundStyle(active ? HMColor.onInk : HMColor.textSecondary)
            .padding(.horizontal, 24)
            .frame(height: 40)
            .background(active ? AnyShapeStyle(HMColor.ink) : AnyShapeStyle(Color.clear), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86), value: store.selectedPreset)
    }

    private func infoChip(icon: String, title: String) -> some View {
        return HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(HMColor.textSecondary)
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(HMColor.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
    }

    private func errorBanner(_ text: String) -> some View {
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(HMColor.warning)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(HMColor.danger)
                .lineLimit(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(HMColor.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(HMColor.danger.opacity(0.18), lineWidth: 0.8))
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
    }

    // MARK: - 输入栏（多行输入 + 附件 / 权限 / 模型 / 发送停止工具栏）

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !pendingImages.isEmpty {
                attachmentTray
            }

            if let imageError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(HMColor.warning)
                    Text(imageError)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HMColor.danger)
                }
                .padding(.horizontal, 4)
            }

            ZStack(alignment: .topLeading) {
                if draft.isEmpty {
                    Text("发消息或创建任务，/ 调用指令，@ 文件或对话")
                        .font(.system(.body))
                        .foregroundStyle(HMColor.textTertiary)
                        .padding(.horizontal, 4)
                        .padding(.top, 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                TextField("", text: $draft, axis: .vertical)
                    .lineLimit(2...6)
                    .textFieldStyle(.plain)
                    .font(.system(.body))
                    .foregroundStyle(HMColor.textPrimary)
                    .tint(HMColor.accent)
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                    .disabled(!store.isReady)
                    .accessibilityLabel("消息输入")
            }
            .frame(minHeight: 44, alignment: .topLeading)

            HStack(spacing: 8) {
                attachButton

                if store.selectedPreset != "chat", !store.permissionOptions.isEmpty {
                    permissionControl
                }

                Spacer(minLength: 4)

                modelPill
                sendOrStopButton
            }
            .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.82), value: store.isSending)
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(HMColor.composerTint))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(HMColor.composerStroke, lineWidth: 1)
        )
        .shadow(color: HMColor.shadow, radius: 20, x: 0, y: 8)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .padding(.top, 4)
    }

    private var attachmentTray: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(pendingImages) { item in
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if let image = UIImage(data: item.data) {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Rectangle()
                                    .fill(HMColor.surfaceMuted)
                                    .overlay(
                                        Image(systemName: "photo")
                                            .font(.system(size: 16, weight: .medium))
                                            .foregroundStyle(HMColor.textTertiary)
                                    )
                            }
                        }
                        .frame(width: 58, height: 58)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))

                        Button {
                            HMHaptics.tap()
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                                pendingImages.removeAll { $0.id == item.id }
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .heavy))
                                .foregroundStyle(.white)
                                .frame(width: 18, height: 18)
                                .background(Color.black.opacity(0.72), in: Circle())
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.6))
                        }
                        .buttonStyle(HMScaleButtonStyle())
                        .offset(x: 5, y: -5)
                        .accessibilityLabel("移除图片")
                    }
                    .padding(.top, 5)
                    .padding(.trailing, 4)
                }
            }
            .padding(.horizontal, 4)
        }
        .frame(height: 64)
    }

    private var attachButton: some View {
        Button {
            HMHaptics.tap()
            showPhotoPicker = true
        } label: {
            HMBarIcon(systemName: "plus", size: 36, iconSize: 16)
                .opacity(store.isReady && !store.isSending ? 1 : 0.45)
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(!store.isReady || store.isSending)
        .accessibilityLabel("添加图片")
    }

    private var permissionControl: some View {
        Menu {
            ForEach(store.permissionOptions) { option in
                Button {
                    if option.value == "danger-full-access" || option.value == "auto" {
                        pendingPermission = option
                    } else {
                        Task { await store.setPermission(option.value) }
                    }
                } label: {
                    if store.currentPermission == option.value {
                        Label(option.name, systemImage: "checkmark")
                    } else {
                        Text(option.name)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: 12, weight: .semibold))
                Text(store.currentPermissionDisplayName)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
            }
            .foregroundStyle(isDangerPermission ? HMColor.warning : HMColor.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(isDangerPermission ? HMColor.warning.opacity(0.12) : HMColor.fillSoft, in: Capsule())
            .overlay(Capsule().strokeBorder(isDangerPermission ? HMColor.warning.opacity(0.28) : HMColor.hairline, lineWidth: 0.8))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(store.isSending || !store.isReady)
        .opacity(store.isSending || !store.isReady ? 0.55 : 1)
        .accessibilityLabel("Agent 权限：\(store.currentPermissionDisplayName)")
    }

    private var modelPill: some View {
        Button {
            HMHaptics.tap()
            toggleModelPanel()
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(store.selectedModel == nil ? HMColor.textTertiary : HMColor.accent)
                    .frame(width: 6, height: 6)
                Text(store.selectedModel?.name ?? "选择模型")
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(HMColor.textPrimary)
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
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(HMColor.fillSoft, in: Capsule())
            .overlay(Capsule().strokeBorder(showModelPanel ? HMColor.accent.opacity(0.5) : HMColor.hairline, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(store.isSending)
        .opacity(store.isSending ? 0.55 : 1)
        .layoutPriority(1)
        .accessibilityLabel("模型：\(store.selectedModel?.name ?? "未选择")，点击打开模型面板")
    }

    @ViewBuilder
    private var sendOrStopButton: some View {
        if store.isSending {
            Button {
                HMHaptics.press()
                store.cancelCurrentTurn()
            } label: {
                ZStack {
                    Circle()
                        .fill(HMColor.ink)
                        .frame(width: 38, height: 38)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(HMColor.onInk)
                        .frame(width: 11, height: 11)
                }
                .contentShape(Circle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("停止生成")
        } else {
            Button {
                sendDraft()
            } label: {
                ZStack {
                    Circle()
                        .fill(canSend ? AnyShapeStyle(HMColor.ink) : AnyShapeStyle(HMColor.surfaceMuted))
                        .frame(width: 38, height: 38)
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(canSend ? HMColor.onInk : HMColor.textTertiary)
                }
                .overlay(
                    Circle()
                        .strokeBorder(canSend ? Color.clear : HMColor.hairline, lineWidth: 0.8)
                        .frame(width: 38, height: 38)
                )
                .contentShape(Circle())
            }
            .buttonStyle(HMScaleButtonStyle())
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
    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        imageError = nil
        var loaded: [PendingImageAttachment] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let jpeg = ImageAttachmentPreparer.jpeg(from: data) else { continue }
            loaded.append(PendingImageAttachment(data: jpeg, mediaType: "image/jpeg", name: "photo-\(pendingImages.count + loaded.count + 1).jpg"))
        }
        if loaded.isEmpty {
            imageError = "无法读取所选图片"
        } else {
            HMHaptics.select()
        }
        pendingImages.append(contentsOf: loaded)
        photoItems = []
    }

    private func sendDraft() {
        guard canSend else { return }
        let text = draft
        let images = pendingImages.map(\.data)
        draft = ""
        pendingImages = []
        imageError = nil
        HMHaptics.tap()
        closeModelPanel()
        store.send(text, images: images)
    }

    private func scrollTarget() -> AnyHashable? {
        if store.turnStartedAt != nil, store.messages.last?.role != .assistant {
            return AnyHashable("activity-live")
        }
        if let last = store.messages.last { return AnyHashable(last.id) }
        if store.turnStartedAt != nil { return AnyHashable("activity-live") }
        return nil
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        // 等 SwiftUI 完成这一轮布局后再滚动；结束时再补一次，覆盖用量/文件卡片等尾部内容的高度变化。
        DispatchQueue.main.async {
            guard let target = self.scrollTarget() else { return }
            if animated {
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo(target, anchor: .bottom)
                }
            } else {
                proxy.scrollTo(target, anchor: .bottom)
            }
        }
        if animated && store.messages.last?.role == .assistant {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                guard let target = self.scrollTarget() else { return }
                proxy.scrollTo(target, anchor: .bottom)
            }
        }
    }
}

// MARK: - 输入区上方目标 / 任务（官方 goal / todos 投影）

struct GoalBarView: View {
    let goal: SessionGoal

    private var phaseText: String {
        switch goal.phase {
        case "active": return "进行中"
        case "paused": return "已暂停"
        case "blocked": return "已阻塞"
        default: return goal.phase
        }
    }

    private var phaseTint: Color {
        switch goal.phase {
        case "active": return HMColor.accent
        case "blocked": return HMColor.warning
        default: return HMColor.textSecondary
        }
    }

    private var phaseIcon: String {
        switch goal.phase {
        case "active": return "scope"
        case "paused": return "pause.circle.fill"
        case "blocked": return "exclamationmark.triangle.fill"
        default: return "scope"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            HMIconTile(systemName: phaseIcon, tint: phaseTint, size: 32, iconSize: 13)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("目标")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HMColor.textSecondary)
                        .tracking(0.4)
                    Text(phaseText)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(phaseTint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(phaseTint.opacity(0.12), in: Capsule())
                }
                Text(goal.blockedMessage ?? goal.objective)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .hmCard(radius: 16, fill: HMColor.surface, shadow: false)
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .accessibilityElement(children: .combine)
    }
}

struct TodoPanelView: View {
    let todos: [SessionTodoItem]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var collapsed = true

    private var doneCount: Int { todos.filter { $0.status == "completed" }.count }
    private var activeCount: Int { todos.filter { $0.status == "in_progress" }.count }
    private var pendingCount: Int { todos.count - doneCount - activeCount }
    private var totalCount: Int { todos.count }
    private var allDone: Bool { totalCount > 0 && doneCount == totalCount }
    private var progress: Double { totalCount > 0 ? Double(doneCount) / Double(totalCount) : 0 }

    private var progressText: String {
        var parts: [String] = []
        if doneCount > 0 { parts.append("\(doneCount)已完成") }
        if activeCount > 0 { parts.append("\(activeCount)进行中") }
        if pendingCount > 0 { parts.append("\(pendingCount)待处理") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                HMHaptics.tap()
                withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86)) {
                    collapsed.toggle()
                }
            } label: {
                HStack(spacing: 9) {
                    progressRing
                    Text("任务")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text("\(doneCount)/\(totalCount)")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HMColor.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(HMColor.fillSoft, in: Capsule())
                    Spacer(minLength: 4)
                    Text(progressText)
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .layoutPriority(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(HMColor.textTertiary)
                        .rotationEffect(.degrees(collapsed ? 0 : 180))
                }
                .padding(.horizontal, 12)
                .frame(height: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("任务，\(progressText)")
            .accessibilityHint(collapsed ? "轻点展开任务清单" : "轻点收起任务清单")

            if !collapsed {
                HMDivider(leadingInset: 12)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(todos.indices, id: \.self) { index in
                        let item = todos[index]
                        HStack(alignment: .top, spacing: 9) {
                            Image(systemName: todoIcon(item.status))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(todoColor(item.status))
                                .frame(width: 18)
                                .padding(.top, 1)
                            Text(item.content)
                                .font(.system(size: 13.5, weight: item.status == "in_progress" ? .semibold : .regular))
                                .strikethrough(item.status == "completed", color: HMColor.textTertiary)
                                .foregroundStyle(item.status == "completed" ? HMColor.textSecondary : HMColor.textPrimary)
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 8)
                        if index < todos.count - 1 {
                            HMDivider(leadingInset: 27)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 5)
                .padding(.bottom, 7)
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    private var progressRing: some View {
        ZStack {
            Circle()
                .stroke(HMColor.hairline, lineWidth: 2.4)
                .frame(width: 20, height: 20)
            Circle()
                .trim(from: 0, to: CGFloat(max(0.001, min(1, progress))))
                .stroke(allDone ? HMColor.success : HMColor.accent, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: 20, height: 20)
            if allDone {
                Image(systemName: "checkmark")
                    .font(.system(size: 7.5, weight: .heavy))
                    .foregroundStyle(HMColor.success)
            } else if activeCount > 0 {
                Circle()
                    .fill(HMColor.accent)
                    .frame(width: 5, height: 5)
            }
        }
    }

    private func todoIcon(_ status: String) -> String {
        switch status {
        case "completed": return "checkmark.circle.fill"
        case "in_progress": return "circle.inset.filled"
        default: return "circle"
        }
    }

    private func todoColor(_ status: String) -> Color {
        switch status {
        case "completed": return HMColor.success
        case "in_progress": return HMColor.accent
        default: return HMColor.textTertiary
        }
    }
}

// MARK: - 会话统计条（官方 sessionStats / tokenUsage / contextPressure）

struct SessionStatsBar: View {
    let stats: SessionStatsSummary

    private var items: [(icon: String, text: String)] {
        var out: [(icon: String, text: String)] = []
        if stats.turns > 0 || stats.steps > 0 {
            out.append((icon: "arrow.triangle.2.circlepath", text: "\(stats.turns) 轮"))
            out.append((icon: "list.number", text: "\(stats.steps) 步"))
        }
        if let tokensPerSecond = stats.tokensPerSecond {
            out.append((icon: "bolt.fill", text: "\(tokensPerSecond) tok/s"))
        }
        if stats.totalTokens > 0 {
            out.append((icon: "sum", text: "\(compactTokenCount(stats.totalTokens)) tok"))
        }
        if let cacheHitPercent = stats.cacheHitPercent {
            out.append((icon: "square.stack", text: "缓存命中 \(cacheHitPercent)%"))
        }
        if let contextPercent = stats.contextPercent {
            out.append((icon: "gauge", text: "上下文 \(contextPercent)%"))
        }
        return out
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items.indices, id: \.self) { index in
                    HStack(spacing: 4) {
                        Image(systemName: items[index].icon)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(HMColor.textTertiary)
                        Text(items[index].text)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(HMColor.fillSoft.opacity(0.7), in: Capsule())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 2)
        }
        .accessibilityElement(children: .combine)
        .padding(.bottom, 2)
    }
}

private func compactTokenCount(_ value: Int) -> String {
    if value >= 1_000_000 {
        let tenths = (value + 50_000) / 100_000
        return "\(tenths / 10).\(tenths % 10)M"
    }
    if value >= 10_000 {
        let tenths = (value + 500) / 1_000
        return "\(tenths / 10).\(tenths % 10)K"
    }
    return "\(value)"
}

// MARK: - 可折叠思考 / 工具过程块

struct ActivityBlock: View {
    @ObservedObject var store: ChatStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    private var runningTool: ActivityItem? {
        store.activityItems.last(where: { $0.kind == .tool && $0.status == .running })
    }

    private var reasoningText: String {
        store.activityItems.filter { $0.kind == .reasoning }.map(\.text).joined()
    }

    private var toolItems: [ActivityItem] {
        store.activityItems.filter { $0.kind == .tool }
    }

    private var rankedProcessKeys: [(key: String, count: Int)] {
        var counts: [String: Int] = [:]
        for item in toolItems {
            let key = processKey(for: item.name ?? "")
            counts[key, default: 0] += 1
        }
        return counts.map { (key: $0.key, count: $0.value) }
            .sorted { $0.count == $1.count ? $0.key < $1.key : $0.count > $1.count }
    }

    private func processKey(for name: String) -> String {
        switch name {
        case "read": return "read"
        case "read_image": return "readImage"
        case "glob", "grep": return "search"
        case "write": return "write"
        case "edit", "apply_patch": return "edit"
        case "bash", "pwsh", "shell", "terminal": return "commands"
        case "web_search": return "webSearch"
        case "web_fetch": return "webFetch"
        case "subagent", "subagent_fork": return "subagents"
        case "todo_write", "todo_read": return "plan"
        case "ask_user_question": return "questions"
        default: return "tools"
        }
    }

    private func doneLabel(for key: String) -> String {
        switch key {
        case "read": return "已读取文件"
        case "readImage": return "已读取图片"
        case "search": return "已搜索代码"
        case "write": return "已写入文件"
        case "edit": return "修改了文件"
        case "commands": return "执行了命令"
        case "webSearch": return "已搜索网页"
        case "webFetch": return "已访问网页"
        case "subagents": return "已协调子智能体"
        case "plan": return "更新了计划"
        case "questions": return "向用户提出了问题"
        default: return "已调用工具"
        }
    }

    private var processTitle: String {
        let ranked = rankedProcessKeys
        let labels = ranked.prefix(3).map { doneLabel(for: $0.key) }
        guard let first = labels.first else { return "" }
        if labels.count == 1 { return first }
        let continuation: (String) -> String = { label in
            guard first.hasPrefix("已"), label.hasPrefix("已") else { return label }
            return String(label.dropFirst())
        }
        if labels.count == 2 { return first + "并" + continuation(labels[1]) }
        var title = first + "，" + labels.dropFirst().map(continuation).joined(separator: "，")
        if ranked.count > 3 { title += "等" }
        return title
    }

    private var headline: String {
        if store.isSending {
            if store.pendingApproval != nil { return "等待你的批准，正在思考下一步" }
            if let tool = runningTool, let name = tool.name { return "执行了\(toolDisplayName(name))，正在思考下一步" }
            if !processTitle.isEmpty { return "\(processTitle)，正在思考下一步" }
            return "正在分析请求"
        }
        return store.lastTurnFailed ? "分析未完成" : "已完成分析"
    }

    private func elapsed(at now: Date) -> Double {
        guard let start = store.turnStartedAt else { return 0 }
        let end = store.turnEndedAt ?? (store.isSending ? now : start)
        return max(0, end.timeIntervalSince(start))
    }

    private func durationText(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total >= 60 { return "\(total / 60)分\(total % 60)秒" }
        return "\(total)秒"
    }

    private func statusIcon(_ status: ChatMessage.ToolStatus) -> String {
        switch status {
        case .running: return "ellipsis.circle"
        case .succeeded: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        }
    }

    private func statusColor(_ status: ChatMessage.ToolStatus) -> Color {
        switch status {
        case .running: return HMColor.accent
        case .succeeded: return HMColor.success
        case .failed: return HMColor.warning
        }
    }

    private func statusText(_ status: ChatMessage.ToolStatus) -> String {
        switch status {
        case .running: return "进行中"
        case .succeeded: return "完成"
        case .failed: return "未完成"
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    HMHaptics.tap()
                    withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.88)) {
                        expanded.toggle()
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        if store.isSending {
                            HStack(spacing: 9) {
                                ZStack {
                                    Circle()
                                        .fill(HMColor.accentSoft)
                                        .frame(width: 26, height: 26)
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(HMColor.accent)
                                }
                                Text(headline)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(HMColor.textPrimary)
                                    .lineLimit(1)
                                Spacer(minLength: 6)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(HMColor.textTertiary)
                                    .rotationEffect(.degrees(expanded ? 180 : 0))
                            }
                            HStack(spacing: 7) {
                                HMPulsingDot()
                                Text("深度求索中，用时 \(durationText(elapsed(at: context.date)))…")
                                    .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                                    .foregroundStyle(HMColor.accent)
                            }
                            .padding(.leading, 35)
                        } else {
                            HStack(spacing: 9) {
                                Image(systemName: store.lastTurnFailed ? "exclamationmark.circle.fill" : "checkmark.seal.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(store.lastTurnFailed ? HMColor.warning : HMColor.success)
                                    .frame(width: 26)
                                Text("\(headline) · \(store.lastTurnFailed ? "未完成" : "已完成")，用时 \(durationText(elapsed(at: context.date)))")
                                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                                    .foregroundStyle(HMColor.textSecondary)
                                    .lineLimit(1)
                                Spacer(minLength: 6)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(HMColor.textTertiary)
                                    .rotationEffect(.degrees(expanded ? 180 : 0))
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(store.isSending ? headline : "\(headline)，用时 \(durationText(elapsed(at: context.date)))")
                .accessibilityHint(expanded ? "轻点收起过程详情" : "轻点查看思考过程与工具步骤")

                if expanded {
                    HMDivider(leadingInset: 12)
                    VStack(alignment: .leading, spacing: 10) {
                        if !reasoningText.isEmpty {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 5) {
                                    Image(systemName: "lightbulb")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text("思考过程")
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                .foregroundStyle(HMColor.textSecondary)
                                Text(reasoningText)
                                    .font(.system(size: 13))
                                    .foregroundStyle(HMColor.textSecondary)
                                    .lineSpacing(4)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(11)
                            .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        if !toolItems.isEmpty {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(toolItems.indices, id: \.self) { index in
                                    let item = toolItems[index]
                                    HStack(spacing: 8) {
                                        Image(systemName: statusIcon(item.status))
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(statusColor(item.status))
                                            .frame(width: 18)
                                        Text(toolDisplayName(item.name ?? "tool"))
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(HMColor.textPrimary)
                                            .lineLimit(1)
                                        if let detail = item.detail, !detail.isEmpty {
                                            Text(shortenToolPath(detail))
                                                .font(.system(size: 11.5, design: .monospaced))
                                                .foregroundStyle(HMColor.textTertiary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                        Spacer(minLength: 4)
                                        Text(statusText(item.status))
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(statusColor(item.status))
                                    }
                                    .padding(.vertical, 7)
                                    if index < toolItems.count - 1 {
                                        HMDivider(leadingInset: 26)
                                    }
                                }
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 3)
                            .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        if reasoningText.isEmpty && toolItems.isEmpty {
                            Text("本轮没有额外工具或思考记录")
                                .font(.system(size: 12.5))
                                .foregroundStyle(HMColor.textTertiary)
                                .padding(.vertical, 2)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .padding(.bottom, 12)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .hmCard(radius: 18, fill: store.isSending ? HMColor.accentSurface : HMColor.surface, shadow: false)
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(store.isSending ? HMColor.accent.opacity(0.24) : HMColor.hairline, lineWidth: 0.9)
            )
        }
    }
}

// MARK: - 消息：用户气泡 / 助手无气泡正文

struct MessageBubble: View {
    let message: ChatMessage
    var isStreaming: Bool = false

    private var isUser: Bool { message.role == .user }

    var body: some View {
        if isUser {
            userMessage
        } else {
            assistantMessage
        }
    }

    private var userMessage: some View {
        HStack(alignment: .bottom, spacing: 0) {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: 6) {
                if !message.images.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(message.images.indices, id: \.self) { index in
                                if let image = UIImage(data: message.images[index]) {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 152, height: 152)
                                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
                                }
                            }
                        }
                    }
                }
                if !message.text.isEmpty {
                    Text(message.text)
                        .font(.system(.body))
                        .foregroundStyle(Color.white)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(
                            LinearGradient(colors: [HMColor.bubbleStart, HMColor.bubbleEnd], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6, topTrailingRadius: 20, style: .continuous)
                        )
                        .shadow(color: HMColor.bubbleEnd.opacity(0.22), radius: 10, x: 0, y: 4)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var assistantMessage: some View {
        HStack(alignment: .top, spacing: 10) {
            HMAssistantAvatar()
            VStack(alignment: .leading, spacing: 10) {
                if !message.text.isEmpty {
                    HMMarkdownText(text: message.text, isStreaming: isStreaming)
                } else if isStreaming {
                    HMTypingIndicator()
                }
                if !message.changedFiles.isEmpty {
                    ChangedFilesCard(files: message.changedFiles)
                }
                if let footer = message.footer {
                    usageFooter(footer)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func usageFooter(_ footer: TurnUsageFooter) -> some View {
        return HStack(spacing: 5) {
            if footer.totalTokens > 0 {
                Image(systemName: "sum")
                    .font(.system(size: 8.5, weight: .semibold))
                Text("用量 \(compactTokenCount(footer.totalTokens)) tok")
                Text("·")
            }
            Image(systemName: "clock")
                .font(.system(size: 8.5, weight: .semibold))
            Text(footer.time, style: .time)
        }
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .foregroundStyle(HMColor.textTertiary)
        .padding(.leading, 2)
        .accessibilityElement(children: .combine)
    }
}

struct HMAssistantAvatar: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(LinearGradient(colors: [HMColor.bubbleStart, HMColor.bubbleEnd], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 26, height: 26)
            Image(systemName: "sparkles")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
        }
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(0.2), lineWidth: 0.8))
        .padding(.top, 1)
        .accessibilityHidden(true)
    }
}

struct ChangedFilesCard: View {
    let files: [TurnChangedFile]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    private let collapsedLimit = 4

    private var addedTotal: Int { files.compactMap(\.added).reduce(0, +) }
    private var removedTotal: Int { files.compactMap(\.removed).reduce(0, +) }
    private var hasCounts: Bool { files.contains { $0.added != nil || $0.removed != nil } }
    private var visibleFiles: [TurnChangedFile] {
        if expanded || files.count <= collapsedLimit { return files }
        return Array(files.prefix(collapsedLimit))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                HMIconTile(systemName: "doc.text.fill", tint: HMColor.accent, size: 32, iconSize: 13)
                VStack(alignment: .leading, spacing: 2) {
                    Text("已编辑 \(files.count) 个文件")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    if hasCounts {
                        HStack(spacing: 5) {
                            Text("+\(addedTotal)").foregroundStyle(HMColor.success)
                            Text("-\(removedTotal)").foregroundStyle(HMColor.danger)
                        }
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    }
                }
                Spacer(minLength: 8)
                if files.count > collapsedLimit {
                    Button {
                        HMHaptics.tap()
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 3) {
                            Text(expanded ? "收起" : "全部")
                                .font(.system(size: 11, weight: .semibold))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                                .rotationEffect(.degrees(expanded ? 180 : 0))
                        }
                        .foregroundStyle(HMColor.textSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(HMColor.fillSoft, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(HMScaleButtonStyle())
                    .accessibilityLabel(expanded ? "收起文件列表" : "展开全部 \(files.count) 个文件")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)

            HMDivider()

            VStack(alignment: .leading, spacing: 0) {
                ForEach(visibleFiles.indices, id: \.self) { index in
                    let file = visibleFiles[index]
                    HStack(spacing: 8) {
                        Image(systemName: "doc")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(HMColor.textTertiary)
                            .frame(width: 16)
                        Text(file.path)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        if let added = file.added, added > 0 {
                            Text("+\(added)")
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HMColor.success)
                        }
                        if let removed = file.removed, removed > 0 {
                            Text("-\(removed)")
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HMColor.danger)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    if index < visibleFiles.count - 1 {
                        HMDivider(leadingInset: 36)
                    }
                }
            }
            .padding(.vertical, 3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .hmCard(radius: 16, fill: HMColor.surface, shadow: false)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - 审批弹层

struct ApprovalSheet: View {
    let approval: ApprovalInfo
    let isBusy: Bool
    let onDecision: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Capsule()
                .fill(HMColor.stroke)
                .frame(width: 36, height: 5)
                .frame(maxWidth: .infinity)
                .padding(.top, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(HMColor.warning.opacity(0.14))
                            Image(systemName: "exclamationmark.shield.fill")
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundStyle(HMColor.warning)
                        }
                        .frame(width: 54, height: 54)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("需要你的批准")
                                .font(.system(size: 22, weight: .bold))
                                .foregroundStyle(HMColor.textPrimary)
                            Text("模型请求执行下面的操作，等待你确认。")
                                .font(.system(size: 13))
                                .foregroundStyle(HMColor.textSecondary)
                        }
                        .padding(.top, 2)
                        Spacer(minLength: 0)
                    }

                    VStack(alignment: .leading, spacing: 0) {
                        approvalRow(icon: "wrench.and.screwdriver", title: "操作", value: toolDisplayName(approval.toolName))
                        if let detail = approval.detail, !detail.isEmpty {
                            HMDivider(leadingInset: 29)
                            approvalRow(icon: "scope", title: "目标", value: shortenToolPath(detail), mono: true)
                        }
                        if let reason = approval.reason, !reason.isEmpty {
                            HMDivider(leadingInset: 29)
                            approvalRow(icon: "text.alignleft", title: "说明", value: approvalReasonText(reason))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 3)
                    .hmCard(radius: 18, fill: HMColor.surface, shadow: false)

                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(HMColor.textTertiary)
                            .padding(.top, 1)
                        Text("只允许这一次操作；拒绝后模型不能执行它。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 2)

                    VStack(spacing: 10) {
                        Button {
                            HMHaptics.press()
                            onDecision(true)
                        } label: {
                            HStack(spacing: 8) {
                                if isBusy {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 13, weight: .bold))
                                }
                                Text("允许一次")
                            }
                        }
                        .buttonStyle(HMButtonStyle(kind: .primary, height: 50))
                        .disabled(isBusy)

                        Button(role: .destructive) {
                            HMHaptics.tap()
                            onDecision(false)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 12, weight: .bold))
                                Text("拒绝")
                            }
                        }
                        .buttonStyle(HMButtonStyle(kind: .destructive, height: 50))
                        .disabled(isBusy)
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 18)
            }
        }
        .background(HMBackdrop())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden)
    }

    @ViewBuilder
    private func approvalRow(icon: String, title: String, value: String, mono: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HMColor.textTertiary)
                .frame(width: 18)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
                    .tracking(0.4)
                Text(value)
                    .font(mono ? .system(size: 13, weight: .medium, design: .monospaced) : .system(size: 14, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 11)
    }
}

func toolDisplayName(_ rawName: String) -> String {
    switch rawName {
    case "read": return "读取文件"
    case "write": return "写入文件"
    case "edit": return "编辑文件"
    case "apply_patch": return "应用补丁"
    case "read_image": return "读取图片"
    case "bash", "pwsh", "shell", "terminal": return "命令"
    case "glob", "grep": return "搜索文件"
    case "web_search", "web_fetch": return "联网搜索"
    case "todo_write", "todo_read": return "整理待办"
    case "ask_user_question": return "询问用户"
    case "subagent", "subagent_fork": return "子代理"
    default: return rawName
    }
}

func shortenToolPath(_ path: String) -> String {
    let normalized = path.replacingOccurrences(of: "\\", with: "/")
    let components = normalized.split(separator: "/").map { String($0) }
    guard components.count > 2 else { return path }
    return components.suffix(2).joined(separator: "/")
}

func approvalReasonText(_ reason: String) -> String {
    let parts = reason.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: true)
    if parts.count == 2, parts[0].contains("escalate sandbox to") {
        let mode = String(parts[0]).replacingOccurrences(of: "escalate sandbox to ", with: "")
        let detail = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
        return "申请一次性「\(mode)」权限：\(detail)"
    }
    return reason
}
