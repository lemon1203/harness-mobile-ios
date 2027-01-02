import Foundation
import ImageIO
import UIKit

// HMNativeTimelineModelMapper.swift — 非泛型时间线行映射主入口（不引用 Store 泛型、不 import SwiftUI）。
// 逐项对齐 ChatTimelineRowView.swift / ConversationRows.swift / MessageBubble.swift / AssistantTurnFooter.swift /
// OfficialProcessViews.swift 的装配顺序、显隐条件、文案与 lineLimit。
// 用法（桥接层）：
//   let model = HMNativeTimelineModelMapper.rowModel(for: input, environment: env, disclosure: snap)
//   let layout = HMNativeRowHeightCalculator.layout(model: model, viewportWidth: env.viewportWidth)

// MARK: - 展开态快照（纯值，脱离 ObservableObject 供任意队列/测试使用）

struct HMNativeExpansionSnapshot: Equatable {
    var flags: [String: Bool]
    var choices: [String: Bool]
    var turnChoices: [String: Bool]
    /// 非官方活动组内单个 step 展开态（key = "\(groupOrRowKey)#\(stepID)"），对应旧视图内部 expandedStepIDs。
    var activityStepExpanded: [String: Bool]

    init(flags: [String: Bool] = [:],
         choices: [String: Bool] = [:],
         turnChoices: [String: Bool] = [:],
         activityStepExpanded: [String: Bool] = [:]) {
        self.flags = flags
        self.choices = choices
        self.turnChoices = turnChoices
        self.activityStepExpanded = activityStepExpanded
    }

    @MainActor
    init(disclosure: HMChatRowDisclosureStore,
         officialTurnChoices: [String: Bool]? = nil,
         activityStepExpanded: [String: Bool] = [:]) {
        self.flags = disclosure.flags
        self.choices = disclosure.choices
        self.turnChoices = officialTurnChoices ?? disclosure.turnChoices
        self.activityStepExpanded = activityStepExpanded
    }

    func flag(_ key: String, defaultValue: Bool = false) -> Bool { flags[key] ?? defaultValue }

    func activityStepIsExpanded(groupKey: String, stepID: String) -> Bool {
        activityStepExpanded["\(groupKey)#\(stepID)"] ?? false
    }
}

// MARK: - 行映射环境（settings + store 派生的非泛型快照，由桥接在主线程组装）

struct HMNativeRowEnvironment {
    var sessionKey: String
    var backend: ActivityDisplayBackend
    var fontScale: CGFloat
    var showsWorkProcess: Bool
    var presentationPolicy: OfficialPresentationPolicy
    var activityExpansionMode: ActivityExpansion
    var allowsActivityExpansion: Bool
    var usageDetail: UsageDetail
    var waitingApproval: Bool
    var isSending: Bool
    var turnStartedAt: Date?
    var dayStart: Date
    var copiedMessageID: UUID?
    var officialTurnChoices: [String: Bool]
    var lastMessageID: UUID?
    var lastAssistantID: UUID?
    var viewportWidth: CGFloat
    var pullArmed: Bool
    var isLoadingOlderHistory: Bool
    var hasMoreHistory: Bool
    var olderHistoryError: String?
    var isReady: Bool
    var usesExplicitOlderHistoryLoading: Bool
    var hasMessages: Bool

    /// 首个 delta flush 前，最近的助手可能仍是上一次已落盘的历史消息。只为未落盘的助手尾条建盒；
    /// 已跟踪的消息拿到 seq 后仍由同一盒子排水。行缓存、普通正文和富行共用同一个判定。
    func isStreamingAssistant(_ message: ChatMessage) -> Bool {
        isSending && message.role == .assistant && message.sourceSeq == nil
            && message.id == lastAssistantID && message.id == lastMessageID
    }

    init(sessionKey: String,
         backend: ActivityDisplayBackend = .local,
         fontScale: CGFloat = 1,
         showsWorkProcess: Bool = true,
         presentationPolicy: OfficialPresentationPolicy = OfficialWorkStepsMode.standard.policy(),
         activityExpansionMode: ActivityExpansion = .collapsed,
         allowsActivityExpansion: Bool = true,
         usageDetail: UsageDetail = .concise,
         waitingApproval: Bool = false,
         isSending: Bool = false,
         turnStartedAt: Date? = nil,
         dayStart: Date = Calendar.current.startOfDay(for: Date()),
         copiedMessageID: UUID? = nil,
         officialTurnChoices: [String: Bool] = [:],
         lastMessageID: UUID? = nil,
         lastAssistantID: UUID? = nil,
         viewportWidth: CGFloat = 390,
         pullArmed: Bool = false,
         isLoadingOlderHistory: Bool = false,
         hasMoreHistory: Bool = false,
         olderHistoryError: String? = nil,
         isReady: Bool = true,
         usesExplicitOlderHistoryLoading: Bool = false,
         hasMessages: Bool = true) {
        self.sessionKey = sessionKey
        self.backend = backend
        self.fontScale = fontScale
        self.showsWorkProcess = showsWorkProcess
        self.presentationPolicy = presentationPolicy
        self.activityExpansionMode = activityExpansionMode
        self.allowsActivityExpansion = allowsActivityExpansion
        self.usageDetail = usageDetail
        self.waitingApproval = waitingApproval
        self.isSending = isSending
        self.turnStartedAt = turnStartedAt
        self.dayStart = dayStart
        self.copiedMessageID = copiedMessageID
        self.officialTurnChoices = officialTurnChoices
        self.lastMessageID = lastMessageID
        self.lastAssistantID = lastAssistantID
        self.viewportWidth = viewportWidth
        self.pullArmed = pullArmed
        self.isLoadingOlderHistory = isLoadingOlderHistory
        self.hasMoreHistory = hasMoreHistory
        self.olderHistoryError = olderHistoryError
        self.isReady = isReady
        self.usesExplicitOlderHistoryLoading = usesExplicitOlderHistoryLoading
        self.hasMessages = hasMessages
    }

    @MainActor
    static func make(settings: AppSettings,
                     backend: ActivityDisplayBackend,
                     sessionKey: String,
                     viewportWidth: CGFloat,
                     officialTurnChoices: [String: Bool],
                     dayStart: Date,
                     copiedMessageID: UUID?,
                     pullArmed: Bool,
                     isSending: Bool,
                     turnStartedAt: Date?,
                     lastMessageID: UUID?,
                     lastAssistantID: UUID?,
                     isLoadingOlderHistory: Bool,
                     hasMoreHistory: Bool,
                     olderHistoryError: String?,
                     isReady: Bool,
                     usesExplicitOlderHistoryLoading: Bool,
                     hasMessages: Bool,
                     waitingApproval: Bool) -> HMNativeRowEnvironment {
        HMNativeRowEnvironment(
            sessionKey: sessionKey, backend: backend, fontScale: settings.chatFontScale,
            showsWorkProcess: settings.showsWorkProcess(for: backend),
            presentationPolicy: settings.presentationPolicy(for: backend),
            activityExpansionMode: settings.activityExpansion(for: backend),
            allowsActivityExpansion: settings.allowsActivityExpansion(for: backend),
            usageDetail: settings.usageDetail(for: backend),
            waitingApproval: waitingApproval, isSending: isSending, turnStartedAt: turnStartedAt,
            dayStart: dayStart, copiedMessageID: copiedMessageID, officialTurnChoices: officialTurnChoices,
            lastMessageID: lastMessageID, lastAssistantID: lastAssistantID, viewportWidth: viewportWidth,
            pullArmed: pullArmed, isLoadingOlderHistory: isLoadingOlderHistory, hasMoreHistory: hasMoreHistory,
            olderHistoryError: olderHistoryError, isReady: isReady,
            usesExplicitOlderHistoryLoading: usesExplicitOlderHistoryLoading, hasMessages: hasMessages)
    }

    var contentWidth: CGFloat {
        HMNativeRowHeightCalculator.contentColumn(viewportWidth: viewportWidth).width
    }
}

// MARK: - 单条消息行输入

struct HMNativeMessageRowInput {
    let message: ChatMessage
    let context: HMChatOfficialMessageContext?
    let officialExists: Bool
    /// 已按 ChatTimelineRowView 规则解析的 ConversationRow：
    /// context == nil 用预计算 richRow（nil 不回退）；context != nil 官方行传 store.conversationRow(for:) 结果。
    let richRow: ConversationRow?
    /// context == nil 且 !suppressLegacyActivity 时的 store.activityGroup(for: message)。
    let historyActivity: ConversationActivityGroup?
    let topGap: CGFloat
    let isFirstVisible: Bool
    let isLastVisible: Bool
    /// 外部 reveal coordinator 的落定状态（nil 时缺省 = !isStreamingMessage，与 MessageBubble 初值一致）。
    let revealSettled: Bool?

    init(message: ChatMessage,
         context: HMChatOfficialMessageContext? = nil,
         officialExists: Bool = false,
         richRow: ConversationRow? = nil,
         historyActivity: ConversationActivityGroup? = nil,
         topGap: CGFloat = 0,
         isFirstVisible: Bool = false,
         isLastVisible: Bool = false,
         revealSettled: Bool? = nil) {
        self.message = message
        self.context = context
        self.officialExists = officialExists
        self.richRow = richRow
        self.historyActivity = historyActivity
        self.topGap = topGap
        self.isFirstVisible = isFirstVisible
        self.isLastVisible = isLastVisible
        self.revealSettled = revealSettled
    }
}

// MARK: - 主映射器

enum HMNativeTimelineModelMapper {
    /// tintKind 编码约定（HMNativeSystemModel.tintKind）：
    /// 0=primary(accent/ink)、1=success、2=warning、3=danger、4=secondary。
    static func tintCode(_ tint: ConversationTint) -> Int {
        switch tint {
        case .primary: return 0
        case .success: return 1
        case .warning: return 2
        case .danger: return 3
        case .secondary: return 4
        }
    }

    // MARK: 主入口

    static func rowModel(for input: HMNativeMessageRowInput,
                         environment env: HMNativeRowEnvironment,
                         disclosure: HMNativeExpansionSnapshot,
                         documentCache: HMNativeMarkdownDocumentCache = .shared) -> HMNativeRowModel {
        let width = env.contentWidth
        let sections: [HMNativeRowSection]
        let role: HMNativeRowRole = input.message.role == .user ? .user : .assistant

        if let context = input.context {
            guard context.hasVisibleContent else {
                return HMNativeRowModel(id: .message(input.message.id), role: role,
                                        topGap: 0, sections: [])
            }
            var out: [HMNativeRowSection] = []
            if context.isUserAnchor {
                // 官方 user anchor = core → header → flow（ChatTimelineRowView.swift:459-465）。
                if context.showCore {
                    out.append(contentsOf: legacyCoreSections(
                        message: input.message, suppressLegacyActivity: true,
                        input: input, env: env, disclosure: disclosure, width: width, documentCache: documentCache))
                }
                if context.showHeader, let header = context.header {
                    out.append(turnHeaderSection(header: header, turn: context.turn, env: env))
                }
                out.append(contentsOf: officialFlowSections(
                    context: context, items: context.prefixItems, show: context.showPrefix,
                    includeOlder: true, idPrefix: "prefix", input: input, env: env,
                    disclosure: disclosure, width: width, documentCache: documentCache))
            } else {
                // 官方 assistant = header → flow(prefix) → core → suffix（:467-484）。
                if context.showHeader, let header = context.header {
                    out.append(turnHeaderSection(header: header, turn: context.turn, env: env))
                }
                out.append(contentsOf: officialFlowSections(
                    context: context, items: context.prefixItems, show: context.showPrefix,
                    includeOlder: true, idPrefix: "prefix", input: input, env: env,
                    disclosure: disclosure, width: width, documentCache: documentCache))
                if context.showCore {
                    out.append(contentsOf: legacyCoreSections(
                        message: input.message, suppressLegacyActivity: true,
                        input: input, env: env, disclosure: disclosure, width: width, documentCache: documentCache))
                }
                out.append(contentsOf: officialFlowSections(
                    context: context, items: context.suffixItems, show: context.showSuffix,
                    includeOlder: false, idPrefix: "suffix", input: input, env: env,
                    disclosure: disclosure, width: width, documentCache: documentCache))
            }
            sections = out
        } else {
            // 非官方分支（ChatTimelineRowView.swift:489-495）：suppressLegacyActivity = officialExists。
            sections = legacyCoreSections(
                message: input.message, suppressLegacyActivity: input.officialExists,
                input: input, env: env, disclosure: disclosure, width: width, documentCache: documentCache)
        }

        return HMNativeRowModel(
            id: .message(input.message.id), role: role, topGap: input.topGap,
            sections: deduplicateSectionIDs(sections))
    }

    static func rowLayout(for input: HMNativeMessageRowInput,
                          environment env: HMNativeRowEnvironment,
                          disclosure: HMNativeExpansionSnapshot,
                          documentCache: HMNativeMarkdownDocumentCache = .shared) -> HMNativeRowLayout {
        let model = rowModel(for: input, environment: env, disclosure: disclosure, documentCache: documentCache)
        return HMNativeRowHeightCalculator.layout(model: model, viewportWidth: env.viewportWidth,
                                                  fontScale: env.fontScale)
    }

    /// section id 在行内保持唯一（防止极特殊上下文下 prefix/suffix 或重复项撞 id 影响 view 复用映射）。
    private static func deduplicateSectionIDs(_ sections: [HMNativeRowSection]) -> [HMNativeRowSection] {
        var seen: [String: Int] = [:]
        return sections.map { section in
            let count = (seen[section.id] ?? 0) + 1
            seen[section.id] = count
            guard count > 1 else { return section }
            return HMNativeRowSection(id: "\(section.id)#\(count)", payload: section.payload)
        }
    }

    // MARK: 官方 turn header 与 flow 段

    private static func turnHeaderSection(header: OfficialTurnHeaderState,
                                          turn: Int,
                                          env: HMNativeRowEnvironment) -> HMNativeRowSection {
        let choice = env.officialTurnChoices[HMChatRowDisclosureKey.turnChoice(scope: env.sessionKey, turn: turn)]
            ?? env.officialTurnChoices["\(env.sessionKey)|\(turn)"]
        let expanded = header.canCollapse ? (choice ?? header.defaultOpen) : header.defaultOpen
        return HMNativeRowSection(
            id: "turn-header",
            payload: .turnHeader(HMNativeTurnHeaderModel(
                turn: turn, title: header.title, canCollapse: header.canCollapse,
                expanded: expanded, isFailed: header.isFailed, isStopped: header.isStopped)))
    }

    private static func officialFlowSections(context: HMChatOfficialMessageContext,
                                             items: [OfficialFlowItem],
                                             show: Bool,
                                             includeOlder: Bool,
                                             idPrefix: String,
                                             input: HMNativeMessageRowInput,
                                             env: HMNativeRowEnvironment,
                                             disclosure: HMNativeExpansionSnapshot,
                                             width: CGFloat,
                                             documentCache: HMNativeMarkdownDocumentCache) -> [HMNativeRowSection] {
        guard show else { return [] }
        let older: OfficialOlderStepsControl? = includeOlder && context.showOlderControl
            ? OfficialOlderStepsControl(hasMore: context.flow.olderStepsHasMore,
                                        loading: context.flow.olderStepsLoading,
                                        error: context.flow.olderStepsError)
            : nil
        return HMNativeOfficialFlowMapper.flowSections(
            items: items, olderControl: older,
            timelineIsOpen: context.flow.timeline.isOpen,
            stepDeferCollapse: context.stepDeferCollapse,
            policy: env.presentationPolicy,
            disclosureScope: env.sessionKey, disclosure: disclosure,
            contentWidth: width, scale: env.fontScale, now: Date(),
            documentCache: documentCache, idPrefix: idPrefix)
    }

    // MARK: legacyTimelineMessageItem（ChatTimelineRowView.swift:524-644）

    private static func legacyCoreSections(message: ChatMessage,
                                           suppressLegacyActivity: Bool,
                                           input: HMNativeMessageRowInput,
                                           env: HMNativeRowEnvironment,
                                           disclosure: HMNativeExpansionSnapshot,
                                           width: CGFloat,
                                           documentCache: HMNativeMarkdownDocumentCache) -> [HMNativeRowSection] {
        let isStreamingMessage = env.isStreamingAssistant(message)

        var rich = input.richRow
        if suppressLegacyActivity, let existingRich = rich, case .message(var m) = existingRich {
            m.activity = nil
            rich = .message(m)
        }

        if let richRow = rich {
            switch richRow {
            case .system(let system):
                return [systemSection(system, scale: env.fontScale)]
            case .message(let richMessage):
                if richMessage.role == .user {
                    return richUserSections(message: richMessage, input: input, env: env,
                                            disclosure: disclosure, width: width)
                }
                return richAssistantSections(
                    richMessage: richMessage, message: message, isStreamingMessage: isStreamingMessage,
                    input: input, env: env, disclosure: disclosure, width: width, documentCache: documentCache)
            }
        }

        guard message.role != .tool else { return [] } // ChatTimelineRowView.swift:599

        if message.role == .user {
            var sections: [HMNativeRowSection] = []
            if let bubble = makeUserBubble(text: message.text,
                                           attachmentImages: message.images,
                                           imagesExpanded: userImagesExpanded(message.id, env: env, disclosure: disclosure),
                                           contentWidth: width, scale: env.fontScale, sectionID: "bubble") {
                sections.append(bubble)
            }
            if !suppressLegacyActivity, env.showsWorkProcess,
               let group = input.historyActivity, !group.isEmpty,
               let activitySection = activitySection(
                   group: group, key: "local-\(message.id.uuidString)",
                   choiceKey: HMChatRowDisclosureKey.activityChoice(scope: env.sessionKey, messageID: message.id),
                   messageKey: "\(message.id.uuidString)",
                   env: env, disclosure: disclosure, width: width, sectionID: "activity") {
                sections.append(activitySection)
            }
            return sections
        }

        // MessageBubble 助手路径（MessageBubble.swift:95-140）。
        var sections: [HMNativeRowSection] = []
        let showActions = message.role == .assistant && !isStreamingMessage
            && !message.text.isEmpty && message.isTurnTail

        // 1. MessageBubble 活动组在正文之前（:97-104），与富行助手顺序不同，严格保留。
        if !suppressLegacyActivity, env.showsWorkProcess,
           let group = input.historyActivity, !group.isEmpty,
           let activitySection = activitySection(
               group: group, key: "local-\(message.id.uuidString)",
               choiceKey: HMChatRowDisclosureKey.activityChoice(scope: env.sessionKey, messageID: message.id),
               messageKey: "\(message.id.uuidString)",
               env: env, disclosure: disclosure, width: width, sectionID: "activity-top") {
            sections.append(activitySection)
        }

        // 2. Markdown 正文。
        if !message.text.isEmpty {
            let doc = documentCache.layout(for: message.text, width: width, scale: env.fontScale)
            sections.append(HMNativeRowSection(id: "markdown", payload: .markdown(doc, isStreaming: isStreamingMessage)))
        }

        // 3. footer / copy：统一预留高度策略（rich 与本地一致）——只要该 turn-tail 行完成后会有 footer/copy
        // 就从首帧保留 28pt 高度，流式/揭示未落定期 revealed=false（仅 alpha=0），落定后只显形不改行高。
        let turnFooter = message.isTurnTail ? message.footer : nil
        let willHaveFooterOrCopy = turnFooter != nil
            || (message.role == .assistant && !message.text.isEmpty && message.isTurnTail)
        if willHaveFooterOrCopy {
            let footerModel: HMNativeFooterModel
            if let footer = turnFooter {
                footerModel = HMNativeFooterModel(
                    totalTokens: footer.totalTokens, time: footer.time,
                    detailedUsage: env.usageDetail == .detailed,
                    showsCopy: showActions, copied: showActions && env.copiedMessageID == message.id,
                    clockText: hmFormatMessageClock(footer.time, now: env.dayStart),
                    usageShortText: "\(HMStatsFormat.compact(footer.totalTokens)) tok",
                    revealed: input.revealSettled ?? !isStreamingMessage,
                    hasTurnFooter: true)
            } else {
                footerModel = HMNativeFooterModel(
                    totalTokens: 0, time: env.dayStart, detailedUsage: false,
                    showsCopy: showActions, copied: showActions && env.copiedMessageID == message.id,
                    clockText: "", usageShortText: "",
                    revealed: input.revealSettled ?? !isStreamingMessage,
                    hasTurnFooter: false)
            }
            sections.append(HMNativeRowSection(id: "footer", payload: .footer(footerModel)))
        }
        return sections
    }

    // MARK: ConversationMessageRowView 用户/助手富行（ConversationRows.swift）

    private static func richUserSections(message: ConversationMessageRow,
                                         input: HMNativeMessageRowInput,
                                         env: HMNativeRowEnvironment,
                                         disclosure: HMNativeExpansionSnapshot,
                                         width: CGFloat) -> [HMNativeRowSection] {
        var sections: [HMNativeRowSection] = []
        let expanded = userImagesExpanded(input.message.id, env: env, disclosure: disclosure)
        if let bubble = makeUserBubble(text: message.text,
                                       conversationImages: message.images,
                                       imagesExpanded: expanded,
                                       contentWidth: width, scale: env.fontScale, sectionID: "bubble") {
            sections.append(bubble)
        }
        if !message.unsupportedBlocks.isEmpty {
            sections.append(HMNativeRowSection(
                id: "unsupported",
                payload: .unsupported(message.unsupportedBlocks.map {
                    HMNativeUnsupportedItemModel(typeName: $0.type, text: $0.text)
                })))
        }
        if env.showsWorkProcess, let group = message.activity, !group.isEmpty,
           let activitySection = activitySection(
               group: group, key: message.id,
               choiceKey: HMChatRowDisclosureKey.activityChoice(scope: env.sessionKey, messageID: input.message.id),
               messageKey: "\(input.message.id.uuidString)",
               env: env, disclosure: disclosure, width: width, sectionID: "activity") {
            sections.append(activitySection)
        }
        return sections
    }

    private static func richAssistantSections(richMessage: ConversationMessageRow,
                                              message rawMessage: ChatMessage,
                                              isStreamingMessage: Bool,
                                              input: HMNativeMessageRowInput,
                                              env: HMNativeRowEnvironment,
                                              disclosure: HMNativeExpansionSnapshot,
                                              width: CGFloat,
                                              documentCache: HMNativeMarkdownDocumentCache) -> [HMNativeRowSection] {
        let hasActivity = env.showsWorkProcess && (richMessage.activity?.isEmpty == false)
        let hasMetadata = !(richMessage.metadata?.isEmpty ?? true)
        // 富行来自单独的历史映射，不用它覆盖当前 plan 的尾条/落盘判定，否则会与行缓存和页脚不同步。
        let richShowsCopy = !richMessage.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let richHasFooterOrCopy = rawMessage.isTurnTail && (rawMessage.footer != nil || richShowsCopy)
        let hasVisible = !richMessage.text.isEmpty || isStreamingMessage
            || (richMessage.showsAssistantImages && !richMessage.images.isEmpty)
            || !richMessage.unsupportedBlocks.isEmpty || richHasFooterOrCopy
            || hasMetadata || hasActivity
        guard hasVisible else { return [] }

        var sections: [HMNativeRowSection] = []
        // 富行助手顺序：markdown → images → unsupported → activity → footer/metadata（ConversationRows.swift:403-435）。
        if !richMessage.text.isEmpty {
            let doc = documentCache.layout(for: richMessage.text, width: width, scale: env.fontScale)
            sections.append(HMNativeRowSection(
                id: "markdown", payload: .markdown(doc, isStreaming: isStreamingMessage)))
        }
        if richMessage.showsAssistantImages, !richMessage.images.isEmpty {
            let items = imageItems(conversationImages: richMessage.images)
            let grid = HMNativeImageGridLayout.make(
                items: items, isUser: false, expanded: true,
                maxGridWidth: max(1, width))
            sections.append(HMNativeRowSection(id: "images", payload: .images(grid, isUser: false)))
        }
        if !richMessage.unsupportedBlocks.isEmpty {
            sections.append(HMNativeRowSection(
                id: "unsupported",
                payload: .unsupported(richMessage.unsupportedBlocks.map {
                    HMNativeUnsupportedItemModel(typeName: $0.type, text: $0.text)
                })))
        }
        if hasActivity, let group = richMessage.activity,
           let activitySection = activitySection(
               group: group, key: richMessage.id,
               choiceKey: HMChatRowDisclosureKey.activityChoice(scope: env.sessionKey, messageID: rawMessage.id),
               messageKey: rawMessage.id.uuidString,
               env: env, disclosure: disclosure, width: width, sectionID: "activity") {
            sections.append(activitySection)
        }

        if richHasFooterOrCopy {
            // rich 与本地同一预留/显形规则：流式期预留 28pt、revealed=false；非流式落定后 revealed=true。
            let showCopyNow = richShowsCopy && !isStreamingMessage
            let config = FooterConfigValue(
                footer: rawMessage.footer, showsCopy: showCopyNow,
                copied: showCopyNow && env.copiedMessageID == rawMessage.id)
            let footerValue = footerModel(from: config, detailedUsage: env.usageDetail == .detailed,
                                          dayStart: env.dayStart,
                                          revealed: input.revealSettled ?? !isStreamingMessage)
            sections.append(HMNativeRowSection(id: "footer", payload: .footer(footerValue)))
        } else if let metadata = richMessage.metadata {
            if let metaLine = metadataLine(metadata) {
                sections.append(HMNativeRowSection(id: "metadata", payload: .metadata(HMNativeMetadataModel(lineText: metaLine))))
            }
        }
        return sections
    }

    struct FooterConfigValue {
        let footer: TurnUsageFooter?
        let showsCopy: Bool
        let copied: Bool
    }

    private static func footerModel(from config: FooterConfigValue,
                                    detailedUsage: Bool,
                                    dayStart: Date,
                                    revealed: Bool) -> HMNativeFooterModel {
        HMNativeFooterModel(
            totalTokens: config.footer?.totalTokens ?? 0,
            time: config.footer?.time ?? dayStart,
            detailedUsage: detailedUsage,
            showsCopy: config.showsCopy,
            copied: config.copied,
            clockText: config.footer.map { hmFormatMessageClock($0.time, now: dayStart) } ?? "",
            usageShortText: config.footer.map { "\(HMStatsFormat.compact($0.totalTokens)) tok" } ?? "",
            revealed: revealed,
            hasTurnFooter: config.footer != nil)
    }

    private static func metadataLine(_ metadata: ConversationMetadata) -> String? {
        var parts: [String] = []
        if let usage = metadata.usageText { parts.append("本轮用量：\(usage)") }
        if let timing = metadata.timingText { parts.append(timing) }
        if let model = metadata.modelText { parts.append(model) }
        if let lifecycle = metadata.lifecycleText { parts.append(lifecycle) }
        let joined = parts.joined(separator: " · ")
        return parts.isEmpty || joined.isEmpty ? nil : joined
    }

    // MARK: 用户气泡与图片

    private static func userImagesExpanded(_ id: UUID,
                                           env: HMNativeRowEnvironment,
                                           disclosure: HMNativeExpansionSnapshot) -> Bool {
        disclosure.flag(HMChatRowDisclosureKey.imagesExpanded(scope: env.sessionKey, messageID: id))
    }

    private static func makeUserBubble(text: String,
                                       attachmentImages: [ChatImageAttachment],
                                       imagesExpanded: Bool,
                                       contentWidth: CGFloat,
                                       scale: CGFloat,
                                       sectionID: String) -> HMNativeRowSection? {
        let items = imageItems(attachments: attachmentImages)
        return userBubbleSection(text: text, items: items, imagesExpanded: imagesExpanded,
                                 contentWidth: contentWidth, scale: scale, sectionID: sectionID)
    }

    private static func makeUserBubble(text: String,
                                       conversationImages: [ConversationImage],
                                       imagesExpanded: Bool,
                                       contentWidth: CGFloat,
                                       scale: CGFloat,
                                       sectionID: String) -> HMNativeRowSection? {
        let items = imageItems(conversationImages: conversationImages)
        return userBubbleSection(text: text, items: items, imagesExpanded: imagesExpanded,
                                 contentWidth: contentWidth, scale: scale, sectionID: sectionID)
    }

    private static func userBubbleSection(text: String,
                                          items: [HMNativeImageItem],
                                          imagesExpanded: Bool,
                                          contentWidth: CGFloat,
                                          scale: CGFloat,
                                          sectionID: String) -> HMNativeRowSection? {
        let hasText = !text.isEmpty
        let hasImages = !items.isEmpty
        guard hasText || hasImages else { return nil }
        let maxBubbleW = floor(contentWidth * 0.78)
        let grid = hasImages
            ? HMNativeImageGridLayout.make(items: items, isUser: true, expanded: imagesExpanded,
                                          maxGridWidth: max(1, maxBubbleW - 24))
            : nil
        // ConversationRows.swift:179-187：用户气泡用普通 Text（非 Markdown），正文色 ink、字号 bodySize*scale、行距 bubbleLineSpacing*scale。
        let attr = hasText
            ? NSAttributedString(string: text, attributes: [
                .font: UIFont.systemFont(ofSize: 17 * scale),
                .foregroundColor: HMNativePalette.textPrimary
            ])
            : nil
        let bubble = HMNativeUserBubbleLayout.make(
            text: attr, lineSpacing: 2 * scale, images: grid, maxBubbleWidth: maxBubbleW)
        return HMNativeRowSection(id: sectionID, payload: .userBubble(bubble))
    }

    static func imageItems(attachments: [ChatImageAttachment]) -> [HMNativeImageItem] {
        attachments.map { attachment in
            let state: HMNativeImageState
            if attachment.failed { state = .unavailable }
            else if attachment.isLoading { state = .loading }
            else { state = .ready }
            // 发送瞬间 attachment.width/height 还是 nil（ChatImageAttachment.local）：若不从数据读真实像素尺寸，
            // 单图首帧会按 4:3 默认框测量，竖屏截图被缩得很小；切会话后从历史拿到宽高才“变正常”。
            let dims = resolvedPixelSize(width: attachment.width, height: attachment.height,
                                         data: attachment.data, fallback: nil)
            return HMNativeImageItem(
                id: attachment.id, pixelWidth: dims.width, pixelHeight: dims.height,
                name: attachment.name, mediaType: attachment.mediaType, bytes: attachment.bytes, state: state)
        }
    }

    static func imageItems(conversationImages: [ConversationImage]) -> [HMNativeImageItem] {
        conversationImages.map { image in
            let state: HMNativeImageState
            if image.unavailable { state = .unavailable }
            else if image.localLoading { state = .loading }
            else if image.uiImage != nil { state = .ready }
            else { state = .unavailable }
            let fallback: (Int, Int)? = image.uiImage.map { ui in
                (max(1, Int((ui.size.width * ui.scale).rounded())),
                 max(1, Int((ui.size.height * ui.scale).rounded())))
            }
            let dims = resolvedPixelSize(width: image.width, height: image.height,
                                         data: nil, fallback: fallback)
            return HMNativeImageItem(
                id: image.id, pixelWidth: dims.width, pixelHeight: dims.height,
                name: image.name, mediaType: image.mediaType, bytes: image.bytes, state: state)
        }
    }

    /// 解析图片真实像素尺寸（优先元数据，其次原始数据 ImageIO 头部，再次调用方提供的 fallback）。
    /// 仅读头部属性，不做完整解码；用于首帧固定外框与气泡/网格高度和后续真实比例一致。
    private static func resolvedPixelSize(width: Int?, height: Int?, data: Data?,
                                          fallback: (Int, Int)?) -> (width: Int?, height: Int?) {
        if let w = width, let h = height, w > 0, h > 0 { return (w, h) }
        if let data, !data.isEmpty,
           let source = CGImageSourceCreateWithData(data as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            var w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            var h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            if let raw = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue, (5...8).contains(raw) {
                swap(&w, &h)
            }
            if w > 0, h > 0 { return (w, h) }
        }
        if let fallback { return (fallback.0, fallback.1) }
        return (width, height)
    }

    // MARK: 活动组 section 包装

    private static func activitySection(group: ConversationActivityGroup,
                                        key: String,
                                        choiceKey: String?,
                                        messageKey: String,
                                        env: HMNativeRowEnvironment,
                                        disclosure: HMNativeExpansionSnapshot,
                                        width: CGFloat,
                                        sectionID: String) -> HMNativeRowSection? {
        // visibility == .hidden 时 ConversationActivityGroupView 整体 EmptyView（:67），等价于 env.showsWorkProcess == false。
        guard env.showsWorkProcess, !group.isEmpty else { return nil }
        guard let model = HMNativeOfficialFlowMapper.activityGroupModel(
            activity: group, messageKey: key, choiceKey: choiceKey,
            backend: env.backend, policyBackendExpansion: env.activityExpansionMode,
            allowsExpansion: env.allowsActivityExpansion, waitingApproval: env.waitingApproval,
            disclosure: disclosure, detailWidth: width, scale: env.fontScale) else { return nil }
        _ = messageKey
        return HMNativeRowSection(id: sectionID, payload: .activityGroup(model))
    }

    // MARK: 系统行 / 压缩行（ConversationSystemRowView）

    private static func systemSection(_ row: ConversationSystemRow, scale: CGFloat) -> HMNativeRowSection {
        _ = scale
        if row.kind == "compaction" {
            let summaryLine = (row.summaryLine ?? row.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedPreview = row.previewText?.trimmingCharacters(in: .whitespacesAndNewlines)
            let preview = (trimmedPreview?.isEmpty == false) ? trimmedPreview : nil
            let state = row.state?.lowercased()
            let model = HMNativeSystemModel(
                rowID: row.id, iconName: row.iconName, title: row.title,
                summaryLine: summaryLine, previewText: preview,
                detail: nil, errorText: nil, badgeText: nil, badgeStatusText: nil,
                tintKind: tintCode(row.tint), isCompaction: true,
                isRunning: state == "running",
                isError: state == "failed" || state == "error")
            return HMNativeRowSection(id: "system", payload: .system(model))
        }
        let model = HMNativeSystemModel(
            rowID: row.id, iconName: row.iconName, title: row.title,
            summaryLine: nil, previewText: nil,
            detail: row.detail, errorText: row.errorText,
            badgeText: row.state, badgeStatusText: row.status,
            tintKind: tintCode(row.tint), isCompaction: false,
            isRunning: false, isError: false)
        return HMNativeRowSection(id: "system", payload: .system(model))
    }

    // MARK: chrome 行（historyBar / runningStatus / liveActivity / emptyState）

    static func historyBarModel(environment env: HMNativeRowEnvironment, topGap: CGFloat = 0) -> HMNativeRowModel? {
        let hasError = !(env.olderHistoryError ?? "").isEmpty
        // 真实历史信号：加载中 / 错误 / 仍有更早页。非空消息保持原口径（含显式分页空闲占位）；
        // 消息为空时只在确有历史信号时显示历史栏，全新空会话不因 usesExplicitOlderHistoryLoading 显示栏。
        let hasHistorySignal = env.isLoadingOlderHistory || hasError || env.hasMoreHistory
        let showBar = env.isReady
            && (env.hasMessages
                ? hasHistorySignal || env.usesExplicitOlderHistoryLoading
                : hasHistorySignal)
        guard showBar else { return nil }

        let mode: HMNativeHistoryBarModel.Mode
        if env.isLoadingOlderHistory {
            mode = .loading
        } else if let error = env.olderHistoryError, !error.isEmpty {
            mode = .error
        } else if !env.isReady {
            mode = .hidden
        } else if env.hasMoreHistory {
            if !env.usesExplicitOlderHistoryLoading { mode = .transparentPlaceholder }
            else if env.pullArmed { mode = .armed }
            // 远程显式分页也不在空闲/连续自动补页时显示“加载更早的消息”按钮：
            // 否则每次加载开始 loading、完成回 button，文字会在顶部反复闪现。
            // 行仍保留（32pt 透明占位，纯插入不改变行 ID/高度）；下拉超过阈值时用 armed 提示松开加载。
            else { mode = .transparentPlaceholder }
        } else {
            mode = .end
        }
        let bar = HMNativeHistoryBarModel(
            mode: mode, errorMessage: env.olderHistoryError,
            showsManualLoad: env.usesExplicitOlderHistoryLoading)
        return HMNativeRowModel(
            id: .historyBar, role: .chrome, topGap: topGap,
            sections: [HMNativeRowSection(id: "history-bar", payload: .historyBar(bar))])
    }

    static func runningStatusModel(startedAt: Date?, active: Bool, showsDivider: Bool,
                                   environment env: HMNativeRowEnvironment,
                                   topGap: CGFloat = 0,
                                   glyph: HMRunningGlyphChoice = .whale,
                                   customImage: UIImage? = nil) -> HMNativeRowModel {
        // uikitItemContent 对 runningStatus 施加 .offset(y: -4)（ChatView+UIKitTimeline.swift:483），不改行高。
        let model = HMNativeRunningStatusModel(
            startedAt: startedAt, active: active, showsDivider: showsDivider, scale: env.fontScale,
            glyphRawValue: glyph.rawValue, customImage: glyph == .custom ? customImage : nil)
        return HMNativeRowModel(
            id: .runningStatus, role: .chrome, topGap: topGap, contentVisualOffsetY: -4,
            sections: [HMNativeRowSection(id: "running-status", payload: .runningStatus(model))])
    }

    static func liveActivityModel(topGap: CGFloat = 0) -> HMNativeRowModel {
        // ActivityBlock.body 当前为 EmptyView（ConversationActivityBlock.swift:12-15），内容高 0、不产生额外 section 间距。
        HMNativeRowModel(id: .liveActivity, role: .chrome, topGap: topGap, sections: [])
    }

    static func emptyStateModel(topGap: CGFloat = 0, availableViewportHeight: CGFloat) -> HMNativeRowModel {
        HMNativeRowModel(
            id: .emptyState, role: .chrome, topGap: topGap, sections: [],
            emptyStateViewportHeight: max(0, availableViewportHeight))
    }
}
