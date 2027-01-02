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

struct HMNativeTimelineBundleData {
    let models: [HMNativeRowModel]
    let layouts: [HMNativeRowLayout]
    let changedRowIDs: Set<HMNativeRowID>
    let cache: [HMNativeRowID: HMNativeCachedRow]
}

@MainActor
struct HMNativeTimelineHostInput {
    let sessionKey: String
    let streamTailMessageID: UUID?
    /// 当前 plan 的行数；历史页到达导致行数变化时，即使正在拖动也允许一次即时 rebuild。
    let visibleRowCount: Int
    let fontScale: CGFloat
    let linkOpenMode: LinkOpenMode
    let topContentInset: CGFloat
    let bottomObstruction: CGFloat
    let listReduceMotion: Bool
    let revealReduceMotion: Bool
    let revealRate: Double
    let hasMoreHistory: Bool
    let canLoadOlderHistory: Bool
    let turnChoices: [String: Bool]
    let disclosureFlags: [String: Bool]
    let disclosureChoices: [String: Bool]
    let commandRequest: HMChatListCommandRequest?
    let settings: AppSettings

    /// 行级增量映射（参数：width, availableHeight, flags, choices, activitySteps, settledMap, previousCache, forceReloadAll）。
    let makeBundle: (CGFloat, CGFloat, [String: Bool], [String: Bool], [String: Bool], [UUID: Bool],
                     [HMNativeRowID: HMNativeCachedRow], Bool) -> HMNativeTimelineBundleData
    /// 增量补丁单行（参数：messageID, revealSettled 覆盖值, viewportWidth），用于 reveal 同步后 settled 翻转的行。
    let makeSingleRow: (UUID, Bool?, CGFloat, CGFloat?) -> (model: HMNativeRowModel, layout: HMNativeRowLayout)?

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
    private var appliedSessionKey: String?
    private var appliedFontScale: CGFloat = -1
    private var appliedViewportWidth: CGFloat = -1
    private var lastBuiltRowCount = 0
    private var hasAppliedFirstBundle = false
    private var pendingHeaderRevealDistance: CGFloat?
    private var headerRevealScheduled = false
    private var localFlags: [String: Bool] = [:]
    private var localChoices: [String: Bool] = [:]
    private var localActivitySteps: [String: Bool] = [:]
    private var revealSettledByID: [UUID: Bool] = [:]
    private var detailRequestedKeys: Set<String> = []

    private var imageCache: [String: UIImage] = [:]
    private var inFlightImageIDs = Set<String>()
    private var lastCommandSerial: Int?
    private var runningTimer: Timer?
    private var emptyStateHosting: UIHostingController<AnyView>?
    private var historyLoadTask: Task<Void, Never>?
    private var historyLoadSerial = 0
    private var pendingHistoryOutcome: PendingHistoryOutcome?
    private var historyOutcomeFallbackTask: Task<Void, Never>?
    private var historyCommitWaitTask: Task<Void, Never>?
    private var lastBuiltOldestMessageID: HMNativeRowID?

    private struct PendingHistoryOutcome {
        let serial: Int
        let sessionKey: String
        let loaded: Bool
        let oldestBefore: HMNativeRowID?
        var targetOldest: HMNativeRowID?
    }

    // 跳转泵状态
    private var jumpPumpTask: Task<Void, Never>?
    private var activeJumpTarget: UUID?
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
            guard let self else { return }
            self.listController.applyReveal(messageID: messageID, reveal: state, sectionID: nil)
        }
        revealCoordinator.onSettled = { [weak self] messageID in
            guard let self else { return }
            self.revealSettledByID[messageID] = true
            self.scheduleRebuild()
        }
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
        historyLoadSerial &+= 1
        historyLoadTask?.cancel()
        historyLoadTask = nil
        historyOutcomeFallbackTask?.cancel()
        historyOutcomeFallbackTask = nil
        historyCommitWaitTask?.cancel()
        historyCommitWaitTask = nil
        pendingHistoryOutcome = nil
        cancelJumpPump(notifyBinding: false)
        revealCoordinator.reset()
        clearEmptyStateHosting()
        pendingHeaderRevealDistance = nil
        headerRevealScheduled = false
        listController.cancel()
        if presentedViewController != nil {
            dismiss(animated: false)
        }
    }

    // MARK: 外部输入

    func applyInput(_ newInput: HMNativeTimelineHostInput) {
        let sessionChanged = appliedSessionKey != nil && appliedSessionKey != newInput.sessionKey
        input = newInput
        localFlags = newInput.disclosureFlags
        localChoices = newInput.disclosureChoices
        if sessionChanged {
            localActivitySteps.removeAll()
            imageCache.removeAll()
            inFlightImageIDs.removeAll()
            revealSettledByID.removeAll()
            rowCache.removeAll()
            detailRequestedKeys.removeAll()
            scrollDeferredRebuild = false
            historyLoadSerial &+= 1
            historyLoadTask?.cancel()
            historyLoadTask = nil
            historyOutcomeFallbackTask?.cancel()
            historyOutcomeFallbackTask = nil
            historyCommitWaitTask?.cancel()
            historyCommitWaitTask = nil
            pendingHistoryOutcome = nil
            lastBuiltOldestMessageID = nil
            lastBuiltRowCount = 0
            revealCoordinator.reset()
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
            } else if activeJumpTarget != nil {
                cancelJumpPump(notifyBinding: false)
            }
        }

        if let request = newInput.commandRequest, request.serial != lastCommandSerial {
            lastCommandSerial = request.serial
            handleExternalCommand(request.command)
        }
        scheduleRebuild()
    }

    private func handleExternalCommand(_ command: HMChatListCommand) {
        switch command {
        case .scrollToBottom(let animated):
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
        // 上滑历史时每帧 headerReveal 等 SwiftUI 更新触发全表增量重建而卡顿。只有“历史加载在途且
        // 行数确实变了（历史页到达）”才立即重建，并由控制器以纯旧页插入事务落盘（拖动中也可插入），
        // 这样连续上滑是一页页无缝续上，而不是停手后成批弹出；流式期间同样只对这个历史页放行。
        // 揭示游标由协调器自带 CADisplayLink 继续推进；恢复时 HMStreamRevealQueue.sync 按 unit 身份+单元内进度
        // reanchor 到新全文，继续匀速打字，不 snap 全文也不卡在旧半截。会话切换/首帧不限流。
        let historyRowsArrived = input.visibleRowCount != lastBuiltRowCount
        let historyLoadInFlight = historyLoadTask != nil
        if hasAppliedFirstBundle, input.sessionKey == appliedSessionKey, appliedViewportWidth > 0.5,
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

        // 先同步已知 tracked 条目的落定态，减少首遍 makeBundle 的 settled 差异。
        for id in revealCoordinator.trackedMessageIDs {
            revealSettledByID[id] = revealCoordinator.isSettled(id)
        }
        let forceReloadAll = width != appliedViewportWidth && appliedViewportWidth > 0.5

        var bundle = input.makeBundle(width, availableHeight,
                                      localFlags, localChoices, localActivitySteps,
                                      revealSettledByID, rowCache, forceReloadAll)
        var models = bundle.models
        var layouts = bundle.layouts
        var changedIDs = bundle.changedRowIDs
        var nextCache = bundle.cache

        // 同步流式揭示队列（只喂顶层正文 markdown）。若某条 settled 状态在本次 sync 后翻转，
        // 只对这几行调 makeSingleRow 原地补丁，保证提交的 footer.revealed 不滞后一拍，又不二次全量映射。
        let now = CACurrentMediaTime()
        revealCoordinator.setTailMessage(input.streamTailMessageID, now: now)
        var settledDeltaIDs: [UUID] = []
        for row in models {
            guard let messageID = row.messageUUID else { continue }
            for section in row.sections {
                if case .markdown(let doc, let isStreaming) = section.payload {
                    let isTail = input.streamTailMessageID == nil || input.streamTailMessageID == messageID
                    let beforeSettled = revealSettledByID[messageID]
                    revealCoordinator.updateMessage(messageID: messageID, document: doc,
                                                    isStreaming: isStreaming, isTail: isTail, now: now)
                    let afterSettled = revealCoordinator.isSettled(messageID)
                    revealSettledByID[messageID] = afterSettled
                    if revealCoordinator.revealState(for: messageID) == nil {
                        // 已落定/未跟踪：清掉控制器里可能残留的部分揭示快照，避免旧消息被永久遮住。
                        listController.clearCachedReveal(messageID: messageID)
                    }
                    if beforeSettled != afterSettled { settledDeltaIDs.append(messageID) }
                    break
                }
            }
        }

        if !settledDeltaIDs.isEmpty {
            var patchedByID: [HMNativeRowID: (HMNativeRowModel, HMNativeRowLayout)] = [:]
            for id in settledDeltaIDs {
                let frozenTopGap = rowCache[.message(id)]?.model.topGap
                if let pair = input.makeSingleRow(id, revealSettledByID[id], width, frozenTopGap) {
                    patchedByID[HMNativeRowID.message(id)] = (pair.model, pair.layout)
                }
            }
            if !patchedByID.isEmpty {
                for index in models.indices {
                    let rid = models[index].id
                    if let pair = patchedByID[rid] {
                        models[index] = pair.0
                        layouts[index] = pair.1
                        if let entry = nextCache[rid] {
                            nextCache[rid] = HMNativeCachedRow(token: entry.token, model: pair.0, layout: pair.1)
                        }
                        changedIDs.insert(rid)
                    }
                }
                bundle = HMNativeTimelineBundleData(
                    models: models, layouts: layouts, changedRowIDs: changedIDs, cache: nextCache)
            }
        }

        currentModels = bundle.models
        rowCache = bundle.cache

        var changedLayouts: [HMNativeRowID: HMNativeRowLayout] = [:]
        changedLayouts.reserveCapacity(bundle.changedRowIDs.count)
        for layout in bundle.layouts where bundle.changedRowIDs.contains(layout.model.id) {
            changedLayouts[layout.model.id] = layout
        }

        let sessionChanged = appliedSessionKey != nil && appliedSessionKey != input.sessionKey
        let firstBuild = !hasAppliedFirstBundle
        let scaleChanged = (abs(appliedFontScale - input.fontScale) > 0.001 || forceReloadAll) && !firstBuild
        let previousIDs = listController.rows.map { $0.id }
        let newIDs = bundle.models.map { $0.id }
        let oldestMessageID = bundle.models.last(where: { $0.messageUUID != nil })?.id
        lastBuiltRowCount = newIDs.count
        lastBuiltOldestMessageID = oldestMessageID

        appliedSessionKey = input.sessionKey
        appliedFontScale = input.fontScale
        appliedViewportWidth = width
        hasAppliedFirstBundle = true

        if sessionChanged || firstBuild {
            listController.applyRows(bundle.models,
                                     reason: sessionChanged ? .sessionSwitch : .initial,
                                     following: true, precomputedLayouts: changedLayouts)
        } else if scaleChanged {
            listController.applyRows(bundle.models, reason: .reloadAll,
                                     following: listController.following ? true : nil,
                                     precomputedLayouts: changedLayouts)
        } else if newIDs != previousIDs {
            // 结构替换：refreshRowIDs 让同批内容/高度变化的存活行在控制器一次结构事务内更新。
            listController.applyRows(bundle.models, reason: .replace, following: nil,
                                     precomputedLayouts: changedLayouts, refreshRowIDs: changedIDs)
        } else if !changedIDs.isEmpty {
            let changedRows = bundle.models.filter { changedIDs.contains($0.id) }
            listController.updateRows(changedRows, precomputedLayouts: changedLayouts,
                                      changedRowIDs: changedIDs)
        }

        if var pending = pendingHistoryOutcome, pending.targetOldest == nil,
           oldestMessageID != pending.oldestBefore, let target = oldestMessageID {
            pending.targetOldest = target
            pendingHistoryOutcome = pending
            historyOutcomeFallbackTask?.cancel()
            historyOutcomeFallbackTask = nil
            beginHistoryCommitWait()
        }

        runAutoDetailLoads(models: bundle.models, rowCache: bundle.cache)
        updateRunningTimerState()
    }

    /// P1-B：对 expanded && needsDetailLoad 自动去重上行加载（无需 cell 参与，绝不每 tick 重发）。
    private func runAutoDetailLoads(models: [HMNativeRowModel], rowCache: [HMNativeRowID: HMNativeCachedRow]) {
        guard let input else { return }
        var needed = Set<String>()
        for row in models {
            for section in row.sections {
                if case .flowItem(.group(let group)) = section.payload {
                    for member in group.members where member.expanded && member.needsDetailLoad {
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
        jumpRunSerial &+= 1
        let runID = jumpRunSerial
        activeJumpTarget = targetID
        jumpOriginalTargetID = targetID
        input?.onJumpBegan()

        jumpPumpTask = Task { @MainActor [weak self] in
            guard let self, let startInput = self.input else { return }
            let sessionAtStart = startInput.sessionKey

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
            var visibleInTable = self.listController.rows.contains { $0.id == HMNativeRowID.message(anchor) }
            for _ in 0..<60 where !visibleInTable {
                if !self.isJumpValid(targetID: targetID, sessionAtStart: sessionAtStart,
                                     runID: runID, bindingDriven: bindingDriven) {
                    await self.finishJumpAborted(targetID: targetID, runID: runID, showError: nil, clearBinding: true)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                visibleInTable = self.listController.rows.contains { $0.id == HMNativeRowID.message(anchor) }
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
            self.listController.executeExternalCommand(.jumpToMessage(anchor))
            self.activeJumpTarget = nil
            self.jumpPumpTask = nil
        }
    }

    @MainActor
    private func isJumpValid(targetID: UUID, sessionAtStart: String, runID: Int,
                             bindingDriven: Bool) -> Bool {
        guard let input = self.input, !Task.isCancelled, self.jumpRunSerial == runID,
              input.sessionKey == sessionAtStart, self.activeJumpTarget == targetID else { return false }
        if bindingDriven { return input.isJumpBindingActive(targetID) }
        return true
    }

    private func cancelJumpPump(notifyBinding: Bool) {
        jumpRunSerial &+= 1
        jumpPumpTask?.cancel()
        jumpPumpTask = nil
        let oldTarget = activeJumpTarget
        let oldOriginal = jumpOriginalTargetID
        activeJumpTarget = nil
        jumpOriginalTargetID = nil
        if let clearID = oldOriginal ?? oldTarget {
            if notifyBinding { input?.clearJumpRequest(clearID) }
            if notifyBinding, let oldTarget { input?.onJumpAborted(oldTarget) }
        }
    }

    private func finishJumpAborted(targetID: UUID,
                                   runID: Int,
                                   showError: String?,
                                   clearBinding: Bool) async {
        guard jumpRunSerial == runID else { return }
        let sessionChanged = input?.sessionKey != appliedSessionKey
        jumpPumpTask = nil
        activeJumpTarget = nil
        let original = jumpOriginalTargetID
        jumpOriginalTargetID = nil
        input?.onJumpAborted(targetID)
        if clearBinding && !sessionChanged {
            input?.clearJumpRequest(original ?? targetID)
            if original != nil { input?.clearJumpRequest(targetID) }
        }
        if let showError, !sessionChanged, viewIfLoaded?.window != nil {
            let alert = UIAlertController(title: "无法跳转", message: showError, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
        }
    }

    // MARK: 预取（单飞 + canLoadOlderHistory 门禁）

    private func runHistoryLoad(manual: Bool) {
        guard let input, historyLoadTask == nil else { return }
        if !manual {
            guard input.canLoadOlderHistory, input.hasMoreHistory else { return }
        } else {
            guard input.hasMoreHistory else { return }
        }
        let sessionAtStart = input.sessionKey
        let oldestBefore = lastBuiltOldestMessageID
        historyLoadSerial &+= 1
        let serial = historyLoadSerial
        historyLoadTask = Task { @MainActor [weak self] in
            let loaded = await input.loadOlderPageAsync(manual)
            guard let self, !Task.isCancelled, self.historyLoadSerial == serial else { return }
            guard self.input?.sessionKey == sessionAtStart else {
                self.historyLoadTask = nil
                return
            }
            self.pendingHistoryOutcome = PendingHistoryOutcome(
                serial: serial, sessionKey: sessionAtStart, loaded: loaded,
                oldestBefore: oldestBefore, targetOldest: nil)
            // 以“最旧可见消息 ID 变老”判定历史页到达；流式新增/状态行变化只动最新端，不会误判。
            if self.lastBuiltOldestMessageID != oldestBefore, let target = self.lastBuiltOldestMessageID {
                self.pendingHistoryOutcome?.targetOldest = target
                self.beginHistoryCommitWait()
            } else {
                self.scheduleHistoryOutcomeFallback()
            }
        }
    }

    /// 页面到达的握手：最旧可见消息变老 = 本页新增了历史行；随后等控制器真正把该页提交进表，
    /// 才释放加载锁（否则守卫延后提交期间，空闲预取还能再拉一页，停手后成批出现）。
    /// 只有最旧消息未变化（空页/无可见新行）才在兜底超时后按空页续拉。
    private func beginHistoryCommitWait() {
        historyCommitWaitTask?.cancel()
        let serial = historyLoadSerial
        if let pending = pendingHistoryOutcome, let target = pending.targetOldest,
           listController.rows.contains(where: { $0.id == target }) {
            finishHistoryLoadOutcome(addedRows: true)
            return
        }
        historyCommitWaitTask = Task { @MainActor [weak self] in
            for _ in 0..<60 {
                guard let self, !Task.isCancelled, self.historyLoadSerial == serial,
                      let pending = self.pendingHistoryOutcome else { return }
                if let target = pending.targetOldest,
                   self.listController.rows.contains(where: { $0.id == target }) {
                    self.finishHistoryLoadOutcome(addedRows: true)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            guard let self, self.historyLoadSerial == serial, self.pendingHistoryOutcome != nil else { return }
            self.finishHistoryLoadOutcome(addedRows: true)
        }
    }

    private func scheduleHistoryOutcomeFallback() {
        historyOutcomeFallbackTask?.cancel()
        let serial = historyLoadSerial
        historyOutcomeFallbackTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard let self, self.historyLoadSerial == serial,
                  let pending = self.pendingHistoryOutcome, pending.targetOldest == nil else { return }
            // 新 plan 已到（行数变化）或 rebuild 正在排队：先不判定为空页，避免把晚到的可见新页误判成空页
            // 后清锁，导致该页被滚动门禁延后、pump 反而多拉一页。
            if self.rebuildScheduled || self.input?.visibleRowCount != self.lastBuiltRowCount {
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
        historyCommitWaitTask?.cancel()
        historyCommitWaitTask = nil
        historyLoadTask = nil
        guard historyLoadSerial == pending.serial, let input, input.sessionKey == pending.sessionKey else { return }
        // 错误/是否还有更早历史以记账时的实时 store 为准；错误只由 olderHistoryError 非空判定。
        let hasMore = input.jumpHasMoreHistory()
        let reason = input.jumpErrorReason() ?? ""
        listController.reportHistoryLoadOutcome(addedRows: addedRows, hasError: !reason.isEmpty,
                                                hasMore: hasMore, allowPump: pending.loaded)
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

    // MARK: 共享 1s 时钟（运行状态文案 + 可见 retry 倒计时）

    private func updateRunningTimerState() {
        let needsClock = currentModels.contains { row in
            row.sections.contains { section in
                if case .runningStatus(let model) = section.payload { return model.active }
                return false
            }
        }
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
        runningTimerFired()
    }

    @objc private func runningTimerFired() {
        let now = Date()
        for case let cell as HMNativeRowCell in listController.tableView.visibleCells {
            guard let rowID = cell.representedRowID,
                  let row = currentModels.first(where: { $0.id == rowID }) else { continue }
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

    func didCompleteJump(id: UUID, atBottom: Bool) {
        jumpPumpTask?.cancel()
        jumpPumpTask = nil
        activeJumpTarget = nil
        let original = jumpOriginalTargetID
        jumpOriginalTargetID = nil
        if let original { input?.clearJumpRequest(original) }
        input?.onJumpCompleted(id, atBottom)
        if UIAccessibility.isVoiceOverRunning,
           let cell = listController.tableView.visibleCells.first(where: {
               ($0 as? HMNativeRowCell)?.representedRowID == HMNativeRowID.message(id)
           }) {
            UIAccessibility.post(notification: .layoutChanged, argument: cell)
        }
    }

    func requestOlderHistory(manual: Bool) {
        if manual { listController.resetHistoryPumpBudget() }
        runHistoryLoad(manual: manual)
    }
    func didChangePullArmed(_ armed: Bool) { input?.onPullArmedChange(armed) }
    func requestLoadForJump(id: UUID) {
        if activeJumpTarget != id { startJumpFlow(targetID: id, bindingDriven: input?.isJumpBindingActive(id) ?? false) }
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
