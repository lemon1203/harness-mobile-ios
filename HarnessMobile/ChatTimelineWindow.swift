import SwiftUI
import UIKit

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
    /// 已画行是否短于一屏：短时间线无需保持阅读位置，可以立即补下一段。
    var short = false
    weak var scrollView: UIScrollView?
    private var sizeWatch: NSKeyValueObservation?
    private var openedAt: TimeInterval = 0
    /// 锚点 inset 补偿序号：只让最近一次 scrollTo 的补偿生效，避免重试时累计扣减。
    var jumpAnchorToken = 0
    /// 轮次跳转聚焦窗口的目标首行 ID：目标仍贴近视口顶部时不允许 trimHead 把它裁掉。
    private var focusedFirst: String?

    /// 当前窗口是否仍是轮次跳转刚聚焦的初始窗口（窗口首行仍是跳转目标、用户尚未上滑展开）。
    /// 上行 `ChatLoadOlderTrigger` 据此开启手势闸门：跳转静止时不自动向上扩张。
    /// 用户首次上滑展开后 `window.first` 前移，本值转 false，闸门关闭恢复自动续载；
    /// `hold`（切会话/回尾窗）清空 `focusedFirst`，同样关闭。
    var hasFocusAnchor: Bool {
        guard let anchor = focusedFirst else { return false }
        return window.first == anchor
    }

    /// 首次布局是否已稳定（参考 Fish Pocket 的 0.6s；避免打开时底部锚点尚未生效就预取）。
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

    /// 远程向上展开一段：只在上方加行，沿用一次 contentOffset 补偿，保持阅读位置。
    /// `force: true` 时即使窗口短于一屏也补偿（远程展开后视觉位置不能跳动）。
    func expandUp(to index: Int, in ids: [String], session: String, force: Bool = false) {
        guard window.session == session else { return }
        addAbove(force: force) { window.expandUp(to: index, in: ids, session: session) }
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

    /// 在 rows 上方补一段时，用 UIKit 在内容高度变化的同一次布局里补偿 contentOffset.y，
    /// 只补一次（首次增长后即停），不调用 scrollTo，也不打断惯性滚动。
    func addAbove(force: Bool = false, _ change: () -> Void) {
        guard force || !short, let scroll = scrollView else {
            change()
            return
        }
        observeGrowth(from: scroll.contentSize.height, cap: 1, change)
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

    /// 一次性内容增长补偿：观察到的内容高度比 `expectedHeight` 高出多少，就补偿相应高度，
    /// 保持阅读位置（远程翻页新页插入、跳目标后的轻微变化）。只补一次（首次增长后即停），
    /// 不做循环采样、不调用 scrollTo，不与手指/惯性滚动打架。
    func compensateGrowthFrom(_ expectedHeight: CGFloat, _ change: () -> Void) {
        guard let scroll = scrollView else {
            change()
            return
        }
        observeGrowth(from: max(expectedHeight, 0), cap: 1, change)
    }

    private func endWatch() {
        sizeWatch?.invalidate()
        sizeWatch = nil
    }
}

/// 挂在时间线内容内部，向上查找承载它的 UIScrollView 供 addAbove 使用。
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
/// 递增 `scrollSettled`，供历史加载触发器做到一次手势只展开一段。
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
