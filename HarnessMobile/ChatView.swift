import SwiftUI

struct ChatView: View {
    @ObservedObject var store: ChatStore
    @State private var draft = ""
    @State private var showModelPanel = false

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !store.isSending && store.isReady && store.selectedModel != nil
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
                if let errorText = store.errorText {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 6)
                }
                modelBar
                Divider()
                inputBar
            }

            if showModelPanel {
                Color.black.opacity(0.001).ignoresSafeArea()
                    .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { showModelPanel = false } }
                ModelPanelView(store: store) {
                    withAnimation(.easeOut(duration: 0.15)) { showModelPanel = false }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 96)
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
                        switch message.role {
                        case .user, .assistant:
                            MessageBubble(message: message)
                                .id(message.id)
                        case .tool:
                            ToolCallCard(message: message)
                                .id(message.id)
                        }
                    }
                    if store.isSending {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(store.pendingApproval != nil ? "等待你的批准…" : "思考中…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .id("thinking")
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

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("发消息…", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .textFieldStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.gray.opacity(0.15))
                )
                .disabled(!store.isReady)
            Button {
                sendDraft()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 30))
            }
            .disabled(!canSend)
            .accessibilityLabel("发送")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var modelBar: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { showModelPanel.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "cpu")
                    Text(store.selectedModel?.name ?? "选择模型").lineLimit(1)
                    if let current = store.selectedModel, !current.efforts.isEmpty {
                        Text(store.selectedEffort ?? current.defaultEffort ?? "")
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.up.chevron.down").font(.caption2)
                }
                .font(.footnote)
            }
            .buttonStyle(.plain)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .disabled(store.isSending)
    }

    private func sendDraft() {
        let text = draft
        draft = ""
        store.send(text)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        if store.isSending {
            proxy.scrollTo("thinking", anchor: .bottom)
        } else if let last = store.messages.last {
            proxy.scrollTo(last.id, anchor: .bottom)
        }
    }
}

struct MessageBubble: View {
    let message: ChatMessage

    private var isUser: Bool { message.role == .user }

    var body: some View {
        HStack {
            if isUser { Spacer(minLength: 40) }
            Text(message.text)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .foregroundStyle(isUser ? Color.white : Color.primary)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(isUser ? Color.accentColor : Color.gray.opacity(0.18))
                )
            if !isUser { Spacer(minLength: 40) }
        }
    }
}

struct ToolCallCard: View {
    let message: ChatMessage

    private var status: ChatMessage.ToolStatus { message.toolStatus ?? .running }

    private var iconName: String {
        switch status {
        case .running: return "ellipsis.circle"
        case .succeeded: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        }
    }

    private var statusColor: Color {
        switch status {
        case .running: return .secondary
        case .succeeded: return .green
        case .failed: return .orange
        }
    }

    private var statusText: String {
        switch status {
        case .running: return "进行中"
        case .succeeded: return "完成"
        case .failed: return "未完成"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: iconName)
                .font(.body)
                .foregroundStyle(statusColor)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(toolDisplayName(message.toolName ?? "tool"))
                        .font(.subheadline.weight(.semibold))
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(statusColor)
                }
                if let detail = message.toolDetail, !detail.isEmpty {
                    Text(shortenToolPath(detail))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.gray.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.gray.opacity(0.22), lineWidth: 0.5)
        )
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
    default: return rawName
    }
}

func shortenToolPath(_ path: String) -> String {
    let components = path.split(separator: "/").map { String($0) }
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
