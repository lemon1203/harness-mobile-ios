import SwiftUI
import UIKit
import PhotosUI
import Combine

/// 空态「Agent / 聊天」分段的强类型选项；rawValue 与官方 preset id 对齐。
internal enum ChatEmptyStateMode: String, CaseIterable, Identifiable {
    case standard
    case chat

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return "Agent"
        case .chat: return "聊天"
        }
    }
}

/// 后台/前台切换时，SwiftUI ScrollView 的 contentOffset 可能停留在旧内容高度之外
/// （视口因 error banner、活动卡片或尾窗变化而缩小），导致聊天区整片空白、必须手动拖动才恢复。
/// 这个透明桥接只在前台恢复后的几帧内把越界 offset clamp 回有效范围，不干预正常滚动/手势，
/// 也不改变 followBottom（用户正在读历史时保持其阅读位置）。
/// 注意：必须挂在 `ScrollView` 内容内部（其 superview 链才经过底层 UIScrollView），
/// 挂在 ScrollView 本体 `.background` 会变成 UIScrollView 的兄弟宿主视图而找不到目标。
internal final class HMChatScrollBoundsView: UIView {
    private var observers: [NSObjectProtocol] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        let center = NotificationCenter.default
        for name in [UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.scheduleClamp()
            })
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    private func scheduleClamp() {
        for delay in [0.02, 0.14, 0.35, 0.7, 1.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.clampIfNeeded()
            }
        }
    }

    private func clampIfNeeded() {
        // 从 ScrollView 内容视图向上找最近的一个 UIScrollView：即聊天主滚动视图
        // （代码块的横向 ScrollView 是内容的子视图，不会出现在 superview 链里）。
        var current: UIView? = superview
        var target: UIScrollView?
        while let view = current {
            if let scrollView = view as? UIScrollView { target = scrollView; break }
            current = view.superview
        }
        guard let scroll = target else { return }
        let inset = scroll.adjustedContentInset
        let minY = -inset.top
        let maxY = max(minY, scroll.contentSize.height - scroll.bounds.height + inset.bottom)
        let offsetY = scroll.contentOffset.y
        let clamped = min(max(offsetY, minY), maxY)
        if abs(clamped - offsetY) > 1 {
            scroll.contentOffset.y = clamped
        }
    }
}

internal struct HMChatScrollBoundsBridge: UIViewRepresentable {
    func makeUIView(context: Context) -> HMChatScrollBoundsView { HMChatScrollBoundsView() }
    func updateUIView(_ uiView: HMChatScrollBoundsView, context: Context) {}
}

/// 初始位置与对齐由系统锚点稳定（Fish Pocket 同款）；空态保持顶部对齐。
/// **不再设置 `.sizeChanges` 底部锚点**：该 role 会在任何内容高度变化（展开更早一段 / 翻更早一页 /
/// 流式追加 / 裁剪重排）时由系统直接调整 contentOffset；且动态改 anchor 值（bottom ↔ nil）在真机上
/// 并不能可靠地关掉它。用户上滑读历史或轮次跳转后一旦内容变化就会被系统锚回底部。
/// 因此非空态只保留 `.initialOffset(.bottom)` 与 `.alignment(.bottom)`：
/// - `.initialOffset(.bottom)` 首帧落底；
/// - `.alignment(.bottom)` 只在内容小于视口时决定静态对齐（短会话 / 生成中内容不足一屏也贴底，
///   不把消息顶在上方留大块空白；与 `.sizeChanges` 不同，它不参与尺寸变化时的 contentOffset 锚定）；
/// - 短内容贴底由两处共同保证：`timelineRowsFrame` 的 `minHeight: visibleHeight` 帧在非空时
///   `alignment: .bottom`（把 VStack 压到可见区底部；空态仍 `.top`），以及本处的 `.alignment(.bottom)`；
/// - 尺寸变化不设锚点（保留当前 contentOffset），贴底跟随全部交给 `ChatBottomFollow` 的显式滚动。
internal struct ChatTimelineAnchor: ViewModifier {
    let isEmpty: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            if isEmpty {
                content
                    .defaultScrollAnchor(.top, for: .initialOffset)
                    .defaultScrollAnchor(.top, for: .sizeChanges)
                    .defaultScrollAnchor(.top, for: .alignment)
            } else {
                content
                    .defaultScrollAnchor(.bottom, for: .initialOffset)
                    .defaultScrollAnchor(.bottom, for: .alignment)
            }
        } else {
            content.defaultScrollAnchor(isEmpty ? .top : .bottom)
        }
    }
}

/// 距底 25pt 内视为跟随（Fish Pocket BottomFollow）：内容增长自动贴底，
/// 视口因键盘/输入栏缩小或底部浮动列（草稿条等）只增 inset 而底边离开时同样补滚。
///
/// 跟随状态代表「用户意图」，不能由几何距离或内容变化自己恢复：
/// - 用户手指开始拖动（`.interacting`）立即暂停跟随；
/// - 暂停后只有用户向下滚到真正底部（且窗口贴尾）或显式操作（回到底部按钮 / 发送）才恢复；
/// - 内容长高 / 收缩（展开更早一段、翻更早一页、裁剪远端行、流式追加、占位收起）一律不改跟随状态；
///   仅在仍在跟随（atBottom && followsTail）时把底边重新贴回可视区下沿：内容长高 / 占位收起（收缩）
///   走 `follow(false)`，视口变高（键盘收起、底部浮动列变矮，distance 变 ≤0）也走 `follow(false)`（force 贴底）；
///   读历史 / 非尾窗不介入；
/// - 轮次跳转期间（isJumping）整个回调短路：跳转前后的窗口重建/重试滚动不得重新武装跟随；
/// - 只有窗口贴住已加载尾部（followsTail）时增长才允许触发贴底——有界历史窗口里「距底 25pt」
///   只是窗口底边；下一次 expandUp 增长若触发 scrollToBottom，会经 ensureTailWindow → resetTail
///   直接跳回会话最新消息。
internal struct ChatBottomFollow: ViewModifier {
    @Binding var atBottom: Bool
    /// 窗口下沿是否贴住已加载消息尾部（ChatTimelineWindow.followsTail）。
    var followsTail: Bool = true
    /// 轮次跳转进行中（ChatView.isJumpScrolling）：回调短路，绝不恢复/触发跟随。
    var isJumping: Bool = false
    let follow: (_ animated: Bool) -> Void
    /// 同帧贴底（build 128）：内容增高的同一几何回调里直接补 contentOffset，不等异步 scrollToBottom；
    /// 前缀布局逐行长高时 running 状态行不再先被压下再弹回。
    var pin: ((CGFloat) -> Void)? = nil

    private struct Metrics: Equatable {
        var contentHeight: CGFloat
        var distance: CGFloat
        var offset: CGFloat
        /// 滚动区底部 inset（safeAreaInset 底部浮动列高度与键盘避让合计）。
        var bottomInset: CGFloat
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: Metrics.self) { geometry in
                Metrics(
                    contentHeight: geometry.contentSize.height,
                    distance: geometry.contentSize.height + geometry.contentInsets.bottom - geometry.visibleRect.maxY,
                    offset: geometry.contentOffset.y,
                    bottomInset: geometry.contentInsets.bottom
                )
            } action: { old, new in
                // 跳转期间窗口在重建：任何 offset/尺寸变化都不是用户滚动意图，短路。
                guard !isJumping else { return }
                let contentDelta = new.contentHeight - old.contentHeight
                let offsetDelta = new.offset - old.offset
                let insetDelta = new.bottomInset - old.bottomInset
                let distanceDelta = new.distance - old.distance

                // 用户向更早内容滚动（offset 减小）优先于一切：即使同一帧内容长高/让路/补偿，
                // 也先退出跟随并直接返回，绝不用旧 atBottom 把用户拉回底部。
                if offsetDelta < -0.5, new.distance > Self.threshold {
                    if atBottom { atBottom = false }
                    return
                }

                if contentDelta > 0 {
                    // 内容长高：只有仍在跟随中且窗口贴住尾部才贴底；读历史 / 有界窗口一律不滚动。
                    if atBottom, followsTail {
                        pin?(new.contentHeight)
                        follow(false)
                    }
                    return
                }
                if contentDelta < 0 {
                    // 内容收缩（回合结束移除运行状态占位 / 富行 hold 结束 / 裁剪远端行）：不改变跟随状态，
                    // 但跟随中且窗口贴尾时末条会被抬起一截（与 composer 间空一块）→ 立即无动画贴底补回。
                    // 读历史（atBottom == false）与有界历史窗口（followsTail == false）不介入。
                    if atBottom, followsTail { follow(false) }
                    return
                }

                // distance 的增量不超过 inset 增量：说明变多的只是底部让出的高度，
                // 同一事件里没有额外的用户上滑（上滑会让增量超过它）。
                let roomShrankOnly = insetDelta > Self.insetEpsilon
                    && distanceDelta > 0
                    && distanceDelta <= insetDelta + 1
                if atBottom, abs(offsetDelta) < 0.5, distanceDelta > 0, new.distance > Self.threshold {
                    // 内容高度与 offset 都没变，只有可见区变矮（键盘/底部浮动列）：继续补滚。
                    follow(true)
                } else if atBottom, roomShrankOnly, distanceDelta > 0, new.distance > Self.threshold {
                    // 同上，但系统已顺手挪了一点 offset / 跟随处于过渡帧：仍跟随就立即贴底。
                    follow(false)
                } else if !atBottom, followsTail, offsetDelta > 0.5, new.distance <= Self.threshold {
                    // 用户自己向下滚到真正底部（且窗口贴尾）才恢复跟随；
                    // 上滑、裁剪、KVO 补偿造成的 distance 变小 offsetDelta 不会为正，不会误触。
                    atBottom = true
                } else if atBottom, followsTail, abs(offsetDelta) < 0.5, distanceDelta < -0.5 {
                    // 视口变高（键盘收起 / 底部浮动列变矮）：contentHeight、offset、inset 都没变，
                    // 只有 visibleRect.maxY 变大、distance 变小 → 旧三分支都不命中，消息会停在旧键盘上沿。
                    // 跟随时旧 distance ≈ 0，视口变高后 distance 变成 ≤0 的负值 → 不能用
                    // `new.distance > threshold` 过滤（那样永远不命中）；offset/内容高度未变而
                    // distance 明显变小已唯一说明可见区变高。
                    // 必须用 follow(false)（animated=false → scrollToBottom force:true）：animated 路径在
                    // `!force && atEnd`（atEnd = distance ≤ 25，负值也 true）处会直接 break 不滚，补不到底部。
                    // 读历史（atBottom == false）与有界历史窗口（followsTail == false）不介入。
                    follow(false)
                }
            }
            .onScrollPhaseChange { _, newPhase, context in
                guard !isJumping else { return }
                if newPhase == .interacting {
                    // 手指接管滚动即暂停跟随，不等距离超过 25pt：拖动首帧若恰与内容增长同帧，
                    // 也不会再用旧 atBottom 触发贴底。只认 .interacting，不据此做任何按钮显隐。
                    if atBottom { atBottom = false }
                } else if newPhase == .idle, followsTail {
                    // 手势 / 惯性停稳在真正底部（含底部回弹归位、小幅拖动松手）才恢复跟随。
                    // 有界历史窗口（!followsTail）不在此恢复：距底 ≤25 只是窗口底边。
                    let g = context.geometry
                    let distance = g.contentSize.height + g.contentInsets.bottom - g.visibleRect.maxY
                    if distance <= Self.threshold, !atBottom { atBottom = true }
                    // 「拖动收键盘」：HMChatDragKeyboardDismissBridge 在 pan `.began` 就 resignFirstResponder，
                    // `.interacting` 已先把 atBottom 置 false；键盘收起期间视口变高，几何回调到来时
                    // atBottom=false → 上面的视口变高分支被跳过；慢拖/按住到键盘完全收完再松手时，
                    // `.idle` 之后不再有几何回调。此时 distance 已 < 0（内容底高于视口底，负值也 ≤25），
                    // 必须在这里 force 贴底（follow(false) → animated=false → scrollToBottom force:true），
                    // 否则消息停在旧键盘上沿、followBottom 仍 true → 回底按钮不可见，用户无入口。
                    // 长内容上滑读历史时 distance 为正 → 不触发、不覆盖用户位置；有界窗口（!followsTail）
                    // 不进本分支；短内容 distance<0 本就该贴底（follow(false) 无副作用）。
                    if distance < -0.5 { follow(false) }
                }
            }
        } else {
            content
        }
    }

    fileprivate static let threshold: CGFloat = 25
    /// inset 变化噪声阈值：避免亚点/取整抖动在布局往返中反复触发。
    fileprivate static let insetEpsilon: CGFloat = 0.5
}

/// iOS 17 无 scroll geometry：通过底部哨兵是否在可见范围内判断是否在底部。
internal struct ChatLegacyBottomFollow: ViewModifier {
    @Binding var atBottom: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
        } else {
            content.onGeometryChange(for: Bool.self) { proxy in
                guard let visible = proxy.bounds(of: .scrollView) else { return true }
                return proxy.size.height - visible.maxY <= ChatBottomFollow.threshold
            } action: { atBottom = $0 }
        }
    }
}

internal struct ChatTimelineFill: Equatable {
    var height: CGFloat
    var room: CGFloat
}

/// 用户自己的消息与新一轮开始才主动贴底；流式/工具增长由 ChatBottomFollow 处理。
internal struct ChatTimelineFollow: View {
    let messages: [ChatMessage]
    let isSending: Bool
    let ownMessage: () -> Void
    let turnStarted: () -> Void

    var body: some View {
        return Color.clear
            .onChange(of: messages.last?.id) { _, _ in
                if messages.last?.role == .user { ownMessage() }
            }
            .onChange(of: isSending) { _, sending in
                if sending { turnStarted() }
            }
    }
}

/// 用户手指一开始拖动时间线就收起键盘（对齐 OpenCode `scrollViewWillBeginDragging` → `dismissKeyboard()`）：
/// SwiftUI 的 `.scrollDismissesKeyboard(.interactively)` 只在朝键盘方向拖时才交互收起，
/// 上滑翻看更早消息不会收。这里挂在聊天 ScrollView 内容内部，向上找到主 UIScrollView，
/// 只在其 `panGestureRecognizer` 进入 `.began`（真实用户拖动，任何方向）时 resignFirstResponder；
/// 程序化 `scrollTo`/内容增长/键盘动画不触发 pan，composer 内部 text view 的滚动与选择也不经过该 pan。
internal struct HMChatDragKeyboardDismissBridge: UIViewRepresentable {
    func makeUIView(context: Context) -> Bridge { Bridge() }

    func updateUIView(_ uiView: Bridge, context: Context) {
        uiView.attach()
    }

    final class Bridge: UIView {
        private weak var attachedScrollView: UIScrollView?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        deinit { detach() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                attach()
            } else {
                detach()
            }
        }

        func attach() {
            var current: UIView? = superview
            var target: UIScrollView?
            while let view = current {
                if let scrollView = view as? UIScrollView { target = scrollView; break }
                current = view.superview
            }
            guard let scroll = target, attachedScrollView !== scroll else { return }
            detach()
            attachedScrollView = scroll
            scroll.panGestureRecognizer.addTarget(self, action: #selector(handlePan(_:)))
        }

        func detach() {
            guard let scroll = attachedScrollView else { return }
            scroll.panGestureRecognizer.removeTarget(self, action: #selector(handlePan(_:)))
            attachedScrollView = nil
        }

        @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard gesture.state == .began,
                  gesture === attachedScrollView?.panGestureRecognizer else { return }
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                            to: nil, from: nil, for: nil)
        }
    }
}

/// 更早历史加载中的统一轻量指示（build 135）：仅 36pt 高的小 spinner。
/// 不再显示整行加载文案，更不再显示任何阻断式上滑提示（build 135 移除）。
internal struct HMOlderLoadingRow: View {
    var body: some View {
        ProgressView()
            .controlSize(.small)
            .tint(HMColor.textSecondary)
            .frame(maxWidth: .infinity, minHeight: 36)
            .accessibilityLabel("正在加载更早的消息")
    }
}

/// 顶部「更早历史」触发器（本机/远程已加载行展开、本机尾窗分页共用）。
/// **连续上滑闸门（build 135）**：闸门状态放在 `ChatTimelineViewport.olderGate`（prepend 后内容键变化不会冲掉它）：
/// - 挂载 / 首屏 / 跳转聚焦时 `near` 可能天生为 true：near 由 false→true **不武装**，只登记、不自动展开；
/// - `armed` 只由真实手指拖动（`scrollPhase == .interacting`）武装，松手后的 `.decelerating` 惯性保持有效；
///   滚动停稳（`.idle`）或程序化滚动（`.animating`）立即解除——停稳静置不会自己把历史铺完；
/// - 触发条件 = 本触发器几何 near && gate.near && gate.armed && !gate.cooling && !isJumping && !isLoading && 无错误；
///   **不要求 `.idle`**：持续按住上滑时，冷却（约 160ms）结束后仍 near && armed 就继续展开下一段，无需新手势；
/// - `fireKey` 在冷却期间为空、冷却结束由视口发布 olderGate 后恢复 → `.task(id:)` 重启 → 连续多段展开；
///   `baseKey`（会话 / 窗口首行 / 已加载首条）只参与 fireKey 内容，**不在内容键变化时重置闸门**；
/// - `near` 用本触发器自己的几何（@State）与 gate.near 双重确认：上一个触发器卸载时的陈旧 near 不会触发多余一段。
/// 加载本身放到非结构化 `Task { @MainActor }`：闸门冷却 / 视图 task 重启都不会把正在 await 的展开取消。
/// `isJumping`（轮次跳转期间）一律不加载。UI：加载中仅轻量 spinner；错误卡 + 重试保留；静置无阻断提示。
internal struct ChatLoadOlderTrigger: View {
    @ObservedObject var viewport: ChatTimelineViewport
    let timelineTop: CGFloat
    let taskKey: [String?]?
    let isLoading: Bool
    let errorMessage: String?
    let load: () async -> Void
    /// 触发距离（屏数）：本机默认两屏；远程窗口只按一段（16 行）展开，收得更紧，避免展开时下沿还在视口里。
    var lead: CGFloat = 2
    /// 轮次跳转进行中：不做任何自动加载（含已排队任务）。
    var isJumping: Bool = false

    /// 本触发器自身几何的 near；挂载初值 false，避免上一触发器卸载时的陈旧 near 触发多余一段。
    @State private var near = false

    private var baseKey: String {
        taskKey?.map { $0 ?? "" }.joined(separator: "|") ?? ""
    }

    /// 可触发的 fireKey：闸门（near/armed/冷却）+ 本地状态都就绪时才非空；
    /// 空串表示未就绪（task 只跑一次空 guard，不加载）。
    private var fireKey: String {
        let gate = viewport.olderGate
        guard near, gate.near, gate.armed, !gate.cooling,
              !isJumping, !isLoading, errorMessage == nil else { return "" }
        return baseKey
    }

    var body: some View {
        return Group {
            if let errorMessage, !isLoading {
                olderErrorCard(errorMessage)
            } else if isLoading {
                HMOlderLoadingRow()
            } else {
                // 已加载的更早行靠近顶部会自动连续展开；静置不显示任何阻断提示。
                // 占位高度与顶部状态行（bar 的 32pt 小按钮/到最早行、36pt spinner）基本一致，
                // 这样自动续页前后 start==0（bar）↔ start>0（本触发器）切换时锚行不会被顶跳。
                Color.clear
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .accessibilityHidden(true)
            }
        }
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.frame(in: .global).maxY > timelineTop - lead * (proxy.bounds(of: .scrollView)?.height ?? 0)
        } action: { isNear in
            if near != isNear { near = isNear }
            viewport.noteOlderTriggerNear(isNear)
        }
        .task(id: fireKey) {
            guard !fireKey.isEmpty else { return }
            // 冷却结束后再等一拍布局稳定（短 yield），然后向闸门领取这一次触发资格。
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled,
                  viewport.takeOlderFire(isJumping: isJumping,
                                         isLoading: isLoading,
                                         hasError: errorMessage != nil) else { return }
            // 非结构化 Task：闸门冷却 / fireKey 变空 / 视图 task 重启都不会取消在途分页或展开。
            Task { @MainActor in
                await load()
            }
        }
        .accessibilityLabel("正在加载更早的消息")
    }

    private func olderErrorCard(_ message: String) -> some View {
        return VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HMColor.warning)
                Text("更早的消息加载失败")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
            }
            Text(message)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineSpacing(2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                HMHaptics.tap()
                Task { await load() }
            } label: {
                Text("重试")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.accent)
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(HMColor.accentSoft, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(HMScaleButtonStyle())
            .disabled(isLoading)
            .accessibilityLabel("重新加载更早的消息")
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
    }
}

/// 远程自动续页触发器（build 135）：窗口已顶到已加载头部（start == 0）且仍有更早历史时，
/// 用户真实拖动靠近顶部（near）→ 自动 `loadOlderHistory()` 取下一页；成功后由
/// `beginRemoteOlderLoad(automatic: true)` 自动展开新页紧邻锚行的 16 行（锚定、窗口仍有界），
/// 继续滑到新页头部再取下一页，直到 `hasMore == false`，最终可展开到 `ids[0]`（第一条）。
/// 与 `ChatLoadOlderTrigger` 共用 `ChatTimelineViewport.olderGate`：
/// - near 只登记、不武装；armed 仅真实拖动（含松手后的 `.decelerating` 惯性）有效；`.idle`/`.animating` 不触发；
/// - 触发后进入约 160ms 短冷却；冷却期间 `fireKey` 为空、结束由视口发布 olderGate 后恢复，
///   新页到达（ids.first / firstDrawnID 变化）也会让 `.task(id:)` 重启 → 无需新手势、无需 `.idle` 继续取页；
/// - 只由调用方在 `start == 0 && hasMore && !loading && error == nil` 时渲染；在途由 store 守卫去重；
/// - 出错停下显示错误卡 + 重试（手动入口），不自动重试、不风暴。
internal struct ChatAutoOlderPageTrigger: View {
    @ObservedObject var viewport: ChatTimelineViewport
    let timelineTop: CGFloat
    let taskKey: [String?]?
    let load: () async -> Void
    var lead: CGFloat = 1
    /// 轮次跳转进行中：不自动翻页。
    var isJumping: Bool = false

    /// 本触发器自身几何的 near；挂载初值 false，避免上一触发器卸载时的陈旧 near 触发多余一页。
    @State private var near = false

    private var baseKey: String {
        taskKey?.map { $0 ?? "" }.joined(separator: "|") ?? ""
    }

    private var fireKey: String {
        let gate = viewport.olderGate
        guard near, gate.near, gate.armed, !gate.cooling, !isJumping else { return "" }
        return baseKey
    }

    var body: some View {
        return Color.clear
            .frame(height: 1)
            .onGeometryChange(for: Bool.self) { proxy in
                proxy.frame(in: .global).maxY > timelineTop - lead * (proxy.bounds(of: .scrollView)?.height ?? 0)
            } action: { isNear in
                if near != isNear { near = isNear }
                viewport.noteOlderTriggerNear(isNear)
            }
            .task(id: fireKey) {
                guard !fireKey.isEmpty else { return }
                // 冷却结束后再等一拍布局稳定，再领取触发资格（自动续页主路径，不需要新手势 / 不要求 .idle）。
                try? await Task.sleep(for: .milliseconds(40))
                guard !Task.isCancelled,
                      viewport.takeOlderFire(isJumping: isJumping, isLoading: false, hasError: false) else { return }
                Task { @MainActor in
                    await load()
                }
            }
            .accessibilityHidden(true)
    }
}

/// 远程非尾部窗口：滚动到已画行下沿附近时，把已加载的更新消息再展开一段（不发起网络请求）。
/// 目标行只在上沿（跳转/首屏）。**保留手势闸门**（一手势最多展开一段）：expandDown 后若
/// `trimHeadIfNeeded` 裁掉头部 16 行并做负向 offset 补偿，尾触发器的全局位置不变（contentY−offset
/// 抵消）→ near 恒 true → 去闸门会在短行窗口（48 行总高 < 2×视口）里每 ~120ms 自走 16 行直到会话尾，
/// 并把跳转聚焦的目标行裁掉。`isJumping`（轮次跳转期间）完全不触发；挂载后首次求值只登记当前
/// 手势序号、不因已有手势/无手势自动展开。上行 `ChatLoadOlderTrigger` 是另一套规则（真实拖动 + 160ms 短冷却
/// 连续展开；expandUp 把顶部触发器上推 16 行、offset-from-top 变大 → near 自然变 false，停稳即停），
/// 下行没有锚定上移、触发器可能恒 near，所以仍只保留「一次拖动停稳后展开一段」这道闸门。
internal struct ChatWindowMoreTrigger: View {
    let timelineTop: CGFloat
    let taskKey: [String?]?
    /// 用户滚动停止序号（HMChatScrollRevealBridge 在真实拖拽结束后递增）：一手势下一次展开。
    let scrollSettled: Int
    /// 轮次跳转进行中：禁止自动向下展开，避免扩张/裁剪抢走跳转目标。
    let isJumping: Bool
    let load: () async -> Void

    @State internal var near = false
    @State private var firedSettled = -1

    private var fireKey: String? {
        guard near, !isJumping else { return nil }
        let base = taskKey?.map { $0 ?? "" }.joined(separator: "|") ?? ""
        return "\(base)|\(scrollSettled)"
    }

    var body: some View {
        return Color.clear
            .frame(height: 1)
            .onGeometryChange(for: Bool.self) { proxy in
                let height = proxy.bounds(of: .scrollView)?.height ?? 0
                guard height > 0 else { return false }
                return proxy.frame(in: .global).minY < timelineTop + 2 * height
            } action: { near = $0 }
            .task(id: fireKey) {
                guard near, !isJumping else { return }
                // 挂载后首次求值只登记当前手势序号：跳转聚焦窗口出现/卸载重挂时不自动展开。
                if firedSettled < 0 {
                    firedSettled = scrollSettled
                    return
                }
                guard firedSettled != scrollSettled else { return }
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled, near, !isJumping, firedSettled != scrollSettled else { return }
                firedSettled = scrollSettled
                await load()
            }
            .accessibilityHidden(true)
    }
}

/// 时间线快照的引用缓存（P0-B）：同一消息版本内复用 O(n) 建好的行/轮次索引，避免每次 body 重建都全量重扫。
/// 无 @Published，不驱动视图失效。键含 messagesRevision + 条数 + 首末条 id + 会话键；
/// 流式 flush / 历史重建 / 切换会话 / 远程对账都会改键。
@MainActor
internal final class ChatTimelineSnapshotCache: ObservableObject {
    /// 显式提供（类内无 @Published，不主动发送）：避免依赖默认合成的 objectWillChange。
    let objectWillChange = ObservableObjectPublisher()

    private struct Key: Equatable {
        let session: String
        let revision: Int
        let count: Int
        let firstID: UUID?
        let lastID: UUID?
    }

    private var cachedKey: Key?
    private var cachedSnapshot: AnyObject?

    func snapshot<Store: ConversationStoreProtocol>(store: Store,
                                                    sessionKey: String) -> ChatTimelineRenderSnapshot<Store> {
        let messages = store.messages
        let key = Key(session: sessionKey,
                      revision: store.messagesRevision,
                      count: messages.count,
                      firstID: messages.first?.id,
                      lastID: messages.last?.id)
        if cachedKey == key, let cached = cachedSnapshot as? ChatTimelineRenderSnapshot<Store> {
            // 每次视图求值重新开始记忆化：flow/header/segments/finalReply 只在该次求值内复用，
            // 避免过程/实时状态变化（messages 未变）时读到旧 flow。
            cached.beginEvaluation()
            return cached
        }
        let snapshot = ChatTimelineRenderSnapshot<Store>(store: store)
        cachedKey = key
        cachedSnapshot = snapshot
        snapshot.beginEvaluation()
        return snapshot
    }
}

/// 一次视图求值内的时间线轻量快照：只读一次 `store.messages`，随后用预计算的行/轮次索引驱动渲染，
/// 避免每个可见行都再 `store.messages.filter` 全量扫描（O(n²)）。实例由 `ChatTimelineSnapshotCache`
/// 按消息版本复用；`beginEvaluation()` 每次求值清空 flow/header/segments/finalReply 记忆化，
/// 同一次求值内按 turn（+ live/history 来源）只计算一次。
@MainActor
internal final class ChatTimelineRenderSnapshot<Store: ConversationStoreProtocol> {
    let messages: [ChatMessage]
    let ids: [String]
    let indexByID: [UUID: Int]
    let assistantIDsByTurn: [Int: [String]]
    let lastUserIDByTurn: [Int: UUID]
    let untypedLastUserID: UUID?
    /// build 136 O(1) 行定位索引（init 一次 O(n) 预计算，供行 context 取代 `snapshot.ids.firstIndex(of:)` /
    /// `snapshot.messages.lastIndex(where:)` 线性扫描；不改任何既有字段语义）：
    /// - `lastUserMessageIndex` / `lastAssistantMessageIndex`：最后一条 user / assistant 行下标（无则 nil）；
    /// - `assistantMessageIndexByTurn`：按 turn 的助手行 UUID → messages / ids 下标（含空正文的纯过程助手行）；
    /// - `lastAssistantReplyIndexByTurn`：按 turn「有正文的助手行」（与 `assistantIDsByTurn` 同口径）最后一行的下标，
    ///   与 `assistantIDsByTurn[turn]?.last.flatMap { ids.firstIndex(of:) }` 等值。
    let lastUserMessageIndex: Int?
    let lastAssistantMessageIndex: Int?
    let assistantMessageIndexByTurn: [Int: [UUID: Int]]
    let lastAssistantReplyIndexByTurn: [Int: Int]
    /// 与 `messages`/`ids` 同序的 turn 归属与 user 标记：渲染范围按 turn 收尾（含 interleaved user）
    /// 时 O(1) 读取，不再每次视图求值重新 map 全量消息。
    let turns: [Int?]
    let isUserRow: [Bool]
    /// 每轮带 footer 的 turn-tail 助手行（复制/用量/时间）：折叠时优先保留它，保证正文与 footer 一起可见。
    let footerRowIDByTurn: [Int: String]
    /// 官方 next-input 延迟收起：已加载最新轮次 + 最新轮之后没有新的用户行（待回声乐观行或已回声但事件不带 turn 的用户行）。
    let latestTurn: Int?
    let hasPendingTranscriptEcho: Bool
    let lastMessageID: UUID?
    let lastAssistantID: UUID?
    private var flowCache: [Int: OfficialTurnFlow?] = [:]
    private var liveFlowLoaded = false
    private var liveFlowValue: OfficialTurnFlow?
    /// 过程派生缓存键：同一 turn 可能同时存在历史 flow 与 live flow（turnStartedAt 未清时），
    /// 用 isLive 区分来源，避免两种 flow 的结果互相串用。
    private struct TurnFlowKey: Hashable {
        let turn: Int
        let isLive: Bool
    }
    private struct HeaderCacheEntry { let state: OfficialTurnHeaderState? }
    private struct SegmentsCacheEntry {
        let ids: [String]
        let segments: [[OfficialFlowItem]]
    }
    private struct FinalReplyCacheEntry {
        let ids: [String]
        let replyID: String?
    }
    private var headerCache: [TurnFlowKey: HeaderCacheEntry] = [:]
    private var segmentsCache: [TurnFlowKey: SegmentsCacheEntry] = [:]
    private var finalReplyCache: [TurnFlowKey: FinalReplyCacheEntry] = [:]

    init(store: Store) {
        let all = store.messages
        messages = all
        ids = all.map(\.id.uuidString)
        var idIndex: [UUID: Int] = [:]
        var assistantIndexByTurn: [Int: [UUID: Int]] = [:]
        var lastReplyIndexByTurn: [Int: Int] = [:]
        var lastUserIndex: Int?
        var lastAssistantIndex: Int?
        for (index, message) in all.enumerated() {
            idIndex[message.id] = index
            if message.role == .user {
                lastUserIndex = index
            } else if message.role == .assistant {
                lastAssistantIndex = index
                if let turn = message.turn {
                    assistantIndexByTurn[turn, default: [:]][message.id] = index
                    // 与 assistantIDsByTurn 同口径：只统计有正文的助手行（最后一条即该轮最后回复行）。
                    if !message.text.isEmpty { lastReplyIndexByTurn[turn] = index }
                }
            }
        }
        indexByID = idIndex
        lastUserMessageIndex = lastUserIndex
        lastAssistantMessageIndex = lastAssistantIndex
        assistantMessageIndexByTurn = assistantIndexByTurn
        lastAssistantReplyIndexByTurn = lastReplyIndexByTurn

        var assistants: [Int: [String]] = [:]
        for message in all where message.role == .assistant && !message.text.isEmpty {
            guard let turn = message.turn else { continue }
            assistants[turn, default: []].append(message.id.uuidString)
        }
        assistantIDsByTurn = assistants

        // 与原 `store.messages.last { $0.role == .user && ($0.turn == turn || $0.turn == nil) }` 等价：
        // 反向扫描，先遇到（数组更靠后）的无轮次 user 覆盖此前尚未定位的轮次。
        var users: [Int: UUID] = [:]
        var untyped: UUID?
        for message in all.reversed() where message.role == .user {
            if untyped != nil { continue }
            if let turn = message.turn {
                if users[turn] == nil { users[turn] = message.id }
            } else if untyped == nil {
                untyped = message.id
            }
        }
        lastUserIDByTurn = users
        untypedLastUserID = untyped

        turns = all.map(\.turn)
        isUserRow = all.map { $0.role == .user }
        latestTurn = all.last(where: { $0.turn != nil })?.turn
        if let latestIndex = all.lastIndex(where: { $0.turn != nil }) {
            // 本机乐观行（turn nil）/ 远程 optimisticSends，以及远程已回声但 user/message 事件不带 data.turn 的用户行，
            // 出现在最新带 turn 消息之后都说明下一条用户输入已出现 → 最新完成轮立即收起。
            hasPendingTranscriptEcho = all[(latestIndex + 1)...].contains { $0.role == .user }
        } else {
            hasPendingTranscriptEcho = false
        }
        var footers: [Int: String] = [:]
        for message in all where message.role == .assistant && message.isTurnTail && message.footer != nil {
            guard let turn = message.turn else { continue }
            footers[turn] = message.id.uuidString
        }
        footerRowIDByTurn = footers

        lastMessageID = all.last?.id
        lastAssistantID = all.last(where: { $0.role == .assistant })?.id
    }

    func index(of id: UUID) -> Int? { indexByID[id] }

    /// build 136：行 context 的 O(1) 定位。
    /// 该 turn 某条助手行（任意正文，含纯过程空 shell）在 messages / ids 中的下标。
    func assistantMessageIndex(for id: UUID, turn: Int) -> Int? { assistantMessageIndexByTurn[turn]?[id] }

    /// 同 `assistantMessageIndex(for:turn:)`，入参为 `ids` 里的 uuidString（`assistantIDsByTurn` 的字符串形态）。
    func assistantMessageIndex(forIDString id: String, turn: Int) -> Int? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        return assistantMessageIndexByTurn[turn]?[uuid]
    }

    /// 该 turn 最后一条有正文助手行的下标（O(1)）：等价于
    /// `assistantIDsByTurn[turn]?.last.flatMap { ids.firstIndex(of: $0) }`，替代线性 `firstIndex(of:)`。
    func lastAssistantReplyIndex(forTurn turn: Int) -> Int? { lastAssistantReplyIndexByTurn[turn] }

    func lastUserID(forTurn turn: Int) -> UUID? { lastUserIDByTurn[turn] ?? untypedLastUserID }

    func footerRowID(forTurn turn: Int) -> String? { footerRowIDByTurn[turn] }

    /// 官方 ChatView deferCollapse：collapseTiming == next-input 且无待回声 transcript 输入，
    /// 且该组所在轮次是已加载最新轮（ChatGroupSeat 的 bottom）。下条用户消息出现即收起。
    func stepDeferCollapse(for turn: Int, policy: OfficialPresentationPolicy) -> Bool {
        policy.collapseTiming == .nextInput && latestTurn == turn && !hasPendingTranscriptEcho
    }

    /// 按 turn 取官方过程 flow：同一 turn 在本次求值内只请求一次 store。
    func flow(forTurn turn: Int, store: Store) -> OfficialTurnFlow? {
        if let cached = flowCache[turn] { return cached }
        let value = store.officialTurnFlow(forTurn: turn)
        flowCache[turn] = value
        return value
    }

    /// 实时轮 flow 只读一次（生成中每个可见行都用到）。
    func liveFlow(store: Store) -> OfficialTurnFlow? {
        if !liveFlowLoaded {
            liveFlowValue = store.officialLiveTurnFlow
            liveFlowLoaded = true
        }
        return liveFlowValue
    }

    /// 每次视图求值开始时调用：清空本次求值内的全部记忆化（保留已建好的消息索引）。
    func beginEvaluation() {
        flowCache.removeAll(keepingCapacity: true)
        headerCache.removeAll(keepingCapacity: true)
        segmentsCache.removeAll(keepingCapacity: true)
        finalReplyCache.removeAll(keepingCapacity: true)
        liveFlowLoaded = false
        liveFlowValue = nil
    }

    /// 按 turn 记忆化官方头状态（纯函数，输入为 flow）。
    func headerState(forTurn turn: Int, flow: OfficialTurnFlow, isLive: Bool) -> OfficialTurnHeaderState? {
        let key = TurnFlowKey(turn: turn, isLive: isLive)
        if let cached = headerCache[key] { return cached.state }
        let state = OfficialTurnHeaderPresentation.state(for: flow)
        headerCache[key] = HeaderCacheEntry(state: state)
        return state
    }

    /// 按 turn 记忆化过程分段；ids 变化（同 turn 助手行集合变化）时重算。
    func segments(forTurn turn: Int, flow: OfficialTurnFlow, ids: [String], isLive: Bool) -> [[OfficialFlowItem]] {
        let key = TurnFlowKey(turn: turn, isLive: isLive)
        if let cached = segmentsCache[key], cached.ids == ids { return cached.segments }
        let segments = flow.processSegments(forReplyMessageIDs: ids)
        segmentsCache[key] = SegmentsCacheEntry(ids: ids, segments: segments)
        return segments
    }

    /// 按 turn 记忆化最终回复行 id（`flow.finalReplyMessageID() ?? ids.last`）。
    func finalReplyID(forTurn turn: Int, flow: OfficialTurnFlow, ids: [String], isLive: Bool) -> String? {
        let key = TurnFlowKey(turn: turn, isLive: isLive)
        if let cached = finalReplyCache[key], cached.ids == ids { return cached.replyID }
        let replyID = flow.finalReplyMessageID() ?? ids.last
        finalReplyCache[key] = FinalReplyCacheEntry(ids: ids, replyID: replyID)
        return replyID
    }
}

/// 会话页顶部渐进模糊（对齐 OpenCode `SessionHeaderBackdrop` / `SessionHeaderAppBlur` / `SessionHeaderStyle`）：
/// 通过 UIKit `UIVisualEffectView + CAFilter(type: "variableBlur") + 1px 灰度 ramp mask`，
/// 自屏幕顶端柔和渐隐到 safeTop + 64；默认 washOpacity = 0，不叠 canvas 实色块，暗色下不会出现 material 抬灰的色带。
/// **滚动揭示**：内容滚到 header 下方 0→24pt 时 radius 从 0→全强度（`revealed = clamp(scrolledUnderHeader/24,0,1)`），
/// 静止在顶部时干净无模糊，滚动中平滑揭示；参数取 OpenCode tunables 默认的轻量渐隐（radius 4.5 / fadeStart −20 / fadeEnd 64），
/// 整段 header 都在渐隐区而非 40pt 全强度实板，文字能透过顶栏被柔和模糊掉而不是被暗带截断。
/// Reduce Transparency / Increase Contrast / variableBlur 不可用时回退到 canvas 渐变 wash（对齐 OpenCode）。
/// 不拦截滚动与点击。
struct HMChatHeaderBackdrop: View {
    /// 滚动揭示单源：由聊天页内的 `HMChatScrollRevealBridge` 写入，只有本背板订阅（见 `HMChatHeaderReveal`）。
    @ObservedObject var reveal: HMChatHeaderReveal
    @Environment(\.hmDrawerSafeTop) private var safeTop
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    /// OpenCode tunables 默认（`HeaderBlurTunables`）：radius 4.5 / fadeStart −20 / fadeEnd 64 / fadeIn 24。
    /// fadeStart/fadeEnd 相对安全区顶：−20 让渐隐从状态栏内开始、贯穿整个 header，避免全强度实板。
    static let blurRadius: CGFloat = 4.5
    static let blurFadeStart: CGFloat = -20
    static let blurFadeEnd: CGFloat = 64
    static let blurFadeIn: CGFloat = 24

    /// 无障碍与 variableBlur 不可用时的 wash 参数（capsule 下沿 = safeTop + 52）。
    static let capsuleBottom: CGFloat = 52
    static let fadeEnd: CGFloat = 92
    static let increasedContrastWashOpacity: Double = 0.92
    static let increasedContrastFadeEnd: CGFloat = 104
    static let reducedTransparencyFadeEnd: CGFloat = 84

    private var blurEnabled: Bool { !reduceTransparency && HMVariableBlurView.isAvailable }
    /// 滚动揭示比例 0…1（对齐 OpenCode `SessionHeaderAppBlur.revealed`）：radius 随揭示比例缩放，
    /// 用 radius 而非 opacity 揭示——半透明 blur view 直接画会出错。
    private var revealed: CGFloat {
        Self.blurFadeIn > 0 ? min(max(reveal.scrolledUnderHeader / Self.blurFadeIn, 0), 1) : 1
    }
    private var washOpacity: Double {
        if reduceTransparency || !HMVariableBlurView.isAvailable { return 1 }
        if colorSchemeContrast == .increased { return Self.increasedContrastWashOpacity }
        return 0
    }
    private var washFadeStart: CGFloat { Self.capsuleBottom }
    private var washFadeEnd: CGFloat {
        if reduceTransparency { return Self.reducedTransparencyFadeEnd }
        if colorSchemeContrast == .increased { return Self.increasedContrastFadeEnd }
        return Self.fadeEnd
    }

    private var blurBandHeight: CGFloat { max(safeTop + max(Self.blurFadeStart, Self.blurFadeEnd), 1) }
    private var washBandHeight: CGFloat { max(safeTop + washFadeEnd, 1) }

    /// 1 到 fadeStart，smoothstep 到 fadeEnd（与 OpenCode `Appearance.strength` 一致）。
    private func strength(at y: CGFloat, fadeStart: CGFloat, fadeEnd: CGFloat) -> Double {
        guard y > fadeStart else { return 1 }
        guard fadeEnd > fadeStart, y < fadeEnd else { return 0 }
        let t = Double((y - fadeStart) / (fadeEnd - fadeStart))
        return 1 - t * t * (3 - 2 * t)
    }

    /// 与 OpenCode `Appearance.stops` 相同的采样方式：顶部到 fadeEnd 之间取 9 段（含起点）。
    private func gradientStops(opacity: Double, fadeStart: CGFloat, fadeEnd: CGFloat) -> [Gradient.Stop] {
        let height = max(safeTop + fadeEnd, 1)
        let solidEnd = safeTop + min(max(fadeStart, -safeTop), fadeEnd)
        var stops: [Gradient.Stop] = [.init(color: HMColor.canvas, location: 0)]
        for index in 0...8 {
            let y = solidEnd + (height - solidEnd) * CGFloat(index) / 8
            stops.append(.init(
                color: HMColor.canvas.opacity(
                    opacity * strength(at: y - safeTop, fadeStart: fadeStart, fadeEnd: fadeEnd)
                ),
                location: min(max(y / height, 0), 1)
            ))
        }
        return stops
    }

    var body: some View {
        ZStack(alignment: .top) {
            if blurEnabled {
                HMHeaderProgressiveBlurView(
                    safeTop: safeTop,
                    fadeStart: Self.blurFadeStart,
                    fadeEnd: Self.blurFadeEnd,
                    radius: Self.blurRadius * revealed
                )
                .frame(height: blurBandHeight)
            }
            if washOpacity > 0 {
                Rectangle()
                    .fill(
                        LinearGradient(
                            stops: gradientStops(
                                opacity: washOpacity,
                                fadeStart: washFadeStart,
                                fadeEnd: washFadeEnd
                            ),
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(height: washBandHeight)
            }
        }
        // 宿主 safeAreaRegions = .container：内容原点在安全区下方，向上偏移 safeTop 覆盖状态栏。
        // 不能再叠加 .edgesIgnoringSafeArea(.top)，否则原点/覆盖区间会错位。
        .offset(y: -safeTop)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 底部 composer 列的背板（对齐 OpenCode 浮动 composer 的玻璃/渐变透明观感）：
/// 自下而上全强度渐进模糊 → 顶缘渐隐，叠一层极淡 canvas 渐变保证可读；滚到输入栏下方的文本被柔和模糊而非黑底遮挡。
/// 作为底部列 `.background` 自动随列高（提示条/多行输入/键盘）伸缩；`allowsHitTesting(false)` 不拦滚动/点击。
/// Reduce Transparency / Increase Contrast / variableBlur 不可用时回退到更实的 canvas 渐变（系统材质自动降级）。
struct HMComposerBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    static let blurRadius: CGFloat = 6

    private var blurEnabled: Bool { !reduceTransparency && HMVariableBlurView.isAvailable }
    /// 底部渐变不透明度：正常极淡（文本可透见），无障碍/不可用时按系统材质回退更实。
    private var washOpacity: Double {
        if reduceTransparency || !HMVariableBlurView.isAvailable { return 0.92 }
        if colorSchemeContrast == .increased { return 0.6 }
        return 0.18
    }

    var body: some View {
        ZStack {
            if blurEnabled {
                HMComposerProgressiveBlurView(radius: Self.blurRadius)
            }
            // 顶部一小段保持全透明，让滚到输入栏上方的文字仍可见，再平滑渐隐进玻璃底色。
            LinearGradient(
                stops: [
                    .init(color: HMColor.canvas.opacity(0), location: 0),
                    .init(color: HMColor.canvas.opacity(0), location: 0.18),
                    .init(color: HMColor.canvas.opacity(washOpacity * 0.45), location: 0.62),
                    .init(color: HMColor.canvas.opacity(washOpacity), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
