import SafariServices
import SwiftUI
import UIKit

// HMNativeTimelineHostViewController.swift — 非泛型宿主 VC（从 ChatView+NativeTimeline.swift 拆出以保持 <1200 行）。
// 职责：
// - 持有 HMNativeTimelineTableController 子 VC 与 HMNativeRevealCoordinator（单 30fps 时钟、cell 离屏不 snap）。
// - 行级增量：rowCache + changedRowIDs 增量提交（unchanged 行不传 updateRows）；reveal 先同步并补齐 settled 差异行再提交。
// - 图片异步解码缓存 + 可见行原地刷新；共享 1s runningStatus 文案时钟；P1-B needsDetailLoad 去重自动拉详情。
// - 深历史跳转有界 pump（取消/切会话中断、hasMore=false 终止、超时/错误 alert 提示、user 锚点落视觉顶、VO focus）。
// - 行内 4 类 sheet/链接由本 VC 层 present/open（cell 不持 sheet/store）。

@MainActor
struct HMNativeTimelineHostInput {
    let revealScope: HMNativeRevealCoordinator.SessionScope
    var sessionKey: String { revealScope.sessionKey }
    let planRevision: UUID
    let loadingHistory: Bool
    let explicitHistory: Bool
    let usageDetail: UsageDetail
    let streamTailMessageID: UUID?
    /// 当前 plan 最旧的消息，忽略状态行和历史栏。
    let oldestVisibleMessageID: HMNativeRowID?
    let fontScale: CGFloat
    let linkOpenMode: LinkOpenMode
    let topContentInset: CGFloat
    let bottomObstruction: CGFloat
    let listReduceMotion: Bool
    let revealReduceMotion: Bool
    let revealRate: Double
    let hasMoreHistory: Bool
    let canLoadOlderHistory: Bool
    /// 实时查询：远程 refresh/轮询等占用历史状态时为 true；此时请求不会被 store 接受，不能记作空页。
    let isOlderHistoryStoreBusy: () -> Bool
    let turnChoices: [String: Bool]
    let disclosureFlags: [String: Bool]
    let disclosureChoices: [String: Bool]
    let commandRequest: HMChatListCommandRequest?
    let settings: AppSettings
    let runningGlyphRawValue: String
    let runningGlyphImageObject: ObjectIdentifier?

    /// 行级增量映射（参数：width, availableHeight, flags, choices, activitySteps, settledMap, previousCache, forceReloadAll）。
    let makeBundle: (CGFloat, CGFloat, [String: Bool], [String: Bool], [String: Bool], [UUID: Bool],
                     [HMNativeRowID: HMNativeCachedRow], Bool) -> HMNativeIncrementalBundle
    /// 增量补丁单行（参数：messageID, revealSettled 覆盖值, viewportWidth），用于 reveal 同步后 settled 翻转的行。
    let makeSingleRow: (UUID, Bool?, CGFloat, CGFloat?, [String: Bool]) -> (model: HMNativeRowModel, layout: HMNativeRowLayout)?

    let makeEmptyStateViewController: () -> UIHostingController<AnyView>
    /// 欢迎页/空态内容随 store 变化重建；Host 会把它更新进已存在的 hosting.rootView（防首帧后冻结）。
    let makeEmptyStateContent: () -> AnyView
    let preloadedImage: (String) -> UIImage?
    let imageData: (String) -> Data?
    let copyMessage: (UUID) -> Void
    let openImage: (String, UUID?) -> Void
    let setFlag: (String, Bool) -> Void
    let setChoice: (String, Bool?) -> Void
    let setTurnChoice: (Int, Bool?) -> Void
    let loadOfficialOlder: (UUID?) -> Bool
    let loadActivityOlder: (UUID?) -> Bool
    let loadStepDetail: (String, Int?, UUID?) -> Bool
    let fullToolOutput: (String, UUID?) -> String?
    let manualLoadOlder: () -> Void
    let loadOlderPageAsync: (Bool) async -> Bool

    // 深历史跳转闭包（桥接读实时 store/binding）
    let jumpRequestID: UUID?
    let isJumpBindingActive: (UUID) -> Bool
    let jumpTargetInStore: (UUID) -> Bool
    let jumpResolveAnchor: (UUID) -> UUID?
    let jumpHasMoreHistory: () -> Bool
    let jumpIsLoadingOlder: () -> Bool
    let jumpBusyBlocked: () -> Bool
    let jumpErrorReason: () -> String?
    let jumpLoadOlderPage: () async -> Bool
    let onJumpBegan: () -> Void
    let clearJumpRequest: (UUID) -> Void
    let onJumpAborted: (UUID) -> Void

    let onFollowBottomChange: (Bool) -> Void
    let onScrollingChange: (Bool) -> Void
    let onJumpCompleted: (UUID, Bool) -> Void
    let onPullArmedChange: (Bool) -> Void
    let onHeaderScrolled: (CGFloat) -> Void

    /// plan 已覆盖消息/过程版本、轮次策略、复制、日期与运行态。其余影响行映射的值必须按值捕获，
    /// 不能临时读前一拍引用的 settings/store（现在可能已经是新值）。
    func needsRowUpdate(from old: Self?) -> Bool {
        guard let old else { return true }
        return planRevision != old.planRevision || loadingHistory != old.loadingHistory
            || explicitHistory != old.explicitHistory || usageDetail != old.usageDetail || fontScale != old.fontScale
            || disclosureFlags != old.disclosureFlags || disclosureChoices != old.disclosureChoices
            || runningGlyphRawValue != old.runningGlyphRawValue
            || runningGlyphImageObject != old.runningGlyphImageObject
    }
}

@MainActor
final class HMNativeTimelineHostViewController: UIViewController, HMNativeTimelineTableControllerDelegate {
    let listController = HMNativeTimelineTableController()
    let revealCoordinator = HMNativeRevealCoordinator(maxRetainedMessages: 48, drivesDisplayLink: true)

    private var input: HMNativeTimelineHostInput?
    private var currentModels: [HMNativeRowModel] = []
    private var rowCache: [HMNativeRowID: HMNativeCachedRow] = [:]
    private var rebuildScheduled = false
    private var scrollDeferredRebuild = false
    private var appliedScope: HMNativeRevealCoordinator.SessionScope?
    private var appliedSessionKey: String? { appliedScope?.sessionKey }
    private var appliedFontScale: CGFloat = -1
    private var appliedViewportWidth: CGFloat = -1
    private var hasAppliedFirstBundle = false
    private var pendingHeaderRevealDistance: CGFloat?
    private var headerRevealScheduled = false
    private var localFlags: [String: Bool] = [:]
    private var localChoices: [String: Bool] = [:]
    private var localActivitySteps: [String: Bool] = [:]
    private var detailRequestedKeys: Set<String> = []
    private var detailCandidateIDs = Set<HMNativeRowID>()

    private var imageCache: [String: UIImage] = [:]
    private var inFlightImageIDs = Set<String>()
    private var lastCommandSerial: Int?
    private var runningTimer: Timer?
    private var emptyStateHosting: UIHostingController<AnyView>?
    private var historyLoadTask: Task<Void, Never>?
    private var historySpinnerDelay: Task<Void, Never>?
    private var historyLoadSerial = 0
    private var pendingHistoryOutcome: PendingHistoryOutcome?
    private var historyOutcomeFallbackTask: Task<Void, Never>?
    private var lastBuiltOldestMessageID: HMNativeRowID?
    private var lastBuiltMessageIDs: Set<HMNativeRowID> = []

    private struct PendingHistoryOutcome {
        let serial: Int
        let sessionKey: String
        let progressed: Bool // 已提交有效历史页；可见增行另由 targetOldest 落表确认。
        let deferredByStoreBusy: Bool
        let oldestBefore: HMNativeRowID?
        let messageIDsBefore: Set<HMNativeRowID>
        var targetOldest: HMNativeRowID?
    }

    // 跳转泵状态
    private var jumpPumpTask: Task<Void, Never>?
    private var submittedJumpAnchor: UUID?
    private var jumpIsBindingDriven = false
    private var jumpOriginalTargetID: UUID?
    private var jumpRunSerial = 0
    private var lastObservedBindingJumpID: UUID?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        addChild(listController)
        listController.view.frame = view.bounds
        listController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        listController.view.backgroundColor = .clear
        view.addSubview(listController.view)
        listController.didMove(toParent: self)

        listController.delegate = self
        listController.sectionViewFactory = { [weak self] payload, rowMessageID, action in
            self?.buildSectionView(payload: payload, rowMessageID: rowMessageID, action: action)
                ?? UIView(frame: .zero)
        }
        listController.sectionViewUpdater = { [weak self] view, payload, rowMessageID, size, action in
            self?.syncFactoryEnvironment()
            return HMNativeSectionViewFactory.configureExisting(
                view: view, payload: payload, rowMessageID: rowMessageID, size: size, action: action)
        }
        listController.revealApplier = { view, payload, reveal in
            HMNativeSectionViewFactory.applyReveal(to: view, payload: payload, reveal: reveal)
        }
        listController.emptyStateViewFactory = { [weak self] _, _ in
            self?.ensureEmptyStateHosting()?.view
        }
        listController.onHeaderReveal = { [weak self] distance in
            self?.scheduleHeaderReveal(distance)
        }

        revealCoordinator.onRevealUpdate = { [weak self] messageID, state in
            self?.listController.updateStreamingReveal(messageID: messageID, reveal: state)
        }
        revealCoordinator.onSettled = { [weak self] _ in self?.scheduleRebuild() }
    }

    deinit {
        runningTimer?.invalidate()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let tableWidth = listController.tableView.bounds.width
        if tableWidth > 1, abs(tableWidth - appliedViewportWidth) > 0.5 {
            scheduleRebuild()
        }
    }

    func tearDown() {
        runningTimer?.invalidate()
        runningTimer = nil
        resetHistoryLoad()
        cancelJumpPump(notifyBinding: false)
        revealCoordinator.attachSession(nil)
        clearEmptyStateHosting()
        pendingHeaderRevealDistance = nil
        headerRevealScheduled = false
        listController.cancel()
        input = nil
        if presentedViewController != nil {
            dismiss(animated: false)
        }
    }

    // MARK: 外部输入

    func applyInput(_ newInput: HMNativeTimelineHostInput) {
        let sessionChanged = input != nil && input?.revealScope != newInput.revealScope
        let needsRows = sessionChanged || !hasAppliedFirstBundle || newInput.needsRowUpdate(from: input)
        revealCoordinator.attachSession(newInput.revealScope)
        input = newInput
        localFlags = newInput.disclosureFlags
        localChoices = newInput.disclosureChoices
        if sessionChanged {
            localActivitySteps.removeAll()
            imageCache.removeAll()
            inFlightImageIDs.removeAll()
            currentModels.removeAll()
            rowCache.removeAll()
            detailRequestedKeys.removeAll()
            detailCandidateIDs.removeAll()
            scrollDeferredRebuild = false
            resetHistoryLoad()
            clearEmptyStateHosting()
            cancelJumpPump(notifyBinding: false)
            lastObservedBindingJumpID = nil
        }
        syncFactoryEnvironment()
        // 空态/欢迎页内容跟随 store（isReady、预设/工作区异步到达、选中态等）刷新；
        // hosting 可以复用，但 rootView 不能停在首帧快照上。
        if !sessionChanged, let hosting = emptyStateHosting {
            hosting.rootView = newInput.makeEmptyStateContent()
        }

        listController.reducesMotion = newInput.listReduceMotion
        listController.fontScale = newInput.fontScale
        let bottomObstruction = newInput.bottomObstruction
        let topContentInset = newInput.topContentInset
        if hasAppliedFirstBundle {
            // updateUIViewController 正处在 SwiftUI 视图更新栈内：inset/offset 改动静默到下一 main 拍，
            // 与 applyRows/updateRows 的 main.async flush 同口径，避免同步触发 UIKit 重排/重入。
            DispatchQueue.main.async { [weak self] in
                self?.listController.updateInsets(bottomObstruction: bottomObstruction,
                                                  topContentInset: topContentInset,
                                                  topPaddingConstant: 12)
            }
        } else {
            // 首帧必须在首次布局/贴底前拿到 inset。
            listController.updateInsets(bottomObstruction: bottomObstruction,
                                        topContentInset: topContentInset,
                                        topPaddingConstant: 12)
        }
        listController.updateHistoryAvailability(hasMoreHistory: newInput.hasMoreHistory,
                                                 canLoadOlderHistory: newInput.canLoadOlderHistory)
        revealCoordinator.rate = newInput.revealRate
        revealCoordinator.reduceMotion = newInput.revealReduceMotion

        // 外部绑定跳转：仅当绑定值变化时启动一次泵（泵内部跳转执行后回调 onJumpCompleted 清绑定）。
        if newInput.jumpRequestID != lastObservedBindingJumpID {
            lastObservedBindingJumpID = newInput.jumpRequestID
            if let target = newInput.jumpRequestID {
                startJumpFlow(targetID: target, bindingDriven: true)
            } else if jumpIsBindingDriven {
                cancelJumpPump(notifyBinding: true)
            }
        }

        if let request = newInput.commandRequest, request.serial != lastCommandSerial {
            lastCommandSerial = request.serial
            handleExternalCommand(request.command)
        }
        // 即使只是键盘/滚动/标题渐变，以上命令、inset、空态和授权闭包也已更新；无需再走全表 mapper。
        if needsRows || !detailCandidateIDs.isEmpty { scheduleRebuild() }
    }

    private func handleExternalCommand(_ command: HMChatListCommand) {
        switch command {
        case .scrollToBottom(let animated):
            if jumpOriginalTargetID != nil { cancelJumpPump(notifyBinding: true) }
            listController.executeExternalCommand(.scrollToBottom(animated: animated))
        case .revealInitialBottom:
            listController.executeExternalCommand(.revealInitialBottom)
        case .retryLoadOlder:
            listController.executeExternalCommand(.retryLoadOlder)
        case .jumpToMessage(let id):
            startJumpFlow(targetID: id, bindingDriven: input?.jumpRequestID == id)
        }
    }

    private func syncFactoryEnvironment() {
        guard let input else { return }
        HMNativeSectionViewFactory.configureEnvironment(
            scale: input.fontScale,
            imageProvider: { [weak self] item in self?.imageForItem(item) ?? nil },
            onOpenLink: { [weak self] url in self?.openLink(url) },
            onCopyCode: { text in
                UIPasteboard.general.string = text
                HMHaptics.success()
            })
        HMNativeSectionViewFactory.configureMarkdownRevealProvider { [weak self] messageID in
            self?.revealCoordinator.revealState(for: messageID)
        }
    }

    // MARK: 模型增量重建与提交（异步 main 拍合并）

    private func scheduleRebuild() {
        guard input != nil, isViewLoaded, !rebuildScheduled else { return }
        rebuildScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.rebuildScheduled = false
            self.performRebuild()
        }
    }

    /// headerReveal 是 SwiftUI 状态；不在 table offset 写入/滚动回调栈内同步发布，按 main 拍合并一次。
    private func scheduleHeaderReveal(_ distance: CGFloat) {
        pendingHeaderRevealDistance = distance
        guard !headerRevealScheduled else { return }
        headerRevealScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.headerRevealScheduled = false
            guard let pending = self.pendingHeaderRevealDistance else { return }
            self.pendingHeaderRevealDistance = nil
            self.input?.onHeaderScrolled(pending)
        }
    }

    private func performRebuild() {
        guard let input, isViewLoaded else { return }
        let table = listController.tableView
        // 滚动中默认仍跳过全量模型量高与揭示文档同步（input 已更新、命令与跳转泵不受影响），避免
        // 上滑历史时每帧 headerReveal 等 SwiftUI 更新触发全表增量重建而卡顿。历史加载在途且最旧可见
        // 消息变化时立即重建，控制器再判断是否可在滚动中插入。最新端流式追加和状态行变化不会放行。
        // 揭示游标由协调器自带 CADisplayLink 继续推进；恢复时 HMStreamRevealQueue.sync 按 unit 身份+单元内进度
        // reanchor 到新全文，继续匀速打字，不 snap 全文也不卡在旧半截。会话切换/首帧不限流。
        let historyRowsArrived = input.oldestVisibleMessageID != lastBuiltOldestMessageID
        let historyLoadInFlight = historyLoadTask != nil
        if hasAppliedFirstBundle, input.revealScope == appliedScope, appliedViewportWidth > 0.5,
           !(historyRowsArrived && historyLoadInFlight) {
            if table.isDragging || table.isDecelerating {
                scrollDeferredRebuild = true
                return
            }
        }
        if scrollDeferredRebuild { scrollDeferredRebuild = false }
        guard table.bounds.width > 1, view.bounds.width > 1 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in self?.scheduleRebuild() }
            return
        }
        let width = table.bounds.width
        let availableHeight = max(0, table.bounds.height - listController.appliedInsetTop - listController.appliedInsetBottom)

        // 只传有盒子的状态。普通历史行缺省为已落定，不把每次翻页的全部 UUID 累积到第二份字典。
        let revealSettledByID = revealCoordinator.settledStates
        let forceReloadAll = width != appliedViewportWidth && appliedViewportWidth > 0.5

        var bundle = input.makeBundle(width, availableHeight,
                                      localFlags, localChoices, localActivitySteps,
                                      revealSettledByID, rowCache, forceReloadAll)
        // 快速自动补页沿用已显示的透明栏。保留旧 token，慢请求到时重建即可命中真实 loading。
        if historySpinnerDelay != nil, let previous = rowCache[.historyBar],
           case .historyBar(let oldBar)? = previous.model.sections.first?.payload,
           oldBar.mode == .transparentPlaceholder, bundle.models.last?.id == .historyBar,
           case .historyBar(let bar)? = bundle.models.last?.sections.first?.payload, bar.mode == .loading,
           !forceReloadAll, previous.layout.fontScale == input.fontScale {
            let index = bundle.models.count - 1
            bundle.models[index] = previous.model
            bundle.cache[.historyBar] = previous
            if bundle.changedIndices.last == index { bundle.changedIndices.removeLast() }
        }

        // 同步流式揭示队列（只喂顶层正文 markdown）。若某条 settled 状态在本次 sync 后翻转，
        // 只对这几行调 makeSingleRow 原地补丁，保证提交的 footer.revealed 不滞后一拍，又不二次全量映射。
        let now = CACurrentMediaTime()
        revealCoordinator.setTailMessage(input.streamTailMessageID, now: now)
        var changedLayouts: [HMNativeRowID: HMNativeRowLayout] = [:]
        changedLayouts.reserveCapacity(bundle.changedIndices.count)
        for index in bundle.changedIndices {
            let row = bundle.models[index]
            guard let entry = bundle.cache[row.id] else { continue }
            changedLayouts[row.id] = entry.layout
            guard let messageID = row.messageUUID else { continue }
            // 最终落盘可能以纯工具/空文替换流式残文，没有 markdown 可通知协调器排水。
            // 只清确实已落盘且无正文的行；临时折叠不能丢掉仍在生成的游标。
            if !entry.token.revealSettled, entry.token.message?.sourceSeq != nil,
               entry.token.message?.text.isEmpty == true, !listController.rowHasMarkdownSection(row) {
                revealCoordinator.removeMessage(messageID)
                listController.clearCachedReveal(messageID: messageID)
                scheduleRebuild() // 下一拍按历史默认落定态恢复可能保留的用量页脚。
                continue
            }
            for section in row.sections {
                guard case .markdown(let doc, let isStreaming) = section.payload else { continue }
                let isTail = input.streamTailMessageID == messageID
                let state = revealCoordinator.updateMessage(messageID: messageID, document: doc,
                                                            isStreaming: isStreaming, isTail: isTail,
                                                            turn: entry.token.message?.turn, now: now)
                if state == nil { listController.clearCachedReveal(messageID: messageID) }
                else if listController.revealByMessage[messageID] == nil {
                    // 折叠后重新挂载，游标未变化时协调器不会重发事件；首个布局也必须拿到当前快照。
                    listController.updateStreamingReveal(messageID: messageID, reveal: state)
                }
                let afterSettled = revealCoordinator.isSettled(messageID)
                var token = entry.token
                if token.revealSettled != afterSettled {
                    let frozenTopGap = rowCache[.message(messageID)]?.model.topGap
                    if let pair = input.makeSingleRow(messageID, afterSettled, width, frozenTopGap, localActivitySteps) {
                        token.revealSettled = afterSettled
                        bundle.models[index] = pair.model
                        bundle.cache[row.id] = HMNativeCachedRow(token: token, model: pair.model, layout: pair.layout)
                        changedLayouts[row.id] = pair.layout
                    }
                }
                break
            }
        }
        currentModels = bundle.models
        rowCache = bundle.cache
        let changedIDs = Set(changedLayouts.keys)

        let sessionChanged = appliedScope != nil && appliedScope != input.revealScope
        let firstBuild = !hasAppliedFirstBundle
        let scaleChanged = (abs(appliedFontScale - input.fontScale) > 0.001 || forceReloadAll) && !firstBuild
        let structureChanged = !bundle.models.elementsEqual(listController.geometry.items, by: { $0.id == $1 })
        if structureChanged || firstBuild || sessionChanged || listController.pendingStructural != nil {
            lastBuiltMessageIDs = Set(bundle.models.lazy.compactMap { $0.messageUUID != nil ? $0.id : nil })
            lastBuiltOldestMessageID = bundle.models.last(where: { $0.messageUUID != nil })?.id
        }

        appliedScope = input.revealScope
        appliedFontScale = input.fontScale
        appliedViewportWidth = width
        hasAppliedFirstBundle = true

        if sessionChanged || firstBuild {
            listController.applyRows(bundle.models,
                                     reason: sessionChanged ? .sessionSwitch : .initial,
                                     following: true, precomputedLayouts: changedLayouts,
                                     initialReveals: revealCoordinator.activeStates)
        } else if scaleChanged {
            listController.applyRows(bundle.models, reason: .reloadAll,
                                     following: listController.following ? true : nil,
                                     precomputedLayouts: changedLayouts)
        } else if structureChanged || listController.pendingStructural != nil {
            // 目标被折叠后，即使 ID 恢复到已提交列表，也要覆盖尚未提交的旧结构。
            let reason: HMNativeRowsUpdateReason = historyRowsArrived && historyLoadInFlight ? .historyAppend : .replace
            listController.applyRows(bundle.models, reason: reason, following: nil,
                                     precomputedLayouts: changedLayouts, refreshRowIDs: changedIDs)
        } else if !changedIDs.isEmpty {
            let changedRows = bundle.changedIndices.map { bundle.models[$0] }
            listController.updateRows(changedRows, precomputedLayouts: changedLayouts,
                                      changedRowIDs: changedIDs)
        }
        if let pending = pendingHistoryOutcome, pending.targetOldest == nil,
           let target = currentHistoryTarget(oldestBefore: pending.oldestBefore, messageIDsBefore: pending.messageIDsBefore) {
            pendingHistoryOutcome?.targetOldest = target
            beginHistoryCommitWait()
        } else if let pending = pendingHistoryOutcome, let target = pending.targetOldest,
                  !lastBuiltMessageIDs.contains(target),
                  !listController.rows.contains(where: { $0.id == target }) {
            // 目标行在提交前被折叠/删除：同页其它新增历史行可能仍在，先改等新的最旧可见新增行；
            // 确认没有可等待的新增行后才收口，避免提前释放加载锁重新积压下一页。
            if let replacement = currentHistoryTarget(oldestBefore: pending.oldestBefore,
                                                      messageIDsBefore: pending.messageIDsBefore) {
                pendingHistoryOutcome?.targetOldest = replacement
                beginHistoryCommitWait()
            } else {
                finishHistoryLoadOutcome(addedRows: false)
            }
        }

        runAutoDetailLoads(changedIDs: changedIDs)
        updateRunningTimerState()
    }

    /// P1-B：对 expanded && needsDetailLoad 自动去重上行加载（无需 cell 参与，绝不每 tick 重发）。
    private func runAutoDetailLoads(changedIDs: Set<HMNativeRowID>) {
        guard let input else { return }
        var needed = Set<String>()
        // 未变化且上次没有待拉详情的历史行无需再展开所有 member。保留上次候选以重试、去重和清理已删除行。
        let candidates = detailCandidateIDs.union(changedIDs)
        detailCandidateIDs.removeAll(keepingCapacity: true)
        for rowID in candidates {
            guard let row = rowCache[rowID]?.model else { continue }
            for section in row.sections {
                if case .flowItem(.group(let group)) = section.payload {
                    for member in group.members where member.expanded && member.needsDetailLoad {
                        detailCandidateIDs.insert(rowID)
                        let key = detailKey(stepID: member.id, turn: member.turn)
                        needed.insert(key)
                        if !detailRequestedKeys.contains(key) {
                            if input.loadStepDetail(member.id, member.turn, row.messageUUID) {
                                detailRequestedKeys.insert(key)
                            }
                        }
                    }
                }
                if case .activityGroup(let group) = section.payload, group.isExpanded {
                    for step in group.steps where step.expanded && step.needsDetailLoad {
                        detailCandidateIDs.insert(rowID)
                        let key = detailKey(stepID: step.id, turn: nil)
                        needed.insert(key)
                        if !detailRequestedKeys.contains(key) {
                            if input.loadStepDetail(step.id, nil, row.messageUUID) {
                                detailRequestedKeys.insert(key)
                            }
                        }
                    }
                }
            }
        }
        detailRequestedKeys.formIntersection(needed)
    }

    private func detailKey(stepID: String, turn: Int?) -> String {
        "\(stepID)|\(turn.map(String.init) ?? "-")"
    }

    // MARK: 视图与图片

    private func buildSectionView(payload: HMNativeRowSection.Payload,
                                  rowMessageID: UUID?,
                                  action: @escaping (HMNativeRowAction) -> Void) -> UIView {
        guard input != nil else { return UIView(frame: .zero) }
        syncFactoryEnvironment()
        let rawW = listController.tableView.bounds.width > 1
            ? listController.tableView.bounds.width : max(1, view.bounds.width)
        let contentWidth = HMNativeRowHeightCalculator.contentColumn(viewportWidth: rawW).width
        return HMNativeSectionViewFactory.makeView(
            for: payload, rowMessageID: rowMessageID, contentWidth: contentWidth, action: action)
    }

    private func imageForItem(_ item: HMNativeImageItem) -> UIImage? {
        if let cached = imageCache[item.id] { return cached }
        if let preloaded = input?.preloadedImage(item.id) {
            imageCache[item.id] = preloaded
            return preloaded
        }
        requestImageAsync(item.id)
        return nil
    }

    private func requestImageAsync(_ imageID: String) {
        guard let input, !inFlightImageIDs.contains(imageID) else { return }
        guard let data = input.imageData(imageID), !data.isEmpty else { return }
        inFlightImageIDs.insert(imageID)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = HMAttachmentThumbnail.image(for: data, maxPixelSize: 640, cacheKey: imageID)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.inFlightImageIDs.remove(imageID)
                if let image {
                    self.imageCache[imageID] = image
                    self.refreshVisibleRowsContainingImage(imageID)
                }
            }
        }
    }

    private func refreshVisibleRowsContainingImage(_ imageID: String) {
        let affected = currentModels.filter { row in
            row.sections.contains { section in
                switch section.payload {
                case .images(let grid, _):
                    return grid.items.contains { $0.id == imageID } || grid.moreTileItem?.id == imageID
                case .userBubble(let bubble):
                    if let grid = bubble.images {
                        return grid.items.contains { $0.id == imageID } || grid.moreTileItem?.id == imageID
                    }
                    return false
                default:
                    return false
                }
            }
        }
        if !affected.isEmpty {
            var precomputed: [HMNativeRowID: HMNativeRowLayout] = [:]
            for row in affected {
                if let layout = rowCache[row.id]?.layout { precomputed[row.id] = layout }
            }
            listController.updateRows(affected, precomputedLayouts: precomputed,
                                      changedRowIDs: Set(affected.map { $0.id }))
        }
    }

    // MARK: 深历史跳转泵（切会话/取消/用户拖动中断，hasMore=false 终止，超时/错误提示）

    private func startJumpFlow(targetID: UUID, bindingDriven: Bool) {
        cancelJumpPump(notifyBinding: false)
        let runID = jumpRunSerial
        jumpIsBindingDriven = bindingDriven
        jumpOriginalTargetID = targetID

        jumpPumpTask = Task { @MainActor [weak self] in
            guard let self, let startInput = self.input, self.jumpRunSerial == runID else { return }
            let sessionAtStart = startInput.sessionKey
            guard self.isJumpValid(targetID: targetID, sessionAtStart: sessionAtStart,
                                   runID: runID, bindingDriven: bindingDriven) else {
                self.cancelJumpPump(notifyBinding: true)
                return
            }
            startInput.onJumpBegan() // 离开 SwiftUI update 栈，且已核对代次、绑定和手势。

            var pages = 0
            var noProgressStreak = 0
            let deadline = CACurrentMediaTime() + 45

            // 阶段 1：把目标消息加载进 store（若已加载直接跳过）。
            while !startInput.jumpTargetInStore(targetID) {
                if !self.isJumpValid(targetID: targetID, sessionAtStart: sessionAtStart,
                                     runID: runID, bindingDriven: bindingDriven) {
                    await self.finishJumpAborted(targetID: targetID, runID: runID, showError: nil, clearBinding: true)
                    return
                }
                if self.listController.tableView.isTracking {
                    await self.finishJumpAborted(targetID: targetID, runID: runID, showError: nil, clearBinding: true)
                    return
                }
                if !startInput.jumpHasMoreHistory() {
                    await self.finishJumpAborted(
                        targetID: targetID, runID: runID,
                        showError: startInput.jumpErrorReason() ?? "已加载到最早历史，未找到目标消息。",
                        clearBinding: true)
                    return
                }
                if CACurrentMediaTime() > deadline || pages >= 120 {
                    await self.finishJumpAborted(targetID: targetID, runID: runID,
                                                 showError: "加载历史超时，请稍后重试跳转。", clearBinding: true)
                    return
                }
                if !startInput.jumpIsLoadingOlder() {
                    if startInput.jumpBusyBlocked() {
                        await self.finishJumpAborted(targetID: targetID, runID: runID,
                                                     showError: "当前正在处理回复，请稍后重试跳转。", clearBinding: true)
                        return
                    }
                    let loaded = await startInput.jumpLoadOlderPage()
                    if !self.isJumpValid(targetID: targetID, sessionAtStart: sessionAtStart,
                                         runID: runID, bindingDriven: bindingDriven) {
                        await self.finishJumpAborted(targetID: targetID, runID: runID, showError: nil, clearBinding: true)
                        return
                    }
                    pages += 1
                    if loaded || startInput.jumpTargetInStore(targetID) {
                        noProgressStreak = 0
                    } else {
                        noProgressStreak += 1
                        if noProgressStreak >= 3 {
                            let reason = startInput.jumpErrorReason()
                                ?? "加载更早的消息没有进展，无法定位该目标。"
                            await self.finishJumpAborted(targetID: targetID, runID: runID,
                                                         showError: reason, clearBinding: true)
                            return
                        }
                    }
                    do { try await Task.sleep(for: .milliseconds(noProgressStreak > 0 ? 200 : 30)) } catch { return }
                } else {
                    do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                }
            }

            // 阶段 2：解析 user 锚点并等待 SwiftUI plan → 原生行提交。
            let anchor = startInput.jumpResolveAnchor(targetID) ?? targetID
            let rowID = HMNativeRowID.message(anchor)
            var visibleInTable = self.listController.geometry.index(of: rowID) != nil
            for _ in 0..<60 where !visibleInTable {
                if !self.isJumpValid(targetID: targetID, sessionAtStart: sessionAtStart,
                                     runID: runID, bindingDriven: bindingDriven) {
                    await self.finishJumpAborted(targetID: targetID, runID: runID, showError: nil, clearBinding: true)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                visibleInTable = self.listController.geometry.index(of: rowID) != nil
            }

            guard self.isJumpValid(targetID: targetID, sessionAtStart: sessionAtStart,
                                   runID: runID, bindingDriven: bindingDriven) else {
                await self.finishJumpAborted(targetID: targetID, runID: runID, showError: nil, clearBinding: true)
                return
            }
            guard visibleInTable else {
                await self.finishJumpAborted(
                    targetID: targetID, runID: runID,
                    showError: "目标消息当前不可见（可能已被折叠）。", clearBinding: true)
                return
            }

            // 交给 controller 一次性跳到 topContentInset + 10（完成回调 didCompleteJump 清 binding / 恢复状态）。
            self.submittedJumpAnchor = anchor
            self.listController.executeExternalCommand(.jumpToMessage(anchor))
            self.jumpPumpTask = nil
        }
    }

    @MainActor
    private func isJumpValid(targetID: UUID, sessionAtStart: String, runID: Int,
                             bindingDriven: Bool) -> Bool {
        guard let input = self.input, !Task.isCancelled, self.jumpRunSerial == runID,
              !listController.tableView.isDragging, input.sessionKey == sessionAtStart,
              jumpOriginalTargetID == targetID else { return false }
        if bindingDriven { return input.isJumpBindingActive(targetID) }
        return true
    }

    private func cancelJumpPump(notifyBinding: Bool) {
        jumpRunSerial &+= 1
        jumpPumpTask?.cancel()
        jumpPumpTask = nil
        if submittedJumpAnchor != nil { listController.invalidateHostJump() }
        submittedJumpAnchor = nil
        jumpIsBindingDriven = false
        let oldTarget = jumpOriginalTargetID
        jumpOriginalTargetID = nil
        guard notifyBinding, let oldTarget else { return }
        let generation = jumpRunSerial
        DispatchQueue.main.async { [weak self] in
            guard let self, self.jumpRunSerial == generation else { return }
            self.input?.clearJumpRequest(oldTarget)
            self.input?.onJumpAborted(oldTarget)
        }
    }

    private func finishJumpAborted(targetID: UUID,
                                   runID: Int,
                                   showError: String?,
                                   clearBinding: Bool) async {
        guard jumpRunSerial == runID else { return }
        let sessionChanged = input?.sessionKey != appliedSessionKey
        jumpPumpTask = nil
        jumpIsBindingDriven = false
        jumpOriginalTargetID = nil
        input?.onJumpAborted(targetID)
        if clearBinding && !sessionChanged { input?.clearJumpRequest(targetID) }
        if let showError, !sessionChanged, viewIfLoaded?.window != nil {
            let alert = UIAlertController(title: "无法跳转", message: showError, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
        }
    }

    // MARK: 预取（单飞 + canLoadOlderHistory 门禁）

    private func resetHistoryLoad() {
        listController.cancelPrefetchPump()
        historySpinnerDelay?.cancel()
        historySpinnerDelay = nil
        historyLoadSerial &+= 1
        historyLoadTask?.cancel()
        historyLoadTask = nil
        historyOutcomeFallbackTask?.cancel()
        historyOutcomeFallbackTask = nil
        pendingHistoryOutcome = nil
        lastBuiltOldestMessageID = nil
        lastBuiltMessageIDs.removeAll()
    }

    /// 请求前已显示过的消息不会成为新增目标，即使折叠或删除使它变成了最旧消息。
    private func currentHistoryTarget(oldestBefore: HMNativeRowID?, messageIDsBefore: Set<HMNativeRowID>) -> HMNativeRowID? {
        guard let oldestBefore, let target = lastBuiltOldestMessageID,
              target != oldestBefore, !messageIDsBefore.contains(target) else { return nil }
        return target
    }

    var historyRequestBlocked: Bool {
        if historyLoadTask != nil || jumpOriginalTargetID != nil || input == nil || input?.sessionKey != appliedSessionKey {
            return true
        }
        // 无旧消息基线时不能把流式首行认作分页成功。即使空页兜底已结束，也等新边界真正提交。
        if let oldest = lastBuiltOldestMessageID, listController.geometry.index(of: oldest) == nil { return true }
        return false
    }

    private func runHistoryLoad(manual: Bool) {
        guard let input, !historyRequestBlocked, !input.isOlderHistoryStoreBusy(), !input.jumpIsLoadingOlder(), input.jumpHasMoreHistory() else { return }
        guard input.hasMoreHistory, manual || input.canLoadOlderHistory else { return }
        listController.cancelPrefetchPump()
        let sessionAtStart = input.sessionKey
        let oldestBefore = lastBuiltOldestMessageID
        let messageIDsBefore = lastBuiltMessageIDs
        historyLoadSerial &+= 1
        let serial = historyLoadSerial
        if !manual {
            historySpinnerDelay = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self, !Task.isCancelled, self.historyLoadSerial == serial else { return }
                self.historySpinnerDelay = nil
                if self.input?.jumpIsLoadingOlder() == true { self.scheduleRebuild() }
            }
        }
        historyLoadTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let receipt = HistoryLoadContext.Receipt()
            let progressed = await HistoryLoadContext.$receipt.withValue(receipt) { await input.loadOlderPageAsync(manual) }
            let busyAtReturn = input.isOlderHistoryStoreBusy() || receipt.deferred
            guard let self, !Task.isCancelled, self.historyLoadSerial == serial else { return }
            self.historySpinnerDelay?.cancel()
            self.historySpinnerDelay = nil
            guard self.input?.sessionKey == sessionAtStart else {
                self.historyLoadTask = nil
                return
            }
            let target = self.currentHistoryTarget(oldestBefore: oldestBefore, messageIDsBefore: messageIDsBefore)
            self.pendingHistoryOutcome = PendingHistoryOutcome(
                serial: serial, sessionKey: sessionAtStart, progressed: progressed, deferredByStoreBusy: busyAtReturn,
                oldestBefore: oldestBefore, messageIDsBefore: messageIDsBefore, targetOldest: target)
            if target != nil {
                self.beginHistoryCommitWait()
            } else {
                self.scheduleHistoryOutcomeFallback()
            }
        }
    }

    /// 目标可能在加载请求返回前已提交，先按同一条件确认一次，否则持锁等待控制器回调。
    private func beginHistoryCommitWait() {
        historyOutcomeFallbackTask?.cancel()
        historyOutcomeFallbackTask = nil
        didCommitStructuralUpdate()
    }

    private func scheduleHistoryOutcomeFallback() {
        historyOutcomeFallbackTask?.cancel()
        let serial = historyLoadSerial
        historyOutcomeFallbackTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard let self, self.historyLoadSerial == serial,
                  let pending = self.pendingHistoryOutcome, pending.targetOldest == nil else { return }
            // 等待已排队的重建或尚未同步的最旧消息，避免提前按空页续拉。
            if self.rebuildScheduled || self.input?.oldestVisibleMessageID != self.lastBuiltOldestMessageID {
                self.scheduleHistoryOutcomeFallback()
                return
            }
            self.finishHistoryLoadOutcome(addedRows: false)
        }
    }

    private func finishHistoryLoadOutcome(addedRows: Bool) {
        guard let pending = pendingHistoryOutcome else { return }
        pendingHistoryOutcome = nil
        historyOutcomeFallbackTask?.cancel()
        historyOutcomeFallbackTask = nil
        historyLoadTask = nil
        guard historyLoadSerial == pending.serial, let input, input.sessionKey == pending.sessionKey else { return }
        // 错误/是否还有更早历史以记账时的实时 store 为准；错误只由 olderHistoryError 非空判定。
        let hasMore = input.jumpHasMoreHistory()
        let reason = input.jumpErrorReason() ?? ""
        // 请求前/中途 store 变忙或被 refresh/取消取代：不是真空页，不记空页退避/暂停；稍后按可用性重试。
        guard let progress = HistoryLoadContext.policyProgress(progressed: pending.progressed, addedRows: addedRows,
            deferred: pending.deferredByStoreBusy || input.isOlderHistoryStoreBusy()) else {
            listController.cancelPrefetchPump()
            listController.schedulePrefetchPumpIfNeeded(after: 0.25)
            return
        }
        // 策略的旧参数名 addedRows 仅用于空页记账；游标推进也扣一次正常预算，不制造可见锚点。
        listController.reportHistoryLoadOutcome(addedRows: progress,
                                                hasError: !reason.isEmpty, hasMore: hasMore)
    }

    // MARK: 链接与模态 sheet

    private func openLink(_ url: URL) {
        guard let input else { return }
        switch HMLinkOpenPolicy.route(for: url, mode: input.linkOpenMode) {
        case .inAppSidebar(let target):
            let safari = SFSafariViewController(url: target)
            safari.modalPresentationStyle = .pageSheet
            present(safari, animated: true)
        case .defaultBrowser(let target):
            UIApplication.shared.open(target)
        case .system:
            UIApplication.shared.open(url)
        case .reject:
            break
        }
    }

    private func currentDayStart() -> Date {
        Calendar.current.startOfDay(for: Date())
    }

    private func presentUsageSheet(totalTokens: Int, time: Date) {
        let root = AnyView(TurnUsageDetailSheet(totalTokens: totalTokens, time: time)
            .environment(\.hmDayStart, currentDayStart()))
        let hosting = UIHostingController(rootView: root)
        if let sheet = hosting.sheetPresentationController {
            sheet.detents = [.custom { _ in 130 }]
            sheet.prefersGrabberVisible = true
        }
        present(hosting, animated: true)
    }

    private func presentCompactionSheet(text: String) {
        guard let settings = input?.settings else { return }
        let root = AnyView(NavigationStack {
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
                    Button("关闭") { [weak self] in self?.dismiss(animated: true) }
                }
            }
        }
        .environmentObject(settings)
        .environment(\.hmDayStart, currentDayStart()))

        let hosting = UIHostingController(rootView: root)
        if let sheet = hosting.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(hosting, animated: true)
    }

    private func presentFullToolOutput(title: String, text: String) {
        let vc = HMNativeFullTextViewController(title: title, text: text)
        let nav = UINavigationController(rootViewController: vc)
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    private func clearEmptyStateHosting() {
        // 先让已挂载的 cell 放弃对旧 hosting.view 的强引用，避免 session 切换/空态重建时
        // 旧 cell 又把已经 removeFromParent 的 view 塞回视图树（UIKit containment 断言）。
        if isViewLoaded {
            for case let cell as HMNativeRowCell in listController.tableView.visibleCells {
                cell.removeEmptyStateViewIfNeeded()
            }
        }
        if let hosting = emptyStateHosting {
            hosting.willMove(toParent: nil)
            hosting.view.removeFromSuperview()
            hosting.removeFromParent()
            emptyStateHosting = nil
        }
    }

    private func ensureEmptyStateHosting() -> UIHostingController<AnyView>? {
        if let existing = emptyStateHosting { return existing }
        guard let input else { return nil }
        let hosting = input.makeEmptyStateViewController()
        emptyStateHosting = hosting
        // 空态宿主视图最终被挂进表格 cell；cell 的视图层级归 listController（tableView 的 owner），
        // UIKit 要求子 VC 的 parent 必须是实际承载其视图的 VC，因此挂到 listController 而不是 Host。
        listController.addChild(hosting)
        hosting.view.backgroundColor = .clear
        hosting.didMove(toParent: listController)
        return hosting
    }

    // MARK: 共享 1s 时钟（仅驱动运行状态文案；retry 倒计时不由此时钟刷新）

    private func updateRunningTimerState() {
        let needsClock = rowCache[.runningStatus]?.model.sections.contains { section in
            if case .runningStatus(let model) = section.payload { return model.active }
            return false
        } ?? false
        if needsClock && runningTimer == nil {
            // block + weak self：target/selector 版会让 RunLoop → Timer → self 形成强引用环，tearDown 前不会 deinit。
            let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.runningTimerFired() }
            }
            timer.tolerance = 0.05
            RunLoop.main.add(timer, forMode: .common)
            runningTimer = timer
        } else if !needsClock, let timer = runningTimer {
            timer.invalidate()
            runningTimer = nil
        }
    }

    @objc private func runningTimerFired() {
        let now = Date()
        for case let cell as HMNativeRowCell in listController.tableView.visibleCells {
            guard cell.representedRowID == .runningStatus, let row = rowCache[.runningStatus]?.model else { continue }
            for section in row.sections {
                if case .runningStatus(let model) = section.payload {
                    let text = OfficialTurnDisplay.runningIndicator(startedAt: model.startedAt, now: now)
                    for item in cell.mountedSections.values {
                        if let statusView = item.view as? HMNativeRunningStatusView {
                            statusView.update(statusText: text)
                        }
                    }
                }
            }
        }
    }

    // MARK: HMNativeTimelineTableControllerDelegate

    func didTrigger(_ action: HMNativeRowAction) { handleAction(action) }
    func didChangeFollowing(_ following: Bool) { input?.onFollowBottomChange(following) }
    func didChangeScrolling(_ scrolling: Bool) {
        input?.onScrollingChange(scrolling)
        if !scrolling, scrollDeferredRebuild {
            scrollDeferredRebuild = false
            scheduleRebuild()
        }
    }

    func didCommitStructuralUpdate() {
        guard let target = pendingHistoryOutcome?.targetOldest,
              listController.rows.contains(where: { $0.id == target }) else { return }
        finishHistoryLoadOutcome(addedRows: true)
    }

    func didBeginUserDrag() {
        if jumpOriginalTargetID != nil { cancelJumpPump(notifyBinding: true) }
    }
    func didAbortJump(id: UUID) {
        if submittedJumpAnchor == id { cancelJumpPump(notifyBinding: true) }
    }
    func didCompleteJump(id: UUID, atBottom: Bool) {
        guard submittedJumpAnchor == id, let original = jumpOriginalTargetID else { return }
        if jumpIsBindingDriven, input?.isJumpBindingActive(original) != true {
            cancelJumpPump(notifyBinding: true)
            return
        }
        submittedJumpAnchor = nil
        jumpIsBindingDriven = false
        jumpOriginalTargetID = nil
        input?.onJumpCompleted(original, atBottom)
        if UIAccessibility.isVoiceOverRunning,
           let cell = listController.tableView.visibleCells.first(where: {
               ($0 as? HMNativeRowCell)?.representedRowID == HMNativeRowID.message(id)
           }) {
            UIAccessibility.post(notification: .layoutChanged, argument: cell)
        }
    }

    func requestOlderHistory(manual: Bool) {
        runHistoryLoad(manual: manual)
    }
    func didChangePullArmed(_ armed: Bool) {
        listController.applyPullArmedPresentation(armed)
        input?.onPullArmedChange(armed)
    }
    func requestLoadForJump(id: UUID) {
        // 已交接的锚点若在 flush 前折叠，保留原始目标，等控制器超时/恢复，不另起同锚点的泵。
        if submittedJumpAnchor != id { startJumpFlow(targetID: id, bindingDriven: input?.isJumpBindingActive(id) ?? false) }
    }

    // MARK: 行内动作分发

    private func handleAction(_ action: HMNativeRowAction) {
        guard let input else { return }
        switch action {
        case .toggleTurnHeader(let turn):
            let key = "\(input.sessionKey)|\(turn)"
            let rowExpanded: Bool? = currentModels
                .first(where: { $0.sections.contains { if case .turnHeader(let m) = $0.payload { return m.turn == turn }; return false } })?
                .sections.compactMap { if case .turnHeader(let m) = $0.payload { return m.expanded }; return nil }.first
            let current = input.turnChoices[key] ?? rowExpanded ?? true
            input.setTurnChoice(turn, !current)
            scheduleRebuild()

        case .toggleProcessGroup(let groupID):
            let key = HMChatRowDisclosureKey.processGroupOpen(scope: input.sessionKey, groupID: groupID)
            let next = !(localFlags[key] ?? false)
            localFlags[key] = next
            input.setFlag(key, next)
            scheduleRebuild()

        case .toggleReasoning(let stepID, let turn):
            let key = HMChatRowDisclosureKey.reasoningExpanded(scope: input.sessionKey, stepID: stepID)
            let next = !(localFlags[key] ?? false)
            localFlags[key] = next
            input.setFlag(key, next)
            if next {
                detailRequestedKeys.remove(detailKey(stepID: stepID, turn: turn))
            }
            scheduleRebuild()

        case .toggleTool(let stepID, let turn):
            let key = HMChatRowDisclosureKey.toolExpanded(scope: input.sessionKey, stepID: stepID)
            let next = !(localFlags[key] ?? false)
            localFlags[key] = next
            input.setFlag(key, next)
            if next {
                detailRequestedKeys.remove(detailKey(stepID: stepID, turn: turn))
            }
            scheduleRebuild()

        case .toggleRetry(let retryID):
            let key = HMChatRowDisclosureKey.retryExpanded(scope: input.sessionKey, retryID: retryID)
            let next = !(localFlags[key] ?? false)
            localFlags[key] = next
            input.setFlag(key, next)
            scheduleRebuild()

        case .toggleActivityGroup(let messageID):
            let key = HMChatRowDisclosureKey.activityChoice(scope: input.sessionKey, messageID: messageID)
            let group = currentModels.first(where: { $0.id == HMNativeRowID.message(messageID) })?
                .sections.compactMap { section -> HMNativeActivityGroupModel? in
                    if case .activityGroup(let model) = section.payload { return model }
                    return nil
                }.first
            let next = !(group?.isExpanded ?? false)
            localChoices[key] = next
            input.setChoice(key, next)
            scheduleRebuild()

        case .toggleActivityStep(let groupKey, let stepID):
            var effectiveGroupKey = groupKey
            if effectiveGroupKey.isEmpty {
                for row in currentModels {
                    var found = false
                    for section in row.sections {
                        if case .activityGroup(let group) = section.payload,
                           group.steps.contains(where: { $0.id == stepID }) {
                            effectiveGroupKey = group.id
                            found = true
                            break
                        }
                    }
                    if found { break }
                }
            }
            guard !effectiveGroupKey.isEmpty else { return }
            let compound = "\(effectiveGroupKey)#\(stepID)"
            let nowExpanded = !(localActivitySteps[compound] ?? false)
            localActivitySteps[compound] = nowExpanded
            if nowExpanded {
                // 下次 rebuild 后 runAutoDetailLoads 会按展开状态 + needsDetailLoad 自动拉详情（旧 Activity 行为）。
                detailRequestedKeys.remove(detailKey(stepID: stepID, turn: nil))
            }
            scheduleRebuild()

        case .toggleImagesExpanded(let messageID):
            let key = HMChatRowDisclosureKey.imagesExpanded(scope: input.sessionKey, messageID: messageID)
            let next = !(localFlags[key] ?? false)
            localFlags[key] = next
            input.setFlag(key, next)
            scheduleRebuild()

        case .loadOlderSteps(let messageID):
            if !input.loadOfficialOlder(messageID) { _ = input.loadActivityOlder(messageID) }

        case .loadStepDetail(let stepID, let turn, let rowMessageID):
            detailRequestedKeys.remove(detailKey(stepID: stepID, turn: turn))
            _ = input.loadStepDetail(stepID, turn, rowMessageID)

        case .loadFullToolOutput(let stepID, let rowMessageID):
            presentFullToolOutput(title: "工具输出", text: input.fullToolOutput(stepID, rowMessageID) ?? "")

        case .copyMessage(let messageID):
            input.copyMessage(messageID)

        case .openUsageDetail(let totalTokens, let time):
            presentUsageSheet(totalTokens: totalTokens, time: time)

        case .openImage(let imageID, let messageID):
            input.openImage(imageID, messageID)

        case .openCompactionSummary(_, let text):
            presentCompactionSheet(text: text)

        case .loadOlderHistory:
            requestOlderHistory(manual: true)

        case .retryLoadOlderHistory:
            listController.executeExternalCommand(.retryLoadOlder)
        }
    }
}
