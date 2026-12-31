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
    @State private var usageDetailItem: TurnUsageDetailSnapshot? = nil
    @State private var footerRowWidth: CGFloat = 0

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

    /// 本机助手正文为无头像全宽内容列：回合尾部合并为官方同一行（复制 → 用量 → 时间）。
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
                officialFooterRow(footer)
            } else if showsCopyAction && !isStreaming {
                copyOnlyRow
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(item: $usageDetailItem) { item in
            TurnUsageDetailSheet(totalTokens: item.totalTokens, time: item.time)
        }
    }

    /// 官方 IconActions 尾部（同一左对齐行）：复制 → 用量 pill（窄屏 ≤480 只显示数据库图标）→ 时间。
    /// 按钮 label 用「+14/-14 纵向、+6/-6 横向」负 padding：布局占位 16 高、真实命中区 44 高且不压相邻按钮。
    private func officialFooterRow(_ footer: TurnUsageFooter) -> some View {
        return HStack(alignment: .center, spacing: 12) {
            if showsCopyAction && !isStreaming {
                copyButton
            }
            if footer.totalTokens > 0, effectiveUsageDetail == .detailed {
                Button {
                    usageDetailItem = TurnUsageDetailSnapshot(totalTokens: footer.totalTokens, time: footer.time)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "cylinder.split.1x2")
                            .font(.system(size: 15, weight: .regular))
                            .frame(width: 16, height: 16)
                        if showsUsageLabel {
                            Text("用量 \(HMStatsFormat.compact(footer.totalTokens)) tok")
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(HMColor.textTertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 14)
                    .contentShape(Rectangle())
                    .padding(.horizontal, -6)
                    .padding(.vertical, -14)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("本轮用量 \(HMStatsFormat.exactCount(footer.totalTokens)) tok，轻点查看详情")
            }
            Text(hmFormatMessageClock(footer.time))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(HMColor.textTertiary)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 0)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { footerRowWidth = $0 }
    }

    /// 首帧宽度未测出（0）时默认只显示图标，避免先出长文案再收起闪动；官方断点 ≤480 隐藏文案。
    private var showsUsageLabel: Bool {
        footerRowWidth > 480
    }

    private var copyOnlyRow: some View {
        return HStack(spacing: 12) {
            copyButton
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 0)
        .padding(.vertical, 6)
    }

    /// 每轮收口后的最终助手回复才提供「复制」；分叉是整段会话级操作，统一由侧栏原生 contextMenu 提供。
    /// 重新生成/点赞点踩暂未接入（官方移动端 overlay 已禁用 feedback 类插件，且无 regenerate RPC），故不放置假按钮。
    private var copyButton: some View {
        return Button {
            onCopy?()
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(copied ? HMColor.success : HMColor.textTertiary)
                .frame(width: 16, height: 16)
                .padding(.horizontal, 6)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
                .padding(.horizontal, -6)
                .padding(.vertical, -14)
        }
        .buttonStyle(.plain)
        .disabled(onCopy == nil)
        .accessibilityLabel(copied ? "已复制回复" : "复制回复")
    }
}

/// 用量详情弹窗的数据快照：footer/isTurnTail 后续迁移或清空不影响已打开的 sheet。
private struct TurnUsageDetailSnapshot: Identifiable {
    let id = UUID()
    let totalTokens: Int
    let time: Date
}

/// 本轮用量详情 sheet：只呈现真实存在的 totalTokens 与时间，不伪造 input/output/cache/route 明细。
private struct TurnUsageDetailSheet: View {
    let totalTokens: Int
    let time: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "cylinder.split.1x2")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .accessibilityHidden(true)
                Text("本轮用量")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                Spacer(minLength: 8)
                Text("\(HMStatsFormat.exactCount(totalTokens)) tok")
                    .font(.system(size: 17, weight: .semibold).monospacedDigit())
                    .foregroundStyle(HMColor.textPrimary)
            }
            HMDivider()
            HStack {
                Text("时间")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                Spacer(minLength: 8)
                Text(hmFormatMessageClock(time))
                    .font(.system(size: 14, weight: .regular).monospacedDigit())
                    .foregroundStyle(HMColor.textPrimary)
            }
        }
        .padding(.horizontal, HMSheetMetrics.pageHorizontalPadding)
        .padding(.top, HMSheetMetrics.pageTopPadding)
        .padding(.bottom, HMSheetMetrics.pageBottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(HMColor.canvas)
        .presentationDetents([.height(130)])
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
    }
}

/// 官方 `formatMessageClock`：今天 `HH:mm`（24h 补零），同年非今天 `M月d日 HH:mm`，跨年 `yyyy年M月d日 HH:mm`。
private func hmFormatMessageClock(_ date: Date) -> String {
    let calendar = Calendar.current
    let now = Date()
    let hour = calendar.component(.hour, from: date)
    let minute = calendar.component(.minute, from: date)
    let clock = String(format: "%02d:%02d", hour, minute)
    if calendar.isDate(date, inSameDayAs: now) {
        return clock
    }
    let year = calendar.component(.year, from: date)
    let month = calendar.component(.month, from: date)
    let day = calendar.component(.day, from: date)
    if year == calendar.component(.year, from: now) {
        return String(format: "%d月%d日 %@", month, day, clock)
    }
    return String(format: "%d年%d月%d日 %@", year, month, day, clock)
}

// MARK: - 审批弹层
