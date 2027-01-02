import Foundation
import UIKit

// HMNativeOfficialFlowMapper.swift — 官方过程流 / 思考 / 工具 / diff / 重试 / notice 与非官方活动组的非泛型映射。
// 纯值输出到 HMNativeRowSection.Payload，cell/view 不接触 Store；本文件仅 import Foundation/UIKit。
// 所有文本宽度均按源码 padding 精确扣除，lineLimit 用 TextKit line fragment 高度计算，保证高度零后验。

/// 跨 mapper 文件共享的 Markdown 文档缓存与构建器（线程安全：内部只用不可变 NSAttributedString 与每次新建的 TextKit 栈）。
final class HMNativeMarkdownDocumentCache: @unchecked Sendable {
    static let shared = HMNativeMarkdownDocumentCache()

    private final class Box {
        let document: HMNativeMarkdownDocumentLayout
        init(document: HMNativeMarkdownDocumentLayout) { self.document = document }
    }

    private let cache = NSCache<NSString, Box>()
    private final class ToolCard {
        let block: HMNativeTextLineBlock
        init(_ block: HMNativeTextLineBlock) { self.block = block }
    }
    private let toolCards = NSCache<NSString, ToolCard>()

    init(countLimit: Int = 600, totalCostLimit: Int = 24 * 1024 * 1024) {
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
        toolCards.countLimit = 96
        toolCards.totalCostLimit = 2 * 1024 * 1024
    }

    /// 解析 blocks：全文缓存 → 增量缓存 → 同步全量解析（绝不出 3 行骨架占位高度）。
    /// 可在后台预载队列直接调用（HMMarkdownBlockCache 与 HMNativeInlineCache 均线程安全）。
    func layout(for text: String, width: CGFloat, scale: CGFloat) -> HMNativeMarkdownDocumentLayout {
        let safeWidth = max(1, floor(width))
        let key = "\(Double(scale).bitPattern)|\(Double(safeWidth).bitPattern)|\(text)" as NSString
        if let hit = cache.object(forKey: key) { return hit.document }

        let blockCache = HMMarkdownBlockCache.shared
        let blocks: [HMMarkdownBlock]
        if let hit = blockCache.cachedBlocks(for: text) {
            blocks = hit
        } else if let inc = blockCache.incrementalBlocks(for: text, storeInFullCache: true) {
            blocks = inc
        } else {
            blocks = blockCache.fullBlocks(for: text, storeInFullCache: true)
        }
        let document = HMNativeMarkdownDocumentLayout.make(
            blocks: blocks, width: safeWidth, scale: scale, sourceText: text)
        cache.setObject(Box(document: document), forKey: key,
                        cost: text.utf8.count * 2 + 1024)
        return document
    }

    /// 流式更新其它成员时复用不变的输入/输出卡。只缓存行内可见文本，不持有完整长输出或 step。
    fileprivate func toolCard(text: String, outputPrefixTruncated: Bool?, width: CGFloat,
                              scale: CGFloat, startY: CGFloat,
                              make: () -> HMNativeTextLineBlock) -> HMNativeTextLineBlock {
        let bytes = text.utf8.count
        guard bytes <= 64 * 1024 else { return make() }
        let kind = outputPrefixTruncated.map { $0 ? "short" : "full" } ?? "args"
        let key = "\(kind)|\(Double(width).bitPattern)|\(Double(scale).bitPattern)|\(Double(startY).bitPattern)|\(text)" as NSString
        if let hit = toolCards.object(forKey: key) { return hit.block }
        let block = make()
        let cost = bytes * 2 + block.attributed.length * 2 + 512
        if cost <= 256 * 1024 { toolCards.setObject(ToolCard(block), forKey: key, cost: cost) }
        return block
    }

    func removeAll() {
        cache.removeAllObjects()
        toolCards.removeAllObjects()
    }
}

enum HMNativeOfficialFlowMapper {
    /// 过程组/成员正文宽度：行内容宽 - 组卡水平 padding(10*2) - 成员正文 leading(24)。
    /// 对应 OfficialProcessViews.swift:383 `.padding(.horizontal, 10)` 与 `:531/:655` `.padding(.leading, 24)`。
    static func memberBodyWidth(contentWidth: CGFloat) -> CGFloat {
        max(1, floor(contentWidth - 20 - 24))
    }

    // MARK: - OfficialFlowItem 列表 → 顺序 sections

    static func flowSections(items: [OfficialFlowItem],
                             olderControl: OfficialOlderStepsControl?,
                             timelineIsOpen: Bool,
                             stepDeferCollapse: Bool,
                             policy: OfficialPresentationPolicy,
                             disclosureScope: String,
                             disclosure: HMNativeExpansionSnapshot,
                             contentWidth: CGFloat,
                             scale: CGFloat,
                             now: Date,
                             documentCache: HMNativeMarkdownDocumentCache,
                             idPrefix: String) -> [HMNativeRowSection] {
        var sections: [HMNativeRowSection] = []
        if let control = olderControl,
           control.hasMore || control.loading || control.error != nil {
            sections.append(HMNativeRowSection(
                id: "\(idPrefix)-older",
                payload: .olderSteps(HMNativeOlderStepsModel(
                    hasMore: control.hasMore, loading: control.loading, errorText: control.error))))
        }

        for item in items {
            switch item {
            case .group(let group):
                let model = processGroup(group: group, timelineIsOpen: timelineIsOpen,
                                         stepDeferCollapse: stepDeferCollapse, policy: policy,
                                         disclosureScope: disclosureScope, disclosure: disclosure,
                                         contentWidth: contentWidth, scale: scale,
                                         documentCache: documentCache)
                sections.append(HMNativeRowSection(id: "\(idPrefix)-\(item.id)", payload: .flowItem(.group(model))))

            case .retry(let chain):
                let model = retryRow(chain: chain, disclosureScope: disclosureScope,
                                     disclosure: disclosure, now: now)
                sections.append(HMNativeRowSection(id: "\(idPrefix)-\(item.id)", payload: .flowItem(.retry(model))))

            case .notice(let notice):
                let model = HMNativeNoticeModel(
                    id: notice.id, kind: noticeKind(notice.kind),
                    title: notice.title, detail: notice.detail, code: notice.code)
                sections.append(HMNativeRowSection(id: "\(idPrefix)-\(item.id)", payload: .flowItem(.notice(model))))

            case .reply:
                // OfficialProcessViews.swift:285-286 `case .reply: EmptyView()` 不占位、不产生间距。
                continue
            }
        }
        return sections
    }

    private static func noticeKind(_ kind: OfficialTurnNotice.Kind) -> HMNativeNoticeKind {
        switch kind {
        case .error: return .error
        case .maxTokens: return .maxTokens
        case .stopped: return .stopped
        case .credential: return .credential
        case .quota: return .quota
        }
    }

    // MARK: - 过程组与成员（OfficialProcessGroupView / OfficialGroupBody / Reasoning / Tool）

    private static func processGroup(group: OfficialProcessGroup,
                                     timelineIsOpen: Bool,
                                     stepDeferCollapse: Bool,
                                     policy: OfficialPresentationPolicy,
                                     disclosureScope: String,
                                     disclosure: HMNativeExpansionSnapshot,
                                     contentWidth: CGFloat,
                                     scale: CGFloat,
                                     documentCache: HMNativeMarkdownDocumentCache) -> HMNativeProcessGroupModel {
        let running = !group.closed
        let grouped = OfficialPresentationPolicy.stepRunsGrouped(
            policy.stepGrouping, turnOpen: timelineIsOpen, deferCollapse: stepDeferCollapse)
        let showsHeader = grouped
        let bodyIsFlat = !grouped
        let openKey = HMChatRowDisclosureKey.processGroupOpen(scope: disclosureScope, groupID: group.id)
        let expanded = disclosure.flags[openKey] ?? false
        let summary = group.summary
        let label = group.closed
            ? OfficialProcessText.completedTitle(summary)
            : OfficialProcessText.runningTitle(summary)
        var headerTitle = label
        if !group.closed, policy.liveProcessDetail,
           let detail = summary.runningDetail, !detail.isEmpty {
            headerTitle = label + " · " + detail
        }
        let headerCategory: OfficialProcessCategory = group.closed
            ? (summary.counts.first?.category ?? .thinking)
            : (summary.running ?? .thinking)

        // Host 会遍历 members 自动请求详情。折叠仅保留组头；成员展开标记仍由 disclosure 持有。
        guard bodyIsFlat || expanded else {
            return HMNativeProcessGroupModel(
                id: group.id, iconAsset: headerCategory.iconAsset, headerTitle: headerTitle,
                running: running, showsHeader: showsHeader, bodyIsFlat: bodyIsFlat,
                expanded: expanded, members: [])
        }
        var members: [HMNativeProcessMemberModel] = []
        members.reserveCapacity(group.members.count)
        for entry in group.members {
            switch entry {
            case .reasoning(let step):
                members.append(reasoningMember(step: step, policy: policy,
                                               disclosureScope: disclosureScope, disclosure: disclosure,
                                               contentWidth: contentWidth, scale: scale,
                                               documentCache: documentCache))
            case .tool(let record):
                members.append(toolMember(record: record, documentCache: documentCache,
                                          disclosureScope: disclosureScope, disclosure: disclosure,
                                          contentWidth: contentWidth, scale: scale))
            case .context(let context):
                members.append(HMNativeProcessMemberModel(
                    id: "context-\(context.id)", kind: .context,
                    iconAsset: "OfficialIcon-context-injection-outline",
                    title: context.title, turn: nil,
                    phase: .success, isRunning: false, canExpand: false, expanded: false,
                    accessibilityLabel: context.title, body: .none))
            default:
                continue
            }
        }

        return HMNativeProcessGroupModel(
            id: group.id, iconAsset: headerCategory.iconAsset, headerTitle: headerTitle,
            running: running, showsHeader: showsHeader, bodyIsFlat: bodyIsFlat,
            expanded: expanded, members: members)
    }

    private static func reasoningMember(step: ConversationActivityStep,
                                        policy: OfficialPresentationPolicy,
                                        disclosureScope: String,
                                        disclosure: HMNativeExpansionSnapshot,
                                        contentWidth: CGFloat,
                                        scale: CGFloat,
                                        documentCache: HMNativeMarkdownDocumentCache) -> HMNativeProcessMemberModel {
        let key = HMChatRowDisclosureKey.reasoningExpanded(scope: disclosureScope, stepID: step.id)
        let expanded = disclosure.flags[key] ?? false
        let phase = OfficialToolPresentation.phase(step.state)
        let running = step.live || phase == .running
        let wantsPreview = !expanded && (running || policy.settledReasoningPreview)
        let bodyText: String? = {
            guard expanded || wantsPreview, let text = step.reasoningText else { return nil }
            let whitespace = CharacterSet.whitespacesAndNewlines
            return text.unicodeScalars.contains(where: { !whitespace.contains($0) }) ? text : nil
        }()
        let preview: String? = {
            guard wantsPreview, let bodyText else { return nil }
            return OfficialReasoningPreview.preview(
                summary: OfficialReasoningPreview.summary(text: bodyText, running: running),
                expanded: expanded, running: running, policy: policy)
        }()
        let title = preview.map { OfficialCopy.think + " · " + $0 } ?? OfficialCopy.think

        var body = HMNativeStepBodyLayout.none
        if expanded {
            let bodyW = memberBodyWidth(contentWidth: contentWidth)
            if let bodyText {
                // OfficialProcessViews.swift:530 HMMarkdownText 在 leading 24 之后；用正文宽测量完整 Markdown。
                let doc = documentCache.layout(for: bodyText, width: bodyW, scale: scale)
                body = HMNativeStepBodyLayout(kind: .markdown, markdown: doc, textBlocks: [], size: doc.size)
            } else if step.detailLoading {
                body = HMNativeStepBodyLayout(
                    kind: .loading, markdown: nil, textBlocks: [],
                    size: CGSize(width: bodyW, height: HMNativeRowHeightCalculator.spinnerHeight + 8))
            } else if let error = step.detailError, !error.isEmpty {
                let attr = NSAttributedString(string: error, attributes: [
                    .font: UIFont.systemFont(ofSize: 13), .foregroundColor: HMNativePalette.danger
                ])
                let contentH = max(18, HMNativeTextMeasurer.measure(attributed: attr, width: max(1, bodyW - 70), lineSpacing: 0).height)
                let block = HMNativeTextLineBlock(
                    title: nil, attributed: attr,
                    frame: CGRect(x: 0, y: 4, width: bodyW, height: contentH),
                    lineLimit: 0,
                    bodyFrame: CGRect(x: 0, y: 0, width: max(1, bodyW - 70), height: contentH),
                    isDetailErrorRetry: true)
                body = HMNativeStepBodyLayout(
                    kind: .error, markdown: nil, textBlocks: [block],
                    size: CGSize(width: bodyW, height: contentH + 8))
            } else if step.canLoadDetail {
                body = HMNativeStepBodyLayout(
                    kind: .loading, markdown: nil, textBlocks: [],
                    size: CGSize(width: bodyW, height: HMNativeRowHeightCalculator.spinnerHeight + 8))
            }
        }

        let needsDetailLoad = expanded && bodyText == nil && step.canLoadDetail
            && !step.detailLoading && (step.detailError?.isEmpty ?? true)
        return HMNativeProcessMemberModel(
            id: step.id, kind: .reasoning, iconAsset: "OfficialIcon-think-outline",
            title: title, turn: step.turn, phase: mapPhase(phase),
            isRunning: running, canExpand: true, expanded: expanded,
            accessibilityLabel: title, body: body, needsDetailLoad: needsDetailLoad)
    }

    private static func toolMember(record: OfficialToolRecord,
                                   documentCache: HMNativeMarkdownDocumentCache,
                                   disclosureScope: String,
                                   disclosure: HMNativeExpansionSnapshot,
                                   contentWidth: CGFloat,
                                   scale: CGFloat) -> HMNativeProcessMemberModel {
        let step = record.step
        let rawPhase = OfficialToolPresentation.phase(step.state)
        let category = OfficialProcessCategory.forToolName(step.name ?? "")
        let title = OfficialToolPresentation.title(toolName: step.name)
        let hasDetail = step.argsRaw != nil || step.output != nil || step.errorText != nil || !step.diffs.isEmpty
        let canExpand = rawPhase != .preparing && (hasDetail || step.canLoadDetail)
        let busy = rawPhase == .preparing || rawPhase == .running
        let key = HMChatRowDisclosureKey.toolExpanded(scope: disclosureScope, stepID: step.id)
        let rawExpanded = disclosure.flags[key] ?? false
        let expanded = rawExpanded && canExpand
        var accessibility = title
        if let status = OfficialToolPresentation.statusLabel(rawPhase) { accessibility += "，" + status }

        var body = HMNativeStepBodyLayout.none
        if expanded {
            let bodyW = memberBodyWidth(contentWidth: contentWidth)
            if step.detailLoading && !hasDetail {
                body = HMNativeStepBodyLayout(
                    kind: .loading, markdown: nil, textBlocks: [],
                    size: CGSize(width: bodyW, height: HMNativeRowHeightCalculator.spinnerHeight + 8))
            } else {
                body = toolDetailBody(step, bodyWidth: bodyW, scale: scale, documentCache: documentCache)
            }
        }

        let needsDetailLoad = expanded && canExpand && !hasDetail && step.canLoadDetail
            && !step.detailLoading && (step.detailError?.isEmpty ?? true)
        return HMNativeProcessMemberModel(
            id: step.id, kind: .tool, iconAsset: category.iconAsset, title: title,
            turn: step.turn, phase: mapPhase(rawPhase), isRunning: busy,
            canExpand: canExpand, expanded: expanded, accessibilityLabel: accessibility,
            body: body, needsDetailLoad: needsDetailLoad)
    }

    private static func mapPhase(_ phase: OfficialToolPresentation.Phase) -> HMNativeToolPhase {
        switch phase {
        case .preparing: return .preparing
        case .running: return .running
        case .error: return .error
        case .stopped: return .stopped
        case .ok, .unknown: return .success
        }
    }

    private static func monospacedBody(_ text: String, fontSize: CGFloat, color: UIColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular),
            .foregroundColor: color
        ])
    }

    /// 按正文实际宽度只排版一次，最后一行与 UILabel 一样截尾。
    private static func measureToolOutput(_ body: NSAttributedString, width: CGFloat,
                                          maxLines: Int) -> (height: CGFloat, overflow: Bool) {
        let storage = HMNativeTextMeasurer.storageWithParagraphStyle(body, lineSpacing: 0)
        let manager = NSLayoutManager()
        manager.usesFontLeading = true
        let container = NSTextContainer(size: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = maxLines
        container.lineBreakMode = .byTruncatingTail
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        let laidOut = manager.glyphRange(for: container)
        guard laidOut.length > 0 else { return (0, body.length > 0) }
        let last = NSMaxRange(laidOut) - 1
        let bottom = manager.lineFragmentRect(forGlyphAt: last, effectiveRange: nil).maxY
        // 后续段落可能未排入容器，同一段落被省略号替代的字形则仍可能在 laidOut 内。
        let overflow = NSMaxRange(laidOut) < manager.numberOfGlyphs
            || manager.truncatedGlyphRange(inLineFragmentForGlyphAt: last).length > 0
        return (ceil(bottom), overflow)
    }

    /// 构造一个 detailSection 卡（OfficialProcessViews.swift:757-768）：padding 10、标题 12 medium、间距 4、正文。
    /// 仅输出卡传入 outputPrefixTruncated，表示预览是否已按字符上限截短。
    private static func detailCardBlock(title: String,
                                        body: NSAttributedString,
                                        maxLines: Int,
                                        bodyW: CGFloat,
                                        outputPrefixTruncated: Bool? = nil,
                                        startY: CGFloat) -> HMNativeTextLineBlock {
        let innerW = max(1, bodyW - 20)
        let titleAttr = NSAttributedString(string: title, attributes: [
            .font: UIFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: HMNativePalette.textTertiary
        ])
        let titleH = HMNativeTextMeasurer.measure(attributed: titleAttr, width: innerW, lineSpacing: 0).height
        let bodyH: CGFloat
        let showsFullOutput: Bool
        if let outputPrefixTruncated {
            let preview = measureToolOutput(body, width: innerW, maxLines: maxLines)
            bodyH = preview.height
            showsFullOutput = outputPrefixTruncated || preview.overflow
        } else {
            bodyH = HMNativeTextMeasurer.measure(
                attributed: body, width: innerW, lineSpacing: 0, maxLines: maxLines).height
            showsFullOutput = false
        }
        let extraButton = showsFullOutput ? HMNativeRowHeightCalculator.fullOutputButtonBlockHeight : 0
        let cardH = ceil(10 + titleH + 4 + bodyH + extraButton + 10)
        return HMNativeTextLineBlock(
            title: title, attributed: body,
            frame: CGRect(x: 0, y: startY, width: bodyW, height: cardH),
            lineLimit: maxLines,
            titleFrame: CGRect(x: 10, y: 10, width: innerW, height: titleH),
            bodyFrame: CGRect(x: 10, y: 10 + titleH + 4, width: innerW, height: bodyH),
            hasCardBackground: true,
            showsFullOutputButton: showsFullOutput)
    }

    private static func toolDetailBody(_ step: ConversationActivityStep,
                                      bodyWidth bodyW: CGFloat,
                                      scale: CGFloat,
                                      documentCache: HMNativeMarkdownDocumentCache) -> HMNativeStepBodyLayout {
        // OfficialToolRowView.detailBody：VStack(spacing: 12 = HMChatMetrics.standard)，leading 24 已在 bodyW 扣除。
        let codeSize = 12.5 * scale
        var blocks: [HMNativeTextLineBlock] = []
        var y: CGFloat = 0

        func appendBlock(_ block: HMNativeTextLineBlock) {
            blocks.append(block)
            y = block.frame.maxY + 12
        }

        if let error = step.detailError, !error.isEmpty {
            let attr = NSAttributedString(string: error, attributes: [
                .font: UIFont.systemFont(ofSize: 13), .foregroundColor: HMNativePalette.danger
            ])
            let textW = max(1, bodyW - 70)
            let textH = HMNativeTextMeasurer.measure(attributed: attr, width: textW, lineSpacing: 0).height
            let rowH = max(18, textH)
            appendBlock(HMNativeTextLineBlock(
                title: nil, attributed: attr,
                frame: CGRect(x: 0, y: y, width: bodyW, height: rowH),
                lineLimit: 0,
                bodyFrame: CGRect(x: 0, y: 0, width: textW, height: textH),
                isDetailErrorRetry: true))
        }

        func appendCard(_ text: String, outputPrefixTruncated: Bool?) {
            let startY = y
            let block = documentCache.toolCard(text: text, outputPrefixTruncated: outputPrefixTruncated,
                                               width: bodyW, scale: scale, startY: startY) {
                let input = outputPrefixTruncated == nil
                let body = monospacedBody(input ? prettyArgs(text) : text, fontSize: codeSize,
                                           color: HMNativePalette.textPrimary)
                return detailCardBlock(title: input ? "输入" : "输出", body: body, maxLines: 24,
                                       bodyW: bodyW, outputPrefixTruncated: outputPrefixTruncated, startY: startY)
            }
            appendBlock(block)
        }

        if let args = step.argsRaw, !args.isEmpty {
            appendCard(args, outputPrefixTruncated: nil)
        }

        if let rawOutput = step.output, !rawOutput.isEmpty {
            let prefix = rawOutput.prefix(1800)
            let shortened = prefix.endIndex != rawOutput.endIndex
            let inline = shortened ? "\(prefix)\n…" : rawOutput
            appendCard(inline, outputPrefixTruncated: shortened)
        }

        if let errorText = step.errorText, !errorText.isEmpty,
           step.output == nil || step.output != errorText {
            appendBlock(detailCardBlock(
                title: "失败原因", body: monospacedBody(errorText, fontSize: codeSize, color: HMNativePalette.danger),
                maxLines: 0, bodyW: bodyW, startY: y))
        }

        for diff in step.diffs {
            appendBlock(diffCardBlock(diff, bodyW: bodyW, startY: y))
        }

        if step.truncated {
            let attr = NSAttributedString(string: "内容过长，已按电脑端上限截断，仅展示保留部分。", attributes: [
                .font: UIFont.systemFont(ofSize: 12.5), .foregroundColor: HMNativePalette.textSecondary
            ])
            let h = HMNativeTextMeasurer.measure(attributed: attr, width: bodyW, lineSpacing: 0).height
            appendBlock(HMNativeTextLineBlock(
                title: nil, attributed: attr,
                frame: CGRect(x: 0, y: y, width: bodyW, height: h),
                lineLimit: 0,
                bodyFrame: CGRect(x: 0, y: 0, width: bodyW, height: h),
                hasCardBackground: false))
        }

        let totalH = blocks.isEmpty ? 0 : (blocks.last?.frame.maxY ?? 0)
        return HMNativeStepBodyLayout(
            kind: .toolSections, markdown: nil, textBlocks: blocks,
            size: CGSize(width: bodyW, height: ceil(totalH)))
    }

    private static func diffCardBlock(_ diff: ConversationFileDiff, bodyW: CGFloat, startY: CGFloat) -> HMNativeTextLineBlock {
        let innerW = max(1, bodyW - 20)
        let header = NSMutableAttributedString(string: diff.path, attributes: [
            .font: UIFont.systemFont(ofSize: 12.5, weight: .medium),
            .foregroundColor: HMNativePalette.textPrimary
        ])
        if let added = diff.added {
            header.append(NSAttributedString(string: "  +\(added)", attributes: [
                .font: UIFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: HMNativePalette.success
            ]))
        }
        if let removed = diff.removed {
            header.append(NSAttributedString(string: "  -\(removed)", attributes: [
                .font: UIFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: HMNativePalette.danger
            ]))
        }

        let body = NSMutableAttributedString()
        var segmentCount = 0
        func appendDiffText(_ text: String, color: UIColor) {
            guard !text.isEmpty else { return }
            if segmentCount > 0 {
                body.append(NSAttributedString(string: "\n", attributes: [
                    .font: UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
                ]))
            }
            body.append(NSAttributedString(string: text, attributes: [
                .font: UIFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                .foregroundColor: color
            ]))
            segmentCount += 1
        }
        if let change = diff.changeText, !change.isEmpty {
            appendDiffText(change, color: HMNativePalette.textPrimary)
        } else {
            if let old = diff.oldText, !old.isEmpty {
                appendDiffText(old, color: HMNativePalette.danger)
            }
            if let new = diff.newText, !new.isEmpty {
                appendDiffText(new, color: HMNativePalette.success)
            }
        }

        let titleH = ceil(UIFont.systemFont(ofSize: 12.5, weight: .medium).lineHeight)
        // view 绘制 titleAttributed 时单行截尾（lineLimit 1），高度用固定 12.5 单行高。
        let bodyH = segmentCount > 0
            ? HMNativeTextMeasurer.measure(attributed: body, width: innerW, lineSpacing: 0, maxLines: 28 * segmentCount).height
            : 0
        let cardH = ceil(10 + titleH + (segmentCount > 0 ? 4 + bodyH : 0) + 10)
        return HMNativeTextLineBlock(
            title: diff.path, attributed: segmentCount > 0 ? body : NSAttributedString(),
            frame: CGRect(x: 0, y: startY, width: bodyW, height: cardH),
            lineLimit: 0,
            titleFrame: CGRect(x: 10, y: 10, width: innerW, height: titleH),
            bodyFrame: CGRect(x: 10, y: 10 + titleH + (segmentCount > 0 ? 4 : 0),
                              width: innerW, height: bodyH),
            hasCardBackground: true,
            titleAttributed: header)
    }

    static func prettyArgs(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: pretty, encoding: .utf8) else { return raw }
        return text
    }

    // MARK: - 重试链（OfficialRetryRowView / OfficialRetryPresentation）

    static func retryRow(chain: OfficialRetryChain,
                         disclosureScope: String,
                         disclosure: HMNativeExpansionSnapshot,
                         now: Date) -> HMNativeRetryModel {
        let needsLiveClock: Bool
        switch chain.phase {
        case .scheduled: needsLiveClock = true
        case .started: needsLiveClock = chain.inFlight
        case .cancelled: needsLiveClock = false
        }
        let state = OfficialRetryPresentation.viewState(
            chain, now: now, isInFlight: chain.phase == .started && chain.inFlight)
        let key = HMChatRowDisclosureKey.retryExpanded(scope: disclosureScope, retryID: chain.retryId)
        let expanded = disclosure.flags[key] ?? false
        return HMNativeRetryModel(
            retryID: chain.retryId, title: state.title, collapsedSuffix: state.collapsedSuffix,
            iconAsset: state.iconAsset, isRetrying: state.isRetrying, isFailed: state.isFailed,
            expanded: expanded, needsLiveClock: needsLiveClock,
            nextRefreshAt: needsLiveClock ? now.addingTimeInterval(0.25) : nil,
            delayDetail: state.delayDetail, failureDetail: state.failureDetail,
            degradationNote: state.degradationNote)
    }

    // MARK: - 非官方活动组 ConversationActivityGroupView → HMNativeActivityGroupModel

    static func activityGroupModel(activity: ConversationActivityGroup,
                                   messageKey: String,
                                   choiceKey: String?,
                                   backend: ActivityDisplayBackend,
                                   policyBackendExpansion: ActivityExpansion,
                                   allowsExpansion: Bool,
                                   waitingApproval: Bool,
                                   disclosure: HMNativeExpansionSnapshot,
                                   detailWidth: CGFloat,
                                   scale: CGFloat) -> HMNativeActivityGroupModel? {
        _ = backend
        _ = scale
        guard !activity.isEmpty else { return nil }
        let steps = ConversationActivitySummary.resolvedSteps(activity)
        let isRunning = ConversationActivitySummary.isRunning(activity, steps: steps)
        let isFailed = ConversationActivitySummary.isFailed(activity, steps: steps)
        let headline = ConversationActivitySummary.text(for: activity, waitingApproval: waitingApproval)
        let hasExpandableContent = !steps.isEmpty || activity.stepsTruncated
            || activity.stepsLoadingMore || !(activity.stepsLoadError?.isEmpty ?? true)
        let canExpandGroup = allowsExpansion
        let defaultExpanded: Bool
        switch policyBackendExpansion {
        case .collapsed: defaultExpanded = false
        case .expanded: defaultExpanded = true
        case .auto: defaultExpanded = activity.stayOpen
        }
        let choice = choiceKey.flatMap { disclosure.choices[$0] }
        let isExpanded = canExpandGroup && hasExpandableContent ? (choice ?? defaultExpanded) : false
        let isInteractive = canExpandGroup && hasExpandableContent
        let isAutoLiveLimited = policyBackendExpansion == .auto && activity.stayOpen && choice == nil && steps.count > 6
        let visible = isExpanded ? steps.suffix(isAutoLiveLimited ? 6 : steps.count) : steps.suffix(0)

        var rows: [HMNativeActivityStepRowModel] = []
        rows.reserveCapacity(visible.count)
        for step in visible {
            let interactive = step.detailAvailable || step.canLoadDetail || step.detailLoading || step.detailError != nil
            let stepExpanded = disclosure.activityStepExpanded["\(messageKey)#\(step.id)"] ?? false
            let detailText: NSAttributedString? = {
                guard stepExpanded else { return nil }
                if let detail = step.output ?? step.reasoningText ?? step.argsRaw, !detail.isEmpty {
                    return NSAttributedString(string: detail, attributes: [
                        .font: UIFont.systemFont(ofSize: 12.5), .foregroundColor: HMNativePalette.textPrimary
                    ])
                }
                return NSAttributedString(string: "（无详情正文）", attributes: [
                    .font: UIFont.systemFont(ofSize: 11.5), .foregroundColor: HMNativePalette.textSecondary
                ])
            }()
            rows.append(HMNativeActivityStepRowModel(
                id: step.id, iconName: ConversationActivitySupport.stepIcon(step),
                title: step.isThink ? "思考" : toolDisplayName(step.name ?? "工具"),
                stateLabel: ConversationActivitySupport.stateLabel(step.state),
                summary: step.summary, isRunningThink: step.isRunning && step.isThink,
                isInteractive: interactive, expanded: stepExpanded, detailText: detailText,
                needsDetailLoad: stepExpanded && !step.detailAvailable && !step.detailLoading
                    && step.detailError == nil && step.canLoadDetail))
        }
        _ = detailWidth

        return HMNativeActivityGroupModel(
            id: messageKey,
            headline: headline,
            timingText: nil,
            summaryTintKind: isRunning ? nil : (isFailed ? .error : nil),
            isSuccessTint: !isRunning && !isFailed,
            isInteractive: isInteractive,
            isExpanded: isExpanded,
            autoLiveLimitedNote: isAutoLiveLimited
                ? "运行中仅展开最近 6 步，结束后自动收起；再次轻点摘要可展开全部步骤。" : nil,
            showOlderControl: activity.stepsTruncated || activity.stepsLoadingMore
                || !(activity.stepsLoadError?.isEmpty ?? true),
            stepsLoadingMore: activity.stepsLoadingMore,
            stepsLoadError: activity.stepsLoadError,
            stepsTruncated: activity.stepsTruncated,
            remainingStepCount: max(0, max(activity.stepCount, steps.count) - steps.count),
            steps: rows)
    }
}
