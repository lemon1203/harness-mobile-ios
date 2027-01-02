import SwiftUI
import Foundation

/// 协作球/紧凑面板按需持有的子智能体目录状态（沿用 build 150/151 语义）：
/// 不自动轮询：overlay 在会话首次出现且 loader 可用时预取一次，面板每次出现/打开强制刷新一次
/// （即使预取已 loaded 也刷新；预取仍在途则复用同一请求）；关闭面板、切会话或任务重开时取消/失效旧结果，
/// 失败/旧宿主与真实空目录由状态区分。
@MainActor
final class ChatSubagentDirectoryModel: ObservableObject {
    enum LoadState: Equatable {
        case loading, loaded, unavailable
    }

    @Published private(set) var entries: [AIHubSubagentEntry] = []
    @Published private(set) var state: LoadState
    private var generation = 0
    private var inFlightID: Int?

    init(loaderAvailable: Bool = false) {
        state = loaderAvailable ? .loading : .unavailable
    }

    /// 按 loader 是否存在恢复初态（有 loader → .loading，无 loader → .unavailable），并清空真实条目。
    /// 用于切会话 / loader 变化 / 离屏：旧会话目录不能留给新会话的球体动效或面板。
    func reset(loaderAvailable: Bool) {
        generation &+= 1
        inFlightID = nil
        entries = []
        state = loaderAvailable ? .loading : .unavailable
    }

    /// 面板关闭：状态回到 loading（或保留已确认的 unavailable，避免自动关闭时闪回 loading 让球重新出现），
    /// 但保留最近一次成功加载的真实条目——球的“有成员运行中”动效只能基于最近一次真实加载，不造假、不轮询；
    /// 下次打开面板会强制再拉一次。旧请求按代次作废。
    func panelClosed(loaderAvailable: Bool) {
        generation &+= 1
        inFlightID = nil
        if !loaderAvailable {
            entries = []
            state = .unavailable
        } else if state == .unavailable {
            entries = []
        } else {
            state = .loading
        }
    }

    /// 加载目录：
    /// - 默认（overlay 预取）保持 loaded/in-flight 去重，同一打开周期只发起一次；
    /// - `forceRefresh: true`（面板每次出现/打开）即使 state == .loaded 也重新请求一次：请求期间保留已有 entries、
    ///   state = .loading 让面板显示载入态，成功替换条目，失败记 .unavailable；
    /// - `inFlightID != nil` 时直接复用同一在途请求（足够新鲜），不并发第二请求；返回 nil 记为 .unavailable。
    /// 取消或 generation 过期的旧响应不写状态。加载中不清空已有条目：面板用 state 显示真实加载态，
    /// 球体只消费最近一次成功加载的真实 activity。
    func load(loader: @MainActor () async -> AIHubSubagentDirectory?, forceRefresh: Bool = false) async {
        guard inFlightID == nil else { return }
        if !forceRefresh, state == .loaded { return }
        generation &+= 1
        let snapshot = generation
        inFlightID = snapshot
        state = .loading
        defer {
            if generation == snapshot, inFlightID == snapshot { inFlightID = nil }
        }
        let directory = await loader()
        guard !Task.isCancelled, generation == snapshot else { return }
        if let directory {
            entries = directory.entries
            state = .loaded
        } else {
            entries = []
            state = .unavailable
        }
    }
}

/// 输入栏右上方 44pt 动态协作球（OpenCode Living Orb 风格：单层玻璃 + 底层径向光晕/细弧环）与
/// 输入栏上方紧凑面板的锚点容器。挂载点与几何由 ChatView 实测后传入；球只在自己的 44pt 矩形热区响应手势，
/// 不拦截整页滚动。面板打开时由 `ChatCollaborationPanel` 在同一容器内渲染（不弹 sheet）。
struct ChatCollaborationBallOverlay<Store: ConversationStoreProtocol>: View {
    @ObservedObject var store: Store
    let sessionScope: String
    let subagentDirectoryLoader: (@MainActor () async -> AIHubSubagentDirectory?)?
    let onOpenSubagent: ((AIHubSubagentEntry) -> Void)?
    /// 时间线正在滚动（手指拖动/惯性/程序动画）：滚动即收起面板。
    let timelineScrolling: Bool
    /// 回底钮此刻可见（三条时间线路径的条件）：可见时球上移避让，不与其重叠。
    let backToBottomVisible: Bool
    /// 聊天页被其他呈现（父页子会话/模型面板/相机/确认框/审批等）遮住：暂停球与面板内环形动画。
    let animationsPaused: Bool
    let anchor: ChatCollaborationAnchor
    @Binding var isPresented: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var subagentModel: ChatSubagentDirectoryModel
    @State private var surgeToken = 0
    /// 切会话 / loader 变化时递增，令 overlay 的目录预取任务在 reset 之后重新起一次（不轮询）。
    @State private var directoryEpoch = 0
    /// 切会话 / loader 变化导致的收起不算“用户关闭面板”，不触发 panelClosed 去作废新会话的预取。
    @State private var suppressPanelClosed = false

    init(store: Store,
         sessionScope: String,
         subagentDirectoryLoader: (@MainActor () async -> AIHubSubagentDirectory?)?,
         onOpenSubagent: ((AIHubSubagentEntry) -> Void)?,
         timelineScrolling: Bool,
         backToBottomVisible: Bool,
         animationsPaused: Bool,
         anchor: ChatCollaborationAnchor,
         isPresented: Binding<Bool>) {
        _store = ObservedObject(wrappedValue: store)
        self.sessionScope = sessionScope
        self.subagentDirectoryLoader = subagentDirectoryLoader
        self.onOpenSubagent = onOpenSubagent
        self.timelineScrolling = timelineScrolling
        self.backToBottomVisible = backToBottomVisible
        self.animationsPaused = animationsPaused
        self.anchor = anchor
        _isPresented = isPresented
        _subagentModel = StateObject(wrappedValue: ChatSubagentDirectoryModel(loaderAvailable: subagentDirectoryLoader != nil))
    }

    private var loaderAvailable: Bool { subagentDirectoryLoader != nil }
    private var showTasks: Bool { store.canOpenSharedTasks }
    private var showGoal: Bool { store.goal != nil || store.hasObservedGoalHistory }
    private var showSubagents: Bool { loaderAvailable && subagentModel.state != .unavailable }
    private var canShowBall: Bool { showTasks || showGoal || showSubagents }

    private var orbBottomInset: CGFloat? {
        return anchor.orbBottomInset(backToBottomVisible: backToBottomVisible)
    }

    /// 面板可用最高：球顶到 header 下沿之间（受 420pt 上限）；空间不足时小于 panelMinHeight。
    private var availablePanelHeight: CGFloat {
        return anchor.panelMaxHeight(backToBottomVisible: backToBottomVisible)
    }

    /// 球可显示的唯一几何门槛：锚点有效且球自身能放进 header 下沿与停靠点之间。
    /// 面板高度不足（如键盘上推导致 availablePanelHeight 很小）不再隐藏球。
    private var hasUsableOrb: Bool {
        return orbBottomInset != nil
    }

    /// P1-A：panelMinHeight 仅用于“面板当前关闭、用户点球准备新开面板”的门槛；
    /// 已打开面板不因可用高度低于它自动关闭（只按 availablePanelHeight 压缩渲染）。
    private var canOpenPanelFromClosed: Bool {
        return orbBottomInset != nil
            && availablePanelHeight >= ChatCollaborationLayout.panelMinHeight
    }

    /// 目录预取任务 id：会话 + loader 可用性 + 本地重置代次；切会话 / loader 变化会取消旧任务并重新预取一次（不轮询）。
    private var directoryPrefetchID: String {
        return "\(sessionScope)|\(loaderAvailable)|\(directoryEpoch)"
    }

    /// 已加载（最近一次成功加载）的真实目录里有 running 成员，或正在生成：球的弧环旋转 + 快速呼吸。
    private var runningMembers: Bool {
        return subagentModel.state != .unavailable && ChatCollaborationCounts.runningSubagents(subagentModel.entries)
    }

    private var orbActive: Bool { store.isSending || runningMembers }

    private var hasPendingWork: Bool {
        return ChatCollaborationCounts.hasPendingWork(goal: store.goal, todos: store.todos, board: store.sharedTaskBoard)
    }

    private var orbAccessibilityValue: String {
        var parts: [String] = []
        if orbActive { parts.append("正在运行") }
        if hasPendingWork { parts.append("有待处理事项") }
        if isPresented { parts.append("面板已展开") }
        return parts.joined(separator: "，")
    }

    private var panelTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .scale(scale: 0.96, anchor: .bottomTrailing).combined(with: .opacity)
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            // P1-A：已打开面板只要求来源仍可显示 + 球几何有效；可用高度可压到 0，面板留在层级中保留编辑草稿。
            if isPresented && canShowBall && hasUsableOrb {
                ChatCollaborationPanel(
                    store: store,
                    sessionScope: sessionScope,
                    subagentDirectoryLoader: subagentDirectoryLoader,
                    onOpenSubagent: onOpenSubagent,
                    subagentModel: subagentModel,
                    animationsPaused: animationsPaused,
                    maxHeight: availablePanelHeight
                )
                .transition(panelTransition)
                .padding(.bottom, ChatCollaborationLayout.panelGap)
            }
            if canShowBall && hasUsableOrb {
                orbButton
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, ChatCollaborationLayout.orbTrailing)
        .padding(.bottom, orbBottomInset ?? 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: canShowBall)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: orbBottomInset)
        .onChange(of: sessionScope) { _, _ in
            suppressPanelClosed = isPresented
            isPresented = false
            subagentModel.reset(loaderAvailable: loaderAvailable)
            directoryEpoch &+= 1
        }
        .onChange(of: loaderAvailable) { _, _ in
            suppressPanelClosed = isPresented
            isPresented = false
            subagentModel.reset(loaderAvailable: loaderAvailable)
            directoryEpoch &+= 1
        }
        .onChange(of: canShowBall) { _, available in
            if !available { isPresented = false }
        }
        .onChange(of: hasUsableOrb) { _, usable in
            // 仅球几何彻底失效（orbBottomInset == nil）才收起面板（球同时隐藏，不显示到 header/输入栏之外）。
            // 键盘上推导致 availablePanelHeight < panelMinHeight 不再自动关面板，避免中断编辑并丢 goalDraft。
            if !usable { closePanel() }
        }
        .onChange(of: isPresented) { _, visible in
            if visible {
                suppressPanelClosed = false
            } else if suppressPanelClosed {
                suppressPanelClosed = false
            } else {
                subagentModel.panelClosed(loaderAvailable: loaderAvailable)
            }
        }
        .onChange(of: store.isSending) { _, sending in
            // 开始发送（false→true）立即收起面板；已经是发送中时打开的面板不被误关。
            if sending { closePanel() }
        }
        .onChange(of: timelineScrolling) { _, scrolling in
            if scrolling { closePanel() }
        }
        .onChange(of: animationsPaused) { _, paused in
            // 其他呈现（父页只读子会话、模型面板、相机、确认框、审批…）盖上来即收起紧凑面板；回来后可重新打开。
            if paused { closePanel() }
        }
        .onDisappear {
            isPresented = false
            subagentModel.reset(loaderAvailable: loaderAvailable)
        }
        // P1-4：保持不轮询——overlay 在会话首次出现且 loader 可用时对 /subagents 预取一次（非强制），
        // 让运行中成员的 active 动效在首次打开面板前即可达；面板打开时由 Panel 的 .task(id: sessionScope)
        // 以 forceRefresh: true 强制刷新（即使预取已 loaded 也重拉；预取在途则 load 复用同一请求，不并发第二请求）。
        // 关闭面板保留最近 entries 并把 state 回 loading，下次打开面板强制刷新。切会话 / loader 变化 / 离屏取消并作废旧响应。
        .task(id: directoryPrefetchID) {
            guard let loader = subagentDirectoryLoader else { return }
            await subagentModel.load(loader: loader)
        }
    }

    /// 同一面板的收起动画令牌；已收起时不重复触发。
    private func closePanel() {
        guard isPresented else { return }
        withAnimation(ChatCollaborationMotion.panel(reduceMotion)) { isPresented = false }
    }

    private var orbButton: some View {
        Button {
            // P2-8：时间线正在滚动（拖动 / 惯性 / 程序动画）时不打开、不切换面板，避免误开；
            // 面板已开而滚动变 true 由 onChange(of: timelineScrolling) 收起。
            guard !timelineScrolling else { return }
            if !isPresented {
                // P1-A：只有从关闭态“新开面板”才要求可用高度 ≥ panelMinHeight；已打开时再点球照常收起（即使高度已变低）。
                guard canOpenPanelFromClosed else { return }
            }
            HMHaptics.tap()
            if !reduceMotion { surgeToken &+= 1 }
            withAnimation(ChatCollaborationMotion.panel(reduceMotion)) { isPresented.toggle() }
        } label: {
            ChatCollaborationOrbVisual(active: orbActive,
                                       hasPendingWork: hasPendingWork,
                                       reduceMotion: reduceMotion,
                                       paused: animationsPaused,
                                       surgeToken: surgeToken)
        }
        .buttonStyle(ChatCollaborationOrbButtonStyle(expanded: isPresented, reduceMotion: reduceMotion))
        .accessibilityLabel("协作与任务")
        .accessibilityValue(orbAccessibilityValue)
        .accessibilityHint("打开输入栏上方的协作面板，查看目标、子智能体与共享任务")
        .accessibilityShowsLargeContentViewer {
            Label("协作与任务", systemImage: "desktopcomputer")
        }
    }
}

/// 球的视觉：44×44 单层 `.glassEffect(.regular.interactive(), in: .circle)`；玻璃内底层 26pt 径向光晕 + 31pt 细弧环，
/// 上层 `desktopcomputer` 18pt semibold / HMColor.ink；右上角 6pt HMColor.success 待办点。
/// 呼吸/旋转用 TimelineView(.animation) 的暂停令牌（不持有 Timer）：
/// - idle：光晕 scale 1.0↔1.08、opacity .22↔.38，单程 5.5s easeInOut（余弦相位）；
/// - active（isSending 或真实 running 成员）：光晕单程 1.1s（2.2s 往返）+ 细弧 6s 线性旋转 360°；
/// - Reduce Motion / 后台 / 离屏 / 被其他呈现遮住（paused）：暂停调度并落到静态（无呼吸、无旋转），涌浪不触发。
private struct ChatCollaborationOrbVisual: View {
    let active: Bool
    let hasPendingWork: Bool
    let reduceMotion: Bool
    let paused: Bool
    let surgeToken: Int
    @Environment(\.scenePhase) private var scenePhase

    private var animating: Bool { !reduceMotion && !paused && scenePhase == .active }

    var body: some View {
        orbSurface
            .overlay(alignment: .topTrailing) {
                if hasPendingWork {
                    Circle()
                        .fill(HMColor.success)
                        .frame(width: 6, height: 6)
                        .offset(x: -3, y: 3)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            .keyframeAnimator(initialValue: CGFloat(1.0), trigger: surgeToken) { content, scale in
                content.scaleEffect(scale)
            } keyframes: { _ in
                KeyframeTrack(\.self) {
                    CubicKeyframe(CGFloat(1.07), duration: 0.14)
                    SpringKeyframe(CGFloat(1.0), duration: 0.35, spring: Spring(duration: 0.35, bounce: 0.25))
                }
            }
    }

    private var orbSurface: some View {
        ZStack {
            TimelineView(.animation(minimumInterval: active ? 1.0 / 60.0 : 1.0 / 20.0,
                                    paused: !animating)) { context in
                let now = context.date.timeIntervalSinceReferenceDate
                let period = active ? 4.4 : 11.0
                let wave = animating ? 0.5 * (1 - cos(2 * .pi * now / period)) : 0
                let glowScale = 1.0 + 0.08 * wave
                let glowOpacity = animating ? 0.22 + 0.16 * wave : 0.28
                let arcAngle = (active && animating)
                    ? (now.truncatingRemainder(dividingBy: 6.0) / 6.0) * 360.0 : 0.0
                ZStack {
                    Circle()
                        .fill(RadialGradient(colors: [HMColor.ink.opacity(0.95), HMColor.ink.opacity(0.0)],
                                             center: .center, startRadius: 0, endRadius: 13))
                        .frame(width: 26, height: 26)
                        .scaleEffect(glowScale)
                        .opacity(glowOpacity)
                    Circle()
                        .trim(from: 0, to: 0.22)
                        .stroke(HMColor.ink.opacity(active ? 0.7 : 0.36),
                                style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
                        .frame(width: 31, height: 31)
                        .rotationEffect(.degrees(arcAngle))
                }
                .frame(width: 44, height: 44)
            }
            Image(systemName: "desktopcomputer")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(HMColor.ink)
                .accessibilityHidden(true)
        }
        .frame(width: 44, height: 44)
        .glassEffect(.regular.interactive(), in: .circle)
    }
}

/// 球体按压/释放弹簧与投影提升：按压 scale 0.90（spring duration .14 / bounce 0），松手 0.35s / bounce 0.25 回弹；
/// 展开或按压时投影提升到 black.opacity(0.28)/r18/y8，其余 black.opacity(0.18)/r10/y4。
/// Reduce Motion 下不缩放（无涌浪/按压缩放），投影仍按展开状态静态切换。
private struct ChatCollaborationOrbButtonStyle: ButtonStyle {
    let expanded: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        return configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.90 : 1)
            .shadow(color: Color.black.opacity(configuration.isPressed || expanded ? 0.28 : 0.18),
                    radius: configuration.isPressed || expanded ? 18 : 10, x: 0,
                    y: configuration.isPressed || expanded ? 8 : 4)
            .animation(reduceMotion ? nil
                                    : (configuration.isPressed
                                        ? Animation.spring(duration: 0.14, bounce: 0)
                                        : Animation.spring(duration: 0.35, bounce: 0.25)),
                       value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: expanded)
    }
}
