import SwiftUI
import UIKit
import PhotosUI
import Combine

struct ApprovalSheet: View {
    let approval: ApprovalInfo
    let isBusy: Bool
    let errorText: String?
    let onDecision: (Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var commandExpanded = false

    private var factText: String? {
        guard let raw = approval.fact?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw
    }

    private var commandText: String? {
        guard let raw = approval.command?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw
    }

    private var detailText: String? {
        guard let raw = approval.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw
    }

    private var reasonText: String? {
        guard let raw = approval.reason?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw
    }

    /// 后端不同来源可能把同一段路径/命令同时填进 detail、fact、command；只保留一份，避免重复刷屏。
    private var showsDetail: Bool {
        guard let detail = detailText else { return false }
        if detail == factText || detail == commandText { return false }
        if let fact = factText, fact.contains(detail), detail.count < fact.count { return false }
        return true
    }

    private var showsCommand: Bool {
        guard let command = commandText else { return false }
        return command != factText
    }

    var body: some View {
        NavigationStack {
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
                        if let fact = factText {
                            HMDivider(leadingInset: 29)
                            approvalRow(
                                icon: approval.factHighlight ? "exclamationmark.triangle.fill" : "doc.text",
                                title: "请求内容",
                                value: fact,
                                valueColor: approval.factHighlight ? HMColor.warning : HMColor.textPrimary,
                                bold: approval.factHighlight
                            )
                        }
                        if showsCommand, let command = commandText {
                            HMDivider(leadingInset: 29)
                            commandRow(command)
                        }
                        if showsDetail, let detail = detailText {
                            HMDivider(leadingInset: 29)
                            approvalRow(icon: "scope", title: "目标", value: shortenToolPath(detail), mono: true)
                        }
                        if let reason = reasonText, reason != factText {
                            HMDivider(leadingInset: 29)
                            approvalRow(icon: "text.alignleft", title: "说明", value: approvalReasonText(reason))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 3)
                    .hmCard(radius: 18, fill: HMColor.surface, shadow: false)

                    if let errorText, !errorText.isEmpty {
                        quietErrorLine(errorText)
                    }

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

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { approvalActions }
                        VStack(spacing: 10) { approvalActions }
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 18)
            }
            .navigationTitle("需要你的批准")
            .navigationBarTitleDisplayMode(.inline)
        }
        .hmSolidSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden)
    }

    @ViewBuilder
    private func approvalRow(
        icon: String,
        title: String,
        value: String,
        mono: Bool = false,
        valueColor: Color = HMColor.textPrimary,
        bold: Bool = false
    ) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(bold ? valueColor : HMColor.textTertiary)
                .frame(width: 18)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
                    .tracking(0.4)
                Text(value)
                    .font(mono
                        ? .system(size: 13, weight: bold ? .semibold : .medium, design: .monospaced)
                        : .system(size: 14, weight: bold ? .semibold : .medium))
                    .foregroundStyle(valueColor)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 11)
    }

    private var approvalActions: some View {
        Group {
            approvalActionButton(title: "允许一次", kind: .primary, showsProgress: isBusy) {
                HMHaptics.press()
                onDecision(true)
            }
            approvalActionButton(title: "拒绝", kind: .destructive, showsProgress: false) {
                HMHaptics.tap()
                onDecision(false)
            }
        }
    }

    private enum ApprovalActionKind {
        case primary, destructive
    }

    private func approvalActionButton(
        title: String,
        kind: ApprovalActionKind,
        showsProgress: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(kind == .primary ? HMColor.onInk : HMColor.danger)
                    .opacity(showsProgress ? 0 : 1)
                if showsProgress {
                    ProgressView()
                        .controlSize(.small)
                        .tint(HMColor.onInk)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(
                (kind == .primary ? HMColor.ink : HMColor.danger.opacity(0.09)),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(kind == .primary ? Color.clear : HMColor.danger.opacity(0.35), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .accessibilityLabel(title)
    }

    /// 先给一行摘要；点开后查看完整命令原文（等宽、可选择、滚动）。
    @ViewBuilder
    private func commandRow(_ command: String) -> some View {
        let flattened = command.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: "terminal")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HMColor.textTertiary)
                .frame(width: 18)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 5) {
                Text("命令")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
                    .tracking(0.4)
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                        commandExpanded.toggle()
                    }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(flattened)
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(HMColor.textPrimary)
                            .lineLimit(commandExpanded ? nil : 2)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: commandExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(HMColor.textSecondary)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("命令摘要：\(flattened)")
                .accessibilityValue(commandExpanded ? "已展开" : "已折叠")
                .accessibilityHint(commandExpanded ? "收起命令原文" : "展开查看完整命令")
                if commandExpanded {
                    ScrollView([.horizontal, .vertical]) {
                        Text("\(Text(verbatim: "$ ").foregroundStyle(HMColor.textTertiary))\(Text(verbatim: command))")
                            .font(.system(size: 12, weight: .regular, design: .monospaced))
                            .foregroundStyle(HMColor.textPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: true, vertical: true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 170, alignment: .topLeading)
                    .padding(10)
                    .background(HMColor.codeSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 11)
    }

    @ViewBuilder
    private func quietErrorLine(_ message: String) -> some View {
        Label {
            Text(message)
                .font(.footnote)
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(3)
                .textSelection(.enabled)
        } icon: {
            Image(systemName: "exclamationmark.circle")
                .font(.footnote)
        }
        .foregroundStyle(HMColor.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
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

// MARK: - 远程提问弹层（ask_user_question / plan-review / approval）
