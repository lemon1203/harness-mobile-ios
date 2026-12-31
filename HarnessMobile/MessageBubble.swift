import SwiftUI
import UIKit
import PhotosUI
import Combine

struct MessageBubble: View {
    @EnvironmentObject private var settings: AppSettings
    let message: ChatMessage
    var isStreaming: Bool = false
    var showsCopyAction: Bool = false
    var copied: Bool = false
    var onCopy: (() -> Void)? = nil
    var onOpenImage: ((ChatImageAttachment) -> Void)? = nil
    var activityGroup: ConversationActivityGroup? = nil
    var activityBackend: ActivityDisplayBackend = .local
    var onLoadOlderSteps: (() async -> Void)? = nil
    var onLoadStepDetail: ((ConversationActivityStep) -> Void)? = nil
    @State private var activityChoice: Bool? = nil

    private var effectiveUsageDetail: UsageDetail {
        settings.usageDetail(for: activityBackend)
    }

    var body: some View {
        if message.role == .user {
            let row = LocalChatUIMapper.messageRow(message,
                                                   isStreaming: isStreaming,
                                                   showsCopyAction: false,
                                                   copied: false,
                                                   onCopy: nil,
                                                   onOpenImage: onOpenImage)
            VStack(alignment: .leading, spacing: HMChatMetrics.clustered) {
                ConversationRowView(row: .message(row), activityChoice: $activityChoice)
                if let activityGroup, !activityGroup.isEmpty {
                    ConversationActivityGroupView(activity: activityGroup,
                                                  choice: $activityChoice,
                                                  backend: activityBackend,
                                                  timingText: nil,
                                                  onLoadOlderSteps: onLoadOlderSteps,
                                                  onLoadStepDetail: onLoadStepDetail)
                }
            }
            .environmentObject(settings)
        } else {
            assistantMessage
        }
    }

    /// 本机助手正文为无头像全宽内容列：用量页脚、复制按钮都在正文列内，顺序与样式不变。
    private var assistantMessage: some View {
        VStack(alignment: .leading, spacing: HMChatMetrics.clustered) {
            if let activityGroup, !activityGroup.isEmpty {
                ConversationActivityGroupView(activity: activityGroup,
                                              choice: $activityChoice,
                                              backend: activityBackend,
                                              timingText: nil,
                                              onLoadOlderSteps: onLoadOlderSteps,
                                              onLoadStepDetail: onLoadStepDetail)
            }
            if !message.text.isEmpty {
                HMMarkdownText(text: message.text,
                               isStreaming: isStreaming,
                               revealID: message.id.uuidString,
                               trackedTailID: message.id)
            }
            if message.isTurnTail, let footer = message.footer {
                usageFooter(footer)
            }
            if showsCopyAction && !isStreaming {
                messageActionsRow
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func usageFooter(_ footer: TurnUsageFooter) -> some View {
        return HStack(spacing: 5) {
            if footer.totalTokens > 0, effectiveUsageDetail == .detailed {
                Image(systemName: "sum")
                    .font(.system(size: 8.5, weight: .semibold))
                Text("本轮用量 \(HMStatsFormat.compact(footer.totalTokens)) tok")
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

    /// 每轮收口后的最终助手回复才提供「复制」；分叉是整段会话级操作，统一由侧栏原生 contextMenu 提供。
    /// 重新生成/点赞点踩暂未接入（官方移动端 overlay 已禁用 feedback 类插件，且无 regenerate RPC），故不放置假按钮。
    private var messageActionsRow: some View {
        HStack(spacing: 8) {
            Button {
                onCopy?()
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 15, weight: .medium))
                .foregroundStyle(copied ? HMColor.success : HMColor.textSecondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(onCopy == nil)
            .accessibilityLabel(copied ? "已复制回复" : "复制回复")
            Spacer(minLength: 0)
        }
        .padding(.top, 1)
    }
}

// MARK: - 审批弹层
