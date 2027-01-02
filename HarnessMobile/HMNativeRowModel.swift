import Foundation
import UIKit

// HMNativeRowModel.swift — 非泛型、cell 不持有 store 的时间线展示模型与 section 固定高度布局。
// 所有字段均为纯值/不可变布局对象；闭包与 store 引用一律不进模型，动作经 HMNativeRowAction 回调上行。
// 本文件只依赖 Foundation/CoreGraphics/UIKit，可直接编入 unhosted HarnessMobileTests。

// MARK: - 行标识与列表项

struct HMNativeRowID: Hashable, Sendable {
    let rawValue: String

    static func message(_ id: UUID) -> HMNativeRowID { HMNativeRowID(rawValue: "msg-\(id.uuidString)") }
    static let historyBar = HMNativeRowID(rawValue: "history-bar")
    static let emptyState = HMNativeRowID(rawValue: "empty-state")
    static let liveActivity = HMNativeRowID(rawValue: "live-activity")
    static let runningStatus = HMNativeRowID(rawValue: "running-status")
}

enum HMNativeRowRole: Equatable {
    case user
    case assistant
    case chrome
}

// MARK: - 动作回调（cell → 控制器，非泛型，cell 不知道 store）

enum HMNativeRowAction {
    case toggleTurnHeader(turn: Int)
    case toggleProcessGroup(groupID: String)
    case toggleReasoning(stepID: String, turn: Int?)
    case toggleTool(stepID: String, turn: Int?)
    case toggleRetry(retryID: String)
    case toggleActivityGroup(messageID: UUID)
    case toggleActivityStep(groupKey: String = "", stepID: String)
    case toggleImagesExpanded(messageID: UUID)
    case loadOlderSteps(messageID: UUID?)
    case loadStepDetail(stepID: String, turn: Int?, rowMessageID: UUID? = nil)
    case loadFullToolOutput(stepID: String, rowMessageID: UUID? = nil)
    case copyMessage(messageID: UUID)
    case openUsageDetail(totalTokens: Int, time: Date)
    case openImage(imageID: String, messageID: UUID?)
    case openCompactionSummary(title: String, text: String)
    case loadOlderHistory
    case retryLoadOlderHistory
}

// MARK: - 图片与网格

enum HMNativeImageState: Equatable {
    case ready
    case loading
    case unavailable
}

struct HMNativeImageItem: Equatable {
    let id: String
    var pixelWidth: Int?
    var pixelHeight: Int?
    var name: String?
    var mediaType: String?
    var bytes: Int?
    var state: HMNativeImageState

    /// 已知元数据宽高比；缺失时回退固定比例（4:3），保证字节到达前后外框高度绝不变。
    var aspectRatio: CGFloat {
        guard let w = pixelWidth, let h = pixelHeight, w > 0, h > 0 else { return 4.0 / 3.0 }
        return min(max(CGFloat(w) / CGFloat(h), 0.2), 5.0)
    }
}

struct HMNativeImageGridLayout {
    /// 普通图片项，严格满足 items.count == itemFrames.count 且 items[i] 对应 itemFrames[i]（view 可直接 zip）。
    let itemFrames: [CGRect]
    let items: [HMNativeImageItem]
    /// 折叠态第 3 格 "+N" 底图（若有 moreTileFrame 则对应底图，tap 手势应展开网格而非打开单图）。
    let moreTileItem: HMNativeImageItem?
    let moreTileFrame: CGRect?
    let moreCount: Int
    let collapseButtonFrame: CGRect?
    let isExpanded: Bool
    let size: CGSize

    init(itemFrames: [CGRect], items: [HMNativeImageItem], moreTileItem: HMNativeImageItem? = nil,
         moreTileFrame: CGRect? = nil, moreCount: Int = 0, collapseButtonFrame: CGRect? = nil,
         isExpanded: Bool = false, size: CGSize) {
        self.itemFrames = itemFrames
        self.items = Array(items.prefix(itemFrames.count))
        self.moreTileItem = moreTileItem
        self.moreTileFrame = moreTileFrame
        self.moreCount = moreCount
        self.collapseButtonFrame = collapseButtonFrame
        self.isExpanded = isExpanded
        self.size = size
    }

    /// 固定外框策略：单图按 aspectRatio 收敛到 maxW/maxH 内的外接框（未知比例用 4:3 固定框），
    /// 多图用固定缩略图格；图片解码完成只换 UIImage，绝不改 frames / size。
    static func make(items: [HMNativeImageItem],
                     isUser: Bool,
                     expanded: Bool,
                     maxGridWidth: CGFloat) -> HMNativeImageGridLayout {
        guard !items.isEmpty else {
            return HMNativeImageGridLayout(itemFrames: [], items: [], moreTileFrame: nil, moreCount: 0,
                                           collapseButtonFrame: nil, isExpanded: expanded, size: .zero)
        }
        let spacing: CGFloat = 6
        if items.count == 1 {
            let maxW: CGFloat = isUser ? 220 : 240
            let maxH: CGFloat = 320
            let ratio = items[0].aspectRatio
            var w = min(maxW, maxGridWidth)
            var h = w / ratio
            if h > maxH { h = maxH; w = h * ratio }
            let boxW = floor(w)
            let boxH = ceil(h)
            return HMNativeImageGridLayout(
                itemFrames: [CGRect(x: 0, y: 0, width: boxW, height: boxH)],
                items: [items[0]], moreTileFrame: nil, moreCount: 0, collapseButtonFrame: nil,
                isExpanded: expanded, size: CGSize(width: boxW, height: boxH))
        }
        if isUser && items.count == 2 {
            let side: CGFloat = 124
            let totalW = side * 2 + spacing
            return HMNativeImageGridLayout(
                itemFrames: [CGRect(x: 0, y: 0, width: side, height: side),
                             CGRect(x: side + spacing, y: 0, width: side, height: side)],
                items: items, moreTileFrame: nil, moreCount: 0, collapseButtonFrame: nil,
                isExpanded: expanded, size: CGSize(width: totalW, height: side))
        }
        let thumb: CGFloat = 80
        if isUser && !expanded {
            let frames = (0..<min(3, items.count)).map { idx in
                CGRect(x: CGFloat(idx) * (thumb + spacing), y: 0, width: thumb, height: thumb)
            }
            let moreFrame = items.count > 2 ? frames[2] : nil
            let count = max(0, items.count - 2)
            return HMNativeImageGridLayout(
                itemFrames: Array(frames.prefix(min(2, items.count))),
                items: Array(items.prefix(min(2, items.count))),
                moreTileItem: items.count > 2 ? items[2] : nil,
                moreTileFrame: moreFrame, moreCount: count, collapseButtonFrame: nil,
                isExpanded: false, size: CGSize(width: thumb * 3 + spacing * 2, height: thumb))
        }
        // 助手多图（ConversationRows.swift:447-453）：LazyVGrid 3 个 flexible 列、spacing 4、格子固定 80×80，
        // 网格占满内容列宽（格子对齐各列起点），与旧 SwiftUI 视觉/行高一致。
        if !isUser {
            let gridSpacing: CGFloat = 4
            let columns = 3
            let gridWidth = max(maxGridWidth, thumb * CGFloat(columns) + gridSpacing * 2)
            let columnWidth = (gridWidth - gridSpacing * 2) / CGFloat(columns)
            let rowCount = (items.count + columns - 1) / columns
            var frames: [CGRect] = []
            frames.reserveCapacity(items.count)
            for idx in items.indices {
                let row = idx / columns
                let column = idx % columns
                // LazyVGrid 的 flexible 列默认列内居中；80pt 图片在列宽里居中，不是贴列起点。
                let x = CGFloat(column) * (columnWidth + gridSpacing) + (columnWidth - thumb) / 2
                frames.append(CGRect(x: x,
                                     y: CGFloat(row) * (thumb + gridSpacing),
                                     width: thumb, height: thumb))
            }
            let height = CGFloat(rowCount) * thumb + CGFloat(max(0, rowCount - 1)) * gridSpacing
            return HMNativeImageGridLayout(
                itemFrames: frames, items: items, moreTileFrame: nil, moreCount: 0,
                collapseButtonFrame: nil, isExpanded: expanded,
                size: CGSize(width: gridWidth, height: height))
        }
        // 展开网格（用户展开或助手多图）：每行 3 列 80×80，间距 6。
        let gridRows = stride(from: 0, to: items.count, by: 3).map { Array($0..<min($0 + 3, items.count)) }
        var frames: [CGRect] = []
        for (rowIdx, row) in gridRows.enumerated() {
            for (col, _) in row.enumerated() {
                frames.append(CGRect(x: CGFloat(col) * (thumb + spacing),
                                     y: CGFloat(rowIdx) * (thumb + spacing),
                                     width: thumb, height: thumb))
            }
        }
        var bottom = CGFloat(gridRows.count) * thumb + CGFloat(max(0, gridRows.count - 1)) * spacing
        var collapseFrame: CGRect? = nil
        if isUser {
            collapseFrame = CGRect(x: 0, y: bottom + spacing, width: 64, height: 28)
            bottom += spacing + 28
        }
        return HMNativeImageGridLayout(
            itemFrames: frames, items: items, moreTileFrame: nil, moreCount: 0,
            collapseButtonFrame: collapseFrame, isExpanded: expanded,
            size: CGSize(width: max(thumb * 3 + spacing * 2, maxGridWidth > 0 ? min(maxGridWidth, thumb * 3 + spacing * 2) : 252),
                         height: bottom))
    }
}

// MARK: - 文本/详情子布局（工具详情、思考、活动组、系统行共用）

struct HMNativeTextLineBlock {
    /// 小节标题（如「输入」「输出」「失败原因」）；nil 表示无标题独立块。
    let title: String?
    let attributed: NSAttributedString
    /// 外层块在 body 容器中的 frame（已含卡片间距；size.height 由最后一个块 maxY 汇总）。
    let frame: CGRect
    let lineLimit: Int
    /// 标题在 frame 内的相对 rect（hasCardBackground=true 时已扣掉卡片 padding 10）。
    var titleFrame: CGRect = .zero
    /// 正文在 frame 内的相对 rect；view 用此精确宽度配置文本，保证与测量零偏差。
    var bodyFrame: CGRect = .zero
    /// true 时 view 在整个 frame 上画 fillSoft 圆角 10 背景卡。
    var hasCardBackground: Bool = false
    /// 非 nil 时标题用此富文本绘制（如 diff 的 path + 绿色 added + 红色 removed）。
    var titleAttributed: NSAttributedString? = nil
    /// true 时在 bodyFrame 下方 HMNativeRowHeightCalculator.fullOutputButtonBlockHeight 区域内画「全屏查看」按钮。
    var showsFullOutputButton: Bool = false
    /// true 时该块是 detailError 行（view 在右侧画「重新加载」按钮，点击发 .loadStepDetail）。
    var isDetailErrorRetry: Bool = false
}

struct HMNativeStepBodyLayout {
    /// 过程成员展开正文框（不含外层 VStack spacing 4；.toolSections 的底部 4pt padding 由计算器另加）。
    /// - loading：size 已含 spinner + 垂直 4pt*2 padding；
    /// - error：textBlocks/size 已含错误文本与重试按钮高度及内边距；
    /// - markdown：markdown.size 已按正文列宽（行宽-20组内边距-24成员缩进 = 行宽-44）测量；
    /// - toolSections：textBlocks 的 frame/titleFrame/bodyFrame 全部由 mapper 一次算死，view 只摆放。
    enum Kind { case none, loading, error, markdown, toolSections }
    let kind: Kind
    let markdown: HMNativeMarkdownDocumentLayout?
    let textBlocks: [HMNativeTextLineBlock]
    let size: CGSize

    static let none = HMNativeStepBodyLayout(kind: .none, markdown: nil, textBlocks: [], size: .zero)
}

// MARK: - 过程流 / 重试 / 通知模型

enum HMNativeToolPhase: Equatable {
    case preparing, running, success, error, stopped

    var isBusy: Bool { self == .preparing || self == .running }
}

struct HMNativeProcessMemberModel {
    enum Kind { case reasoning, tool, context }
    let id: String
    let kind: Kind
    let iconAsset: String
    let title: String
    let turn: Int?
    let phase: HMNativeToolPhase
    let isRunning: Bool
    let canExpand: Bool
    let expanded: Bool
    let accessibilityLabel: String
    let body: HMNativeStepBodyLayout
    /// 展开且正文/详情尚未加载且可加载详情且未在加载（映射 OfficialReasoningRow/ToolRow 的 requestDetailIfNeeded）。
    /// 桥接/协调层在展开动作或首次配置后对 expanded && needsDetailLoad 去重上行 .loadStepDetail。
    var needsDetailLoad: Bool = false
}

struct HMNativeProcessGroupModel {
    let id: String
    let iconAsset: String
    let headerTitle: String
    let running: Bool
    let showsHeader: Bool
    let bodyIsFlat: Bool
    let expanded: Bool
    let members: [HMNativeProcessMemberModel]
}

struct HMNativeRetryModel {
    let retryID: String
    let title: String
    let collapsedSuffix: String?
    let iconAsset: String
    let isRetrying: Bool
    let isFailed: Bool
    let expanded: Bool
    let needsLiveClock: Bool
    let nextRefreshAt: Date?
    let delayDetail: String?
    let failureDetail: String?
    let degradationNote: String?
}

enum HMNativeNoticeKind {
    case error, maxTokens, stopped, credential, quota
}

struct HMNativeNoticeModel {
    let id: String
    let kind: HMNativeNoticeKind
    let title: String?
    let detail: String?
    let code: String?
}

enum HMNativeFlowItemModel {
    case group(HMNativeProcessGroupModel)
    case retry(HMNativeRetryModel)
    case notice(HMNativeNoticeModel)
}

// MARK: - 活动组 / 页脚 / 系统行 / 历史栏模型

struct HMNativeActivityStepRowModel {
    let id: String
    let iconName: String
    let title: String
    let stateLabel: String?
    let summary: String?
    let isRunningThink: Bool
    let isInteractive: Bool
    let expanded: Bool
    let detailText: NSAttributedString?
    /// 展开且无正文、可加载、未在加载、无错误（对齐旧 ConversationActivityGroupView.toggleStep 的请求条件）。
    var needsDetailLoad: Bool = false
}

struct HMNativeActivityGroupModel {
    let id: String
    let headline: String
    let timingText: String?
    let summaryTintKind: HMNativeNoticeKind?
    let isSuccessTint: Bool
    let isInteractive: Bool
    let isExpanded: Bool
    let autoLiveLimitedNote: String?
    let showOlderControl: Bool
    let stepsLoadingMore: Bool
    let stepsLoadError: String?
    let stepsTruncated: Bool
    let remainingStepCount: Int
    let steps: [HMNativeActivityStepRowModel]
}

struct HMNativeFooterModel {
    let totalTokens: Int
    let time: Date
    let detailedUsage: Bool
    let showsCopy: Bool
    let copied: Bool
    let clockText: String
    let usageShortText: String
    /// 揭示未落定时只把 alpha 置 0，布局高度恒为 layoutHeight（MessageBubble.swift:113-126 语义）。
    let revealed: Bool
    /// false 表示 footer==nil 的 copyOnlyRow（不画时间与用量，避免伪造 Date()）。
    var hasTurnFooter: Bool = true

    static let layoutHeight: CGFloat = 28

    var showsUsagePill: Bool { hasTurnFooter && totalTokens > 0 && detailedUsage }

    /// 对齐 AssistantTurnFooter.swift:151 `footerRowWidth > 480`（footer 宽即行内容列宽）。
    func showsUsageLabel(footerWidth: CGFloat) -> Bool {
        showsUsagePill && footerWidth > 480
    }
}

struct HMNativeMetadataModel {
    let lineText: String
}

struct HMNativeUnsupportedItemModel {
    let typeName: String
    let text: String?
}

struct HMNativeSystemModel {
    let rowID: String
    let iconName: String
    let title: String
    let summaryLine: String?
    let previewText: String?
    let detail: String?
    let errorText: String?
    let badgeText: String?
    let badgeStatusText: String?
    let tintKind: Int
    let isCompaction: Bool
    let isRunning: Bool
    let isError: Bool
}

struct HMNativeTurnHeaderModel {
    let turn: Int
    let title: String
    let canCollapse: Bool
    let expanded: Bool
    let isFailed: Bool
    let isStopped: Bool
}

struct HMNativeOlderStepsModel {
    let hasMore: Bool
    let loading: Bool
    let errorText: String?
}

struct HMNativeHistoryBarModel {
    enum Mode { case loading, hidden, transparentPlaceholder, armed, button, end, error }
    let mode: Mode
    let errorMessage: String?
    let showsManualLoad: Bool
}

struct HMNativeRunningStatusModel {
    let startedAt: Date?
    let active: Bool
    let showsDivider: Bool
    let scale: CGFloat
    /// 运行图案原始标识（"whale" / "symbol:<name>" / "custom"）；字符串保持本模型不依赖测试闭包外的类型。
    var glyphRawValue: String = "whale"
    var customImage: UIImage? = nil
}

// MARK: - 用户气泡确定性布局（工厂一次算死，测量与放置共用）

struct HMNativeUserBubbleLayout {
    let text: NSAttributedString?
    let textLineSpacing: CGFloat
    let textRectInBubble: CGRect
    let images: HMNativeImageGridLayout?
    let imagesOriginInBubble: CGPoint
    let bubbleSize: CGSize
    let cornerRadii: (topLeading: CGFloat, bottomLeading: CGFloat, bottomTrailing: CGFloat, topTrailing: CGFloat) = (18, 18, 6, 18)

    static func make(text: NSAttributedString?,
                     lineSpacing: CGFloat,
                     images: HMNativeImageGridLayout?,
                     maxBubbleWidth: CGFloat) -> HMNativeUserBubbleLayout {
        let hasImages = images != nil && (images?.size.height ?? 0) > 0
        let effectiveImages = hasImages ? images : nil
        let hInset: CGFloat = hasImages ? 20 : 14
        let padV: CGFloat = hasImages ? 8 : 10
        let maxTextW = max(1, floor(maxBubbleWidth - hInset - (hasImages ? 20 : 14)))
        var measuredText = CGSize.zero
        if let text, text.length > 0 {
            measuredText = HMNativeTextMeasurer.measure(attributed: text, width: maxTextW, lineSpacing: lineSpacing)
        }
        let textW = measuredText.height > 0 ? max(1, measuredText.width) : 0
        let hasText = textW > 0
        let imageH = effectiveImages?.size.height ?? 0
        let textY = hasImages ? (12 + imageH + padV) : padV
        let bubbleH: CGFloat
        if hasText {
            bubbleH = ceil(textY + measuredText.height + padV + (hasImages ? 6 : 0))
        } else if hasImages {
            bubbleH = ceil(12 + imageH + 6)
        } else {
            bubbleH = 0
        }
        let textRight = hasText ? hInset + textW + 14 : 0
        let imageRight = hasImages ? 24 + (effectiveImages?.size.width ?? 0) : 0
        let bubbleW = min(maxBubbleWidth, ceil(max(textRight, imageRight)))
        return HMNativeUserBubbleLayout(
            text: hasText ? text : nil, textLineSpacing: lineSpacing,
            textRectInBubble: CGRect(x: hInset, y: hasText ? textY : 0,
                                     width: textW, height: measuredText.height),
            images: effectiveImages, imagesOriginInBubble: CGPoint(x: 12, y: 12),
            bubbleSize: CGSize(width: bubbleW, height: max(0, bubbleH)))
    }

    /// 气泡在行内容列（宽 contentWidth）中的右对齐 frame（对齐 HMUserBubbleLayout trailing 放置）。
    func bubbleFrame(inContentWidth contentWidth: CGFloat) -> CGRect {
        let w = min(contentWidth, bubbleSize.width)
        return CGRect(x: max(0, floor(contentWidth - w)), y: 0, width: w, height: bubbleSize.height)
    }
}

// MARK: - 活动组共享布局计划（高度计算器与原生 view 同源，所有 frame 相对 section 原点）

struct HMNativeActivityStepLayoutFrames {
    let headerFrame: CGRect
    let dividerAboveFrame: CGRect?
    let iconFrame: CGRect
    let titleTextFrame: CGRect
    let summaryTextFrame: CGRect?
    let chevronFrame: CGRect?
    let detailCardFrame: CGRect?
    let detailTextFrame: CGRect?
}

struct HMNativeActivityGroupLayoutPlan {
    let summaryDotFrame: CGRect
    let summaryTextFrame: CGRect
    let summaryChevronFrame: CGRect?
    let dividerFrame: CGRect?
    let olderErrorFrame: CGRect?
    let olderActionFrame: CGRect?
    let listCardFrame: CGRect?
    let stepFrames: [HMNativeActivityStepLayoutFrames]
    let noteFrame: CGRect?
    let size: CGSize

    static func build(model: HMNativeActivityGroupModel, width: CGFloat) -> HMNativeActivityGroupLayoutPlan {
        let w = max(1, floor(width))
        let summaryFont = UIFont.systemFont(ofSize: 12.5, weight: .medium)
        let summaryTitleH = ceil(summaryFont.lineHeight)
        let summaryH = ceil(max(6, summaryFont.lineHeight)) + 16
        let summaryDot = CGRect(x: 4, y: (summaryH - 6) / 2, width: 6, height: 6)
        let summaryChevron: CGRect? = model.isInteractive
            ? CGRect(x: max(0, w - 4 - 10), y: (summaryH - 12) / 2, width: 10, height: 12) : nil
        let summaryTextW = max(1, w - 14 - (model.isInteractive ? 22 : 10))
        let summaryText = CGRect(x: 14, y: (summaryH - summaryTitleH) / 2, width: summaryTextW, height: summaryTitleH)

        guard model.isExpanded else {
            return HMNativeActivityGroupLayoutPlan(
                summaryDotFrame: summaryDot, summaryTextFrame: summaryText, summaryChevronFrame: summaryChevron,
                dividerFrame: nil, olderErrorFrame: nil, olderActionFrame: nil,
                listCardFrame: nil, stepFrames: [], noteFrame: nil,
                size: CGSize(width: w, height: summaryH))
        }

        let dividerRect = CGRect(x: 0, y: summaryH, width: w, height: 0.5)
        let contentX: CGFloat = 8
        let contentW = max(1, w - 16)
        var cursorY = summaryH + 0.5 + 8 // expandedContent 顶 padding 8
        var hasPreviousChild = false

        func advanceChild() {
            if hasPreviousChild { cursorY += 8 } // expandedContent VStack spacing = 8
            hasPreviousChild = true
        }

        // 按顺序摆放三类 child（older / steps list / note），每个 child 内部 frame 与高度同式。
        var olderErrorFrame: CGRect? = nil
        var olderActionFrame: CGRect? = nil
        if model.showOlderControl {
            var innerY = cursorY
            var blockH: CGFloat = 0
            var errH: CGFloat = 0
            if let error = model.stepsLoadError, !error.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let attr = NSAttributedString(string: error, attributes: [.font: UIFont.systemFont(ofSize: 11.5)])
                errH = HMNativeTextMeasurer.measure(attributed: attr, width: contentW, lineSpacing: 0).height
                blockH += errH
            }
            var actionH: CGFloat = 0
            if model.stepsLoadingMore || model.stepsTruncated {
                actionH = model.stepsLoadingMore ? HMNativeRowHeightCalculator.spinnerHeight : 34
                if errH > 0 { blockH += 4 }
                blockH += actionH
            }
            if blockH > 0 {
                advanceChild()
                innerY = cursorY
                if errH > 0 {
                    olderErrorFrame = CGRect(x: contentX, y: innerY, width: contentW, height: errH)
                    innerY += errH + (actionH > 0 ? 4 : 0)
                }
                if actionH > 0 {
                    olderActionFrame = CGRect(x: contentX, y: innerY, width: contentW, height: actionH)
                }
                cursorY += blockH
            }
        }

        var listCardFrame: CGRect? = nil
        var stepFrames: [HMNativeActivityStepLayoutFrames] = []
        if !model.steps.isEmpty {
            advanceChild()
            let listTopY = cursorY
            var listY = listTopY
            let titleFont = UIFont.systemFont(ofSize: 12.5, weight: .semibold)
            let titleLineH = ceil(titleFont.lineHeight)
            let textColX: CGFloat = contentX + 4 + 16 + 8 // = 36
            let textColW = max(1, w - 48)                 // 右 inset = 8 + 4 = 12
            let cardW = contentW
            let cardX = contentX

            for (idx, step) in model.steps.enumerated() {
                var dividerAbove: CGRect? = nil
                if idx > 0 {
                    dividerAbove = CGRect(x: cardX + 28, y: listY, width: max(0, cardW - 28), height: 0.5)
                    listY += 0.5
                }
                var summaryHForRow: CGFloat = 0
                var summaryFrame: CGRect? = nil
                let showSummaryText = step.summary != nil && !(step.summary?.isEmpty ?? true)
                if showSummaryText || step.isRunningThink {
                    let text = showSummaryText ? (step.summary ?? "") : "正在分析…"
                    let attr = NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 11.5)])
                    summaryHForRow = HMNativeTextMeasurer.measure(
                        attributed: attr, width: textColW, lineSpacing: 0, maxLines: 2).height
                }
                let stepColH = titleLineH + (summaryHForRow > 0 ? 4 + summaryHForRow : 0)
                let headerH = max(17, stepColH) + 16
                let headerY = listY
                let titleY = headerY + 8
                if summaryHForRow > 0 {
                    summaryFrame = CGRect(x: textColX, y: titleY + titleLineH + 4, width: textColW, height: summaryHForRow)
                }
                listY += headerH

                var detailCard: CGRect? = nil
                var detailTextFrame: CGRect? = nil
                if step.expanded, let detail = step.detailText {
                    let detailW = max(1, w - 68)
                    let detailH = HMNativeTextMeasurer.measure(
                        attributed: detail, width: detailW, lineSpacing: 0, maxLines: 12).height
                    let detailY = listY
                    detailCard = CGRect(x: contentX + 8, y: detailY, width: max(1, w - 32), height: detailH + 36)
                    detailTextFrame = CGRect(x: contentX + 26, y: detailY + 18, width: detailW, height: detailH)
                    listY += detailH + 44
                }

                stepFrames.append(HMNativeActivityStepLayoutFrames(
                    headerFrame: CGRect(x: cardX, y: headerY, width: cardW, height: headerH),
                    dividerAboveFrame: dividerAbove,
                    iconFrame: CGRect(x: contentX + 4, y: headerY + 9, width: 16, height: 16),
                    titleTextFrame: CGRect(x: textColX, y: titleY, width: textColW, height: titleLineH),
                    summaryTextFrame: summaryFrame,
                    chevronFrame: step.isInteractive
                        ? CGRect(x: cardX + cardW - 4 - 12, y: headerY + 8, width: 12, height: 12) : nil,
                    detailCardFrame: detailCard, detailTextFrame: detailTextFrame))
            }
            listCardFrame = CGRect(x: cardX, y: listTopY, width: cardW, height: listY - listTopY)
            cursorY = listY
        }

        var noteFrame: CGRect? = nil
        if let note = model.autoLiveLimitedNote {
            let attr = NSAttributedString(string: note, attributes: [.font: UIFont.systemFont(ofSize: 11)])
            let noteH = HMNativeTextMeasurer.measure(attributed: attr, width: contentW, lineSpacing: 0).height
            advanceChild()
            noteFrame = CGRect(x: contentX, y: cursorY, width: contentW, height: noteH)
            cursorY += noteH
        }

        let totalH = ceil(cursorY + 8) // expandedContent 底 padding 8
        return HMNativeActivityGroupLayoutPlan(
            summaryDotFrame: summaryDot, summaryTextFrame: summaryText, summaryChevronFrame: summaryChevron,
            dividerFrame: dividerRect, olderErrorFrame: olderErrorFrame, olderActionFrame: olderActionFrame,
            listCardFrame: listCardFrame, stepFrames: stepFrames, noteFrame: noteFrame,
            size: CGSize(width: w, height: totalH))
    }
}

// MARK: - 行内 Section（顺序即行内垂直栈顺序；间距规则集中在 HeightCalculator）

struct HMNativeRowSection {
    enum Payload {
        case turnHeader(HMNativeTurnHeaderModel)
        case olderSteps(HMNativeOlderStepsModel)
        case flowItem(HMNativeFlowItemModel)
        case userBubble(HMNativeUserBubbleLayout)
        case markdown(HMNativeMarkdownDocumentLayout, isStreaming: Bool)
        case images(HMNativeImageGridLayout, isUser: Bool)
        case unsupported([HMNativeUnsupportedItemModel])
        case activityGroup(HMNativeActivityGroupModel)
        case footer(HMNativeFooterModel)
        case metadata(HMNativeMetadataModel)
        case system(HMNativeSystemModel)
        case historyBar(HMNativeHistoryBarModel)
        case runningStatus(HMNativeRunningStatusModel)
    }

    let id: String
    let payload: Payload
}

struct HMNativeRowModel {
    let id: HMNativeRowID
    /// 每个新模型只解析一次；历史/滚动热路径不再对每次查询复制并解析 UUID 字符串。
    let messageUUID: UUID?
    let role: HMNativeRowRole
    let topGap: CGFloat
    /// 视觉内容相对顶部的额外偏移（如运行状态旧 `.offset(y: -4)`，不改行高）。
    let contentVisualOffsetY: CGFloat
    let sections: [HMNativeRowSection]
    /// 空态行铺满可用视口高（boundsH - insetTop - insetBottom）。
    let emptyStateViewportHeight: CGFloat

    init(id: HMNativeRowID,
         role: HMNativeRowRole,
         topGap: CGFloat,
         contentVisualOffsetY: CGFloat = 0,
         sections: [HMNativeRowSection],
         emptyStateViewportHeight: CGFloat = 0) {
        self.id = id
        self.messageUUID = id.rawValue.hasPrefix("msg-") ? UUID(uuidString: String(id.rawValue.dropFirst(4))) : nil
        self.role = role
        self.topGap = topGap
        self.contentVisualOffsetY = contentVisualOffsetY
        self.sections = sections
        self.emptyStateViewportHeight = emptyStateViewportHeight
    }
}

// MARK: - 行布局结果与固定高度计算器

struct HMNativeSectionFrame {
    let sectionID: String
    let payload: HMNativeRowSection.Payload
    let frame: CGRect
}

final class HMNativeRowLayout {
    let model: HMNativeRowModel
    let contentWidth: CGFloat
    let sectionFrames: [HMNativeSectionFrame]
    let contentHeight: CGFloat
    /// 含 topGap 的总行高（与当前 HMChatCellRootView 含 topGap 自报告口径一致）。
    let rowHeight: CGFloat
    /// 列表可视宽（cell.contentView 宽）；contentLeadingX 为居中列在 cell 内的左缘 x（iPhone 通常 0，iPad 居中留白）。
    let viewportWidth: CGFloat
    let contentLeadingX: CGFloat
    /// 本次测量使用的 chatFontScale（与 factory configure 的 view.fontScale 必须一致）。
    let fontScale: CGFloat
    /// 只在显示布局缩短时持有原始布局。投影永远从原件取 frame，不串联旧投影、不累积取整误差。
    private let fullLayout: HMNativeRowLayout?
    var isRevealProjection: Bool { fullLayout != nil }

    /// 唯一摆放约定：cell 在自身 contentView（已反翻转）中放内容容器，容器 frame = contentFrameInCell；
    /// 容器内各 section 子视图按 `sectionFrames[i].frame`（x=0，相对 y）直接赋 frame，不再另加 gutter/leading。
    var contentFrameInCell: CGRect {
        CGRect(x: contentLeadingX,
               y: model.topGap + model.contentVisualOffsetY,
               width: contentWidth,
               height: contentHeight)
    }

    init(model: HMNativeRowModel, contentWidth: CGFloat, sectionFrames: [HMNativeSectionFrame],
         contentHeight: CGFloat, rowHeight: CGFloat,
         viewportWidth: CGFloat = 0, contentLeadingX: CGFloat = 0, fontScale: CGFloat = 1,
         fullLayout: HMNativeRowLayout? = nil) {
        self.model = model
        self.contentWidth = contentWidth
        self.sectionFrames = sectionFrames
        self.contentHeight = contentHeight
        self.rowHeight = rowHeight
        self.viewportWidth = viewportWidth
        self.contentLeadingX = contentLeadingX
        self.fontScale = fontScale
        self.fullLayout = fullLayout
    }

    /// 新 chunk 的单元或字符尚不在旧文档时，旧文档的 clamp 会伪装成“同高”，不能据此提前回放。
    func containsRevealUnits(_ state: [String: Int]?) -> Bool {
        guard let state, !state.isEmpty else { return true }
        for section in sectionFrames {
            guard case .markdown(let doc, _) = section.payload else { continue }
            return state.allSatisfy { id, count in
                guard let unit = doc.revealUnitByID[id] else { return false }
                return count <= unit.charCount
            }
        }
        return false
    }

    /// 同显示高度不新建 layout、返回 nil；跨行才从 fullLayout 原件投影，不串联旧投影，不按高度键缓存显示布局。
    /// 每行只有一个顶层正文，过程组内的 markdown 不参与。nil（落定/历史）恢复原件。
    func revealHeightChange(for state: [String: Int]?) -> (index: Int, height: CGFloat)? {
        guard state != nil || fullLayout != nil else { return nil }
        for (index, section) in sectionFrames.enumerated() {
            guard case .markdown(let doc, _) = section.payload else { continue }
            let height = ceil(doc.revealedPrefixHeight(for: state))
            if height == section.frame.height { return nil }
            return (index, height)
        }
        return nil
    }

    /// 文档内部始终用全文排版；只改变正文容器的可见高度和后续各节的 y，保留 gap/过程组/页脚。
    func projectingReveal(_ state: [String: Int]?) -> HMNativeRowLayout {
        guard let change = revealHeightChange(for: state) else { return self }
        let full = fullLayout ?? self
        let body = full.sectionFrames[change.index]
        let hidden = body.frame.height - change.height
        guard hidden > 0 else { return full }
        var frames = full.sectionFrames
        for index in change.index..<frames.count {
            let section = frames[index]
            var rect = section.frame
            if index == change.index { rect.size.height = change.height }
            else { rect.origin.y -= hidden }
            frames[index] = HMNativeSectionFrame(sectionID: section.sectionID, payload: section.payload, frame: rect)
        }
        return HMNativeRowLayout(model: model, contentWidth: contentWidth, sectionFrames: frames,
                                 contentHeight: full.contentHeight - hidden, rowHeight: full.rowHeight - hidden,
                                 viewportWidth: viewportWidth, contentLeadingX: contentLeadingX,
                                 fontScale: fontScale, fullLayout: full)
    }
}

enum HMNativeRowHeightCalculator {
    static let contentGutter: CGFloat = 16
    static let readableWidth: CGFloat = 760
    static let sectionSpacing: CGFloat = 8 // HMChatMetrics.clustered
    /// 「全屏查看」按钮块占位（bodyFrame 下方 4pt 间距 + 18pt 文本框），mapper 与 view 共用同一常量。
    static let fullOutputButtonBlockHeight: CGFloat = 22
    /// 小 spinner 占位高度（loading 卡内文本/ spinner 行高）。
    static let spinnerHeight: CGFloat = 20

    /// 对齐 uikitColumn（ChatView+UIKitTimeline.swift:496-501）：
    /// 先取 min(viewportWidth, 760) 的居中外列，再在两侧各留 16pt gutter（contentLeadingX 必须含这 16pt；
    /// cell/内容容器按绝对 frame 摆放，没有外层 frame(maxWidth: .infinity) 再补居中）。
    static func contentColumn(viewportWidth: CGFloat) -> (leading: CGFloat, width: CGFloat) {
        let columnOuter = min(max(0, viewportWidth), readableWidth)
        let centeredOuterLeading = max(0, (viewportWidth - columnOuter) / 2)
        return (centeredOuterLeading + contentGutter, max(1, columnOuter - contentGutter * 2))
    }

    static func layout(model: HMNativeRowModel, viewportWidth: CGFloat,
                       fontScale: CGFloat = 1) -> HMNativeRowLayout {
        let col = contentColumn(viewportWidth: viewportWidth)
        let width = col.width
        if model.emptyStateViewportHeight > 0.5 {
            return HMNativeRowLayout(model: model, contentWidth: width, sectionFrames: [],
                                     contentHeight: model.emptyStateViewportHeight,
                                     rowHeight: model.emptyStateViewportHeight + model.topGap,
                                     viewportWidth: viewportWidth, contentLeadingX: col.leading,
                                     fontScale: fontScale)
        }
        var frames: [HMNativeSectionFrame] = []
        var y: CGFloat = 0
        for (index, section) in model.sections.enumerated() {
            if index > 0 { y += sectionSpacing(for: section.payload) }
            let size = height(for: section.payload, width: width, scale: fontScale)
            frames.append(HMNativeSectionFrame(sectionID: section.id, payload: section.payload,
                                               frame: CGRect(x: 0, y: y, width: size.width, height: size.height)))
            y += size.height
        }
        return HMNativeRowLayout(model: model, contentWidth: width, sectionFrames: frames,
                                 contentHeight: ceil(y), rowHeight: ceil(model.topGap + y),
                                 viewportWidth: viewportWidth, contentLeadingX: col.leading,
                                 fontScale: fontScale)
    }

    /// 组间距：Markdown 文档内部由自身控制（段距 16 / 列表行距 8）；组内 flow 子块在 OfficialProcessGroup 内部用 8/4，
    /// 外层 VStack（officialTimelineMessageItem / MessageBubble / ConversationMessageRowView）统一 clustered(8)。
    private static func sectionSpacing(for payload: HMNativeRowSection.Payload) -> CGFloat {
        _ = payload
        return HMNativeRowHeightCalculator.sectionSpacing
    }

    static func height(for payload: HMNativeRowSection.Payload, width: CGFloat,
                       scale: CGFloat = 1) -> CGSize {
        switch payload {
        case .turnHeader(_):
            return CGSize(width: width, height: 32)

        case .olderSteps(let model):
            var h: CGFloat = 0
            if let error = model.errorText, !error.isEmpty {
                let attr = NSAttributedString(string: error, attributes: [
                    .font: UIFont.systemFont(ofSize: 12.5 * scale), .foregroundColor: HMNativePalette.danger
                ])
                h += HMNativeTextMeasurer.measure(attributed: attr, width: width, lineSpacing: 0).height
            }
            if model.hasMore || model.errorText != nil || model.loading {
                if h > 0 { h += 4 }
                h += 36
            }
            return CGSize(width: width, height: ceil(h))

        case .flowItem(let item):
            return flowItemSize(item, width: width, scale: scale)

        case .userBubble(let bubble):
            // 与 ConversationRows.swift:175-200 对齐：bubble 右对齐贴在 contentWidth 末端。
            return CGSize(width: width, height: bubble.bubbleSize.height)

        case .markdown(let doc, _):
            return doc.size

        case .images(let grid, _):
            return grid.size

        case .unsupported(let items):
            var h: CGFloat = 0
            for (index, item) in items.enumerated() {
                if index > 0 { h += 4 }
                var inner: CGFloat = 0
                let title = NSAttributedString(string: "未支持的内容块 · \(item.typeName)", attributes: [.font: UIFont.systemFont(ofSize: 11.5, weight: .semibold)])
                inner += HMNativeTextMeasurer.measure(attributed: title, width: max(1, width - 20), lineSpacing: 0).height
                if let text = item.text, !text.isEmpty {
                    inner += 4
                    let attr = NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 11.5)])
                    inner += cappedTextHeight(attr, width: max(1, width - 20), lineSpacing: 0, maxLines: 3)
                }
                h += inner + 12
            }
            return CGSize(width: width, height: ceil(h))

        case .activityGroup(let group):
            return activityGroupSize(group, width: width)

        case .footer(_):
            return CGSize(width: width, height: HMNativeFooterModel.layoutHeight)

        case .metadata(let model):
            let attr = NSAttributedString(string: model.lineText, attributes: [.font: UIFont.systemFont(ofSize: 11.5)])
            return CGSize(width: width, height: cappedTextHeight(attr, width: width, lineSpacing: 0, maxLines: 2))

        case .system(let model):
            return systemSize(model, width: width)

        case .historyBar(let bar):
            switch bar.mode {
            // loading 与其它非错误态同高（32）：加载状态切换若改变 historyBar 行高，历史页到达时
            // 存活行高度变化会迫使整表 reloadData，破坏拖动中纯插入/连续加载的无缝感。
            case .loading, .hidden, .transparentPlaceholder, .armed, .button, .end:
                return CGSize(width: width, height: 32)
            case .error:
                let msg = bar.errorMessage ?? ""
                let attr = NSAttributedString(string: msg, attributes: [.font: UIFont.systemFont(ofSize: 11.5)])
                let msgH = HMNativeTextMeasurer.measure(attributed: attr, width: max(1, width - 24), lineSpacing: 2).height
                let innerH = 16 + 6 + msgH + 6 + 32
                return CGSize(width: width, height: ceil(innerH + 12))
            }

        case .runningStatus(let model):
            _ = model
            return CGSize(width: width, height: 32)
        }
    }

    static func cappedTextHeight(_ attributed: NSAttributedString, width: CGFloat,
                                 lineSpacing: CGFloat, maxLines: Int) -> CGFloat {
        HMNativeTextMeasurer.measure(attributed: attributed, width: width,
                                     lineSpacing: lineSpacing, maxLines: maxLines).height
    }

    private static func flowItemSize(_ item: HMNativeFlowItemModel, width: CGFloat,
                                     scale: CGFloat) -> CGSize {
        switch item {
        case .group(let group):
            var h: CGFloat = group.showsHeader ? 36 : 0
            let bodyVisible = group.bodyIsFlat || (group.showsHeader && group.expanded)
            if bodyVisible {
                if group.showsHeader { h += 8 }
                var contentH: CGFloat = 0
                for (idx, member) in group.members.enumerated() {
                    if idx > 0 { contentH += 2 }
                    let memberBody = member.expanded ? member.body : HMNativeStepBodyLayout.none
                    contentH += 36 + memberBodyExtra(memberBody)
                }
                let maxInner = CGFloat(340) - 16
                let clampedInner = group.showsHeader && group.members.count > 8
                    ? min(contentH, maxInner) : contentH
                h += clampedInner + 16
            }
            return CGSize(width: width, height: ceil(h))

        case .retry(let retry):
            var h: CGFloat = 36
            if retry.expanded {
                var inner: CGFloat = 0
                for text in [retry.delayDetail, retry.failureDetail].compactMap({ $0 }) where !text.isEmpty {
                    if inner > 0 { inner += 4 }
                    let attr = NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 13 * scale)])
                    inner += HMNativeTextMeasurer.measure(attributed: attr, width: max(1, width - 24), lineSpacing: 0).height
                }
                if let note = retry.degradationNote, !note.isEmpty {
                    if inner > 0 { inner += 4 }
                    let attr = NSAttributedString(string: note, attributes: [.font: UIFont.systemFont(ofSize: 12 * scale)])
                    inner += HMNativeTextMeasurer.measure(attributed: attr, width: max(1, width - 24), lineSpacing: 0).height
                }
                h += 6 + inner + 4
            }
            return CGSize(width: width, height: ceil(h))

        case .notice(let notice):
            var inner: CGFloat = 0
            if let title = notice.title, !title.isEmpty {
                let attr = NSAttributedString(string: title, attributes: [.font: UIFont.systemFont(ofSize: 13.5 * scale, weight: .medium)])
                inner += HMNativeTextMeasurer.measure(attributed: attr, width: max(1, width - 16), lineSpacing: 0).height
            }
            if let detail = notice.detail, !detail.isEmpty {
                if inner > 0 { inner += 4 }
                let attr = NSAttributedString(string: detail, attributes: [.font: UIFont.systemFont(ofSize: 13 * scale)])
                inner += HMNativeTextMeasurer.measure(attributed: attr, width: max(1, width - 16), lineSpacing: 0).height
            }
            if let code = notice.code, !code.isEmpty, code != "INTERRUPTED" {
                if inner > 0 { inner += 4 }
                let attr = NSAttributedString(string: code, attributes: [.font: UIFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)])
                inner += HMNativeTextMeasurer.measure(attributed: attr, width: max(1, width - 16), lineSpacing: 0).height
            }
            return CGSize(width: width, height: ceil(max(8, inner) + 8))
        }
    }

    private static func memberBodyExtra(_ body: HMNativeStepBodyLayout) -> CGFloat {
        switch body.kind {
        case .none:
            return 0
        case .loading, .error:
            return 4 + body.size.height
        case .markdown:
            return 4 + (body.markdown?.size.height ?? 0)
        case .toolSections:
            return 4 + body.size.height + 4
        }
    }

    private static func activityGroupSize(_ group: HMNativeActivityGroupModel, width: CGFloat) -> CGSize {
        HMNativeActivityGroupLayoutPlan.build(model: group, width: width).size
    }

    private static func systemSize(_ model: HMNativeSystemModel, width: CGFloat) -> CGSize {
        if model.isCompaction {
            return CGSize(width: width, height: model.previewText != nil ? 44 : 32)
        }
        let textW = max(1, width - 20 - 8 - 24)
        var textH: CGFloat = 20
        if let detail = model.detail, !detail.isEmpty {
            let attr = NSAttributedString(string: detail, attributes: [.font: UIFont.systemFont(ofSize: 12.5)])
            textH += 4 + HMNativeTextMeasurer.measure(attributed: attr, width: textW, lineSpacing: 2).height
        }
        if let error = model.errorText, !error.isEmpty {
            let attr = NSAttributedString(string: error, attributes: [.font: UIFont.systemFont(ofSize: 12)])
            textH += 4 + HMNativeTextMeasurer.measure(attributed: attr, width: textW, lineSpacing: 0).height
        }
        return CGSize(width: width, height: ceil(max(20, textH) + 16))
    }
}
