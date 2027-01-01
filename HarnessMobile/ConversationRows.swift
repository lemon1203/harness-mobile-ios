import Foundation
import SwiftUI

/// 统一聊天行展示组件：本机 MessageBubble 与远程历史共用同一套视觉与折叠规则。
/// 样式严格遵循本机 ChatView.swift：无助手头像的全宽正文列 + HMMarkdownText；
/// 活动展开策略由 AppSettings 统一控制。

struct ConversationRowView: View {
    let row: ConversationRow
    /// 用户按 row.id 持有的手动展开/折叠选择；nil 时跟随 AppSettings.activityExpansion。
    @Binding var activityChoice: Bool?
    var activityBackend: ActivityDisplayBackend = .local
    var activityTimingText: String? = nil
    var waitingApproval: Bool = false
    var onLoadOlderSteps: (() async -> Void)? = nil
    var onLoadStepDetail: ((ConversationActivityStep) -> Void)? = nil
    var artifactInfoLoader: ArtifactRemoteInfoLoader? = nil
    var artifactDownloader: ArtifactRemoteDownloader? = nil
    var assistantFooter: HMAssistantTurnFooterConfig? = nil
    /// build 136：用户多图网格展开外置（nil = 内部 `@State`，旧调用不变）。
    var externalImagesExpanded: Binding<Bool>? = nil
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        switch row {
        case .message(let message):
            ConversationMessageRowView(message: message,
                                       activityChoice: $activityChoice,
                                       activityBackend: activityBackend,
                                       activityTimingText: activityTimingText,
                                       waitingApproval: waitingApproval,
                                       onLoadOlderSteps: onLoadOlderSteps,
                                       onLoadStepDetail: onLoadStepDetail,
                                       artifactInfoLoader: artifactInfoLoader,
                                       artifactDownloader: artifactDownloader,
                                       assistantFooter: assistantFooter,
                                       externalImagesExpanded: externalImagesExpanded)
                .environmentObject(settings)
        case .system(let system):
            ConversationSystemRowView(row: system)
        }
    }
}

/// 自带每行 `activityChoice` 状态的共享行宿主：统一 ChatView 的远程富行使用；
/// 由 ForEach 的稳定消息 id 保持手动展开/折叠选择，默认策略仍由 AppSettings 决定。
struct ConversationRowHost: View {
    let row: ConversationRow
    let activityBackend: ActivityDisplayBackend
    let activityTimingText: String?
    let waitingApproval: Bool
    let onLoadOlderSteps: (() async -> Void)?
    let onLoadStepDetail: ((ConversationActivityStep) -> Void)?
    let artifactInfoLoader: ArtifactRemoteInfoLoader?
    let artifactDownloader: ArtifactRemoteDownloader?
    let assistantFooter: HMAssistantTurnFooterConfig?
    /// build 136：行内展开状态外置（nil = 旧行为，用内部 `@State`）。
    private let externalActivityChoice: Binding<Bool?>?
    private let externalImagesExpanded: Binding<Bool>?
    @State private var activityChoice: Bool? = nil

    init(row: ConversationRow,
         activityBackend: ActivityDisplayBackend = .local,
         activityTimingText: String? = nil,
         waitingApproval: Bool = false,
         onLoadOlderSteps: (() async -> Void)? = nil,
         onLoadStepDetail: ((ConversationActivityStep) -> Void)? = nil,
         artifactInfoLoader: ArtifactRemoteInfoLoader? = nil,
         artifactDownloader: ArtifactRemoteDownloader? = nil,
         assistantFooter: HMAssistantTurnFooterConfig? = nil,
         externalActivityChoice: Binding<Bool?>? = nil,
         externalImagesExpanded: Binding<Bool>? = nil) {
        self.row = row
        self.activityBackend = activityBackend
        self.activityTimingText = activityTimingText
        self.waitingApproval = waitingApproval
        self.onLoadOlderSteps = onLoadOlderSteps
        self.onLoadStepDetail = onLoadStepDetail
        self.artifactInfoLoader = artifactInfoLoader
        self.artifactDownloader = artifactDownloader
        self.assistantFooter = assistantFooter
        self.externalActivityChoice = externalActivityChoice
        self.externalImagesExpanded = externalImagesExpanded
    }

    var body: some View {
        ConversationRowView(row: row,
                            activityChoice: externalActivityChoice ?? $activityChoice,
                            activityBackend: activityBackend,
                            activityTimingText: activityTimingText,
                            waitingApproval: waitingApproval,
                            onLoadOlderSteps: onLoadOlderSteps,
                            onLoadStepDetail: onLoadStepDetail,
                            artifactInfoLoader: artifactInfoLoader,
                            artifactDownloader: artifactDownloader,
                            assistantFooter: assistantFooter,
                            externalImagesExpanded: externalImagesExpanded)
    }
}

/// 用户气泡布局：把气泡贴在行尾，最大宽限制为行宽的 `fraction`；
/// 短消息按内容收缩，长文本与长 URL 在 78% 处换行（对齐 OpenCode TrailingFractionLayout）。
struct HMUserBubbleLayout: Layout {
    var fraction: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let availableWidth = proposal.width ?? subview.sizeThatFits(.unspecified).width
        let child = subview.sizeThatFits(
            .init(width: availableWidth * fraction, height: proposal.height)
        )
        return .init(width: availableWidth, height: child.height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard let subview = subviews.first else { return }
        let childProposal = ProposedViewSize(width: bounds.width * fraction, height: proposal.height)
        let size = subview.sizeThatFits(childProposal)
        subview.place(
            at: .init(x: bounds.maxX - size.width, y: bounds.minY),
            anchor: .topLeading,
            proposal: childProposal
        )
    }
}

private struct ConversationMessageRowView: View {
    let message: ConversationMessageRow
    @Binding var activityChoice: Bool?
    var activityBackend: ActivityDisplayBackend = .local
    var activityTimingText: String? = nil
    var waitingApproval: Bool = false
    var onLoadOlderSteps: (() async -> Void)? = nil
    var onLoadStepDetail: ((ConversationActivityStep) -> Void)? = nil
    var artifactInfoLoader: ArtifactRemoteInfoLoader? = nil
    var artifactDownloader: ArtifactRemoteDownloader? = nil
    var assistantFooter: HMAssistantTurnFooterConfig? = nil
    /// build 136：用户多图网格展开外置（nil = 内部 `@State`，旧调用不变）。
    var externalImagesExpanded: Binding<Bool>? = nil
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var internalImagesExpanded = false

    /// 图片网格展开：外部绑定优先，否则内部 `@State`（旧路径）。
    private var imagesExpanded: Bool {
        get { externalImagesExpanded?.wrappedValue ?? internalImagesExpanded }
        nonmutating set {
            if let externalImagesExpanded { externalImagesExpanded.wrappedValue = newValue }
            else { internalImagesExpanded = newValue }
        }
    }

    private let gridThumbSize: CGFloat = 80
    private let gridSpacing: CGFloat = 6

    var body: some View {
        if message.role == .user {
            userMessage
        } else {
            assistantMessage
        }
    }

    private var userMessage: some View {
        VStack(alignment: .trailing, spacing: HMChatMetrics.clustered) {
            HMUserBubbleLayout(fraction: HMChatMetrics.bubbleMaxWidthFraction) {
                VStack(alignment: .leading, spacing: 0) {
                    if !message.images.isEmpty { userImagesView }
                    if !message.text.isEmpty {
                        Text(message.text)
                            .font(HMChatMetrics.bodyFont(scale: settings.chatFontScale))
                            .foregroundStyle(HMColor.ink)
                            .lineSpacing(HMChatMetrics.scaled(HMChatMetrics.bubbleLineSpacing,
                                                              by: settings.chatFontScale))
                            .textSelection(.enabled)
                            .padding(.horizontal, HMChatMetrics.bubbleHorizontal)
                            .padding(.vertical, message.images.isEmpty
                                     ? HMChatMetrics.bubbleVertical : HMChatMetrics.clustered)
                    }
                }
                .padding(message.images.isEmpty ? 0 : 6)
                .background(
                    HMColor.surfaceMuted,
                    in: UnevenRoundedRectangle(
                        topLeadingRadius: HMChatMetrics.bubbleCornerRadius,
                        bottomLeadingRadius: HMChatMetrics.bubbleCornerRadius,
                        bottomTrailingRadius: HMChatMetrics.bubbleTail,
                        topTrailingRadius: HMChatMetrics.bubbleCornerRadius,
                        style: .continuous)
                )
            }

            if !message.unsupportedBlocks.isEmpty {
                ConversationUnsupportedBlocksView(blocks: message.unsupportedBlocks)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if settings.showsActivityBlock(for: activityBackend), let activity = message.activity, !activity.isEmpty {
                ConversationActivityGroupView(activity: activity,
                                              choice: $activityChoice,
                                              backend: activityBackend,
                                              waitingApproval: waitingApproval,
                                              timingText: activityTimingText,
                                              onLoadOlderSteps: onLoadOlderSteps,
                                              onLoadStepDetail: onLoadStepDetail)
            }
        }
    }

    @ViewBuilder
    private var userImagesView: some View {
        let images = message.images
        if images.count == 1 {
            singleUserImageCell(images[0])
                .padding(.horizontal, 6)
                .padding(.top, 6)
        } else if images.count == 2 {
            HStack(spacing: 6) {
                ForEach(images.indices, id: \.self) { imageIndex in
                    userImageCell(images[imageIndex], size: 124)
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 6)
        } else if !imagesExpanded {
            HStack(spacing: gridSpacing) {
                userImageCell(images[0], size: gridThumbSize)
                userImageCell(images[1], size: gridThumbSize)
                moreImagesTile(count: images.count - 2, size: gridThumbSize)
            }
            .padding(.horizontal, 6)
            .padding(.top, 6)
        } else {
            VStack(alignment: .leading, spacing: gridSpacing) {
                let rows = stride(from: 0, to: images.count, by: 3).map { start in
                    Array(images[start..<min(start + 3, images.count)])
                }
                ForEach(rows.indices, id: \.self) { rowIndex in
                    let rowItems = rows[rowIndex]
                    HStack(spacing: gridSpacing) {
                        ForEach(rowItems.indices, id: \.self) { imageIndex in
                            userImageCell(rowItems[imageIndex], size: gridThumbSize)
                        }
                    }
                }
                Button {
                    HMHaptics.tap()
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                        imagesExpanded = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10, weight: .bold))
                        Text("收起")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(HMColor.ink)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(HMColor.fillStrong, in: Capsule())
                }
                .buttonStyle(HMScaleButtonStyle())
                .accessibilityLabel("收起图片")
            }
            .padding(.horizontal, 6)
            .padding(.top, 6)
        }
    }

    @ViewBuilder
    private func singleUserImageCell(_ image: ConversationImage) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if let uiImage = image.uiImage {
            Button {
                HMHaptics.tap()
                message.onOpenImage?(image)
            } label: {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 220, maxHeight: 320)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .contentShape(shape)
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("查看已发送图片")
        } else if image.localLoading {
            localImagePlaceholder(size: 176, failed: image.unavailable, single: true)
        } else {
            ConversationImagePlaceholderView(image: image)
        }
    }

    @ViewBuilder
    private func userImageCell(_ image: ConversationImage, size: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if let uiImage = image.uiImage {
            Button {
                HMHaptics.tap()
                message.onOpenImage?(image)
            } label: {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .contentShape(shape)
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("查看已发送图片")
        } else if image.localLoading {
            localImagePlaceholder(size: size, failed: image.unavailable, single: false)
        } else {
            ConversationImagePlaceholderView(image: image)
                .frame(width: size, height: size)
        }
    }

    @ViewBuilder
    private func localImagePlaceholder(size: CGFloat, failed: Bool, single: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ZStack {
            shape.fill(HMColor.surfaceMuted)
            VStack(spacing: single ? 5 : 4) {
                if failed {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: single ? 16 : 14, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                    if single {
                        Text("图片不可用")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                    }
                } else {
                    ProgressView().controlSize(.mini).tint(HMColor.textSecondary)
                    if single {
                        Text("图片加载中…")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(HMColor.textTertiary)
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .overlay(shape.strokeBorder(HMColor.hairline, lineWidth: 0.8))
        .accessibilityLabel(failed ? "历史图片暂不可用" : "历史图片加载中")
    }

    private func moreImagesTile(count: Int, size: CGFloat) -> some View {
        return ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(HMColor.fillStrong)
            if message.images.count > 2 {
                let third = message.images[2]
                if let uiImage = third.uiImage {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size, height: size)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .opacity(0.45)
                }
            }
            Text("+\(count)")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
        }
        .frame(width: size, height: size)
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
        .onTapGesture {
            HMHaptics.tap()
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { imagesExpanded = true }
        }
        .accessibilityLabel("展开另外 \(count) 张图片")
    }

    /// 助手富行是否有任一可见内容：正文、流式指示、只读图片、未知块、元数据，或当前设置允许显示的活动组。
    private var assistantHasVisibleContent: Bool {
        if !message.text.isEmpty || message.isStreaming { return true }
        if message.showsAssistantImages, !message.images.isEmpty { return true }
        if !message.unsupportedBlocks.isEmpty { return true }
        if assistantFooter != nil { return true }
        if let metadata = message.metadata, !metadata.isEmpty { return true }
        if settings.showsActivityBlock(for: activityBackend), let activity = message.activity, !activity.isEmpty { return true }
        return false
    }

    @ViewBuilder
    private var assistantMessage: some View {
        if assistantHasVisibleContent {
            VStack(alignment: .leading, spacing: HMChatMetrics.clustered) {
                if !message.text.isEmpty {
                    HMMarkdownText(text: message.text,
                                   isStreaming: message.isStreaming,
                                   revealID: message.id)
                }
                if message.showsAssistantImages, !message.images.isEmpty {
                    assistantImagesView
                }
                if !message.unsupportedBlocks.isEmpty {
                    ConversationUnsupportedBlocksView(blocks: message.unsupportedBlocks)
                }
                if settings.showsActivityBlock(for: activityBackend), let activity = message.activity, !activity.isEmpty {
                    ConversationActivityGroupView(activity: activity,
                                                  choice: $activityChoice,
                                                  backend: activityBackend,
                                                  waitingApproval: waitingApproval,
                                                  timingText: activityTimingText,
                                                  onLoadOlderSteps: onLoadOlderSteps,
                                                  onLoadStepDetail: onLoadStepDetail)
                }
                if let assistantFooter {
                    // 助手回合尾行统一用官方单行；非尾行的其它 metadata 仍保留原 metaLine 以免丢信息。
                    HMAssistantTurnFooter(footer: assistantFooter.footer,
                                          showsCopy: assistantFooter.showsCopy,
                                          copied: assistantFooter.copied,
                                          onCopy: assistantFooter.onCopy,
                                          usageDetail: settings.usageDetail(for: activityBackend))
                } else if let metadata = message.metadata, !metadata.isEmpty {
                    ConversationMetadataFooterView(metadata: metadata,
                                                   artifactInfoLoader: artifactInfoLoader,
                                                   artifactDownloader: artifactDownloader)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var assistantImagesView: some View {
        let images = message.images
        if images.count == 1 {
            singleAssistantImageCell(images[0])
        } else {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                      spacing: HMChatMetrics.compact) {
                ForEach(images.indices, id: \.self) { index in
                    assistantImageCell(images[index], size: 80)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func singleAssistantImageCell(_ image: ConversationImage) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        if let uiImage = image.uiImage {
            Button {
                HMHaptics.tap()
                message.onOpenImage?(image)
            } label: {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 240, maxHeight: 320)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .contentShape(shape)
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("查看图片")
        } else if image.localLoading || image.unavailable {
            localImagePlaceholder(size: 176, failed: image.unavailable, single: true)
        } else {
            ConversationImagePlaceholderView(image: image)
        }
    }

    @ViewBuilder
    private func assistantImageCell(_ image: ConversationImage, size: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        if let uiImage = image.uiImage {
            Button {
                HMHaptics.tap()
                message.onOpenImage?(image)
            } label: {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .contentShape(shape)
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("查看图片")
        } else if image.localLoading || image.unavailable {
            localImagePlaceholder(size: size, failed: image.unavailable, single: false)
        } else {
            ConversationImagePlaceholderView(image: image)
                .frame(width: size, height: size)
        }
    }
}

/// 未知/不支持内容块的只读占位：远端新增块类型时仍可见，不把消息静默丢成空白。
struct ConversationUnsupportedBlocksView: View {
    let blocks: [ConversationUnsupportedBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: HMChatMetrics.compact) {
            ForEach(blocks.indices, id: \.self) { blockIndex in
                let block = blocks[blockIndex]
                VStack(alignment: .leading, spacing: HMChatMetrics.compact) {
                    Text("未支持的内容块 · \(block.type)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(HMColor.textSecondary)
                    if let text = block.text, !text.isEmpty {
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
                .background(HMColor.surface,
                            in: RoundedRectangle(cornerRadius: HMChatMetrics.controlCornerRadius,
                                                 style: .continuous))
            }
        }
    }
}

/// 图片/附件占位：已有 uiImage 时显示真实缩略图；未加载或不可用则显示真实状态说明。
struct ConversationImagePlaceholderView: View {
    let image: ConversationImage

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
                Text(image.placeholderText ?? (image.unavailable
                                              ? "图片不可用"
                                              : (image.localLoading ? "图片加载中…" : "图片暂不可用")))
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
        .background(HMColor.surface,
                    in: RoundedRectangle(cornerRadius: HMChatMetrics.controlCornerRadius,
                                         style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(image.unavailable ? "历史图片暂不可用"
                            : (image.localLoading ? "历史图片加载中" : "图片暂不可用"))
    }

    private static func byteText(_ bytes: Int) -> String {
        if bytes >= 1_000_000 { return String(format: "%.1f MB", Double(bytes) / 1_000_000) }
        if bytes >= 1_000 { return String(format: "%.0f KB", Double(bytes) / 1_000) }
        return "\(bytes) B"
    }
}

private struct ConversationMetadataFooterView: View {
    let metadata: ConversationMetadata
    var artifactInfoLoader: ArtifactRemoteInfoLoader? = nil
    var artifactDownloader: ArtifactRemoteDownloader? = nil

    private var metaLine: String? {
        var meta: [String] = []
        // 单条消息的本轮用量与底栏会话累计区分：远程历史这里只写「本轮用量：输入… · 输出…」。
        if let usageText = metadata.usageText { meta.append("本轮用量：\(usageText)") }
        if let timingText = metadata.timingText { meta.append(timingText) }
        if let modelText = metadata.modelText { meta.append(modelText) }
        if let lifecycleText = metadata.lifecycleText { meta.append(lifecycleText) }
        return meta.isEmpty ? nil : meta.joined(separator: " · ")
    }

    @ViewBuilder
    var body: some View {
        if let metaLine {
            Text(metaLine)
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineLimit(2)
                .textSelection(.enabled)
        }
    }
}

struct ConversationSystemRowView: View {
    let row: ConversationSystemRow
    @State private var showingSummary = false
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        Group {
            if row.kind == "compaction" {
                compactionRow
            } else {
                systemCard
            }
        }
    }

    /// 压缩行：官方 CompactionItem 的单行标记（标题 · 条数/用量），完整摘要点按后在 sheet 查看。
    private var compactionRow: some View {
        let title = row.title
        let summaryLine = (row.summaryLine ?? row.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let preview = row.previewText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let tint = tintColor(row.tint)
        let hasPreview = !(preview?.isEmpty ?? true)
        let label = [title, summaryLine].filter { !$0.isEmpty }.joined(separator: "，")
        return Group {
            if hasPreview, let preview {
                Button {
                    HMHaptics.tap()
                    showingSummary = true
                } label: {
                    compactionLabel(title: title, summaryLine: summaryLine, tint: tint, showsChevron: true)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(label)
                .accessibilityHint("查看完整压缩摘要")
                .sheet(isPresented: $showingSummary) {
                    compactionSummarySheet(text: preview)
                }
            } else {
                compactionLabel(title: title, summaryLine: summaryLine, tint: tint, showsChevron: false)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(label)
            }
        }
    }

    private var normalizedState: String? { row.state?.lowercased() }
    private var compactionIsError: Bool { normalizedState == "failed" || normalizedState == "error" }
    private var compactionIsRunning: Bool { normalizedState == "running" }

    @ViewBuilder
    private func compactionLabel(title: String, summaryLine: String, tint: Color, showsChevron: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: row.iconName)
                .font(.system(size: 13 * settings.chatFontScale, weight: .semibold))
                .foregroundStyle(compactionIsRunning ? tint : HMColor.textSecondary)
                .frame(width: 18, height: 18)
            Text(title)
                .font(.system(size: 13 * settings.chatFontScale, weight: .medium))
                .foregroundStyle(compactionIsError ? HMColor.danger : HMColor.textSecondary)
                .lineLimit(1)
            if !summaryLine.isEmpty {
                Circle()
                    .fill(HMColor.textTertiary)
                    .frame(width: 2, height: 2)
                Text(summaryLine)
                    .font(.system(size: 13 * settings.chatFontScale))
                    .foregroundStyle(compactionIsError ? HMColor.danger : HMColor.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
            if compactionIsRunning {
                ProgressView().controlSize(.mini)
            }
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11 * settings.chatFontScale, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
            }
        }
        .frame(minHeight: showsChevron ? 44 : 32)
        .contentShape(Rectangle())
    }

    private func compactionSummarySheet(text: String) -> some View {
        return NavigationStack {
            ScrollView {
                HMMarkdownText(text: text, isStreaming: false)
                    .frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
            }
            .navigationTitle("上下文压缩")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HMSheetCloseButton(accessibilityLabel: "关闭压缩摘要") {
                        showingSummary = false
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var systemCard: some View {
        let tint = tintColor(row.tint)
        return HStack(alignment: .top, spacing: HMChatMetrics.clustered) {
            Image(systemName: row.iconName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: HMChatMetrics.compact) {
                HStack(spacing: HMChatMetrics.compact) {
                    Text(row.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    if let state = row.state { HMBadge(text: state, tint: tint) }
                    if let status = row.status { HMBadge(text: status, tint: tint) }
                    Spacer(minLength: 0)
                }
                if let detail = row.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 12.5))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if let error = row.errorText, !error.isEmpty {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(HMColor.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, HMChatMetrics.standard)
        .padding(.vertical, HMChatMetrics.clustered)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.surface,
                    in: RoundedRectangle(cornerRadius: HMChatMetrics.cardCornerRadius,
                                         style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func tintColor(_ tint: ConversationTint) -> Color {
        switch tint {
        case .primary: return HMColor.accent
        case .success: return HMColor.success
        case .warning: return HMColor.warning
        case .danger: return HMColor.danger
        case .secondary: return HMColor.textSecondary
        }
    }
}
