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

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                messagesArea
                if let errorText = store.errorText, !errorText.isEmpty {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .lineLimit(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 4)
                }
                composer
            }

            if showModelPanel {
                Color.black.opacity(0.001).ignoresSafeArea()
                    .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { showModelPanel = false } }
                ModelPanelView(store: store) {
                    withAnimation(.easeOut(duration: 0.15)) { showModelPanel = false }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 138)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
                .zIndex(2)
            }
        }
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

    private var messagesArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if store.messages.isEmpty && !store.isSending {
                        VStack(spacing: 18) {
                            Text("探索未至之境")
                                .font(.system(size: 34, weight: .bold))
                                .padding(.top, 54)
                            HStack(spacing: 4) {
                                Button {
                                    Task { await store.switchPreset("standard") }
                                } label: {
                                    Label("Agent", systemImage: "sparkles")
                                        .font(.subheadline.weight(store.selectedPreset == "standard" ? .semibold : .medium))
                                        .padding(.horizontal, 18).padding(.vertical, 10)
                                        .foregroundStyle(store.selectedPreset == "standard" ? Color.white : Color.secondary)
                                        .background(store.selectedPreset == "standard" ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.clear), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                Button {
                                    Task { await store.switchPreset("chat") }
                                } label: {
                                    Label("聊天", systemImage: "bubble.left")
                                        .font(.subheadline.weight(store.selectedPreset == "chat" ? .semibold : .medium))
                                        .padding(.horizontal, 18).padding(.vertical, 10)
                                        .foregroundStyle(store.selectedPreset == "chat" ? Color.white : Color.secondary)
                                        .background(store.selectedPreset == "chat" ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.clear), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(4)
                            .background(Color.gray.opacity(0.12), in: Capsule())
                            .disabled(store.isSending)
                            HStack(spacing: 10) {
                                Label(store.workspaces.first(where: { $0.id == store.workspaceForNewSession })?.title ?? "默认工作区", systemImage: "folder")
                                    .font(.footnote.weight(.medium))
                                    .padding(.horizontal, 14).padding(.vertical, 9)
                                    .background(Color.gray.opacity(0.12), in: Capsule())
                                Label(store.selectedPreset == "standard" ? "Agent 模式" : "聊天模式", systemImage: "cpu")
                                    .font(.footnote.weight(.medium))
                                    .padding(.horizontal, 14).padding(.vertical, 9)
                                    .background(Color.gray.opacity(0.12), in: Capsule())
                            }
                            .foregroundStyle(.secondary)
                            if store.selectedModel == nil {
                                Text("还没有可用模型，点击下方「选择模型」添加提供商。")
                                    .font(.footnote)
                                    .multilineTextAlignment(.center)
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 8)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }

                    ForEach(store.messages) { message in
                        if message.role != .tool {
                            if message.role == .assistant,
                               message.id == lastAssistantID,
                               store.turnStartedAt != nil {
                                ActivityBlock(store: store)
                                    .id("activity-\(message.id.uuidString)")
                            }
                            MessageBubble(message: message)
                                .id(message.id)
                        }
                    }

                    if store.turnStartedAt != nil, store.messages.last?.role != .assistant {
                        ActivityBlock(store: store)
                            .id("activity-live")
                    }
                }
                .padding(16)
            }
            .onChange(of: store.messages.count) { _ in
                scrollToBottom(proxy)
            }
            .onChange(of: store.isSending) { _ in
                scrollToBottom(proxy)
            }
        }
    }

    // MARK: - 输入栏（多行输入 + 附件/权限/模型/发送工具栏）

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !pendingImages.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(pendingImages) { item in
                            ZStack(alignment: .topTrailing) {
                                if let image = UIImage(data: item.data) {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 58, height: 58)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                Button {
                                    pendingImages.removeAll { $0.id == item.id }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 18))
                                        .foregroundStyle(.white, .black.opacity(0.65))
                                }
                                .offset(x: 6, y: -6)
                                .accessibilityLabel("移除图片")
                            }
                            .padding(.top, 6)
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .frame(height: 66)
            }

            if let imageError {
                Text(imageError).font(.caption).foregroundStyle(.red)
            }

            TextField("发消息或创建任务，/ 调用指令，@ 文件或对话", text: $draft, axis: .vertical)
                .lineLimit(2...6)
                .textFieldStyle(.plain)
                .padding(.horizontal, 6)
                .padding(.top, 2)
                .frame(minHeight: 46, alignment: .topLeading)
                .disabled(!store.isReady)

            HStack(spacing: 10) {
                Button {
                    showPhotoPicker = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 19, weight: .medium))
                        .frame(width: 36, height: 36)
                        .background(Color.primary.opacity(0.07), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!store.isReady || store.isSending)
                .accessibilityLabel("添加图片")

                if store.selectedPreset != "chat", !store.permissionOptions.isEmpty {
                    permissionControl
                }

                Spacer(minLength: 4)

                modelPill
                sendOrStopButton
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
        .padding(.top, 4)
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
                Image(systemName: "checkmark.shield").font(.footnote)
                Text(store.currentPermissionDisplayName).font(.footnote).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 8).padding(.vertical, 8)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .disabled(store.isSending || !store.isReady)
    }

    private var modelPill: some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { showModelPanel.toggle() }
        } label: {
            HStack(spacing: 5) {
                Text(store.selectedModel?.name ?? "选择模型")
                    .font(.subheadline)
                    .lineLimit(1)
                    .foregroundStyle(.primary)
                if let current = store.selectedModel, !current.efforts.isEmpty {
                    Text(store.selectedEffort ?? current.defaultEffort ?? "")
                        .font(.subheadline)
                        .foregroundStyle(.blue)
                }
                Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.blue.opacity(0.22)))
        }
        .buttonStyle(.plain)
        .disabled(store.isSending)
    }

    @ViewBuilder
    private var sendOrStopButton: some View {
        if store.isSending {
            Button {
                store.cancelCurrentTurn()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Color.accentColor, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("停止生成")
        } else {
            Button {
                sendDraft()
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(canSend ? Color.accentColor : Color.gray.opacity(0.35), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("发送")
        }
    }

    @MainActor
    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        imageError = nil
        var loaded: [PendingImageAttachment] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data),
                  let jpeg = image.jpegData(compressionQuality: 0.82) else { continue }
            loaded.append(PendingImageAttachment(data: jpeg, mediaType: "image/jpeg", name: "photo-\(pendingImages.count + loaded.count + 1).jpg"))
        }
        if loaded.isEmpty { imageError = "无法读取所选图片" }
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
        withAnimation(.easeOut(duration: 0.15)) { showModelPanel = false }
        store.send(text, images: images)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        if store.isSending && store.messages.last?.role != .assistant {
            proxy.scrollTo("activity-live", anchor: .bottom)
        } else if let last = store.messages.last {
            proxy.scrollTo(last.id, anchor: .bottom)
        }
    }
}

// MARK: - 可折叠思考/工具过程块

struct ActivityBlock: View {
    @ObservedObject var store: ChatStore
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

    private var headline: String {
        if store.isSending {
            if store.pendingApproval != nil { return "等待你的批准，正在思考下一步" }
            if let tool = runningTool, let name = tool.name { return "执行了\(toolDisplayName(name))，正在思考下一步" }
            if !reasoningText.isEmpty { return "深度求索中" }
            return "正在思考"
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
        case .running: return .secondary
        case .succeeded: return .green
        case .failed: return .orange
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
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        if store.isSending {
                            HStack(spacing: 8) {
                                Image(systemName: "sparkles").font(.footnote)
                                Text(headline).font(.subheadline)
                                Spacer()
                                Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption2)
                            }
                            .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Image(systemName: "bolt.horizontal.circle").font(.footnote)
                                Text("深度求索中，用时 \(durationText(elapsed(at: context.date)))…").font(.subheadline)
                            }
                            .foregroundStyle(.blue)
                            .padding(.leading, 2)
                        } else {
                            HStack(spacing: 8) {
                                Image(systemName: store.lastTurnFailed ? "exclamationmark.circle" : "checkmark.seal").font(.footnote)
                                Text("\(headline) · \(store.lastTurnFailed ? "未完成" : "已完成")，用时 \(durationText(elapsed(at: context.date)))")
                                    .font(.subheadline)
                                Spacer()
                                Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption2)
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if expanded {
                    if !reasoningText.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("思考过程").font(.caption).foregroundStyle(.secondary)
                            Text(reasoningText)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(10)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    if !toolItems.isEmpty {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(toolItems) { item in
                                HStack(spacing: 8) {
                                    Image(systemName: statusIcon(item.status)).foregroundStyle(statusColor(item.status))
                                    Text(toolDisplayName(item.name ?? "tool")).font(.footnote)
                                    if let detail = item.detail, !detail.isEmpty {
                                        Text(shortenToolPath(detail)).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    Text(statusText(item.status)).font(.caption2).foregroundStyle(statusColor(item.status))
                                }
                            }
                        }
                        .padding(10)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    if reasoningText.isEmpty && toolItems.isEmpty {
                        Text("本轮没有额外工具或思考记录").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

// MARK: - 消息气泡 / 审批

struct MessageBubble: View {
    let message: ChatMessage

    private var isUser: Bool { message.role == .user }

    var body: some View {
        HStack(alignment: .bottom) {
            if isUser { Spacer(minLength: 40) }
            VStack(alignment: isUser ? .trailing : .leading, spacing: 5) {
                if !message.images.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(message.images.indices, id: \.self) { index in
                                if let image = UIImage(data: message.images[index]) {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(maxWidth: 170, maxHeight: 190)
                                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                }
                            }
                        }
                    }
                }
                if !message.text.isEmpty {
                    Text(message.text)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .foregroundStyle(isUser ? Color.white : Color.primary)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(isUser ? Color.accentColor : Color.gray.opacity(0.18))
                        )
                }
            }
            if !isUser { Spacer(minLength: 40) }
        }
    }
}

struct ApprovalSheet: View {
    let approval: ApprovalInfo
    let isBusy: Bool
    let onDecision: (Bool) -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text("需要你的批准")
                        .font(.title2.bold())
                }
                VStack(alignment: .leading, spacing: 10) {
                    approvalRow(title: "操作", value: toolDisplayName(approval.toolName))
                    if let detail = approval.detail, !detail.isEmpty {
                        approvalRow(title: "目标", value: shortenToolPath(detail))
                    }
                    if let reason = approval.reason, !reason.isEmpty {
                        approvalRow(title: "说明", value: approvalReasonText(reason))
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.gray.opacity(0.12))
                )
                Text("只允许这一次操作；拒绝后模型不能执行它。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button {
                    onDecision(true)
                } label: {
                    Text("允许一次")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isBusy)
                Button(role: .destructive) {
                    onDecision(false)
                } label: {
                    Text("拒绝")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(isBusy)
            }
            .padding(24)
            .navigationTitle("审批")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func approvalRow(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline)
                .textSelection(.enabled)
        }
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
