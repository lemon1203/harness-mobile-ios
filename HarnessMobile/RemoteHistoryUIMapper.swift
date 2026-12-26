import Foundation
import SwiftUI

/// 远程 `RemoteHistoryItem` → 协议无关统一展示行的薄适配器。
/// 只做字段映射与 UI 口径归一化，不承载网络/状态逻辑；渲染统一交给 `ConversationRowView`。

enum RemoteHistoryUIMapper {
    static func row(for item: RemoteHistoryItem, showMetadata: Bool) -> ConversationRow {
        if item.isMessage {
            return .message(messageRow(for: item, showMetadata: showMetadata))
        }
        return .system(systemRow(for: item))
    }

    private static func messageRow(for item: RemoteHistoryItem, showMetadata: Bool) -> ConversationMessageRow {
        let callIDs = Set(item.toolCalls.map(\.callId).filter { !$0.isEmpty })
        let dedupedSteps = (item.turnProcess?.steps ?? []).filter { step in
            guard let callID = step.callId, !callID.isEmpty else { return true }
            return !callIDs.contains(callID)
        }
        let loweredStates = (item.toolCalls.map(\.state) + dedupedSteps.map(\.state))
            .compactMap { $0?.lowercased() }
        let badStates = ["error", "failed", "aborted", "interrupted", "max-tokens"]
        let lifecycle = item.turnLifecycleState?.lowercased()
        let stayOpen = loweredStates.contains("running")
            || loweredStates.contains(where: { badStates.contains($0) })
            || (lifecycle.map { ["running", "error", "aborted", "interrupted", "max-tokens"].contains($0) } ?? false)

        let tools = item.toolCalls.map { call in
            ConversationToolCall(id: call.callId,
                                 name: call.name,
                                 state: call.state,
                                 argsRaw: call.argsRaw,
                                 output: call.output,
                                 phaseText: call.phase?.displayText,
                                 imageCount: call.images.count)
        }
        let steps = dedupedSteps.map { step in
            ConversationActivityStep(kind: step.kind,
                                     name: step.name,
                                     summary: step.summary,
                                     state: step.state,
                                     callID: step.callId)
        }
        let activity: ConversationActivityGroup? = (tools.isEmpty && steps.isEmpty) ? nil : ConversationActivityGroup(
            tools: tools,
            steps: steps,
            stepCount: item.turnProcess?.count ?? max(steps.count, tools.count),
            stepsTruncated: item.turnProcess?.stepsTruncated ?? false,
            lifecycleState: item.turnLifecycleState,
            stayOpen: stayOpen
        )

        let images = (item.images + item.unavailableImages).map { image in
            ConversationImage(id: "\(item.id)-\(image.attachmentId ?? "")-\(image.name ?? "")-\(image.mediaType ?? "")",
                              name: image.name,
                              mediaType: image.mediaType,
                              width: image.width,
                              height: image.height,
                              bytes: image.bytes,
                              unavailable: image.unavailable)
        }

        let metadata: ConversationMetadata? = showMetadata ? ConversationMetadata(
            presentedFiles: item.presentedFiles.map(\.path),
            producedFiles: item.producedFiles,
            fileChanges: item.fileChanges.map(\.path),
            usageText: usageText(item.usage),
            timingText: item.timing?.runMs.map { String(format: "%.1f 秒", $0 / 1000.0) },
            modelText: item.actualModel?.displayText,
            lifecycleText: item.turnLifecycleState
        ) : nil

        return ConversationMessageRow(id: item.id,
                                      role: item.isUserMessage ? .user : .assistant,
                                      text: item.text,
                                      images: images,
                                      activity: activity,
                                      metadata: metadata,
                                      showsAssistantImages: !item.isUserMessage)
    }

    private static func usageText(_ usage: RemoteTokenUsage?) -> String? {
        guard let usage else { return nil }
        let input = usage.uncachedInputTokens + usage.cacheReadTokens + usage.cacheWriteTokens
        return "输入 \(input) · 输出 \(usage.outputTokens)"
    }

    private static func systemRow(for item: RemoteHistoryItem) -> ConversationRow {
        let info = classify(item)
        return .system(ConversationSystemRow(
            id: item.id,
            kind: item.kind,
            title: info.title,
            detail: info.detail,
            errorText: item.errorText,
            state: item.state,
            status: item.status,
            iconName: info.icon,
            tint: info.tint
        ))
    }

    private static func classify(_ item: RemoteHistoryItem) ->
        (icon: String, title: String, detail: String?, tint: ConversationTint) {
        let detail = structuredDetail(item)
        switch item.kind {
        case "compaction":
            var parts: [String] = []
            if let count = item.shadowedItemCount { parts.append("折叠 \(count) 条事件") }
            if let tokens = item.shadowedTokenCount { parts.append("\(tokens) tokens") }
            if !parts.isEmpty {
                return ("arrow.triangle.2.circlepath", "上下文压缩",
                        parts.joined(separator: " · ") + (detail.map { "\n\($0)" } ?? ""),
                        conversationTint(item.state))
            }
            return ("arrow.triangle.2.circlepath", "上下文压缩", detail, conversationTint(item.state))
        case "retry":
            let title: String
            if let retry = item.retry, let max = item.maxRetries {
                title = "重试 \(retry)/\(max)"
            } else if let retry = item.retry {
                title = "重试 \(retry)"
            } else {
                title = "重试中"
            }
            return ("arrow.clockwise", title, detail, conversationTint(item.status))
        case "command":
            return ("terminal", "命令 · \(item.name ?? "命令")", detail,
                    conversationTint(item.status ?? item.state))
        case "wake":
            return ("alarm", "定时唤醒", detail, .primary)
        case "question-reply":
            return ("bubble.left.and.bubble.right", "问题回复", detail, .primary)
        case "turn-error":
            return ("exclamationmark.triangle.fill", "轮次出错", detail, .danger)
        case "max-tokens":
            return ("textformat.size", "达到最大 token 限制", detail, .warning)
        case "turn-aborted":
            return ("stop.circle", "本轮已中止", detail, .warning)
        default:
            if let kind = item.kind, kind.hasPrefix("tool-workflow") {
                return ("rectangle.3.group", "工作流 · \(kind)", detail, .secondary)
            }
            return ("line.3.horizontal", "系统事件 · \(item.kind ?? "未知")", detail, .secondary)
        }
    }

    private static func structuredDetail(_ item: RemoteHistoryItem) -> String? {
        let candidates = [item.questionReply?.displayText, item.summary, item.detailMessage, item.text]
        let parts = candidates
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    private static func conversationTint(_ raw: String?) -> ConversationTint {
        switch raw?.lowercased() {
        case "error", "failed", "aborted", "max-tokens": return .danger
        case "running", "scheduled", "started", "cancelled": return .warning
        case "done", "ok", "completed", "success": return .success
        default: return .secondary
        }
    }
}
