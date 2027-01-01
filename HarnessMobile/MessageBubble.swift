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
    /// build 136：行内活动组展开选择外置（nil = 内部 `@State`，旧调用不变）。
    private let externalActivityChoice: Binding<Bool?>?
    /// build 136：用户多图网格展开外置（透传 `ConversationRowView`；nil = 旧行为）。
    private let externalImagesExpanded: Binding<Bool>?
    /// build 136：外部注入的揭示状态盒引用（nil = `HMMarkdownText` 内部创建，旧调用不变）；气泡层只透传不构造。
    private let externalRevealBox: HMRevealBox?
    /// 助手回复是否已揭示落定（流式 / 排水完成并切回普通 Text）：尾部 / 复制按钮据此延迟出现。
    @State private var revealSettled: Bool
    @State private var activityChoice: Bool? = nil

    /// 显式 init：`revealSettled` 初值按进入时的运行态决定（进入时非流式 → 立即落定；流式中 → 等揭示回调）。
    init(message: ChatMessage,
         isStreaming: Bool = false,
         showsCopyAction: Bool = false,
         copied: Bool = false,
         onCopy: (() -> Void)? = nil,
         onOpenImage: ((ChatImageAttachment) -> Void)? = nil,
         activityGroup: ConversationActivityGroup? = nil,
         activityBackend: ActivityDisplayBackend = .local,
         onLoadOlderSteps: (() async -> Void)? = nil,
         onLoadStepDetail: ((ConversationActivityStep) -> Void)? = nil,
         externalActivityChoice: Binding<Bool?>? = nil,
         externalImagesExpanded: Binding<Bool>? = nil,
         externalRevealBox: HMRevealBox? = nil) {
        self.message = message
        self.isStreaming = isStreaming
        self.showsCopyAction = showsCopyAction
        self.copied = copied
        self.onCopy = onCopy
        self.onOpenImage = onOpenImage
        self.activityGroup = activityGroup
        self.activityBackend = activityBackend
        self.onLoadOlderSteps = onLoadOlderSteps
        self.onLoadStepDetail = onLoadStepDetail
        self.externalActivityChoice = externalActivityChoice
        self.externalImagesExpanded = externalImagesExpanded
        self.externalRevealBox = externalRevealBox
        _revealSettled = State(initialValue: !isStreaming)
    }

    /// 行内活动组展开选择：外部绑定优先，否则内部 `@State`（旧路径）。
    private var resolvedActivityChoice: Binding<Bool?> {
        externalActivityChoice ?? $activityChoice
    }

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
                ConversationRowView(row: .message(row),
                                    activityChoice: resolvedActivityChoice,
                                    externalImagesExpanded: externalImagesExpanded)
                if let activityGroup, !activityGroup.isEmpty {
                    ConversationActivityGroupView(activity: activityGroup,
                                                  choice: resolvedActivityChoice,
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

    /// 本机助手正文为无头像全宽内容列：回合尾部合并为官方同一行（复制 → 用量 → 时间）。
    private var assistantMessage: some View {
        VStack(alignment: .leading, spacing: HMChatMetrics.clustered) {
            if let activityGroup, !activityGroup.isEmpty {
                ConversationActivityGroupView(activity: activityGroup,
                                              choice: resolvedActivityChoice,
                                              backend: activityBackend,
                                              timingText: nil,
                                              onLoadOlderSteps: onLoadOlderSteps,
                                              onLoadStepDetail: onLoadStepDetail)
            }
            if !message.text.isEmpty {
                HMMarkdownText(text: message.text,
                               isStreaming: isStreaming,
                               revealID: message.id.uuidString,
                               trackedTailID: message.id,
                               onRevealSettled: { revealSettled = true },
                               externalRevealBox: externalRevealBox)
            }
            // 尾部（复制 / 用量 / 时间）从完成帧起就保留真实行高：运行状态占位释放时不再二次位移
            //（completionAddsTrailingReplacement 的假设与事实一致）；揭示 / 排水未落定前只隐藏、
            // 不可点、不朗读，落定后整行显形——不再改变布局高度。
            if !isStreaming {
                Group {
                    if message.isTurnTail, let footer = message.footer {
                        officialFooterRow(footer)
                    } else if showsCopyAction {
                        copyOnlyRow
                    }
                }
                .opacity(revealSettled ? 1 : 0)
                .allowsHitTesting(revealSettled)
                .accessibilityHidden(!revealSettled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: isStreaming) { _, streaming in
            if streaming {
                revealSettled = false
            } else if message.text.isEmpty {
                revealSettled = true
            }
        }
        .onChange(of: message.text) { _, text in
            if text.isEmpty, !isStreaming { revealSettled = true }
        }
    }

    /// 官方 IconActions 尾部与本机/远程共享组件同一实现（复制 → 用量 pill → 时间）。
    private func officialFooterRow(_ footer: TurnUsageFooter) -> some View {
        return HMAssistantTurnFooter(footer: footer,
                                     showsCopy: showsCopyAction && !isStreaming,
                                     copied: copied,
                                     onCopy: onCopy,
                                     usageDetail: effectiveUsageDetail)
    }

    private var copyOnlyRow: some View {
        HMAssistantTurnFooter(footer: nil,
                              showsCopy: showsCopyAction && !isStreaming,
                              copied: copied,
                              onCopy: onCopy,
                              usageDetail: effectiveUsageDetail)
    }
}

// MARK: - 审批弹层
