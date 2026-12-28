import SwiftUI
import UIKit

/// 按 Fish Pocket 的分段渲染模型管理聊天时间线：记住第一条已画消息的 ID，
/// 新回复不挤掉已画行，读入更早一页也不会一次把整页铺开。
struct ChatTimelineWindow: Equatable {
    private(set) var session: String?
    private(set) var first: String?
    private var index = 0

    static let part = 16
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

    func start(in ids: [String], session: String, weight: (Int) -> Int = { _ in 1 }) -> Int {
        guard session == self.session, let first else { return Self.back(from: ids.count, weight: weight) }
        if let current = ids.firstIndex(of: first) { return current }
        // 快照重建或消息 ID 变化时按记忆中的大致位置回退，而不是静默丢掉整段位置。
        return min(index, Self.back(from: ids.count, weight: weight))
    }

    mutating func hold(_ index: Int, in ids: [String], session: String) {
        guard ids.indices.contains(index) else { return }
        self.session = session
        first = ids[index]
        self.index = index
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

    func hold(_ index: Int, in ids: [String], session: String) {
        if window.session != session {
            endWatch()
            openedAt = Date().timeIntervalSinceReferenceDate
        }
        window.hold(index, in: ids, session: session)
    }

    /// 在 rows 上方补一段时，用 UIKit 在内容高度变化的同一次布局里补偿 contentOffset.y，
    /// 只补一次；不调用 scrollTo，也不打断用户正在进行的惯性滚动。
    func addAbove(_ change: () -> Void) {
        guard !short, let scroll = scrollView else {
            change()
            return
        }
        endWatch()
        let height = scroll.contentSize.height
        let watch = scroll.observe(\.contentSize, options: [.new]) { [weak self] scroll, _ in
            MainActor.assumeIsolated {
                let grown = scroll.contentSize.height - height
                guard grown > 0 else { return }
                self?.endWatch()
                scroll.contentOffset.y += grown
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
