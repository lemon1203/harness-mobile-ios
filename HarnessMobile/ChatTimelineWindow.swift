import SwiftUI
import UIKit

/// 时间线内容坐标空间名：行几何以内容坐标（不随滚动变化）上报给锚定收敛。
internal enum ChatTimelineCoordinateSpace {
    static let content = "hm-chat-timeline-content"
}

/// 一行在时间线内容坐标中的上下沿（Equatable，供 onGeometryChange 去抖）。
internal struct ChatRowExtent: Equatable {
    var minY: CGFloat
    var maxY: CGFloat
}

/// 上行历史加载闸门（纯状态机，`timeline_window_replay.py` 有镜像回放用例）。
/// **build 135 无缝上滑**：不再要求「每次重新起手势 / 等滚动完全停稳」——一手势、一段冷却可连续展开多段。
/// - `near`：上行触发器进入离视口 `lead` 屏内；near 由 false→true 本身不武装（挂载 / 首屏 /
///   跳转聚焦时 near 可能天生为 true，不能自动展开）。
/// - `armed`：**仅真实用户拖动**产生——`.interacting`（手指按住拖动）武装；松手后的 `.decelerating`
///   惯性滚动保持武装（快滑到顶也能继续加载）；`.idle`（停稳）与 `.animating`（程序化滚动）立即解除。
///   `near` 只登记、不武装：触发器装卸/替换、几何值 false→true 抖动都不会在无手势时自动触发。
/// - `cooling`：一次成功触发后进入短冷却（约 160ms，由 `ChatTimelineViewport` 定时解除），防同帧/过密
///   连续展开；冷却结束时若仍 near && armed（用户还在拖或在惯性中）可继续触发下一段，**不需要新手势、
///   也不要求 `.idle`**。
/// - `takeFire`：near && armed && !cooling && !isJumping && !isLoading && 无错误才消费一次；消费只进入冷却、
///   不解除武装。用户停稳（`.idle`）后 armed 清零 → 静置不会自己把历史铺完；每次展开后顶部触发器随锚定
///   上移、offset-from-top 变大，near 自然变 false，连续续摊有界。内容键变化不影响闸门。
internal struct ChatOlderLoadGate: Equatable {
    private(set) var near = false
    private(set) var armed = false
    private(set) var cooling = false

    mutating func reset() {
        // 不清 near：清掉它会让已经挂载的触发器在下一次几何值变化前读不到 near（吞掉第一下手势）。
        armed = false
        cooling = false
    }

    /// 滚动相位：`.interacting` 武装；`.decelerating` 保持武装（用户惯性是拖动的延续）；
    /// `.idle` / `.animating` 解除武装（停稳静置不自动续载；程序化滚动不加载）。
    mutating func notePhase(interacting: Bool, decelerating: Bool) {
        if interacting {
            armed = true
        } else if !decelerating {
            armed = false
        }
    }

    /// 触发器 near 变化：只登记，不武装（离开/重新进入 near 区都必须等真实手指拖动才可加载）。
    mutating func setNear(_ value: Bool) {
        near = value
    }

    /// 短冷却结束（视口定时器调用）：允许下一次连续触发。
    mutating func noteCooldownElapsed() {
        cooling = false
    }

    func canFire(isJumping: Bool, isLoading: Bool, hasError: Bool) -> Bool {
        near && armed && !cooling && !isJumping && !isLoading && !hasError
    }

    /// 消费一次触发资格：成功只进入冷却（armed 保留）；冷却结束后用户仍在拖/惯性中可继续触发。
    @discardableResult
    mutating func takeFire(isJumping: Bool, isLoading: Bool, hasError: Bool) -> Bool {
        guard canFire(isJumping: isJumping, isLoading: isLoading, hasError: hasError) else { return false }
        cooling = true
        return true
    }
}

/// 按 Fish Pocket 的分段渲染模型管理聊天时间线：记住第一条已画消息的 ID，
/// 新回复不挤掉已画行，读入更早一页也不会一次把整页铺开。
///
/// 远程长会话：本机只按「尾部尾窗 + 自动分段展开」渲染；远程改为**有界双向滑动窗口**
/// `[first, last]`：首屏/跳转只铺开目标附近一段，上滑逐段展开已加载的更早消息，
/// 下滑逐段展开已加载的更新消息；窗口超过 `maxRows` 时从离视口远的一端裁剪，
/// 避免一次把整页/整段已加载历史同时铺出来。`followsTail` 表示窗口下沿贴住已加载尾部。
struct ChatTimelineWindow: Equatable {
    private(set) var session: String?
    private(set) var first: String?
    private(set) var last: String?
    /// 下沿是否贴住已加载消息尾部；为 false 时窗口是历史中段的一段，新消息不会自动进入窗口。
    private(set) var followsTail = true
    private var index = 0
    private var tail = 0

    static let part = 16
    /// 远程滑动窗口最多同时铺开的行数（超过后从远端裁剪）；本机尾窗不受影响。
    static let maxRows = 48
    static let rowSpacing: CGFloat = HMChatMetrics.flowGap

    static func back(from end: Int, weight: (Int) -> Int = { _ in 1 }) -> Int {
        var start = end
        var total = 0
        while start > 0, total < part {
            start -= 1
            total += weight(start)
        }
        return start
    }

    /// 当前应绘制的消息下标区间 `[lowerBound, upperBound)`。
    /// 快照重建或消息 ID 变化时按记忆中的大致位置回退，而不是静默丢掉整段位置。
    func range(in ids: [String], session: String, weight: (Int) -> Int = { _ in 1 }) -> Range<Int> {
        guard !ids.isEmpty else { return 0..<0 }
        let fallback = Self.back(from: ids.count, weight: weight)..<ids.count
        guard session == self.session, let first else { return fallback }
        let start = ids.firstIndex(of: first) ?? min(index, fallback.lowerBound)
        let end: Int
        if followsTail {
            end = ids.count
        } else if let last, let currentLast = ids.lastIndex(of: last) {
            end = currentLast + 1
        } else {
            end = min(ids.count, max(start + 1, tail))
        }
        let upper = min(max(end, start + 1), ids.count)
        return start..<upper
    }

    func start(in ids: [String], session: String, weight: (Int) -> Int = { _ in 1 }) -> Int {
        range(in: ids, session: session, weight: weight).lowerBound
    }

    func end(in ids: [String], session: String) -> Int {
        range(in: ids, session: session).upperBound
    }

    /// 窗口是否已经顶到已加载历史的头部（顶部可显式触发加载更早一页）。
    func isAtHead(in ids: [String], session: String) -> Bool {
        guard session == self.session, let first else { return false }
        return ids.first == first
    }

    mutating func hold(_ index: Int, in ids: [String], session: String) {
        guard ids.indices.contains(index) else { return }
        self.session = session
        first = ids[index]
        self.index = index
        last = ids[ids.count - 1]
        tail = ids.count
        followsTail = true
    }

    /// 轮次跳转（本机与远程共用）：只铺开目标附近一段（目标在上沿，下面放一段），
    /// 上下滑动再逐段展开；本机不再用 `hold` 把目标到尾部的整段已加载历史一次铺开。
    mutating func focus(on index: Int, in ids: [String], session: String) {
        guard ids.indices.contains(index) else { return }
        self.session = session
        first = ids[index]
        self.index = index
        let upper = min(ids.count, index + Self.part)
        last = ids[upper - 1]
        tail = upper
        followsTail = upper >= ids.count
    }

    /// 向上展开到指定下标（不发起网络请求，只揭示已加载的更早消息）。
    mutating func expandUp(to index: Int, in ids: [String], session: String) {
        guard session == self.session, ids.indices.contains(index), index < ids.count else { return }
        first = ids[index]
        self.index = index
    }

    /// 向下展开一段已加载的更新消息；到尾部时恢复 `followsTail`。
    mutating func expandDown(in ids: [String], session: String) -> Bool {
        guard session == self.session, !ids.isEmpty else { return false }
        let current = range(in: ids, session: session)
        guard current.upperBound < ids.count else {
            followsTail = true
            return false
        }
        let newEnd = min(ids.count, current.upperBound + Self.part)
        last = ids[newEnd - 1]
        tail = newEnd
        followsTail = newEnd >= ids.count
        return true
    }

    /// 展开后下沿超过 `maxRows`：从下方裁剪（上方内容位置不变，不需要补偿）。
    mutating func trimTail(in ids: [String], session: String) -> Bool {
        guard session == self.session, !ids.isEmpty else { return false }
        let current = range(in: ids, session: session)
        let newEnd = min(ids.count, current.lowerBound + Self.maxRows)
        guard newEnd < current.upperBound else { return false }
        last = ids[newEnd - 1]
        tail = newEnd
        followsTail = false
        return true
    }

    /// 向下展开后上沿超过 `maxRows`：从上方裁剪，保留窗口最后 `maxRows` 行；调用方负责一次 contentOffset 补偿。
    mutating func trimHead(in ids: [String], session: String) -> Bool {
        guard session == self.session, !ids.isEmpty else { return false }
        let current = range(in: ids, session: session)
        let newStart = max(current.lowerBound, current.upperBound - Self.maxRows)
        guard newStart > current.lowerBound else { return false }
        first = ids[newStart]
        index = newStart
        return true
    }
}

/// 时间线视口状态：持有当前窗口、底层 UIScrollView 与一次性的 contentSize 补偿观察器。
@MainActor
final class ChatTimelineViewport: ObservableObject {
    @Published var window = ChatTimelineWindow()
    /// 上行历史加载统一闸门（本机/远程、普通/跳转后一致；真实拖动期内按约 160ms 短冷却连续展开多段，
    /// 停稳/静置即停）。
    @Published var olderGate = ChatOlderLoadGate()
    /// 已画行是否短于一屏：短时间线无需保持阅读位置，可以立即补下一段。
    var short = false
    weak var scrollView: UIScrollView?
    private var sizeWatch: NSKeyValueObservation?
    private var openedAt: TimeInterval = 0
    /// 上行加载短冷却定时器（一次 fire 后约 160ms 自动解除 cooling 并发布 olderGate 续上下一次触发）。
    private var olderCooldownTask: Task<Void, Never>?
    private static let olderCooldown: Duration = .milliseconds(160)
    /// 已画行在内容坐标中的上下沿（由行内 onGeometryChange 上报，不发布）。
    private var rowExtents: [String: ChatRowExtent] = [:]
    private var anchorTask: Task<Void, Never>?
    private var anchorToken = 0
    /// 锚点 inset 补偿序号：只让最近一次 scrollTo 的补偿生效，避免重试时累计扣减。
    var jumpAnchorToken = 0
    /// 轮次跳转聚焦窗口的目标首行 ID：目标仍贴近视口顶部时不允许 trimHead 把它裁掉。
    private var focusedFirst: String?

    /// 当前窗口是否仍是轮次跳转刚聚焦的初始窗口（窗口首行仍是跳转目标、用户尚未上滑展开）。
    /// 仅用于 focus 窗口保护语义（`trimHeadIfNeeded` 等）；上行加载闸门已统一放到 `olderGate`，
    /// 不再依赖本值开关（跳转静止时不自动展开；跳转后仍需真实拖动才连续展开）。
    /// `hold`（切会话/回尾窗）清空 `focusedFirst`，同 false。
    var hasFocusAnchor: Bool {
        guard let anchor = focusedFirst else { return false }
        return window.first == anchor
    }

    /// 首次布局是否已稳定（参考 Fish Pocket 的 0.6s）。build 135 起上行加载不再依赖它（闸门只需真实拖动），
    /// 保留供短内容补窗/其它历史判定读取。
    var settled: Bool {
        window.session != nil && Date().timeIntervalSinceReferenceDate - openedAt > 0.6
    }

    /// 当前滚动视图是否位于末尾（与 ChatBottomFollow 的 25pt 阈值一致）。
    var atEnd: Bool {
        guard let scroll = scrollView else { return false }
        let inset = scroll.adjustedContentInset
        let distance = scroll.contentSize.height + inset.bottom - (scroll.contentOffset.y + scroll.bounds.height)
        return distance <= 25
    }

    /// 内容明显长于一屏时，当前是否仍停在底部（用于判断跳转 scrollTo 是否落空）。
    var stuckAtBottom: Bool {
        guard let scroll = scrollView, scroll.contentSize.height > scroll.bounds.height + 50 else { return false }
        return atEnd
    }

    // MARK: - 上行历史加载闸门（真实拖动 + 短冷却；所有上行加载共用）

    /// 滚动相位变化（`.onScrollPhaseChange`）：`.interacting` 武装（真实手指拖动）；
    /// `.decelerating` 保持武装（松手后的惯性仍是用户滚动，继续上滑可连续展开）；
    /// `.idle` / `.animating` 解除武装（停稳静置不自动续载；程序化滚动不加载）。
    func noteScrollPhase(interacting: Bool, decelerating: Bool) {
        var gate = olderGate
        gate.notePhase(interacting: interacting, decelerating: decelerating)
        if gate != olderGate { olderGate = gate }
    }

    /// 上行触发器几何变化：只更新 near（near false→true、true→false 都不武装；只有真实拖动武装）。
    func noteOlderTriggerNear(_ near: Bool) {
        var gate = olderGate
        gate.setNear(near)
        if gate != olderGate { olderGate = gate }
    }

    /// 触发器向闸门领取一次触发资格（复核 near/armed/冷却 + 调用方状态）。成功进入约 160ms 短冷却并安排解除；
    /// 冷却结束发布 olderGate，触发器在仍 near && armed 时继续连续展开（无需新手势、不要求 `.idle`）。
    func takeOlderFire(isJumping: Bool, isLoading: Bool, hasError: Bool) -> Bool {
        var gate = olderGate
        guard gate.takeFire(isJumping: isJumping, isLoading: isLoading, hasError: hasError) else { return false }
        olderGate = gate
        scheduleOlderCooldownEnd()
        return true
    }

    /// 短冷却结束：清 cooling 并发布 olderGate（只有变化才发布），让在拖/惯性中的触发器续上下一次展开。
    private func scheduleOlderCooldownEnd() {
        olderCooldownTask?.cancel()
        olderCooldownTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: Self.olderCooldown) } catch { return }
            guard let self else { return }
            var gate = self.olderGate
            gate.noteCooldownElapsed()
            if gate != self.olderGate { self.olderGate = gate }
        }
    }

    /// 切会话 / 轮次跳转开始与结束时清闸门：不自动武装，需用户新的上滑手势（并取消未到期的冷却定时器）。
    func resetOlderGate() {
        olderCooldownTask?.cancel()
        olderCooldownTask = nil
        var gate = olderGate
        gate.reset()
        if gate != olderGate { olderGate = gate }
    }

    // MARK: - 行几何上报与锚定硬保（锚行 screenY 残差收敛）

    /// 行内容坐标回报（不发布，仅锚定收敛读取）。
    func noteRowExtent(id: String, extent: ChatRowExtent) {
        rowExtents[id] = extent
    }

    /// 丢弃已不在窗口内的行几何，避免陈旧坐标被当成锚点。
    func syncDrawnRows(_ ids: [String]) {
        guard !rowExtents.isEmpty else { return }
        let keep = Set(ids)
        if rowExtents.contains(where: { !keep.contains($0.key) }) {
            rowExtents = rowExtents.filter { keep.contains($0.key) }
        }
    }

    /// 某行当前的屏幕坐标（内容坐标 − contentOffset.y）；锚点捕获用。
    func anchorScreenY(ofRow id: String) -> CGFloat? {
        guard let scroll = scrollView, let extent = rowExtents[id] else { return nil }
        return extent.minY - scroll.contentOffset.y
    }

    /// 估算一组已画行的总高（内容坐标行高之和）；任一行几何缺失返回 nil（调用方保守处理）。
    func estimatedHeight(ofRowIDs ids: ArraySlice<String>) -> CGFloat? {
        var total: CGFloat = 0
        for id in ids {
            guard let extent = rowExtents[id] else { return nil }
            total += max(extent.maxY - extent.minY, 0)
        }
        return total
    }

    /// 滚动内容当前能否纵向滚动（内容高度 + 上下 inset 超过视口高度）。
    private var isVerticallyScrollable: Bool {
        guard let scroll = scrollView, scroll.bounds.height > 0 else { return false }
        let inset = scroll.adjustedContentInset
        return scroll.contentSize.height + inset.top + inset.bottom > scroll.bounds.height + 1
    }

    func hold(_ index: Int, in ids: [String], session: String) {
        focusedFirst = nil
        if window.session != session {
            endWatch()
            openedAt = Date().timeIntervalSinceReferenceDate
        }
        window.hold(index, in: ids, session: session)
    }

    func focus(on index: Int, in ids: [String], session: String) {
        if window.session != session {
            endWatch()
            openedAt = Date().timeIntervalSinceReferenceDate
        }
        window.focus(on: index, in: ids, session: session)
        focusedFirst = window.first
    }

    /// 窗口是否已经顶到已加载历史的头部。
    func isAtHead(in ids: [String], session: String) -> Bool {
        window.isAtHead(in: ids, session: session)
    }

    /// 向上展开一段（远程/有界窗口 / 本机尾窗）：锚定硬保——在 rows 上方只插入更早内容，
    /// 变更前窗口首行（`anchorID` 缺省为旧 window.first；可见首行无几何时由 observeGrowth 兜底）的屏幕位置保持不动。
    func expandUp(to index: Int, in ids: [String], session: String, force: Bool = false, anchorID: String? = nil) {
        guard window.session == session else { return }
        anchoredAbove(anchorID: anchorID ?? window.first) {
            window.expandUp(to: index, in: ids, session: session)
        }
    }

    /// 远程向下展开一段已加载的更新消息：只在下方加行，不改 contentOffset。
    func expandDown(in ids: [String], session: String) {
        guard window.session == session else { return }
        window.expandDown(in: ids, session: session)
    }

    /// 展开后下沿超过上限：从下方裁剪（上方内容位置不变，无需补偿）。
    func trimTailIfNeeded(in ids: [String], session: String) {
        guard window.session == session else { return }
        window.trimTail(in: ids, session: session)
    }

    /// 向下展开后上沿超过上限：从上方裁剪，并做一次负向补偿保持阅读位置。
    /// 跳转聚焦窗口保护：首行仍是聚焦目标、且目标离开视口顶不足一屏时本轮不裁——
    /// trimHead 裁掉的正是目标行与用户正在读的行，不能把定位目标裁走。
    func trimHeadIfNeeded(in ids: [String], session: String) {
        guard window.session == session else { return }
        let current = window.range(in: ids, session: session)
        guard current.count > ChatTimelineWindow.maxRows else { return }
        if let anchor = focusedFirst, window.first == anchor, !window.followsTail,
           current.count <= ChatTimelineWindow.maxRows + 96,
           let scroll = scrollView {
            let topSlack = scroll.contentOffset.y + scroll.adjustedContentInset.top
            guard topSlack > scroll.bounds.height else { return }
        }
        removeAbove { window.trimHead(in: ids, session: session) }
    }

    /// 回到已加载尾部的尾窗（发送新消息/回到底部时，先从历史中段的窗口切回尾部）。
    func resetTail(in ids: [String], session: String) {
        guard !ids.isEmpty else { return }
        hold(ChatTimelineWindow.back(from: ids.count), in: ids, session: session)
    }

    /// 一次性增长补偿（Fish 同款）：每个观察周期只补第一次正值增长，补偿后立即 endWatch；
    /// 1s 超时只用于「一直没长高」时收尾。多留一次补偿会把 1s 内尾部流式增量 / 新消息 / 图片
    /// 可忽略的缓慢撑高也算进 offset，把视口无谓往下推；后续真实撑高由下一次布局/触发器重新 arm。
    /// 只补偿 contentOffset，不调用 scrollTo。
    private func observeGrowth(from height: CGFloat, cap: Int, _ change: () -> Void) {
        guard let scroll = scrollView else {
            change()
            return
        }
        endWatch()
        var remaining = max(cap, 1)
        var baseline = height
        let watch = scroll.observe(\.contentSize, options: [.new, .initial]) { [weak self] scroll, _ in
            MainActor.assumeIsolated {
                let current = scroll.contentSize.height
                let delta = current - baseline
                baseline = current
                guard delta > 0, remaining > 0, self != nil else { return }
                remaining -= 1
                if remaining == 0 { self?.endWatch() }
                scroll.contentOffset.y += delta
            }
        }
        sizeWatch = watch
        change()
        Task { @MainActor [weak self, weak watch] in
            try? await Task.sleep(for: .seconds(1))
            if let self, let watch, self.sizeWatch === watch { self.endWatch() }
        }
    }

    /// 以「在 rows 上方插入」的方式变更窗口，并硬保变更前窗口首行的屏幕位置：
    /// 第一遍沿用同一次布局里的 contentSize KVO 当帧补偿（addAbove 的 cap 1 保留），
    /// 之后按锚行实际内容坐标逐拍收敛残差（多 pass 增长 / 首次 delta=0 / KVO 误补尾部增长 /
    /// trim clamp 都由这里补齐）。用户一旦接管滚动（isDragging/isDecelerating）立即停止，不抢意图。
    func anchoredAbove(anchorID: String?, _ change: () -> Void) {
        guard let scroll = scrollView else {
            change()
            return
        }
        guard let anchorID, let extent = rowExtents[anchorID] else {
            // 首帧行几何尚未回报：退回一次性 contentSize 增长补偿。
            if isVerticallyScrollable {
                observeGrowth(from: scroll.contentSize.height, cap: 1, change)
            } else {
                change()
            }
            return
        }
        let screenY = extent.minY - scroll.contentOffset.y
        if isVerticallyScrollable {
            observeGrowth(from: scroll.contentSize.height, cap: 1, change)
        } else {
            // 内容不足一屏：minHeight 帧底对齐会让旧行自然停在原位，不能把 offset 推到越界区。
            change()
        }
        convergeAnchor(id: anchorID, screenY: screenY)
    }

    /// 布局落定后把锚行拉回捕获时的屏幕位置（远程翻页后上方顶栏 UI 高度变化等；调用方先捕获 screenY）。
    func restoreAnchor(id: String, screenY: CGFloat) {
        convergeAnchor(id: id, screenY: screenY)
    }

    /// 锚行几何尚未回报时的兜底：一次性 contentSize 增长补偿（只补首次正增长；远程显式翻页加载后
    /// 典型只有顶栏 UI 高度差引起的内容高度变化）。已有锚行几何时优先用 `restoreAnchor`。
    func compensateGrowthFrom(_ expectedHeight: CGFloat) {
        guard let scroll = scrollView else { return }
        observeGrowth(from: max(expectedHeight, 0), cap: 1) {}
    }

    /// 残差收敛（OpenCode 等价 SwiftUI 版）：每拍
    /// `delta = (锚行内容坐标 − 当前 offset) − 锚定时屏幕坐标`，offset += delta 并夹到有效范围；
    /// |delta| ≤ 0.5 连续 20 拍或 1.2s 截止即停；有变化的迭代最多 8 次。用屏幕坐标而非内容坐标：
    /// KVO 首遍 / 系统已做的补偿不会重复补，KVO 误补的尾部增长也会被反向抵消。
    private func convergeAnchor(id: String, screenY: CGFloat) {
        anchorToken &+= 1
        let token = anchorToken
        anchorTask?.cancel()
        anchorTask = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            let deadline = clock.now + .milliseconds(1200)
            var quiet = 0
            var applied = 0
            while !Task.isCancelled, clock.now < deadline {
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                guard let self, token == self.anchorToken, let scroll = self.scrollView else { return }
                if scroll.isDragging || scroll.isDecelerating { return }
                scroll.layoutIfNeeded()
                guard let extent = self.rowExtents[id] else { return }
                let delta = (extent.minY - scroll.contentOffset.y) - screenY
                if abs(delta) > 0.5 {
                    guard applied < 8 else { return }
                    let inset = scroll.adjustedContentInset
                    let minY = -inset.top
                    let maxY = max(minY, scroll.contentSize.height - scroll.bounds.height + inset.bottom)
                    let target = min(max(scroll.contentOffset.y + delta, minY), maxY)
                    // 已被边界夹住（短内容不可滚 / 已到顶）：布局本身钉住了锚行，无处可补，停止。
                    guard abs(target - scroll.contentOffset.y) > 0.01 else { return }
                    scroll.contentOffset.y = target
                    applied += 1
                    quiet = 0
                } else {
                    quiet += 1
                    if quiet >= 20 { return }
                }
            }
        }
    }

    /// 在 rows 上方裁剪一段时，用同一次内容高度变化做负向补偿，保持可见行位置不动。
    func removeAbove(_ change: () -> Void) {
        guard let scroll = scrollView else {
            change()
            return
        }
        endWatch()
        let height = scroll.contentSize.height
        let watch = scroll.observe(\.contentSize, options: [.new]) { [weak self] scroll, _ in
            MainActor.assumeIsolated {
                let grown = scroll.contentSize.height - height
                guard grown < 0 else { return }
                self?.endWatch()
                scroll.contentOffset.y = max(-scroll.adjustedContentInset.top, scroll.contentOffset.y + grown)
            }
        }
        sizeWatch = watch
        change()
        Task { @MainActor [weak self, weak watch] in
            try? await Task.sleep(for: .seconds(1))
            if let self, let watch, self.sizeWatch === watch { self.endWatch() }
        }
    }

    private func endWatch() {
        sizeWatch?.invalidate()
        sizeWatch = nil
    }
}

/// 挂在时间线内容内部，向上查找承载它的 UIScrollView 供锚定收敛 / 贴底使用。
struct ChatScrollViewFinder: UIViewRepresentable {
    let viewport: ChatTimelineViewport

    func makeUIView(context: Context) -> Finder {
        let view = Finder()
        view.isUserInteractionEnabled = false
        view.target = viewport
        return view
    }

    func updateUIView(_ view: Finder, context: Context) {
        view.target = viewport
        view.find()
    }

    final class Finder: UIView {
        weak var target: ChatTimelineViewport?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            find()
        }

        func find() {
            var current = superview
            while let view = current {
                if let scroll = view as? UIScrollView {
                    target?.scrollView = scroll
                    return
                }
                current = view.superview
            }
        }
    }
}

/// 顶部渐进模糊的滚动揭示单源（对齐 OpenCode `SessionScrollEdgeBridge.scrolledUnderHeader`）：
/// 只承载「内容已滚到 header 下方的距离」，上限钳制到揭示距离，滚过 24pt 后不再变化（阅读时静止）。
/// 由 `HMChatScrollRevealBridge` 每帧轻量写入；只有 `HMChatHeaderBackdrop` 一个小子视图以
/// `@ObservedObject` 订阅，宿主/聊天页 body 只传递引用、不读属性，因此不随滚动每帧重算
/// （与抽屉 `HMDrawerMotionModel` 的「@State 持有 + 图层 @ObservedObject」隔离同款）。
@MainActor
final class HMChatHeaderReveal: ObservableObject {
    @Published private(set) var scrolledUnderHeader: CGFloat = 0

    /// 与 OpenCode 一致：钳制到 `max(revealDistance, 24)` 并取整，避免每帧浮点抖动触发重绘。
    func scrolled(_ distance: CGFloat, revealDistance: CGFloat) {
        let capped = min(max(distance, 0), max(revealDistance, 24)).rounded()
        if capped != scrolledUnderHeader { scrolledUnderHeader = capped }
    }
}

/// 挂在时间线内容内部，向上找到主 UIScrollView（复用 `ChatScrollViewFinder` 的查找模式），
/// KVO `contentOffset` 计算「滚到 header 下方的距离」= offset.y + adjustedContentInset.top，
/// 轻量写入 `HMChatHeaderReveal`。不新开 SwiftUI 每帧发布源：KVO 只写一个被小背板订阅的
/// ObservableObject，且距离钳制后静止不再发布。切会话/ScrollView 重建时重新挂接。
/// 同时复用这条 KVO 链区分「用户真实滚动」与程序化补偿：只在用户拖动结束时（90ms 后）
/// 递增 `scrollSettled`，供向下展开触发器（`ChatWindowMoreTrigger`）做到一次手势只展开一段；
/// 上行加载已改为真实拖动 + 短冷却的连续展开，不依赖本值。
struct HMChatScrollRevealBridge: UIViewRepresentable {
    let reveal: HMChatHeaderReveal?
    var revealDistance: CGFloat = 24
    var scrollSettled: Binding<Int>? = nil

    func makeUIView(context: Context) -> Bridge {
        let view = Bridge()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.reveal = reveal
        view.revealDistance = revealDistance
        view.scrollSettled = scrollSettled
        return view
    }

    func updateUIView(_ view: Bridge, context: Context) {
        view.reveal = reveal
        view.revealDistance = revealDistance
        view.scrollSettled = scrollSettled
        view.attach()
    }

    final class Bridge: UIView {
        weak var reveal: HMChatHeaderReveal?
        var revealDistance: CGFloat = 24
        var scrollSettled: Binding<Int>?
        private weak var attached: UIScrollView?
        private var observation: NSKeyValueObservation?
        private var settleWork: DispatchWorkItem?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { attach() } else { detach() }
        }

        deinit { detach() }

        func attach() {
            var current: UIView? = superview
            var target: UIScrollView?
            while let view = current {
                if let scroll = view as? UIScrollView { target = scroll; break }
                current = view.superview
            }
            guard let scroll = target, attached !== scroll else { return }
            detach()
            attached = scroll
            scroll.panGestureRecognizer.addTarget(self, action: #selector(handlePan(_:)))
            observation = scroll.observe(\.contentOffset, options: [.new]) { [weak self] scroll, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let distance = scroll.contentOffset.y + scroll.adjustedContentInset.top
                    self.reveal?.scrolled(distance, revealDistance: self.revealDistance)
                }
            }
            // 初始同步一次：打开/切会话已停在底部时立即揭示，停在顶部时保持干净。
            let distance = scroll.contentOffset.y + scroll.adjustedContentInset.top
            reveal?.scrolled(distance, revealDistance: revealDistance)
        }

        func detach() {
            if let scroll = attached {
                scroll.panGestureRecognizer.removeTarget(self, action: #selector(handlePan(_:)))
            }
            observation?.invalidate()
            observation = nil
            settleWork?.cancel()
            settleWork = nil
            attached = nil
        }

        @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard gesture === attached?.panGestureRecognizer else { return }
            if gesture.state == .ended || gesture.state == .cancelled {
                scheduleSettle()
            }
        }

        private func scheduleSettle() {
            settleWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let scroll = self.attached, !scroll.isDragging else { return }
                    self.scrollSettled?.wrappedValue &+= 1
                    self.settleWork = nil
                }
            }
            settleWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: work)
        }
    }
}
