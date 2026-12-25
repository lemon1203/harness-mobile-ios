import Foundation
import SwiftUI

/// 远程只读历史中的单条时间线行：普通消息与结构化行混排，按服务端 seq 顺序呈现。
struct RemoteHistoryItemRow: View {
    let item: RemoteHistoryItem
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        if item.isMessage {
            messageContent
        } else {
            RemoteStructuredRow(item: item)
        }
    }

    @ViewBuilder
    private var messageContent: some View {
        if item.isUserMessage {
            userMessage
        } else {
            assistantMessage
        }
    }

    private var userMessage: some View {
        VStack(alignment: .trailing, spacing: 8) {
            VStack(alignment: .trailing, spacing: 6) {
                if !item.text.isEmpty {
                    Text(item.text)
                        .font(.system(size: 16 * settings.chatFontScale))
                        .foregroundStyle(HMColor.ink)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(
                            HMColor.surfaceMuted,
                            in: UnevenRoundedRectangle(topLeadingRadius: 22,
                                                       bottomLeadingRadius: 22,
                                                       bottomTrailingRadius: 6,
                                                       topTrailingRadius: 22,
                                                       style: .continuous)
                        )
                }
                remoteImages
            }
            if !item.toolCalls.isEmpty {
                RemoteToolList(calls: item.toolCalls)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var assistantMessage: some View {
        HStack(alignment: .top, spacing: 9) {
            HMAssistantAvatar()
            VStack(alignment: .leading, spacing: 8) {
                if !item.text.isEmpty {
                    HMMarkdownText(text: item.text)
                }
                remoteImages
                if let process = item.turnProcess {
                    RemoteTurnProcessCard(process: process)
                }
                if !item.toolCalls.isEmpty {
                    RemoteToolList(calls: item.toolCalls)
                }
                RemoteUnknownBlocksView(blocks: item.unknownBlocks)
                RemoteFileSummaryView(item: item)
                RemoteTurnMetaFooter(item: item)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var remoteImages: some View {
        let images = item.images + item.unavailableImages
        if !images.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(images.enumerated()), id: \.offset) { _, image in
                    RemoteHistoryImagePlaceholder(image: image)
                }
            }
        }
    }
}

private func remoteStateTint(_ state: String?) -> Color {
    guard let state else { return HMColor.textSecondary }
    switch state.lowercased() {
    case "error", "failed", "aborted", "max-tokens":
        return HMColor.danger
    case "running", "scheduled", "started", "cancelled":
        return HMColor.warning
    case "stopped":
        return HMColor.textSecondary
    case "done", "ok", "completed", "success":
        return HMColor.success
    default:
        return HMColor.textSecondary
    }
}

private struct RemoteHistoryImagePlaceholder: View {
    let image: RemoteHistoryImage

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: image.unavailable ? "photo.badge.exclamationmark" : "photo")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(HMColor.textTertiary)
            VStack(alignment: .leading, spacing: 1) {
                Text(image.name ?? image.mediaType ?? "图片附件")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                Text(image.unavailable
                     ? "图片不可用（电脑端未保留附件）"
                     : "远程图片附件 · 只读历史暂不展示内容")
                    .font(.system(size: 11))
                    .foregroundStyle(HMColor.textTertiary)
            }
            Spacer(minLength: 0)
            if let bytes = image.bytes, bytes > 0 {
                Text(Self.byteText(bytes))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(HMColor.textTertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(image.unavailable ? "图片不可用" : "远程图片附件，只读历史不展示内容")
    }

    private static func byteText(_ bytes: Int) -> String {
        if bytes >= 1_000_000 { return String(format: "%.1f MB", Double(bytes) / 1_000_000) }
        if bytes >= 1_000 { return String(format: "%.0f KB", Double(bytes) / 1_000) }
        return "\(bytes) B"
    }
}

private struct RemoteToolList: View {
    let calls: [RemoteToolCall]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(calls.enumerated()), id: \.offset) { _, call in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: "wrench.and.screwdriver")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(HMColor.textSecondary)
                        Text(call.name ?? "工具调用")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                            .lineLimit(1)
                        if let phaseText = call.phase?.displayText, !phaseText.isEmpty {
                            Text(phaseText)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(HMColor.textSecondary)
                                .lineLimit(1)
                        }
                        if let state = call.state {
                            HMBadge(text: state, tint: remoteStateTint(state))
                        }
                        Spacer(minLength: 0)
                    }
                    if let args = call.argsRaw, !args.isEmpty {
                        Text(Self.truncate(args, limit: 320))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(3)
                            .textSelection(.enabled)
                    }
                    if let output = call.output, !output.isEmpty {
                        Text(Self.truncate(output, limit: 480))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(4)
                            .textSelection(.enabled)
                    }
                    if !call.images.isEmpty {
                        Text("工具返回 \(call.images.count) 张图片（只读历史不展示）")
                            .font(.system(size: 11))
                            .foregroundStyle(HMColor.textTertiary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
        }
    }

    private static func truncate(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "…"
    }
}

private struct RemoteTurnProcessCard: View {
    let process: RemoteTurnProcess

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet.rectangle")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                Text("过程 · \(process.count) 步")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                if process.stepsTruncated {
                    Text("（已截断）")
                        .font(.system(size: 11))
                        .foregroundStyle(HMColor.textTertiary)
                }
                Spacer(minLength: 0)
            }
            ForEach(Array(process.steps.enumerated()), id: \.offset) { _, step in
                HStack(alignment: .top, spacing: 5) {
                    Text(Self.kindLabel(step.kind))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(HMColor.textSecondary)
                    if let name = step.name, !name.isEmpty {
                        Text(name)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(HMColor.textPrimary)
                            .lineLimit(1)
                    }
                    if let summary = step.summary, !summary.isEmpty {
                        Text(summary)
                            .font(.system(size: 11.5))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(2)
                    }
                    if let state = step.state {
                        HMBadge(text: state, tint: remoteStateTint(state))
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private static func kindLabel(_ kind: String) -> String {
        switch kind {
        case "tool": return "工具"
        case "think": return "思考"
        default: return kind
        }
    }
}

private struct RemoteUnknownBlocksView: View {
    let blocks: [RemoteHistoryBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                if case .unknown(let type, let text) = block {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("未支持的内容块 · \(type)")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(HMColor.textSecondary)
                        if let text, !text.isEmpty {
                            Text(text)
                                .font(.system(size: 11.5))
                                .foregroundStyle(HMColor.textSecondary)
                                .lineLimit(3)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
    }
}

private struct RemoteFileSummaryView: View {
    let item: RemoteHistoryItem

    private var summaryLines: [String] {
        var lines: [String] = []
        if !item.presentedFiles.isEmpty {
            lines.append("展示文件：" + item.presentedFiles.map(\.path).joined(separator: "、"))
        }
        if !item.producedFiles.isEmpty {
            lines.append("产出文件：" + item.producedFiles.joined(separator: "、"))
        }
        if !item.fileChanges.isEmpty {
            lines.append("改动：" + item.fileChanges.map(\.path).joined(separator: "、"))
        }
        return lines
    }

    var body: some View {
        let lines = summaryLines
        return Group {
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(lines, id: \.self) { line in
                        Text(line)
                            .font(.system(size: 11.5))
                            .foregroundStyle(HMColor.textTertiary)
                            .lineLimit(2)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }
}

private struct RemoteTurnMetaFooter: View {
    let item: RemoteHistoryItem

    private var summary: String {
        var parts: [String] = []
        if let usage = item.usage {
            let input = usage.uncachedInputTokens + usage.cacheReadTokens + usage.cacheWriteTokens
            parts.append("输入 \(input) · 输出 \(usage.outputTokens)")
        }
        if let runMs = item.timing?.runMs {
            parts.append(String(format: "%.1f 秒", runMs / 1000.0))
        }
        if let model = item.actualModel, !model.displayText.isEmpty { parts.append(model.displayText) }
        if let lifecycle = item.turnLifecycleState, !lifecycle.isEmpty { parts.append(lifecycle) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let text = summary
        return Group {
            if !text.isEmpty {
                Text(text)
                    .font(.system(size: 11))
                    .foregroundStyle(HMColor.textTertiary)
                    .textSelection(.enabled)
            }
        }
    }
}

/// 结构化行：按 kind 映射为可读的只读状态行；未知 kind 安全降级，不静默丢弃。
private struct RemoteStructuredRow: View {
    let item: RemoteHistoryItem

    var body: some View {
        let info = classify(item)
        return HStack(alignment: .top, spacing: 9) {
            Image(systemName: info.icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(info.tint)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(info.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    if let state = item.state {
                        HMBadge(text: state, tint: remoteStateTint(state))
                    }
                    if let status = item.status {
                        HMBadge(text: status, tint: remoteStateTint(status))
                    }
                    Spacer(minLength: 0)
                }
                if let detail = info.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 12.5))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if let error = item.errorText, !error.isEmpty {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(HMColor.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func classify(_ item: RemoteHistoryItem) -> (icon: String, title: String, detail: String?, tint: Color) {
        let detail = structuredDetail(item)
        switch item.kind {
        case "compaction":
            var parts: [String] = []
            if let count = item.shadowedItemCount { parts.append("折叠 \(count) 条事件") }
            if let tokens = item.shadowedTokenCount { parts.append("\(tokens) tokens") }
            if !parts.isEmpty {
                return ("arrow.triangle.2.circlepath", "上下文压缩", parts.joined(separator: " · ") + (detail.map { "\n\($0)" } ?? ""), remoteStateTint(item.state))
            }
            return ("arrow.triangle.2.circlepath", "上下文压缩", detail, remoteStateTint(item.state))
        case "retry":
            let title: String
            if let retry = item.retry, let max = item.maxRetries {
                title = "重试 \(retry)/\(max)"
            } else if let retry = item.retry {
                title = "重试 \(retry)"
            } else {
                title = "重试中"
            }
            return ("arrow.clockwise", title, detail, remoteStateTint(item.status))
        case "command":
            let name = item.name ?? "命令"
            return ("terminal", "命令 · \(name)", detail, remoteStateTint(item.status ?? item.state))
        case "wake":
            return ("alarm", "定时唤醒", detail, HMColor.accent)
        case "question-reply":
            return ("bubble.left.and.bubble.right", "问题回复", detail, HMColor.accent)
        case "turn-error":
            return ("exclamationmark.triangle.fill", "轮次出错", detail, HMColor.danger)
        case "max-tokens":
            return ("textformat.size", "达到最大 token 限制", detail, HMColor.warning)
        case "turn-aborted":
            return ("stop.circle", "本轮已中止", detail, HMColor.warning)
        default:
            if let kind = item.kind, kind.hasPrefix("tool-workflow") {
                return ("rectangle.3.group", "工作流 · \(kind)", detail, HMColor.textSecondary)
            }
            return ("line.3.horizontal", "系统事件 · \(item.kind ?? "未知")", detail, HMColor.textSecondary)
        }
    }

    private func structuredDetail(_ item: RemoteHistoryItem) -> String? {
        let candidates = [item.questionReply?.displayText, item.summary, item.detailMessage, item.text]
        let parts = candidates
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
}
