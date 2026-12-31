import Foundation
import SwiftUI

/// 远程 `RemoteHistoryItem` → 协议无关统一展示行的薄适配器。
/// 只做字段映射与 UI 口径归一化，不承载网络/状态逻辑；渲染统一交给 `ConversationRowView`。

enum RemoteHistoryUIMapper {
    static func row(for item: RemoteHistoryItem, showMetadata: Bool) -> ConversationRow {
        if item.role == "user" || item.role == "assistant" {
            let message = messageRow(for: item, showMetadata: showMetadata)
            // 消息行必须有任一可展示内容（正文/活动/图片/元数据/未知块）；
            // 完全空壳的畸形项走系统占位，避免出现只有头像的空白 assistant 行。
            if hasVisibleContent(message) {
                return .message(message)
            }
        }
        // 结构化行、未知 kind、既无 role 又无 kind 的未知原始项：全部给可见系统/占位行，不静默丢。
        return .system(systemRow(for: item))
    }

    private static func hasVisibleContent(_ message: ConversationMessageRow) -> Bool {
        if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if !message.images.isEmpty { return true }
        if let activity = message.activity, !activity.isEmpty { return true }
        if !message.unsupportedBlocks.isEmpty { return true }
        if let metadata = message.metadata, !metadata.isEmpty { return true }
        return false
    }

    /// 仅 `role == user/assistant` 的项走消息行；纯工具调用 assistant（text 空）与纯图片 user 都保留。
    private static func messageRow(for item: RemoteHistoryItem, showMetadata: Bool) -> ConversationMessageRow {
        let isUser = item.isUserMessage
        var toolCallsByID: [String: RemoteToolCall] = [:]
        for call in item.toolCalls where !call.callId.isEmpty {
            if toolCallsByID[call.callId] == nil { toolCallsByID[call.callId] = call }
        }
        var mappedSteps: [ConversationActivityStep] = []
        var seenStepIDs = Set<String>()
        if let process = item.turnProcess, !process.steps.isEmpty {
            for raw in process.steps {
                let call = raw.callId.flatMap { toolCallsByID[$0] }
                let step = activityStep(from: raw, turn: item.turn, toolCall: call)
                if seenStepIDs.insert(step.id).inserted { mappedSteps.append(step) }
            }
        } else {
            // 老宿主没有 turnProcess：退回把 item 自身工具调用映射为步骤（有内联详情，按钮不可用）。
            for call in item.toolCalls {
                let step = fallbackToolStep(call, turn: item.turn)
                if seenStepIDs.insert(step.id).inserted { mappedSteps.append(step) }
            }
        }
        let loweredStates = (item.toolCalls.map(\.state) + mappedSteps.map(\.state))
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
        let activity: ConversationActivityGroup? = (tools.isEmpty && mappedSteps.isEmpty) ? nil : ConversationActivityGroup(
            tools: tools,
            steps: mappedSteps,
            stepCount: item.turnProcess?.count ?? max(mappedSteps.count, tools.count),
            stepsTruncated: item.turnProcess?.stepsTruncated ?? false,
            lifecycleState: item.turnLifecycleState,
            stayOpen: stayOpen,
            turn: item.turn
        )

        // 助手消息只展示正文 image 块（不存在时用 unavailableImages 占位），工具结果图不并入消息图片。
        let images = ((isUser ? item.images : item.blockImages) + item.unavailableImages).map { image in
            ConversationImage(id: "\(item.id)-\(image.attachmentId ?? "")-\(image.name ?? "")-\(image.mediaType ?? "")",
                              name: image.name,
                              mediaType: image.mediaType,
                              width: image.width,
                              height: image.height,
                              bytes: image.bytes,
                              unavailable: image.unavailable)
        }

        let unsupportedBlocks: [ConversationUnsupportedBlock] = item.unknownBlocks.map { block -> ConversationUnsupportedBlock in
            switch block {
            case .unknown(let type, let text):
                let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
                return ConversationUnsupportedBlock(type: type,
                                                    text: (trimmed?.isEmpty ?? true) ? nil : trimmed)
            default:
                return ConversationUnsupportedBlock(type: "unknown", text: nil)
            }
        }

        let metadata: ConversationMetadata? = showMetadata ? ConversationMetadata(
            usageText: usageText(item.usage),
            timingText: item.timing?.runMs.map { String(format: "%.1f 秒", $0 / 1000.0) },
            modelText: item.actualModel?.displayText,
            lifecycleText: item.turnLifecycleState
        ) : nil

        return ConversationMessageRow(id: item.id,
                                      role: isUser ? .user : .assistant,
                                      text: item.text,
                                      images: images,
                                      activity: activity,
                                      metadata: metadata,
                                      unsupportedBlocks: unsupportedBlocks,
                                      showsAssistantImages: !isUser)
    }

    static func activityStep(from raw: RemoteTurnStep,
                             turn: Int?,
                             toolCall: RemoteToolCall?) -> ConversationActivityStep {
        let kind = raw.kind == "think" ? "think" : (raw.kind.isEmpty ? "tool" : raw.kind)
        let callID = raw.callId ?? toolCall?.callId
        let name = raw.name ?? toolCall?.name
        var summary = raw.summary?.trimmingCharacters(in: .whitespacesAndNewlines)
        if summary?.isEmpty ?? true {
            if kind == "think" {
                summary = nil
            } else {
                let computed = ConversationActivitySupport.toolStepSummary(name: name, rawArgs: toolCall?.argsRaw)
                summary = computed.isEmpty ? name : computed
            }
        }
        let state = raw.state ?? toolCall?.state
        let inlineArgs = toolCall?.argsRaw
        let inlineOutput = toolCall?.output
        let hasInlineDetail = inlineArgs != nil || inlineOutput != nil
        // 直播副本可按 index/callId 取详情；历史副本还会带 seq/resultSeq。缺少基本身份才禁用加载。
        let canLoad = kind == "think" ? raw.index != nil : !(callID ?? "").isEmpty
        return ConversationActivityStep(id: ConversationActivityStep.stableID(kind: kind,
                                                                               callId: callID,
                                                                               turn: turn,
                                                                               seq: raw.seq,
                                                                               index: raw.index),
                                        kind: kind,
                                        name: name,
                                        summary: summary,
                                        state: state,
                                        callID: callID,
                                        turn: turn,
                                        index: raw.index,
                                        seq: raw.seq,
                                        resultSeq: raw.resultSeq,
                                        detailAvailable: hasInlineDetail,
                                        canLoadDetail: canLoad,
                                        argsRaw: inlineArgs,
                                        output: inlineOutput)
    }

    private static func fallbackToolStep(_ call: RemoteToolCall, turn: Int?) -> ConversationActivityStep {
        let name = call.name
        let computed = ConversationActivitySupport.toolStepSummary(name: name, rawArgs: call.argsRaw)
        let summary = computed.isEmpty ? call.phase?.displayText : computed
        return ConversationActivityStep(kind: "tool",
                                        name: name,
                                        summary: summary,
                                        state: call.state,
                                        callID: call.callId.isEmpty ? nil : call.callId,
                                        turn: turn,
                                        detailAvailable: call.argsRaw != nil || call.output != nil,
                                        canLoadDetail: false,
                                        argsRaw: call.argsRaw,
                                        output: call.output)
    }

    private static func usageText(_ usage: RemoteTokenUsage?) -> String? {
        guard let usage else { return nil }
        let input = usage.uncachedInputTokens + usage.cacheReadTokens + usage.cacheWriteTokens
        return "输入 \(input) · 输出 \(usage.outputTokens)"
    }

    private static func systemRow(for item: RemoteHistoryItem) -> ConversationSystemRow {
        if item.kind == "compaction" {
            return compactionRow(for: item)
        }
        let info = classify(item)
        return ConversationSystemRow(
            id: item.id,
            kind: item.kind,
            title: info.title,
            detail: info.detail,
            errorText: item.errorText,
            state: item.state,
            status: item.status,
            iconName: info.icon,
            tint: info.tint
        )
    }

    /// 官方 CompactionItem：时间线只留一行「标题 · 条数/用量」，完整摘要点按后查看。
    private static func compactionRow(for item: RemoteHistoryItem) -> ConversationSystemRow {
        let state = item.state?.lowercased()
        let errorText = item.errorText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fullSummary = item.summary?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = item.compactionFallbackSummary?.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleOverride = item.compactionTitle?.trimmingCharacters(in: .whitespacesAndNewlines)

        var title = "上下文已压缩"
        var summaryLine = "较早的历史已压缩为摘要"
        var previewText: String? = (fullSummary?.isEmpty == false) ? fullSummary : nil
        var tint: ConversationTint = conversationTint(item.state)

        if state == "running" {
            title = "compact"
            summaryLine = "正在压缩…"
            previewText = nil
            tint = .warning
        } else if state == "failed" || state == "error"
            || (state != "done" && state != "completed" && errorText?.isEmpty == false) {
            title = "compact"
            summaryLine = (errorText?.isEmpty == false) ? errorText! : "压缩失败"
            var parts: [String] = []
            if let errorText, !errorText.isEmpty { parts.append(errorText) }
            if let fullSummary, !fullSummary.isEmpty { parts.append(fullSummary) }
            previewText = parts.isEmpty ? nil : parts.joined(separator: "\n\n")
            tint = .danger
        } else {
            if let titleOverride, !titleOverride.isEmpty {
                title = titleOverride
            }
            if let count = item.shadowedItemCount, let tokens = item.shadowedTokenCount {
                summaryLine = "已压缩 \(count) 条历史记录（约 \(tokens) tokens）"
            } else if let fallback, !fallback.isEmpty {
                summaryLine = fallback
            }
        }

        return ConversationSystemRow(
            id: item.id,
            kind: item.kind,
            title: title,
            detail: nil,
            errorText: nil,
            state: item.state,
            status: item.status,
            iconName: "arrow.triangle.2.circlepath",
            tint: tint,
            summaryLine: summaryLine,
            previewText: previewText
        )
    }

    private static func classify(_ item: RemoteHistoryItem) ->
        (icon: String, title: String, detail: String?, tint: ConversationTint) {
        let detail = structuredDetail(item)
        switch item.kind {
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
            return classifyFallback(item)
        }
    }

    /// 未知/新 kind 与畸形项的通用可见兜底：workflow 新 kind、普通系统事件、既无 role 又无 kind 的占位。
    private static func classifyFallback(_ item: RemoteHistoryItem) ->
        (icon: String, title: String, detail: String?, tint: ConversationTint) {
        let trimmedKind = item.kind?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let generic = genericDetail(item)
        let tint = conversationTint(item.status ?? item.state)

        if trimmedKind.hasPrefix("tool-workflow") {
            let label = firstNonEmpty([item.name, item.summary])
            let title = label.map { "工作流 · \($0)" } ?? "工作流 · \(trimmedKind)"
            return ("rectangle.3.group", title, combine(["类型：\(trimmedKind)", generic]), tint)
        }
        if !trimmedKind.isEmpty {
            // 非 tool-workflow 的新 workflow / 未知系统 kind：标题优先用 name/summary/status/error 兜底。
            let label = firstNonEmpty([item.name, item.summary, item.status, item.errorText])
            let title = label.map { "系统事件 · \($0)" } ?? "系统事件 · \(trimmedKind)"
            return ("line.3.horizontal", title, combine(["类型：\(trimmedKind)", generic]), tint)
        }
        // 既无合法 role 又无 kind 的未知原始项（或没有任何可展示内容的消息壳）：通用“未识别事件”占位。
        return ("questionmark.circle", "未识别事件",
                generic ?? "该记录缺少可识别的类型或正文内容，暂无法展示。",
                conversationTint(item.state ?? item.status))
    }

    private static func structuredDetail(_ item: RemoteHistoryItem) -> String? {
        let candidates = [item.questionReply?.displayText, item.summary, item.detailMessage, item.text]
        let parts = candidates
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    /// 通用兜底详情：把 name/status/summary/error/正文全部显式展示（未知 / 新 kind 不丢信息）。
    private static func genericDetail(_ item: RemoteHistoryItem) -> String? {
        var parts: [String] = []
        var seen = Set<String>()
        func append(_ label: String?, _ raw: String?) {
            guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty, seen.insert(value).inserted else { return }
            parts.append(label.map { "\($0)：\(value)" } ?? value)
        }
        append(nil, item.questionReply?.displayText)
        append("名称", item.name)
        append("状态", item.status)
        append("摘要", item.summary)
        append(nil, item.detailMessage)
        append(nil, item.text)
        append("错误", item.errorText)
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    private static func combine(_ parts: [String?]) -> String? {
        let filtered = parts.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return filtered.isEmpty ? nil : filtered.joined(separator: "\n")
    }

    private static func firstNonEmpty(_ candidates: [String?]) -> String? {
        for candidate in candidates {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return nil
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
