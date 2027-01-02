import Foundation
import UIKit
// 与现有测试一致：check.py 的 import 白名单不含 XCTest，用 SE-0337 属性写法。
@preconcurrency import XCTest

/// 原生行布局/TextKit 测试（真实 UIKit 测量，但不创建 window/table，不需要 app target）。
/// 依赖闭包：HMNativeRowModel.swift + HMNativeMarkdownLayout.swift + HMMarkdownParser.swift
/// + HMChatTimelinePolicy.swift（几何测试也用到旧 Policy 对照）。
@MainActor
final class HMNativeRowLayoutTests: XCTestCase {
    private let viewport: CGFloat = 390
    private var contentWidth: CGFloat {
        HMNativeRowHeightCalculator.contentColumn(viewportWidth: viewport).width
    }

    private func markdownBlocks() -> [HMMarkdownBlock] {
        [
            .heading(level: 2, text: "原生时间线 Native Timeline"),
            .paragraph("中文段落与 English words 混排，含 emoji 👨‍👩‍👧‍👦、组合字符 e\u{301} 与长 URL https://example.com/a/very/long/path?q=1。"),
            .bullet(level: 0, text: "无序列表项 with inline `code` and **bold**"),
            .ordered(level: 0, marker: "1.", text: "有序列表第一项"),
            .task(level: 0, state: .done, text: "任务已完成"),
            .quote("引用块：固定高度下的换行必须与测量一致。"),
            .rule,
            .code(language: "swift", content: "let veryLongIdentifierWithoutAnyWrapOpportunity = \"0123456789abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz\"\nprint(veryLongIdentifierWithoutAnyWrapOpportunity)"),
            .table(header: ["列 A", "Column B"], rows: [["1", "短文本"], ["很长的单元格内容需要换行以验证行高", "another cell"]]),
        ]
    }

    private func markdownDoc(width: CGFloat, scale: CGFloat = 1) -> HMNativeMarkdownDocumentLayout {
        HMNativeMarkdownDocumentLayout.make(
            blocks: markdownBlocks(), width: width, scale: scale,
            sourceText: "fixture-native-markdown"
        )
    }

    private func row(_ id: String, topGap: CGFloat = 16,
                     visualOffset: CGFloat = 0,
                     sections: [HMNativeRowSection]) -> HMNativeRowModel {
        HMNativeRowModel(id: HMNativeRowID(rawValue: id), role: .assistant,
                         topGap: topGap, contentVisualOffsetY: visualOffset, sections: sections)
    }

    private func imageItem(_ id: String, width: Int? = 1200, height: Int? = 900,
                           state: HMNativeImageState = .ready) -> HMNativeImageItem {
        HMNativeImageItem(id: id, pixelWidth: width, pixelHeight: height, name: nil,
                          mediaType: "image/png", bytes: nil, state: state)
    }

    private func userBubble(text: String) -> HMNativeUserBubbleLayout {
        let attr = NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 17)])
        return HMNativeUserBubbleLayout.make(text: attr, lineSpacing: 4.5,
                                             images: nil, maxBubbleWidth: 280)
    }

    private func imageGrid(count: Int, maxGridWidth: CGFloat = 260) -> HMNativeImageGridLayout {
        let items = (0..<count).map { imageItem("img-\($0)", width: 1200, height: 900, state: .loading) }
        return HMNativeImageGridLayout.make(items: items, isUser: false, expanded: false,
                                            maxGridWidth: maxGridWidth)
    }

    private func processGroup() -> HMNativeProcessGroupModel {
        let member = HMNativeProcessMemberModel(
            id: "step-1", kind: .tool, iconAsset: "hammer", title: "工具调用",
            turn: 1, phase: .success, isRunning: false, canExpand: true, expanded: false,
            accessibilityLabel: "工具调用，已完成", body: .none
        )
        return HMNativeProcessGroupModel(
            id: "group-1", iconAsset: "cpu", headerTitle: "过程 1", running: false,
            showsHeader: true, bodyIsFlat: false, expanded: true, members: [member]
        )
    }

    private func footer() -> HMNativeFooterModel {
        HMNativeFooterModel(totalTokens: 0, time: Date(timeIntervalSince1970: 0), detailedUsage: false,
                            showsCopy: false, copied: false, clockText: "00:00",
                            usageShortText: "", revealed: true)
    }

    private func kitchenSinkSections(doc: HMNativeMarkdownDocumentLayout) -> [HMNativeRowSection] {
        [
            HMNativeRowSection(id: "header", payload: .turnHeader(
                HMNativeTurnHeaderModel(turn: 1, title: "第 1 轮", canCollapse: true,
                                        expanded: true, isFailed: false, isStopped: false))),
            HMNativeRowSection(id: "md", payload: .markdown(doc, isStreaming: false)),
            HMNativeRowSection(id: "bubble", payload: .userBubble(userBubble(text: "用户气泡消息，带图片与多行文本用于固定高度校验。"))),
            // 海报/助手图片网格在真实 mapper 里以内容列宽为 maxGridWidth，铺满 section 宽度。
            HMNativeRowSection(id: "images", payload: .images(imageGrid(count: 3, maxGridWidth: contentWidth), isUser: false)),
            HMNativeRowSection(id: "flow", payload: .flowItem(.group(processGroup()))),
            HMNativeRowSection(id: "footer", payload: .footer(footer())),
            HMNativeRowSection(id: "bar", payload: .historyBar(
                HMNativeHistoryBarModel(mode: .button, errorMessage: nil, showsManualLoad: true)))
        ]
    }

    // MARK: - rowHeight / section frames

    func testRowHeightEqualsTopGapPlusContentHeightForRepresentativeRows() {
        let md = markdownDoc(width: contentWidth)
        let cases: [(String, [HMNativeRowSection])] = [
            ("markdown-only", [HMNativeRowSection(id: "md", payload: .markdown(md, isStreaming: false))]),
            ("user-bubble", [HMNativeRowSection(id: "bubble", payload: .userBubble(userBubble(text: "用户消息，纯文本气泡。")))]),
            ("images", [HMNativeRowSection(id: "images", payload: .images(imageGrid(count: 4), isUser: false))]),
            ("process-group", [HMNativeRowSection(id: "flow", payload: .flowItem(.group(processGroup())))]),
            ("footer", [HMNativeRowSection(id: "footer", payload: .footer(footer()))]),
            ("kitchen-sink", kitchenSinkSections(doc: md)),
        ]
        for (name, sections) in cases {
            let model = row(name, sections: sections)
            let layout = HMNativeRowHeightCalculator.layout(model: model, viewportWidth: viewport)
            XCTAssertEqual(layout.rowHeight, model.topGap + layout.contentHeight, accuracy: 0.01,
                           "\(name): rowHeight must equal topGap + contentHeight")
            XCTAssertEqual(layout.contentFrameInCell.origin.y, model.topGap + model.contentVisualOffsetY,
                           accuracy: 1e-9, "\(name): content frame must include topGap")
            XCTAssertEqual(layout.contentFrameInCell.height, layout.contentHeight, accuracy: 1e-9)
            XCTAssertGreaterThan(layout.rowHeight, 0, "\(name)")
            XCTAssertEqual(layout.viewportWidth, viewport)
            XCTAssertEqual(layout.contentWidth, contentWidth, accuracy: 1e-9)
        }
    }

    func testSectionFramesDoNotOverlapAndCoverContent() {
        let md = markdownDoc(width: contentWidth)
        let model = row("kitchen", sections: kitchenSinkSections(doc: md))
        let layout = HMNativeRowHeightCalculator.layout(model: model, viewportWidth: viewport)
        XCTAssertEqual(layout.sectionFrames.count, 7)
        var previousMaxY: CGFloat = -1
        for (index, section) in layout.sectionFrames.enumerated() {
            XCTAssertEqual(section.frame.width, layout.contentWidth, accuracy: 0.5, "section \(index) width")
            XCTAssertGreaterThanOrEqual(section.frame.minY, previousMaxY - 0.001, "section \(index) overlaps previous")
            XCTAssertGreaterThan(section.frame.height, 0, "section \(index) must be non-empty")
            if index > 0 {
                XCTAssertEqual(section.frame.minY - previousMaxY,
                               HMNativeRowHeightCalculator.sectionSpacing, accuracy: 0.01,
                               "section \(index) spacing")
            }
            previousMaxY = section.frame.maxY
        }
        XCTAssertLessThanOrEqual(previousMaxY, layout.contentHeight + 0.01)
        // contentHeight 是 ceil(最后一节 maxY)；整数 topGap 下总行高再等于 topGap + contentHeight。
        XCTAssertEqual(layout.contentHeight, ceil(previousMaxY), accuracy: 0.01)
    }

    func testRemainingSectionPayloadsProducePositiveConsistentHeights() {
        let detail = NSAttributedString(string: "步骤详情", attributes: [.font: UIFont.systemFont(ofSize: 13)])
        let activity = HMNativeActivityGroupModel(
            id: "activity-1", headline: "执行了 1 个步骤", timingText: "1.2s",
            summaryTintKind: nil, isSuccessTint: true, isInteractive: true, isExpanded: true,
            autoLiveLimitedNote: "仅显示最近步骤", showOlderControl: true, stepsLoadingMore: false,
            stepsLoadError: nil, stepsTruncated: false, remainingStepCount: 0,
            steps: [HMNativeActivityStepRowModel(
                id: "activity-step-1", iconName: "circle", title: "读取文件", stateLabel: "完成",
                summary: "摘要文本", isRunningThink: false, isInteractive: true, expanded: true,
                detailText: detail
            )]
        )
        let system = HMNativeSystemModel(
            rowID: "system-1", iconName: "info.circle", title: "系统提示", summaryLine: "摘要",
            previewText: "预览", detail: "详情文本", errorText: "错误文本", badgeText: "badge",
            badgeStatusText: "完成", tintKind: 1, isCompaction: false, isRunning: false, isError: false
        )
        let retry = HMNativeRetryModel(
            retryID: "retry-1", title: "重试", collapsedSuffix: "1 次", iconAsset: "arrow.clockwise",
            isRetrying: false, isFailed: true, expanded: true, needsLiveClock: false,
            nextRefreshAt: nil, delayDetail: "5 秒后重试", failureDetail: "网络不可用",
            degradationNote: "已降级"
        )
        let cases: [(String, HMNativeRowSection)] = [
            ("older", HMNativeRowSection(id: "older", payload: .olderSteps(
                HMNativeOlderStepsModel(hasMore: true, loading: false, errorText: nil)))),
            ("notice", HMNativeRowSection(id: "notice", payload: .flowItem(.notice(
                HMNativeNoticeModel(id: "notice-1", kind: .error, title: "出错了", detail: "错误详情", code: "E1"))))),
            ("retry", HMNativeRowSection(id: "retry", payload: .flowItem(.retry(retry)))),
            ("unsupported", HMNativeRowSection(id: "unsupported", payload: .unsupported([
                HMNativeUnsupportedItemModel(typeName: "future-block", text: "尚未支持的块内容")
            ]))),
            ("activity", HMNativeRowSection(id: "activity", payload: .activityGroup(activity))),
            ("metadata", HMNativeRowSection(id: "metadata", payload: .metadata(
                HMNativeMetadataModel(lineText: "元数据：模型 / 用量")))),
            ("system", HMNativeRowSection(id: "system", payload: .system(system))),
            ("running", HMNativeRowSection(id: "running", payload: .runningStatus(
                HMNativeRunningStatusModel(startedAt: Date(timeIntervalSince1970: 0), active: true,
                                           showsDivider: true, scale: 1)))),
            ("history-error", HMNativeRowSection(id: "history-error", payload: .historyBar(
                HMNativeHistoryBarModel(mode: .error, errorMessage: "加载失败，请重试", showsManualLoad: true)))),
        ]
        for (name, section) in cases {
            let model = row("extra-\(name)", sections: [section])
            let layout = HMNativeRowHeightCalculator.layout(model: model, viewportWidth: viewport)
            XCTAssertEqual(layout.rowHeight, model.topGap + layout.contentHeight, accuracy: 0.01, name)
            XCTAssertGreaterThan(layout.rowHeight, 0, name)
            XCTAssertEqual(layout.sectionFrames.count, 1, name)
            XCTAssertEqual(layout.sectionFrames[0].frame.height, layout.contentHeight, accuracy: 0.01, name)
        }
    }

    func testVisualOffsetChangesFrameNotRowHeight() {
        let md = markdownDoc(width: contentWidth)
        let sections = [HMNativeRowSection(id: "flow", payload: .flowItem(.group(processGroup())))]
        let base = HMNativeRowHeightCalculator.layout(model: row("flow", sections: sections),
                                                       viewportWidth: viewport)
        let shifted = HMNativeRowHeightCalculator.layout(
            model: row("flow", topGap: 16, visualOffset: -4, sections: sections),
            viewportWidth: viewport
        )
        XCTAssertEqual(base.rowHeight, shifted.rowHeight, accuracy: 1e-9)
        XCTAssertEqual(base.contentHeight, shifted.contentHeight, accuracy: 1e-9)
        XCTAssertEqual(shifted.contentFrameInCell.origin.y, 12, accuracy: 1e-9)
        XCTAssertEqual(base.sectionFrames.first?.frame, shifted.sectionFrames.first?.frame)
    }

    func testEmptyStateUsesViewportHeightAndIgnoresNaturalSections() {
        let model = HMNativeRowModel(id: .emptyState, role: .chrome, topGap: 16,
                                     sections: [], emptyStateViewportHeight: 500)
        let layout = HMNativeRowHeightCalculator.layout(model: model, viewportWidth: viewport)
        XCTAssertTrue(layout.sectionFrames.isEmpty)
        XCTAssertEqual(layout.contentHeight, 500, accuracy: 1e-9)
        XCTAssertEqual(layout.rowHeight, 516, accuracy: 1e-9)
        XCTAssertEqual(layout.contentFrameInCell.height, 500, accuracy: 1e-9)
        XCTAssertEqual(layout.contentFrameInCell.origin.y, 16, accuracy: 1e-9)
        // 空态 no-scroll 时仍保留足够最小高度；topGap 被计入 rowHeight。
        XCTAssertGreaterThan(layout.rowHeight, layout.contentHeight)
    }

    // MARK: - determinism / key isolation

    func testLayoutIsDeterministicForSameInputs() {
        let md = markdownDoc(width: contentWidth)
        let model = row("kitchen", sections: kitchenSinkSections(doc: md))
        let first = HMNativeRowHeightCalculator.layout(model: model, viewportWidth: viewport)
        for _ in 0..<5 {
            let again = HMNativeRowHeightCalculator.layout(model: model, viewportWidth: viewport)
            XCTAssertEqual(again.rowHeight, first.rowHeight, accuracy: 0.0001)
            XCTAssertEqual(again.contentHeight, first.contentHeight, accuracy: 0.0001)
            XCTAssertEqual(again.sectionFrames.map(\.sectionID), first.sectionFrames.map(\.sectionID))
            for (a, b) in zip(again.sectionFrames, first.sectionFrames) {
                XCTAssertEqual(a.frame.minX, b.frame.minX, accuracy: 0.0001)
                XCTAssertEqual(a.frame.minY, b.frame.minY, accuracy: 0.0001)
                XCTAssertEqual(a.frame.width, b.frame.width, accuracy: 0.0001)
                XCTAssertEqual(a.frame.height, b.frame.height, accuracy: 0.0001)
            }
        }
        let sameDocAgain = markdownDoc(width: contentWidth)
        XCTAssertEqual(sameDocAgain.size.width, md.size.width, accuracy: 0.0001)
        XCTAssertEqual(sameDocAgain.size.height, md.size.height, accuracy: 0.0001)
        XCTAssertEqual(sameDocAgain.items.map(\.id), md.items.map(\.id))
    }

    func testHeightCacheKeysIsolateWidthFontScaleAndLayoutVersion() {
        let base = HMNativeHeightKey(contentFingerprint: "same", fontScale: 1, width: 390,
                                     expansionFingerprint: "expanded:false")
        let otherWidth = HMNativeHeightKey(contentFingerprint: "same", fontScale: 1, width: 320,
                                           expansionFingerprint: "expanded:false")
        let otherScale = HMNativeHeightKey(contentFingerprint: "same", fontScale: 1.25, width: 390,
                                           expansionFingerprint: "expanded:false")
        let otherExpansion = HMNativeHeightKey(contentFingerprint: "same", fontScale: 1, width: 390,
                                               expansionFingerprint: "expanded:true")
        let otherVersion = HMNativeHeightKey(contentFingerprint: "same", fontScale: 1, width: 390,
                                             expansionFingerprint: "expanded:false", layoutVersion: 2)
        let same = HMNativeHeightKey(contentFingerprint: "same", fontScale: 1, width: 390,
                                     expansionFingerprint: "expanded:false")
        XCTAssertEqual(base, same)
        XCTAssertNotEqual(base, otherWidth)
        XCTAssertNotEqual(base, otherScale)
        XCTAssertNotEqual(base, otherExpansion)
        XCTAssertNotEqual(base, otherVersion)

        let cache = HMNativeHeightCache(capacity: 64)
        cache.insert(height: 111, for: base)
        cache.insert(height: 222, for: otherWidth)
        cache.insert(height: 333, for: otherScale)
        cache.insert(height: 444, for: otherExpansion)
        cache.insert(height: 555, for: otherVersion)
        XCTAssertEqual(cache.height(for: base), 111)
        XCTAssertEqual(cache.height(for: otherWidth), 222)
        XCTAssertEqual(cache.height(for: otherScale), 333)
        XCTAssertEqual(cache.height(for: otherExpansion), 444)
        XCTAssertEqual(cache.height(for: otherVersion), 555)
        cache.removeAll()
        XCTAssertNil(cache.height(for: base))
    }

    func testDifferentFontScaleProducesDifferentDocumentHeight() {
        let normal = markdownDoc(width: contentWidth, scale: 1)
        let large = markdownDoc(width: contentWidth, scale: 1.35)
        XCTAssertGreaterThan(large.size.height, normal.size.height)
        XCTAssertEqual(normal.scale, 1)
        XCTAssertEqual(large.scale, 1.35)
    }

    // MARK: - reveal cursor never moves/re-measures document

    func testRevealCursorIterationDoesNotChangeDocumentHeightOrFrames() {
        let doc = markdownDoc(width: contentWidth)
        let sizeBefore = doc.size
        let framesBefore = doc.items.map(\.frame)
        let idsBefore = doc.items.map(\.id)
        var checkedCursors = 0
        var atomicItems = 0
        for unit in doc.revealUnits {
            guard let itemIndex = doc.itemIndexByRevealUnitID[unit.id] else {
                XCTFail("reveal unit \(unit.id) has no item index")
                continue
            }
            let item = doc.items[itemIndex]
            if unit.isRevealable {
                var previous = -1
                for cursor in 0...max(0, unit.charCount) {
                    let clip = item.glyphClipUTF16Length(revealedCharacters: cursor)
                    XCTAssertGreaterThanOrEqual(clip, previous, "\(unit.id) cursor \(cursor) must be monotonic")
                    XCTAssertFalse(item.isAtomicRevealBlock)
                    if cursor == 0 { XCTAssertEqual(clip, 0) }
                    if cursor == unit.charCount { XCTAssertEqual(clip, item.attributed?.length ?? -1) }
                    previous = clip
                    checkedCursors += 1
                }
                // 超出/负游标必须 clamp，不能越界。
                XCTAssertEqual(item.glyphClipUTF16Length(revealedCharacters: -9), 0)
                XCTAssertEqual(item.glyphClipUTF16Length(revealedCharacters: 9_999_999),
                               item.attributed?.length ?? 0)
            } else {
                atomicItems += 1
                XCTAssertEqual(item.glyphClipUTF16Length(revealedCharacters: 0), -1)
                XCTAssertEqual(item.glyphClipUTF16Length(revealedCharacters: 9_999_999), -1)
                checkedCursors += 2
            }
        }
        XCTAssertGreaterThan(checkedCursors, 20)
        XCTAssertGreaterThan(atomicItems, 0, "code/table/rule must remain atomic / non-clipped")
        XCTAssertEqual(doc.size.width, sizeBefore.width, accuracy: 0)
        XCTAssertEqual(doc.size.height, sizeBefore.height, accuracy: 0)
        XCTAssertEqual(doc.items.map(\.frame), framesBefore)
        XCTAssertEqual(doc.items.map(\.id), idsBefore)
        verifyRevealedPrefixHeightContract()
        verifyProjectedSectionFrames(doc: doc)
        verifyLongTextAndStablePrefix()
        verifyResumeAcrossHosts()
    }

    /// 全文布局始终可复用。排水期间即使 isStreaming=false，也只为可见行和已到达原子块留位置。
    private func verifyProjectedSectionFrames(doc: HMNativeMarkdownDocumentLayout) {
        let sections: [HMNativeRowSection] = [
            .init(id: "before", payload: .flowItem(.group(processGroup()))),
            .init(id: "markdown", payload: .markdown(doc, isStreaming: false)),
            .init(id: "after", payload: .flowItem(.group(processGroup()))),
            .init(id: "footer", payload: .footer(footer()))
        ]
        let model = row("projection", topGap: 12, sections: sections)
        let full = HMNativeRowHeightCalculator.layout(model: model, viewportWidth: viewport)
        let original = full.sectionFrames.map(\.frame)
        var state: [String: Int] = [:]
        var displayed = full.projectingReveal(state)
        XCTAssertEqual(displayed.sectionFrames[1].frame.height, 0)
        XCTAssertEqual(displayed.rowHeight, full.rowHeight - doc.size.height)
        XCTAssertFalse(full.containsRevealUnits(["new-block": 0]))
        XCTAssertTrue(full.containsRevealUnits(nil))
        for unit in doc.revealUnits {
            XCTAssertFalse(full.containsRevealUnits([unit.id: unit.charCount + 1]))
            for n in 0...unit.charCount {
                state[unit.id] = n
                let height = ceil(doc.revealedPrefixHeight(for: state))
                let hidden = doc.size.height - height
                let next = displayed.projectingReveal(state)
                XCTAssertTrue(next.containsRevealUnits(state))
                verifyProjectedClips(doc, state: state, height: next.sectionFrames[1].frame.height)
                if height == displayed.sectionFrames[1].frame.height { XCTAssertTrue(next === displayed) }
                XCTAssertGreaterThanOrEqual(next.rowHeight, displayed.rowHeight)
                XCTAssertEqual(next.rowHeight, full.rowHeight - hidden)
                XCTAssertEqual(next.contentHeight, full.contentHeight - hidden)
                XCTAssertEqual(next.sectionFrames[0].frame, original[0])
                XCTAssertEqual(next.sectionFrames[1].frame.minY, original[1].minY)
                XCTAssertEqual(next.sectionFrames[1].frame.height, height)
                for index in 2...3 {
                    XCTAssertEqual(next.sectionFrames[index].frame, original[index].offsetBy(dx: 0, dy: -hidden))
                    XCTAssertEqual(next.sectionFrames[index].frame.minY - next.sectionFrames[index - 1].frame.maxY,
                                   HMNativeRowHeightCalculator.sectionSpacing)
                }
                displayed = next
            }
        }
        XCTAssertTrue(displayed === full)
        XCTAssertTrue(displayed.projectingReveal(nil) === full)
        XCTAssertTrue(full.projectingReveal([:]).projectingReveal(nil) === full)
        XCTAssertEqual(full.sectionFrames.map(\.frame), original)
        // 空可揭示单元在到达时即完成，不能永久遮住后续段落或原子块。
        let emptyFirst = HMNativeMarkdownDocumentLayout.make(
            blocks: [.bullet(level: 0, text: ""), .paragraph("正文")], width: contentWidth, scale: 1)
        let all = Dictionary(uniqueKeysWithValues: emptyFirst.revealUnits.map { ($0.id, $0.charCount) })
        XCTAssertEqual(emptyFirst.revealedPrefixHeight(for: all), emptyFirst.size.height)
        verifyProjectedClips(emptyFirst, state: all, height: emptyFirst.size.height)
        var settled = HMNativeMarkdownRevealPrefix(nil)
        for item in doc.items { XCTAssertEqual(settled.glyphClip(for: item), -1) }
        if let last = doc.revealUnits.last {
            var orphan = HMNativeMarkdownRevealPrefix([last.id: last.charCount])
            for item in doc.items { XCTAssertNil(orphan.glyphClip(for: item), "缺失首项时不提前放行后续原子块") }
        }
    }

    /// 使用生产容器的裁剪函数逐项核对：每个已解锁的 glyph 或原子块都落在本次投影内部。
    private func verifyProjectedClips(_ doc: HMNativeMarkdownDocumentLayout, state: [String: Int], height: CGFloat) {
        var prefix = HMNativeMarkdownRevealPrefix(state)
        for item in doc.items {
            let clip = prefix.glyphClip(for: item)
            guard let count = state[item.id], let unit = doc.revealUnitByID[item.id] else {
                XCTAssertNil(clip)
                continue
            }
            if count >= unit.charCount {
                XCTAssertEqual(clip, -1)
                XCTAssertLessThanOrEqual(item.frame.maxY, height)
            } else if count == 0 {
                XCTAssertNil(clip, "非空列表/引用未揭示首字时整项隐藏")
            } else {
                let end = item.glyphClipUTF16Length(revealedCharacters: count)
                XCTAssertEqual(clip, end)
                guard let line = item.lastRevealedFragment(beforeUTF16: end) else { return XCTFail("缺少已揭示行") }
                let bottom = line.characterRange == item.lineFragments.last?.characterRange
                    ? item.frame.maxY : item.frame.minY + item.textRect.minY + line.bottom
                XCTAssertLessThanOrEqual(bottom, height)
            }
        }
    }

    private func verifyLongTextAndStablePrefix() {
        let text = String(repeating: "UnbreakableLongIdentifier1234567890中👩🏽‍💻e\u{301}", count: 64)
        let doc = HMNativeMarkdownDocumentLayout.make(blocks: [.paragraph(text)], width: 91.75, scale: 1.15)
        guard let item = doc.items.first, let attr = item.attributed else { return XCTFail("missing long prose") }
        let lines = independentLineFragments(for: item)
        XCTAssertEqual(item.textRect.width, 91, accuracy: 0.001)
        XCTAssertGreaterThan(doc.size.height, 2000)
        XCTAssertEqual(lines.count, item.lineFragments.count)
        XCTAssertEqual(doc.revealUnits.first?.charCount, attr.string.count)
        XCTAssertNil(item.lastRevealedFragment(beforeUTF16: 0))
        for (index, line) in lines.enumerated() {
            let start = line.range.location
            let before = item.lastRevealedFragment(beforeUTF16: start)
            XCTAssertEqual(before?.characterRange, index == 0 ? nil : lines[index - 1].range)
            XCTAssertEqual(item.lastRevealedFragment(beforeUTF16: start + 1)?.characterRange, line.range)
        }
        let full = HMNativeTextMeasurer.measure(attributed: attr, width: 91, lineSpacing: item.lineSpacing)
        XCTAssertEqual(item.textRect.height, full.height, accuracy: 0.001)
        for limit in [0, 1, 3, 24, lines.count + 1] {
            let capped = HMNativeTextMeasurer.measure(attributed: attr, width: 91, lineSpacing: item.lineSpacing, maxLines: limit)
            let bottom = lines.prefix(limit).last?.bottom ?? full.height
            XCTAssertEqual(capped.height, min(full.height, ceil(bottom)), accuracy: 0.001)
        }
        func fixture(_ body: String, _ code: String, _ cell: String, width: CGFloat = 211) -> HMNativeMarkdownDocumentLayout {
            HMNativeMarkdownDocumentLayout.make(blocks: [.paragraph(body), .code(language: "swift", content: code),
                .table(header: ["A"], rows: [[cell]])], width: width, scale: 1)
        }
        let original = fixture("短", "a", "x")
        let repeated = fixture("短", "a", "x")
        XCTAssertEqual(original.items.first?.textRect.width, 211)
        for (a, b) in zip(original.items, repeated.items) { XCTAssertTrue(a.canReuseRendering(of: b)) }
        let replaced = fixture("长", "b", "y")
        for (a, b) in zip(original.items, replaced.items) { XCTAssertFalse(a.canReuseRendering(of: b)) }
        XCTAssertFalse(original.items[0].canReuseRendering(of: fixture("短", "a", "x", width: 180).items[0]))
    }

    private func verifyResumeAcrossHosts() {
        typealias Coordinator = HMNativeRevealCoordinator
        let key = UUID().uuidString
        let scope = Coordinator.SessionScope(backend: "test", sessionKey: key)
        let id = UUID()
        let unit = HMNativeMarkdownRevealUnit(id: "prose-0", isRevealable: true, charCount: 80)
        let later = HMNativeMarkdownRevealUnit(id: "prose-0", isRevealable: true, charCount: 120)
        let first = Coordinator(drivesDisplayLink: false)
        first.attachSession(scope)
        first.updateMessage(messageID: id, units: [unit], isStreaming: true, isTail: true, turn: 7, now: 1)
        for i in 0..<18 { first.tick(now: 1 + Double(i) / 30) }
        guard let partial = first.revealState(for: id), let count = partial[unit.id] else { return XCTFail("missing cursor") }
        XCTAssertGreaterThan(count, 0)
        XCTAssertLessThan(count, unit.charCount)
        first.setTailMessage(nil, now: 2) // 导航中可能先交付一个空 plan。
        first.attachSession(nil)
        XCTAssertFalse(first.hasActiveReveal)
        XCTAssertTrue(first.activeStates.isEmpty)
        let next = Coordinator(drivesDisplayLink: false)
        next.attachSession(.init(backend: "other", sessionKey: key))
        XCTAssertEqual(next.updateMessage(messageID: id, units: [later], isStreaming: true,
                                          isTail: true, turn: 7, now: 3)?[unit.id], 0)
        next.reset()
        next.attachSession(scope)
        var emitted: [[String: Int]] = []
        next.onRevealUpdate = { _, state in if let state { emitted.append(state) } }
        XCTAssertEqual(next.updateMessage(messageID: id, units: [later], isStreaming: true,
                                          isTail: true, turn: 7, now: 5), partial)
        XCTAssertEqual(next.activeStates[id], partial)
        XCTAssertEqual(emitted, [partial], "新宿主必须收到一次首帧状态，即使游标没变")
        next.tick(now: 5)
        XCTAssertEqual(emitted, [partial], "离开时间不折算成补吐字符")
        for i in 1...6 { next.tick(now: 5 + Double(i) / 30) }
        XCTAssertGreaterThan(next.revealState(for: id)?[unit.id] ?? 0, count)
        next.attachSession(nil)
        next.attachSession(scope)
        XCTAssertEqual(next.updateMessage(messageID: id, units: [unit], isStreaming: true,
                                          isTail: true, turn: 8, now: 6)?[unit.id], 0, "轮次冲突不能继承")
        next.reduceMotion = true
        XCTAssertEqual(next.revealState(for: id)?[unit.id], unit.charCount)
        next.attachSession(nil)
        next.reduceMotion = false
        next.attachSession(scope)
        XCTAssertNil(next.updateMessage(messageID: id, units: [later], isStreaming: false, isTail: true, now: 7))
        XCTAssertTrue(next.isSettled(id))
        XCTAssertFalse(next.hasActiveReveal)
        XCTAssertEqual(next.updateMessage(messageID: id, units: [unit], isStreaming: true,
                                          isTail: true, turn: 8, now: 8)?[unit.id], 0)
        next.snapMessage(id, now: 9)
        next.attachSession(nil)
        next.attachSession(scope)
        XCTAssertEqual(next.updateMessage(messageID: UUID(), units: [unit], isStreaming: true,
                                          isTail: true, turn: 8, now: 10)?[unit.id], 0, "同轮其它消息不能继承")
        next.reset()
        // 首见已落盘直接全显；相同 UUID 先见流式、后见落盘则继续排水，而不是补播或一拍跳到全文。
        XCTAssertNil(next.updateMessage(messageID: id, units: [unit], isStreaming: false, isTail: true, now: 11))
        XCTAssertTrue(next.activeStates.isEmpty)
        XCTAssertEqual(next.trackedMessageCount, 0)
        next.updateMessage(messageID: id, units: [unit], isStreaming: true, isTail: true, now: 12)
        for i in 0...9 { next.tick(now: 12 + Double(i) / 30) }
        let inFlight = next.revealState(for: id)
        XCTAssertNotNil(inFlight)
        XCTAssertEqual(next.updateMessage(messageID: id, units: [later], isStreaming: false, isTail: true, now: 13), inFlight)
        XCTAssertFalse(next.isSettled(id))
        for i in 0...300 { next.tick(now: 13 + Double(i) / 30) }
        XCTAssertNil(next.revealState(for: id))
        XCTAssertTrue(next.isSettled(id))
        XCTAssertFalse(next.hasActiveReveal)
        next.reset()
    }

    /// 独立 TextKit 1 栈（与 `HMNativeMarkdownRevealTextView` 渲染同参）取行 fragment，校验预计算与高度换算。
    private func independentLineFragments(for item: HMNativeMarkdownItemLayout) -> [(range: NSRange, bottom: CGFloat)] {
        guard let attr = item.attributed, attr.length > 0 else { return [] }
        let storage = HMNativeTextMeasurer.storageWithParagraphStyle(attr, lineSpacing: item.lineSpacing, wrap: true)
        let manager = NSLayoutManager()
        manager.usesFontLeading = true
        let container = NSTextContainer(size: CGSize(width: max(1, item.textRect.width),
                                                     height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        var out: [(range: NSRange, bottom: CGFloat)] = []
        var glyph = 0
        while glyph < manager.numberOfGlyphs {
            var eff = NSRange(location: 0, length: 0)
            let rect = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &eff)
            let chars = manager.characterRange(forGlyphRange: eff, actualGlyphRange: nil)
            out.append((chars, rect.maxY))
            if eff.length == 0 { break }
            glyph = NSMaxRange(eff)
        }
        return out
    }

    private func expectedPrefixHeight(_ doc: HMNativeMarkdownDocumentLayout, item: HMNativeMarkdownItemLayout,
                                      cursor: Int, charCount: Int,
                                      fragments: [(range: NSRange, bottom: CGFloat)]) -> CGFloat {
        guard cursor > 0 else { return 0 }
        if cursor >= charCount { return min(doc.size.height, item.frame.maxY) }
        let utf16 = item.utf16Length(forRevealedCharacters: cursor)
        let revealed = NSRange(location: 0, length: utf16)
        guard let frag = fragments.last(where: { NSIntersectionRange($0.range, revealed).length > 0 }) else { return 0 }
        if frag.range == fragments.last?.range { return min(doc.size.height, item.frame.maxY) }
        return min(doc.size.height, max(0, item.frame.minY + item.textRect.minY + frag.bottom))
    }

    private func verifyRevealedPrefixHeightContract() {
        let doc = markdownDoc(width: contentWidth)
        XCTAssertEqual(doc.revealedPrefixHeight(for: nil), doc.size.height, accuracy: 0.0001)
        XCTAssertEqual(doc.revealedPrefixHeight(for: [:]), 0, accuracy: 0.0001)
        var full: [String: Int] = [:]
        for unit in doc.revealUnits { full[unit.id] = unit.isRevealable ? unit.charCount : 0 }
        XCTAssertEqual(doc.revealedPrefixHeight(for: full), doc.size.height, accuracy: 0.0001)

        // 1) 行粒度 + 与独立 TextKit 行底逐像素一致（非字符比例估算）+ 同一行内逐字高度不变。
        let longProse = (1...14).map { "第\($0)行中文 English mixed words wrapping content" }.joined(separator: " ")
        let proseDoc = HMNativeMarkdownDocumentLayout.make(blocks: [.paragraph(longProse)], width: 180, scale: 1)
        guard let item = proseDoc.items.first, let unit = proseDoc.revealUnits.first else {
            return XCTFail("prose fixture missing")
        }
        let frags = independentLineFragments(for: item)
        XCTAssertGreaterThan(frags.count, 5)
        XCTAssertEqual(item.lineFragments.count, frags.count, "precomputed line fragment count must match TextKit")
        for (pre, indep) in zip(item.lineFragments, frags) {
            XCTAssertEqual(pre.characterRange, indep.range)
            XCTAssertEqual(pre.bottom, indep.bottom, accuracy: 0.0001)
        }
        var previous: CGFloat = -1
        var distinctHeights = Set<String>()
        var repeatedWithinLine = 0
        var lastExpected: CGFloat = -1
        for cursor in 0...unit.charCount {
            let expected = expectedPrefixHeight(proseDoc, item: item, cursor: cursor,
                                                charCount: unit.charCount, fragments: frags)
            let actual = proseDoc.revealedPrefixHeight(for: [unit.id: cursor])
            XCTAssertEqual(actual, expected, accuracy: 0.01, "cursor=\(cursor)")
            XCTAssertGreaterThanOrEqual(actual, previous - 0.0001, "monotonic non-decreasing")
            previous = actual
            distinctHeights.insert(String(format: "%.3f", Double(actual)))
            if cursor > 0, cursor < unit.charCount, actual == lastExpected { repeatedWithinLine += 1 }
            lastExpected = actual
        }
        XCTAssertGreaterThan(repeatedWithinLine, frags.count, "characters on same line must share identical height")
        XCTAssertLessThan(distinctHeights.count, unit.charCount, "height changes by line, not by character")

        // 2) emoji（surrogate pair + ZWJ 族 emoji）按 grapheme 游标 → UTF-16 边界映射，不切半字符。
        let family = "👨‍👩‍👧‍👦"
        let emojiDoc = HMNativeMarkdownDocumentLayout.make(
            blocks: [.paragraph(Array(repeating: family, count: 30).joined(separator: " "))], width: 160, scale: 1)
        guard let emojiItem = emojiDoc.items.first, let emojiUnit = emojiDoc.revealUnits.first else {
            return XCTFail("emoji fixture missing")
        }
        XCTAssertEqual(emojiItem.utf16Length(forRevealedCharacters: 1), family.utf16.count)
        let emojiFrags = independentLineFragments(for: emojiItem)
        for cursor in 0...emojiUnit.charCount {
            let expected = expectedPrefixHeight(emojiDoc, item: emojiItem, cursor: cursor,
                                                charCount: emojiUnit.charCount, fragments: emojiFrags)
            XCTAssertEqual(emojiDoc.revealedPrefixHeight(for: [emojiUnit.id: cursor]), expected, accuracy: 0.01)
        }
        XCTAssertEqual(emojiDoc.revealedPrefixHeight(for: [emojiUnit.id: -5]), 0, accuracy: 0.0001)
        XCTAssertEqual(emojiDoc.revealedPrefixHeight(for: [emojiUnit.id: 9_999_999]), emojiDoc.size.height, accuracy: 0.01)

        // 3) 列表与 quote：textRect.minY / listGap / quoteVertical 计入前缀底部，缺 key 停止延伸前缀。
        let listQuote = HMNativeMarkdownDocumentLayout.make(
            blocks: [
                .bullet(level: 0, text: "列表第一项需要换行的长文本内容用于测试列表缩进宽度"),
                .bullet(level: 0, text: "列表第二项也保持足够长度以便产生多行折行"),
                .quote("引用块内容需要多行折行以验证 quoteVertical 偏移是否正确计入已揭示前缀高度"),
            ], width: 210, scale: 1)
        XCTAssertEqual(listQuote.items.map(\.kind), [.listItem, .listItem, .quote])
        let i0 = listQuote.items[0], i1 = listQuote.items[1], quoteItem = listQuote.items[2]
        let u0 = listQuote.revealUnits[0], u1 = listQuote.revealUnits[1], uq = listQuote.revealUnits[2]
        XCTAssertEqual(listQuote.revealedPrefixHeight(for: [i0.id: u0.charCount]), i0.frame.maxY, accuracy: 0.01)
        let lFrags = independentLineFragments(for: i1)
        XCTAssertEqual(listQuote.revealedPrefixHeight(for: [i0.id: u0.charCount, i1.id: 1]),
                       i1.frame.minY + i1.textRect.minY + lFrags[0].bottom, accuracy: 0.01)
        XCTAssertGreaterThan(listQuote.revealedPrefixHeight(for: [i0.id: u0.charCount, i1.id: 1]), i0.frame.maxY)
        // 中间 item 缺 key（隐藏）时，即使后面的 unit 出现在字典里也不跨过空洞。
        XCTAssertEqual(listQuote.revealedPrefixHeight(for: [i0.id: u0.charCount, quoteItem.id: 5]),
                       i0.frame.maxY, accuracy: 0.01)
        let qFrags = independentLineFragments(for: quoteItem)
        guard qFrags.count > 1, let lastLine = qFrags.last,
              let firstCursor = quoteItem.utf16BoundaryOffsets.firstIndex(where: { $0 > lastLine.range.location }) else {
            return XCTFail("引用夹具必须有可揭示的末行")
        }
        XCTAssertEqual(quoteItem.textRect.minY, HMNativeMarkdownStyle.quoteVertical, accuracy: 0.0001)
        let qPartial = listQuote.revealedPrefixHeight(
            for: [i0.id: u0.charCount, i1.id: u1.charCount, quoteItem.id: 1])
        XCTAssertEqual(qPartial, quoteItem.frame.minY + HMNativeMarkdownStyle.quoteVertical + qFrags[0].bottom, accuracy: 0.01)
        // 末行可能只有一个字；用独立 TextKit 行首反查第一个越过它的 grapheme 边界。
        func quoteHeight(_ cursor: Int) -> CGFloat {
            listQuote.revealedPrefixHeight(for: [i0.id: u0.charCount, i1.id: u1.charCount, quoteItem.id: cursor])
        }
        XCTAssertLessThan(quoteHeight(firstCursor - 1), quoteItem.frame.maxY)
        XCTAssertEqual(quoteHeight(firstCursor), quoteItem.frame.maxY, accuracy: 0.01)
        XCTAssertEqual(quoteHeight(uq.charCount), quoteHeight(firstCursor), accuracy: 0.01, "末行已含下内边距")

        // 4) 同为 0：代码块已整块显示，后续正文尚无可见字符；正文完成后才计入该项全高。
        let atomicDoc = HMNativeMarkdownDocumentLayout.make(
            blocks: [.code(language: "swift", content: "let a = 1\nlet b = 2"), .paragraph("代码后正文"),
                     .rule, .table(header: ["A"], rows: [["1"]])], width: 240, scale: 1)
        let codeItem = atomicDoc.items[0], afterCode = atomicDoc.items[1]
        let codeID = atomicDoc.revealUnits[0].id, after = atomicDoc.revealUnits[1]
        let codeOnly = atomicDoc.revealedPrefixHeight(for: [codeID: 0])
        XCTAssertEqual(codeOnly, codeItem.frame.maxY, accuracy: 0.01)
        XCTAssertGreaterThan(codeOnly, 0)
        XCTAssertEqual(atomicDoc.revealedPrefixHeight(for: [codeID: 0, after.id: 0]), codeItem.frame.maxY, accuracy: 0.01)
        XCTAssertEqual(atomicDoc.revealedPrefixHeight(for: [codeID: 0, after.id: after.charCount]), afterCode.frame.maxY, accuracy: 0.01)
        XCTAssertEqual(atomicDoc.revealedPrefixHeight(for: [after.id: 10]), 0, accuracy: 0.01, "缺首项 key 即隐藏")
        XCTAssertGreaterThanOrEqual(codeOnly, 0)
        XCTAssertLessThanOrEqual(atomicDoc.revealedPrefixHeight(for: [codeID: 9_999]), atomicDoc.size.height)
        // 显示行高会变，但文档原件完全不动。
        XCTAssertEqual(doc.revealedPrefixHeight(for: nil), doc.size.height, accuracy: 0)
    }

    // MARK: - UTF-16 boundaries

    func testUTF16BoundariesAreValidGraphemeBoundaries() {
        let doc = markdownDoc(width: contentWidth)
        for item in doc.items {
            guard let attr = item.attributed else { continue }
            if item.isAtomicRevealBlock {
                // code 的 boundaries 只有 [0, 全文长度]；其 glyphClip 走原子分支，不按字符揭示。
                XCTAssertEqual(item.glyphClipUTF16Length(revealedCharacters: 1), -1)
                continue
            }
            let string = attr.string
            let boundaries = item.utf16BoundaryOffsets
            XCTAssertEqual(boundaries.count, string.count + 1, "\(item.id): one boundary per Character")
            XCTAssertEqual(boundaries.first, 0)
            XCTAssertEqual(boundaries.last, string.utf16.count)
            let units = Array(string.utf16)
            for idx in 1..<boundaries.count {
                XCTAssertGreaterThan(boundaries[idx], boundaries[idx - 1], "\(item.id): strictly increasing")
                if idx < boundaries.count - 1 {
                    XCTAssertFalse((0xDC00...0xDFFF).contains(units[boundaries[idx]]),
                                   "\(item.id): boundary must not split a UTF-16 surrogate pair")
                }
            }
            for cursor in 0...string.count {
                XCTAssertEqual(item.utf16Length(forRevealedCharacters: cursor), boundaries[cursor])
                XCTAssertEqual(item.glyphClipUTF16Length(revealedCharacters: cursor), boundaries[cursor])
            }
        }
    }

    // MARK: - code does not wrap; table row heights

    func testCodeBlockDoesNotWrapAndKeepsHeightAcrossWidths() {
        let long = "let veryLongIdentifierWithoutAnyWrapOpportunity = \"0123456789abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz0123456789\"\nprint(veryLongIdentifierWithoutAnyWrapOpportunity)"
        let blocks: [HMMarkdownBlock] = [.code(language: "swift", content: long)]
        let narrow = HMNativeMarkdownDocumentLayout.make(blocks: blocks, width: 300, scale: 1)
        let wide = HMNativeMarkdownDocumentLayout.make(blocks: blocks, width: 700, scale: 1)
        guard let narrowCode = narrow.items.first(where: { $0.id.hasPrefix("code-") }),
              let wideCode = wide.items.first(where: { $0.id.hasPrefix("code-") }),
              let attr = narrowCode.attributed else {
            return XCTFail("code item missing")
        }
        XCTAssertEqual(narrow.items.count, 1)
        XCTAssertEqual(wide.items.count, 1)
        XCTAssertEqual(narrowCode.textRect.height, wideCode.textRect.height, accuracy: 0.5,
                       "non-wrapping code height must not depend on available width")
        let expected = HMNativeTextMeasurer.measure(attributed: attr, width: 1,
                                                   lineSpacing: narrowCode.lineSpacing, wrap: false)
        XCTAssertEqual(narrowCode.textRect.height, expected.height, accuracy: 0.5)
        XCTAssertGreaterThan(narrowCode.codeScrollContentSize.width, 300,
                             "long code line should overflow horizontally and scroll, not wrap")
        XCTAssertGreaterThan(narrowCode.frame.width, 300 - 0.5) // outer code card follows available width
        // hairlines 为 0.5pt，卡片高度允许半像素；总高 = 头 + 分割线 + 非换行代码高度 + 上下内边距。
        XCTAssertEqual(narrowCode.frame.height,
                       HMNativeMarkdownStyle.codeHeaderHeight + HMNativeMarkdownStyle.hairlineHeight
                           + narrowCode.textRect.height + HMNativeMarkdownStyle.codePadding * 2,
                       accuracy: 0.01)
        XCTAssertEqual(wideCode.frame.width, 700, accuracy: 0.5)
    }

    func testTableRowsHaveMeasuredHeightsAndStayInBounds() {
        let blocks: [HMMarkdownBlock] = [
            .table(header: ["A", "B"], rows: [["first", "second"], ["a much longer cell that may wrap onto more lines", "x"]])
        ]
        let doc = HMNativeMarkdownDocumentLayout.make(blocks: blocks, width: contentWidth, scale: 1)
        guard let tableItem = doc.items.first(where: { $0.id.hasPrefix("table-") }) else {
            return XCTFail("table item missing")
        }
        XCTAssertEqual(tableItem.tableRows.count, 3, "header + 2 body rows")
        XCTAssertEqual(tableItem.tableColumnWidths.count, 2)
        XCTAssertTrue(tableItem.isAtomicRevealBlock)
        XCTAssertEqual(tableItem.glyphClipUTF16Length(revealedCharacters: 3), -1)
        XCTAssertEqual(doc.size.height, tableItem.frame.height, accuracy: 0.01)
        var previousRowMaxY: CGFloat = -1
        for (index, row) in tableItem.tableRows.enumerated() {
            XCTAssertEqual(row.attributedCells.count, 2)
            XCTAssertGreaterThan(row.frame.height, 0, "row \(index)")
            XCTAssertGreaterThanOrEqual(row.frame.minY, previousRowMaxY - 0.001, "row \(index) overlap")
            if row.showsRule {
                XCTAssertGreaterThanOrEqual(row.ruleRect.minY, row.frame.minY - 0.001)
                XCTAssertLessThanOrEqual(row.ruleRect.maxY, row.frame.maxY + 0.01)
            }
            // frame 应至少容纳最高单元格的测量高度。
            var maxCellHeight: CGFloat = 0
            for (col, attr) in row.attributedCells.enumerated() where col < tableItem.tableColumnWidths.count {
                let measured = HMNativeTextMeasurer.measure(
                    attributed: attr, width: tableItem.tableColumnWidths[col],
                    lineSpacing: tableItem.lineSpacing
                )
                maxCellHeight = max(maxCellHeight, measured.height)
            }
            XCTAssertGreaterThanOrEqual(row.frame.height + 0.51, maxCellHeight, "row \(index) too short")
            previousRowMaxY = row.frame.maxY
        }
        XCTAssertLessThanOrEqual(previousRowMaxY, tableItem.frame.height + 0.01)
        XCTAssertLessThanOrEqual(tableItem.tableContentSize.height, tableItem.frame.height + 0.01)
        XCTAssertLessThanOrEqual(tableItem.tableContentSize.width, tableItem.frame.width + 0.01)
    }

    // MARK: - images / user bubble

    func testImageFramesDoNotDependOnDecodeStateAndUnknownAspectUsesStableFallback() {
        let loadingItems = [imageItem("a", state: .loading), imageItem("b", width: nil, height: nil, state: .loading)]
        let readyItems = [imageItem("a", state: .ready), imageItem("b", width: nil, height: nil, state: .ready)]
        let loading = HMNativeImageGridLayout.make(items: loadingItems, isUser: false,
                                                   expanded: false, maxGridWidth: 260)
        let ready = HMNativeImageGridLayout.make(items: readyItems, isUser: false,
                                                 expanded: false, maxGridWidth: 260)
        XCTAssertEqual(loading.size, ready.size)
        XCTAssertEqual(loading.itemFrames, ready.itemFrames)
        XCTAssertEqual(loading.items.map(\.id), ready.items.map(\.id))
        // 解码态变化不能改高度，只有元数据比例影响外框。
        let unknown = HMNativeImageItem(id: "u", pixelWidth: nil, pixelHeight: nil, name: nil,
                                        mediaType: nil, bytes: nil, state: .ready)
        XCTAssertEqual(unknown.aspectRatio, 4.0 / 3.0, accuracy: 1e-9)
        let wide = imageItem("w", width: 10_000, height: 10)
        XCTAssertEqual(wide.aspectRatio, 5.0, accuracy: 1e-9)
        let tall = imageItem("t", width: 10, height: 10_000)
        XCTAssertEqual(tall.aspectRatio, 0.2, accuracy: 1e-9)
        let single = HMNativeImageGridLayout.make(items: [imageItem("s", width: 400, height: 1200)],
                                                  isUser: false, expanded: false, maxGridWidth: 260)
        XCTAssertEqual(single.itemFrames.count, 1)
        XCTAssertLessThanOrEqual(single.size.height, 320.01)
        XCTAssertGreaterThan(single.size.height, 0)
        let assistantGrid = imageGrid(count: 5)
        XCTAssertEqual(assistantGrid.itemFrames.count, 5)
        XCTAssertFalse(assistantGrid.isExpanded)
        XCTAssertEqual(assistantGrid.moreCount, 0)
        // 助手 3 列 flexible：80pt 图片在列内居中（LazyVGrid 默认列对齐），不是贴列起点。
        let assistantColumnWidth = (assistantGrid.size.width - 8) / 3
        XCTAssertEqual(assistantGrid.itemFrames[0].minX,
                       (assistantColumnWidth - 80) / 2, accuracy: 0.01)
        XCTAssertEqual(assistantGrid.itemFrames[1].minX,
                       assistantColumnWidth + 4 + (assistantColumnWidth - 80) / 2, accuracy: 0.01)
        let userItems = (0..<5).map { imageItem("user-img-\($0)", state: .loading) }
        let userCollapsed = HMNativeImageGridLayout.make(
            items: userItems, isUser: true, expanded: false, maxGridWidth: 252
        )
        XCTAssertEqual(userCollapsed.itemFrames.count, 2)
        XCTAssertEqual(userCollapsed.moreCount, 3)
        XCTAssertNotNil(userCollapsed.moreTileFrame)
        XCTAssertNotNil(userCollapsed.moreTileItem)
    }

    func testUserBubbleHeightAndTextFrameFitBubble() {
        let bubble = userBubble(text: "用户消息，带多行文本：第一行、第二行、第三行。English text should wrap within the bubble.")
        let model = row("bubble", sections: [HMNativeRowSection(id: "bubble", payload: .userBubble(bubble))])
        let layout = HMNativeRowHeightCalculator.layout(model: model, viewportWidth: viewport)
        XCTAssertEqual(layout.sectionFrames.count, 1)
        XCTAssertEqual(layout.sectionFrames[0].frame.height, bubble.bubbleSize.height, accuracy: 0.01)
        XCTAssertEqual(layout.rowHeight, 16 + bubble.bubbleSize.height, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(bubble.textRectInBubble.maxY, 0)
        XCTAssertLessThanOrEqual(bubble.textRectInBubble.maxY, bubble.bubbleSize.height + 0.5)
        let images = imageGrid(count: 2)
        let withImages = HMNativeUserBubbleLayout.make(
            text: NSAttributedString(string: "two images", attributes: [.font: UIFont.systemFont(ofSize: 17)]),
            lineSpacing: 4.5, images: images, maxBubbleWidth: 280
        )
        XCTAssertGreaterThan(withImages.bubbleSize.height, images.size.height)
        XCTAssertLessThanOrEqual(withImages.imagesOriginInBubble.y + images.size.height,
                                 withImages.bubbleSize.height + 0.5)
        // build 151 回归：用户气泡渲染端必须用与测量相同的 paragraph style/lineSpacing 构造 attributed，
        // 否则多行正文实绘行距为 0（矮于 textRectInBubble），长消息底部累积大片空白。
        // 本测不创建视图（HMNativeRowChromeViews 不在测试闭包），锁住的是测量/渲染共用的 style 口径。
        let longText = String(repeating: "长消息每一行都必须按测量行距绘制。", count: 40) + "END"
        // 末尾 END 单独标色：storage 只改 paragraph style，font/color runs 必须原样保留。
        let markerColor = UIColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        let markerRange = NSRange(location: (longText as NSString).length - 3, length: 3)
        let longAttributed = NSMutableAttributedString(
            string: longText, attributes: [.font: UIFont.systemFont(ofSize: 17)])
        longAttributed.addAttribute(.foregroundColor, value: markerColor, range: markerRange)
        let longBubble = HMNativeUserBubbleLayout.make(
            text: longAttributed, lineSpacing: 4.5, images: nil, maxBubbleWidth: 280)
        guard let rawText = longBubble.text else { XCTFail("长文本应产出 layout.text"); return }
        XCTAssertEqual(longBubble.textLineSpacing, 4.5, accuracy: 0.001)
        let rendered = HMNativeTextMeasurer.storageWithParagraphStyle(
            rawText, lineSpacing: longBubble.textLineSpacing, wrap: true)
        let fullRange = NSRange(location: 0, length: rendered.length)
        var styledRuns = 0
        rendered.enumerateAttribute(.paragraphStyle, in: fullRange) { value, range, _ in
            guard let style = value as? NSParagraphStyle else { return }
            styledRuns += 1
            XCTAssertEqual(style.lineSpacing, longBubble.textLineSpacing, accuracy: 0.001)
            XCTAssertEqual(style.lineBreakMode, .byWordWrapping)
            // TextKit 可将 CJK 文本解析为具体 fallback 字体（如 PingFang），不能比较字体对象或家族身份；
            // 实际渲染契约是 .font run 仍存在、字号 17pt、regular 字重（非 bold）保留。
            guard let font = rendered.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont else {
                XCTFail("渲染结果必须保留 .font")
                return
            }
            XCTAssertEqual(font.pointSize, 17, accuracy: 0.001)
            XCTAssertFalse(font.fontDescriptor.symbolicTraits.contains(.traitBold))
        }
        XCTAssertGreaterThan(styledRuns, 0)
        // 颜色只写在末尾 marker：storage 后应仍是同一段、同一 RGB，且不能被铺到整段。
        var colorRuns: [(range: NSRange, color: UIColor)] = []
        rendered.enumerateAttribute(.foregroundColor, in: fullRange) { value, range, _ in
            guard let color = value as? UIColor else { return }
            colorRuns.append((range: range, color: color))
        }
        XCTAssertEqual(colorRuns.count, 1, "应只保留末尾 marker 的一段前景色 run")
        guard let markerRun = colorRuns.first else {
            XCTFail("渲染结果必须保留 foregroundColor run")
            return
        }
        XCTAssertEqual(markerRun.range, markerRange)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        XCTAssertTrue(markerRun.color.getRed(&red, green: &green, blue: &blue, alpha: &alpha),
                      "marker 颜色应为可比较的 RGB 颜色")
        XCTAssertEqual(red, 0.2, accuracy: 0.001)
        XCTAssertEqual(green, 0.4, accuracy: 0.001)
        XCTAssertEqual(blue, 0.8, accuracy: 0.001)
        XCTAssertEqual(alpha, 1, accuracy: 0.001)
        let styledHeight = HMNativeTextMeasurer.measure(
            attributed: rendered, width: longBubble.textRectInBubble.width,
            lineSpacing: longBubble.textLineSpacing).height
        XCTAssertEqual(styledHeight, longBubble.textRectInBubble.height, accuracy: 0.01)
        XCTAssertLessThan(styledHeight, longBubble.bubbleSize.height)
        let unstyledHeight = HMNativeTextMeasurer.measure(
            attributed: rawText, width: longBubble.textRectInBubble.width, lineSpacing: 0).height
        XCTAssertGreaterThan(styledHeight, unstyledHeight + 20)
    }

    func testExpandedUserImageGridWrapsEveryThreeItemsInsideBubbleWidth() {
        let items = (0..<6).map { imageItem("user-expanded-\($0)", width: 400, height: 300) }
        let grid = HMNativeImageGridLayout.make(items: items, isUser: true, expanded: true, maxGridWidth: 252)
        XCTAssertEqual(grid.itemFrames.count, 6)
        for (idx, frame) in grid.itemFrames.enumerated() {
            XCTAssertEqual(frame.minX, CGFloat(idx % 3) * 86, accuracy: 0.01)
            XCTAssertEqual(frame.minY, CGFloat(idx / 3) * 86, accuracy: 0.01)
            XCTAssertLessThanOrEqual(frame.maxX, grid.size.width + 0.01)
        }
        XCTAssertEqual(grid.size.width, 252, accuracy: 0.01)
    }

    func testContentColumnIncludesGutterAndCentersReadableWidth() {
        // 旧 uikitColumn：padding(.horizontal, 16) + frame(maxWidth: 760) 居中。原生行把内容容器按绝对
        // frame 摆在 cell 内，因此 leading 必须同时含居中偏移与 16pt gutter；否则消息整体左移、右侧留空。
        let phone = HMNativeRowHeightCalculator.contentColumn(viewportWidth: 390)
        XCTAssertEqual(phone.leading, 16, accuracy: 0.001)
        XCTAssertEqual(phone.width, 358, accuracy: 0.001)
        let pad = HMNativeRowHeightCalculator.contentColumn(viewportWidth: 1024)
        XCTAssertEqual(pad.leading, (1024 - 760) / 2 + 16, accuracy: 0.001)
        XCTAssertEqual(pad.width, 760 - 32, accuracy: 0.001)
        // 小于 gutter 净宽的极端窄视口仍保证正宽度，且不会产生负 leading。
        let narrow = HMNativeRowHeightCalculator.contentColumn(viewportWidth: 20)
        XCTAssertGreaterThanOrEqual(narrow.leading, 0)
        XCTAssertGreaterThan(narrow.width, 0)
    }
}
