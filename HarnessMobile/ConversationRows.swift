import Foundation
import SwiftUI

/// 统一聊天行展示组件：本机 MessageBubble 与远程只读历史共用同一套视觉与折叠规则。
/// 样式严格遵循本机 ChatView.swift：48pt 左侧留白、UnevenRoundedRectangle(22/22/6/22)、
/// HMAssistantAvatar + HMMarkdownText；活动展开策略由 AppSettings 统一控制。

struct ConversationRowView: View {
    let row: ConversationRow
    /// 用户按 row.id 持有的手动展开/折叠选择；nil 时跟随 AppSettings.activityExpansion。
    @Binding var activityChoice: Bool?
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        switch row {
        case .message(let message):
            ConversationMessageRowView(message: message, activityChoice: $activityChoice)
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
    @State private var activityChoice: Bool? = nil

    init(row: ConversationRow) {
        self.row = row
    }

    var body: some View {
        ConversationRowView(row: row, activityChoice: $activityChoice)
    }
}

private struct ConversationMessageRowView: View {
    let message: ConversationMessageRow
    @Binding var activityChoice: Bool?
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var imagesExpanded = false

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
        VStack(alignment: .trailing, spacing: 8) {
            HStack(alignment: .bottom, spacing: 0) {
                Spacer(minLength: 48)
                VStack(alignment: .leading, spacing: 0) {
                    if !message.images.isEmpty { userImagesView }
                    if !message.text.isEmpty {
                        Text(message.text)
                            .font(.system(size: 16 * settings.chatFontScale))
                            .foregroundStyle(HMColor.ink)
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .padding(.horizontal, 14)
                            .padding(.vertical, message.images.isEmpty ? 12 : 8)
                    }
                }
                .padding(message.images.isEmpty ? 0 : 6)
                .background(HMColor.surfaceMuted,
                            in: UnevenRoundedRectangle(topLeadingRadius: 22,
                                                       bottomLeadingRadius: 22,
                                                       bottomTrailingRadius: 6,
                                                       topTrailingRadius: 22,
                                                       style: .continuous))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)

            if !message.unsupportedBlocks.isEmpty {
                ConversationUnsupportedBlocksView(blocks: message.unsupportedBlocks)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if settings.showsActivityBlock, let activity = message.activity, !activity.isEmpty {
                ConversationActivityGroupView(activity: activity, choice: $activityChoice)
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
        if let metadata = message.metadata, !metadata.isEmpty { return true }
        if settings.showsActivityBlock, let activity = message.activity, !activity.isEmpty { return true }
        return false
    }

    @ViewBuilder
    private var assistantMessage: some View {
        if assistantHasVisibleContent {
            HStack(alignment: .top, spacing: 10) {
                HMAssistantAvatar()
                VStack(alignment: .leading, spacing: 10) {
                    if !message.text.isEmpty {
                        HMMarkdownText(text: message.text, isStreaming: message.isStreaming)
                    }
                    if message.showsAssistantImages, !message.images.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(message.images.indices, id: \.self) { imageIndex in
                                ConversationImagePlaceholderView(image: message.images[imageIndex])
                            }
                        }
                    }
                    if !message.unsupportedBlocks.isEmpty {
                        ConversationUnsupportedBlocksView(blocks: message.unsupportedBlocks)
                    }
                    if settings.showsActivityBlock, let activity = message.activity, !activity.isEmpty {
                        ConversationActivityGroupView(activity: activity, choice: $activityChoice)
                    }
                    if let metadata = message.metadata, !metadata.isEmpty {
                        ConversationMetadataFooterView(metadata: metadata)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 未知/不支持内容块的只读占位：远端新增块类型时仍可见，不把消息静默丢成空白。
struct ConversationUnsupportedBlocksView: View {
    let blocks: [ConversationUnsupportedBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(blocks.indices, id: \.self) { blockIndex in
                let block = blocks[blockIndex]
                VStack(alignment: .leading, spacing: 2) {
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
                .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }
}

/// 只读图片/附件占位：本机已有 uiImage 时显示真实缩略图，远程仅显示可读占位，不访问未约定端点。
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
                                              ? "图片不可用（电脑端未保留附件）"
                                              : "远程图片附件 · 只读历史暂不展示内容"))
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

/// 折叠活动组：完整遵循本机 ActivityBlock 的 AppSettings 策略；
/// hidden 不显示，compact 只留不可点摘要，full 按 activityExpansion 与 choice 决定展开。
private struct ConversationActivityGroupView: View {
    let activity: ConversationActivityGroup
    @Binding var choice: Bool?
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var canExpand: Bool { settings.allowsActivityExpansion }

    private var defaultExpanded: Bool {
        switch settings.activityExpansion {
        case .collapsed: return false
        case .auto: return activity.stayOpen
        case .expanded: return true
        }
    }

    private var showWork: Bool {
        guard settings.showsActivityBlock, canExpand else { return false }
        return choice ?? defaultExpanded
    }

    /// 自动展开最近 6 步仅用于 .auto 且未手动选择；.expanded / 手动展开显示所有步骤。
    private var visibleSteps: [ConversationActivityStep] {
        let steps = activity.steps
        let autoLive = settings.activityExpansion == .auto && choice == nil && activity.stayOpen
        if autoLive && steps.count > 6 { return Array(steps.suffix(6)) }
        return steps
    }

    private var headline: String {
        if activity.stepCount > 0 { return "执行过程 · \(activity.stepCount) 步" }
        if !activity.tools.isEmpty { return "执行过程 · \(activity.tools.count) 个工具" }
        return "执行过程"
    }

    private var statusTint: Color {
        let lowered = (activity.tools.map(\.state) + activity.steps.map(\.state)).compactMap { $0?.lowercased() }
        if lowered.contains(where: { ["error", "failed", "aborted", "interrupted", "max-tokens"].contains($0) }) {
            return HMColor.danger
        }
        if lowered.contains("running") { return HMColor.accent }
        return HMColor.success
    }

    @ViewBuilder
    var body: some View {
        if !settings.showsActivityBlock {
            EmptyView()
        } else if !canExpand {
            compactSummary
        } else {
            expandableContent
        }
    }

    private var compactSummary: some View {
        HStack(spacing: 7) {
            Circle().fill(statusTint).frame(width: 6, height: 6)
            Text(headline)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(1)
            if !activity.tools.isEmpty {
                Text(Self.toolSummary(activity.tools))
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(Self.statusText(aggregateState))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(statusTint)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(headline)，简洁显示")
    }

    private var aggregateState: String? {
        let lowered = (activity.tools.map(\.state) + activity.steps.map(\.state)).compactMap { $0?.lowercased() }
        if lowered.contains(where: { ["error", "failed", "aborted", "interrupted", "max-tokens"].contains($0) }) {
            return "error"
        }
        if lowered.contains("running") { return "running" }
        return "ok"
    }

    private var expandableContent: some View {
        VStack(alignment: .leading, spacing: showWork ? 7 : 0) {
            Button {
                HMHaptics.tap()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    choice = !showWork
                }
            } label: {
                HStack(spacing: 7) {
                    Circle().fill(statusTint).frame(width: 6, height: 6)
                    Text(headline)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                    if !activity.tools.isEmpty {
                        Text(Self.toolSummary(activity.tools))
                            .font(.system(size: 11.5))
                            .foregroundStyle(HMColor.textTertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                        .rotationEffect(.degrees(showWork ? 180 : 0))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(headline)，\(showWork ? "已展开，轻点收起" : "已折叠，轻点展开")")

            if showWork {
                VStack(alignment: .leading, spacing: 6) {
                    if let reasoning = activity.reasoningText, !reasoning.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 5) {
                                Image(systemName: "lightbulb")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("思考过程")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(HMColor.textSecondary)
                            Text(reasoning)
                                .font(.system(size: 13 * settings.chatFontScale))
                                .foregroundStyle(HMColor.textSecondary)
                                .lineSpacing(4)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(11)
                        .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    if !activity.tools.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(activity.tools.indices, id: \.self) { toolIndex in
                                let tool = activity.tools[toolIndex]
                                HStack(spacing: 8) {
                                    Image(systemName: Self.statusIcon(tool.state))
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Self.statusColor(tool.state))
                                        .frame(width: 18)
                                    Text(tool.name ?? "工具调用")
                                        .font(.system(size: 12.5 * settings.chatFontScale, weight: .medium))
                                        .foregroundStyle(HMColor.textPrimary)
                                        .lineLimit(1)
                                    if let phase = tool.phaseText, !phase.isEmpty {
                                        Text(phase)
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(HMColor.textSecondary)
                                            .lineLimit(1)
                                    }
                                    if let detail = tool.detail, !detail.isEmpty {
                                        Text(detail)
                                            .font(.system(size: 11.5 * settings.chatFontScale, design: .monospaced))
                                            .foregroundStyle(HMColor.textTertiary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer(minLength: 4)
                                    if let state = tool.state {
                                        Text(Self.statusText(state))
                                            .font(.system(size: max(10, 10.5 * settings.chatFontScale), weight: .semibold))
                                            .foregroundStyle(Self.statusColor(state))
                                    }
                                }
                                .padding(.vertical, 7)
                                if toolIndex < activity.tools.count - 1 { HMDivider(leadingInset: 26) }
                            }
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 3)
                        .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    if !visibleSteps.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Image(systemName: "list.bullet.rectangle")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(HMColor.textSecondary)
                                Text("过程 · \(activity.stepCount) 步")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(HMColor.textPrimary)
                                if activity.stepsTruncated {
                                    Text("（已截断）")
                                        .font(.system(size: 11))
                                        .foregroundStyle(HMColor.textTertiary)
                                }
                                Spacer(minLength: 0)
                            }
                            ForEach(visibleSteps.indices, id: \.self) { stepIndex in
                                let step = visibleSteps[stepIndex]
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
                                        HMBadge(text: state, tint: Self.stateColor(state))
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
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private static func toolSummary(_ tools: [ConversationToolCall]) -> String {
        let allNames = tools.map { $0.name ?? "工具" }
        var seen = Set<String>()
        var names: [String] = []
        for name in allNames where seen.insert(name).inserted {
            names.append(name)
            if names.count >= 3 { break }
        }
        var text = names.joined(separator: "、")
        if Set(allNames).count > 3 { text += "等" }
        return text
    }

    private static func kindLabel(_ kind: String) -> String {
        switch kind {
        case "tool": return "工具"
        case "think": return "思考"
        default: return kind
        }
    }

    private static func statusIcon(_ state: String?) -> String {
        switch state?.lowercased() {
        case "running": return "ellipsis.circle"
        case "error", "failed", "aborted", "max-tokens": return "xmark.octagon.fill"
        default: return "checkmark.circle.fill"
        }
    }

    private static func statusColor(_ state: String?) -> Color {
        switch state?.lowercased() {
        case "running": return HMColor.accent
        case "error", "failed", "aborted", "max-tokens": return HMColor.warning
        default: return HMColor.success
        }
    }

    private static func stateColor(_ state: String?) -> Color {
        switch state?.lowercased() {
        case "error", "failed", "aborted", "max-tokens": return HMColor.danger
        case "running", "scheduled", "started", "cancelled": return HMColor.warning
        case "stopped": return HMColor.textSecondary
        case "done", "ok", "completed", "success": return HMColor.success
        default: return HMColor.textSecondary
        }
    }

    private static func statusText(_ state: String?) -> String {
        switch state?.lowercased() {
        case "running": return "进行中"
        case "error", "failed", "aborted", "max-tokens": return "未完成"
        default: return "完成"
        }
    }
}

/// 本机 ActivityBlock 与共享活动行共用的标题文案，保证两端措辞一致。
enum ConversationActivityHeadline {
    static func text(isSending: Bool,
                     hasPendingApproval: Bool,
                     runningToolName: String?,
                     toolNames: [String?],
                     lastTurnFailed: Bool) -> String {
        let ranked = rankedProcessKeys(toolNames)
        let labels = ranked.prefix(3).map { doneLabel(for: $0.key) }
        let first = labels.first ?? ""
        var processTitle = ""
        if !first.isEmpty {
            if labels.count == 1 {
                processTitle = first
            } else {
                let continuation: (String) -> String = { label in
                    guard first.hasPrefix("已"), label.hasPrefix("已") else { return label }
                    return String(label.dropFirst())
                }
                if labels.count == 2 {
                    processTitle = first + "并" + continuation(labels[1])
                } else {
                    processTitle = first + "，" + labels.dropFirst().map(continuation).joined(separator: "，")
                    if ranked.count > 3 { processTitle += "等" }
                }
            }
        }
        if isSending {
            if hasPendingApproval { return "等待你的批准，正在思考下一步" }
            if let runningToolName { return "执行了\(toolDisplayName(runningToolName))，正在思考下一步" }
            if !processTitle.isEmpty { return "\(processTitle)，正在思考下一步" }
            return "正在分析请求"
        }
        return lastTurnFailed ? "分析未完成" : "已完成分析"
    }

    private static func rankedProcessKeys(_ names: [String?]) -> [(key: String, count: Int)] {
        var counts: [String: Int] = [:]
        for name in names { counts[processKey(for: name ?? ""), default: 0] += 1 }
        return counts.map { ($0.key, $0.value) }
            .sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
    }

    private static func processKey(for name: String) -> String {
        switch name {
        case "read": return "read"
        case "read_image": return "readImage"
        case "glob", "grep": return "search"
        case "write": return "write"
        case "edit", "apply_patch": return "edit"
        case "bash", "pwsh", "shell", "terminal": return "commands"
        case "web_search": return "webSearch"
        case "web_fetch": return "webFetch"
        case "subagent", "subagent_fork": return "subagents"
        case "todo_write", "todo_read": return "plan"
        case "ask_user_question": return "questions"
        default: return "tools"
        }
    }

    private static func doneLabel(for key: String) -> String {
        switch key {
        case "read": return "已读取文件"
        case "readImage": return "已读取图片"
        case "search": return "已搜索代码"
        case "write": return "已写入文件"
        case "edit": return "修改了文件"
        case "commands": return "执行了命令"
        case "webSearch": return "已搜索网页"
        case "webFetch": return "已访问网页"
        case "subagents": return "已协调子智能体"
        case "plan": return "更新了计划"
        case "questions": return "向用户提出了问题"
        default: return "已调用工具"
        }
    }

    private static func toolDisplayName(_ name: String) -> String {
        // 直接复用本机 ChatView.swift 的全局 toolDisplayName，保证 headline 一字不差。
        return HarnessMobile.toolDisplayName(name)
    }
}

private struct ConversationMetadataFooterView: View {
    let metadata: ConversationMetadata

    private var lines: [String] {
        var result: [String] = []
        if !metadata.presentedFiles.isEmpty {
            result.append("展示文件：" + metadata.presentedFiles.joined(separator: "、"))
        }
        if !metadata.producedFiles.isEmpty {
            result.append("产出文件：" + metadata.producedFiles.joined(separator: "、"))
        }
        if !metadata.fileChanges.isEmpty {
            result.append("改动：" + metadata.fileChanges.joined(separator: "、"))
        }
        var meta: [String] = []
        if let usageText = metadata.usageText { meta.append(usageText) }
        if let timingText = metadata.timingText { meta.append(timingText) }
        if let modelText = metadata.modelText { meta.append(modelText) }
        if let lifecycleText = metadata.lifecycleText { meta.append(lifecycleText) }
        if !meta.isEmpty { result.append(meta.joined(separator: " · ")) }
        return result
    }

    var body: some View {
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

struct ConversationSystemRowView: View {
    let row: ConversationSystemRow

    var body: some View {
        let tint = tintColor(row.tint)
        return HStack(alignment: .top, spacing: 9) {
            Image(systemName: row.iconName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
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
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
