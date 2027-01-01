import Combine
import SwiftUI
import UIKit

/// 从当前前台 key window 读取真实 safeAreaInsets 与屏幕点尺寸。
/// 抽屉根页与会话卡片使用显式全屏 frame，内部内容按 window 安全区避让；不引私有 API。
@MainActor
final class HMDrawerSafeAreaProvider: ObservableObject {
    @Published var top: CGFloat = 0
    @Published var leading: CGFloat = 0
    @Published var bottom: CGFloat = 0
    @Published var trailing: CGFloat = 0
    @Published var screenSize: CGSize = .zero

    init() { refresh() }

    func refresh() {
        guard let window = Self.keyWindow else { return }
        let inset = window.safeAreaInsets
        let bounds = window.bounds.size
        if top != inset.top || leading != inset.left || bottom != inset.bottom || trailing != inset.right {
            top = inset.top
            leading = inset.left
            bottom = inset.bottom
            trailing = inset.right
        }
        if screenSize != bounds { screenSize = bounds }
    }

    /// 只取 App 的普通层级窗口：键盘所在窗口不是普通窗口，不能拿它的 safeArea 作为内容顶部/底部基准。
    static var keyWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
        let normalWindows = scenes.flatMap { scene in
            scene.windows.filter { !$0.isHidden && $0.windowLevel == .normal }
        }
        if let key = normalWindows.first(where: { $0.isKeyWindow }) { return key }
        if let first = normalWindows.first { return first }
        for scene in scenes {
            if let key = scene.windows.first(where: { $0.isKeyWindow && $0.windowLevel == .normal }) { return key }
        }
        return scenes.first?.windows.first { $0.windowLevel == .normal }
    }
}

/// 从当前前台 key window 读取的真实安全区上沿；无注入时安全降级为 0。
private struct HMDrawerSafeTopKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var hmDrawerSafeTop: CGFloat {
        get { self[HMDrawerSafeTopKey.self] }
        set { self[HMDrawerSafeTopKey.self] = newValue }
    }
}

/// 键盘通知动画参数统一入口：UIKit 容器与 SwiftUI 会话页共用同一时长与曲线，
/// 避免 UIView 与 SwiftUI 动画曲线不一致导致统计条/输入栏弹跳；raw 7/未知统一为 easeInOut。
enum HMKeyboardAnimation {
    static let defaultDuration: TimeInterval = 0.25

    static func duration(from note: Notification?) -> TimeInterval {
        guard let userInfo = note?.userInfo,
              let raw = (userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double)
                  ?? (userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue
        else { return defaultDuration }
        return max(0, raw)
    }

    static func curve(from note: Notification?) -> UIView.AnimationCurve {
        guard let userInfo = note?.userInfo,
              let raw = (userInfo[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int)
                  ?? (userInfo[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.intValue,
              let curve = UIView.AnimationCurve(rawValue: raw)
        else { return .easeInOut }
        return curve
    }

    static func curveOption(from note: Notification?) -> UIView.AnimationOptions {
        switch curve(from: note) {
        case .easeIn: return .curveEaseIn
        case .easeOut: return .curveEaseOut
        case .linear: return .curveLinear
        case .easeInOut: return .curveEaseInOut
        @unknown default: return .curveEaseInOut
        }
    }

    static func animation(from note: Notification?) -> Animation {
        let duration = duration(from: note)
        switch curve(from: note) {
        case .easeIn: return .easeIn(duration: duration)
        case .easeOut: return .easeOut(duration: duration)
        case .linear: return .linear(duration: duration)
        case .easeInOut: return .easeInOut(duration: duration)
        @unknown default: return .easeInOut(duration: duration)
        }
    }
}

/// 无公开 API 可读取屏幕圆角；按参考 OpenCode Mobile `DrawerCorner`（MIT）的屏尺寸表映射。
private enum HMDrawerScreenRadii {
    static func radius(screen: CGSize, hasHomeIndicator: Bool) -> CGFloat {
        guard hasHomeIndicator else { return 0 }
        let key = "\(Int(min(screen.width, screen.height)))x\(Int(max(screen.width, screen.height)))"
        return phoneRadii[key] ?? 39
    }

    private static let phoneRadii: [String: CGFloat] = [
        "375x812": 39, "360x780": 44, "414x896": 41.5, "390x844": 47.33,
        "428x926": 53.33, "393x852": 55, "430x932": 55, "402x874": 62,
        "420x912": 62, "440x956": 62,
    ]
}

/// 卡片变暗遮罩：浅色黑 0.32、深色白 0.24 α0.6，Increase Contrast 时加深。
private enum HMDrawerScrim {
    static let uiColor = UIColor { traits in
        let highContrast = traits.accessibilityContrast == .high
        if traits.userInterfaceStyle == .dark {
            return UIColor(white: 0.24, alpha: highContrast ? 0.7 : 0.6)
        }
        return UIColor(white: 0, alpha: highContrast ? 0.45 : 0.32)
    }
    static let color = Color(uiColor: uiColor)
}

/// 与 `HMColor.canvas` 完全一致的 UIKit 动态色，供 UIHostingController 背景使用。
private enum HMDrawerColor {
    static let uiCanvas = UIColor { traits in
        let hex: UInt32 = traits.userInterfaceStyle == .dark ? 0x0C0C0D : 0xFFFFFF
        return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255.0,
                       green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                       blue: CGFloat(hex & 0xFF) / 255.0,
                       alpha: 1)
    }
    static let canvas = Color(uiColor: uiCanvas)
}

private enum HMDrawerKeyboard {
    @MainActor
    static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

/// 拖动期间暂时停用宿主内 UIScrollView 的滚动：抽屉 DragGesture 与底层列表/时间线的 pan 不再同时识别，
/// 避免双份滚动、误触发「拖动收键盘」与滚动相位/几何回调；松手/取消/复位立即恢复原状。
/// 只切 `isScrollEnabled`（不替换手势识别器），并记录原状态只恢复自己关掉的那些。
@MainActor
final class HMDrawerScrollGate {
    private weak var root: UIView?
    private var locked = false
    private struct WeakScroll { weak var scroll: UIScrollView? }
    private var disabled: [WeakScroll] = []

    func setLocked(_ locked: Bool) {
        guard self.locked != locked else { return }
        self.locked = locked
        if locked { disableAll() } else { restoreAll() }
    }

    /// 宿主 view 加载完成后挂根；若控制器创建时拖动已在进行（旗标已锁），立即补锁。
    func attach(root: UIView) {
        self.root = root
        if locked { disableAll() }
    }

    private func disableAll() {
        guard let root else { return }
        disabled.removeAll { $0.scroll == nil }
        var found: [UIScrollView] = []
        Self.collect(root, into: &found)
        for scroll in found where scroll.isScrollEnabled {
            disabled.append(WeakScroll(scroll: scroll))
            scroll.isScrollEnabled = false
        }
    }

    private func restoreAll() {
        for item in disabled { item.scroll?.isScrollEnabled = true }
        disabled.removeAll()
    }

    private static func collect(_ view: UIView, into out: inout [UIScrollView]) {
        if let scroll = view as? UIScrollView { out.append(scroll) }
        for sub in view.subviews { collect(sub, into: &out) }
    }
}

/// 抽屉进度单源：拖动帧只发布 progress/activeDrag，只有两个轻量变换层订阅，根视图/抽屉列表/聊天页不参与每帧重算。
@MainActor
final class HMDrawerMotionModel: ObservableObject {
    /// 持久 progress：0 关闭（卡片完全覆盖）→ 1 打开（抽屉露出，卡片右移 drawerWidth）。
    @Published private(set) var progress: CGFloat = 0
    /// 仅在拖动开始/结束变化，供命中测试/取消回位判断；不随帧变化。
    @Published private(set) var activeDrag = false

    private var dragStartProgress: CGFloat = 0
    private var lastTranslation: CGFloat = 0
    private var lastPredicted: CGFloat = 0
    private var skipPresentationSync = false
    /// 拖动期滚动闸门：宿主控制器创建时注册（弱引用），拖动开始/结束统一开关。
    private struct WeakScrollGate { weak var gate: HMDrawerScrollGate? }
    private var scrollGates: [WeakScrollGate] = []
    private var scrollsLocked = false

    func registerScrollGate(_ gate: HMDrawerScrollGate) {
        scrollGates.removeAll { $0.gate == nil || $0.gate === gate }
        scrollGates.append(WeakScrollGate(gate: gate))
        if scrollsLocked { gate.setLocked(true) }
    }

    func unregisterScrollGate(_ gate: HMDrawerScrollGate) {
        scrollGates.removeAll { $0.gate == nil || $0.gate === gate }
    }

    private func setScrollsLocked(_ locked: Bool) {
        guard scrollsLocked != locked else { return }
        scrollsLocked = locked
        scrollGates.removeAll { $0.gate == nil }
        for item in scrollGates { item.gate?.setLocked(locked) }
    }

    func prepareInitial(isPresented: Bool) {
        setScrollsLocked(false)
        activeDrag = false
        skipPresentationSync = false
        progress = isPresented ? 1 : 0
    }

    func updateDrag(translation: CGFloat, predicted: CGFloat, width: CGFloat) {
        if !activeDrag {
            activeDrag = true
            dragStartProgress = progress
            // 在底层 ScrollView 的 pan 达到识别阈值前先停用滚动：横向抽屉拖动不再触发聊天「拖动收键盘」/列表滚动相位。
            setScrollsLocked(true)
        }
        lastTranslation = translation
        lastPredicted = predicted
        let next = min(1, max(0, dragStartProgress + translation / max(width, 1)))
        if next != progress { progress = next }
    }

    func finishDrag(width: CGFloat,
                    isPresented: Bool,
                    animation: Animation?,
                    setPresented: @escaping (Bool) -> Void) {
        guard activeDrag else { return }
        activeDrag = false
        setScrollsLocked(false)
        let w = max(width, 1)
        let current = min(1, max(0, dragStartProgress + lastTranslation / w))
        let shouldOpen = Self.shouldCommitOpen(currentProgress: current, predicted: lastPredicted, width: w)
        let changed = shouldOpen != isPresented
        applyPresentation(shouldOpen, isPresented: isPresented, animation: animation, setPresented: setPresented)
        if changed { HMHaptics.snap() }
    }

    /// 手势被系统取消：回到拖动前状态（不提交、不震动、不卡半开）。
    func cancelDrag(isPresented: Bool, animation: Animation?) {
        guard activeDrag else { return }
        activeDrag = false
        setScrollsLocked(false)
        withAnimation(animation) { progress = isPresented ? 1 : 0 }
    }

    func handlePresentationChange(open: Bool, animation: Animation?) {
        guard !skipPresentationSync else { return }
        HMDrawerKeyboard.dismiss()
        withAnimation(animation) { progress = open ? 1 : 0 }
    }

    func closeFromScrim(isPresented: Bool,
                        animation: Animation?,
                        setPresented: @escaping (Bool) -> Void) {
        guard isPresented else { return }
        applyPresentation(false, isPresented: isPresented, animation: animation, setPresented: setPresented)
        HMHaptics.snap()
    }

    func reset() {
        setScrollsLocked(false)
        activeDrag = false
        skipPresentationSync = false
        progress = 0
    }

    /// 朝目标方向 flick（predicted 位移超过 0.8×width）或过半即提交；反向 flick 不提交。
    private static func shouldCommitOpen(currentProgress: CGFloat, predicted: CGFloat, width: CGFloat) -> Bool {
        if predicted >= width * 0.8 { return true }
        if predicted <= -width * 0.8 { return false }
        return currentProgress >= 0.5
    }

    /// 唯一的状态提交入口：同一 release 弹簧从当前 progress 过渡到目标，避免双动画。
    private func applyPresentation(_ open: Bool,
                                   isPresented: Bool,
                                   animation: Animation?,
                                   setPresented: @escaping (Bool) -> Void) {
        skipPresentationSync = true
        if open || isPresented { HMDrawerKeyboard.dismiss() }
        withAnimation(animation) {
            progress = open ? 1 : 0
            setPresented(open)
        }
        DispatchQueue.main.async { [weak self] in
            self?.skipPresentationSync = false
        }
    }
}

/// OpenCode 式抽屉：抽屉根页在下层（0.96→1 缩放），会话卡片在上层右移 0...drawerWidth。
/// 键盘隔离（参考 `_ref/opencode-mobile/ios/OpenCode/Drawer/SessionDrawerContainer.swift` 与 `HomeView.swift:218-224`）：
/// - 抽屉与聊天内容分别由独立 `UIHostingController` 托管，view 固定在窗口 bounds，`safeAreaRegions = []`：
///   宿主 SwiftUI 根既不吃系统键盘安全区，也不吃容器安全区；安全区由 `HMDrawerSafeAreaProvider` 的窗口
///   `safeAreaInsets` 单点施加，避免「SwiftUI 自动键盘避让 + 手动 keyboardOverlap」双算。
/// - 根 ZStack 柔性 `Color.clear` + 单个 `.ignoresSafeArea(.all, edges: .all)` + App 根 `.ignoresSafeArea(.keyboard)`：
///   键盘弹出/关闭不改变根原点与尺寸，搜索栏/标题/列表/底部胶囊不被顶起或遮挡；
/// - 卡片层关闭时只监听键盘 frame 施加一层手动 keyboardOverlap（抽屉存在/拖动时不施加），输入栏贴键盘上沿留 6pt；
/// - 拖动帧只由 `HMDrawerMotionModel` 驱动两个轻量图层观察者，不重算根 body / 抽屉与聊天页。
/// - 宿主子树用 `HMDrawerHosted` Equatable 盒屏蔽逐帧重算（不逐帧重设 rootView）；手势与 `@GestureState` 在
///   `HMDrawerSurface` 子视图内（拖动起止不重算根 body）；拖动期间由 `HMDrawerScrollGate` 暂停底层 UIScrollView 滚动。
struct HMHalfDrawerContainer<Content: View, Drawer: View>: View {
    @Binding var isPresented: Bool
    let reducedMotion: Bool
    @ViewBuilder let content: Content
    @ViewBuilder let drawer: Drawer

    /// 独立 UIHostingController 不继承外层 SwiftUI EnvironmentObject / scenePhase，必须逐项显式注入。
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var taskNotificationPreferences: TaskNotificationPreferences
    @EnvironmentObject private var taskNotifications: TaskNotificationCoordinator
    @Environment(\.scenePhase) private var scenePhase

    /// 用 @State 持有引用（而不是 @StateObject）：根视图不订阅 motion，拖动帧不会让根 body 重算。
    /// 只有两个图层观察者通过 @ObservedObject 响应 progress/activeDrag。
    @State private var motion = HMDrawerMotionModel()
    @StateObject private var safeArea = HMDrawerSafeAreaProvider()

    private var releaseAnimation: Animation? {
        reducedMotion ? nil : .spring(response: 0.28, dampingFraction: 1.0, blendDuration: 0)
    }

    private var drawerWidth: CGFloat {
        min(safeArea.screenSize.width * 0.75, 400)
    }

    /// 圆角常驻为屏幕圆角（不再按 progress 切 0↔display，避免拖动首帧圆角/遮罩重建灰闪）。
    private var screenCorner: CGFloat {
        HMDrawerScreenRadii.radius(screen: safeArea.screenSize,
                                   hasHomeIndicator: safeArea.bottom > 0)
    }

    var body: some View {
        let width = drawerWidth
        // 宿主视图在根 body 构造一次并封进引用盒：拖动帧只由 HMDrawerSurface 里的两个轻量图层改
        // transform/opacity；图层 body 重算时 HMDrawerHosted 的 `==` 命中同一盒子而跳过子树求值，
        // 不再逐帧触发 updateUIViewController → UIHostingController.rootView 重设（整棵抽屉列表/聊天页重排）。
        // 宿主 safeAreaRegions = .container：只排除 keyboard，容器安全区由 UIKit 原生提供；
        // 不再手动 padding(insets)，避免与 ChatView 的 .ignoresSafeArea(.container, .bottom) 双算抬高统计条。
        let drawerHosted = HMDrawerHosted(box: HMDrawerHostedBox(AnyView(
            HMDrawerHostingView(
                root: drawer
                    .environmentObject(settings)
                    .environmentObject(taskNotificationPreferences)
                    .environmentObject(taskNotifications)
                    .environment(\.scenePhase, scenePhase)
                    .ignoresSafeArea(.keyboard),
                backgroundColor: .clear,
                motion: motion
            )
        )))
        let contentHosted = HMDrawerHosted(box: HMDrawerHostedBox(AnyView(
            HMDrawerHostingView(
                root: content
                    .environmentObject(settings)
                    .environmentObject(taskNotificationPreferences)
                    .environmentObject(taskNotifications)
                    .environment(\.scenePhase, scenePhase)
                    .environment(\.hmDrawerSafeTop, safeArea.top)
                    .ignoresSafeArea(.keyboard),
                 backgroundColor: HMDrawerColor.uiCanvas,
                 tracksContentKeyboard: true,
                 drawerOwnsKeyboard: { isPresented || motion.activeDrag || motion.progress > 0.001 },
                 reducedMotion: reducedMotion,
                 motion: motion
             )
         )))
        // 手势与 @GestureState 收进 HMDrawerSurface：dragActive 翻转只重算该子视图，不重算根 body、
        // 不重建上面两个宿主盒（拖动起止不再各重设一次两个 UIHostingController.rootView）。
        return HMDrawerSurface(isPresented: $isPresented,
                               reducedMotion: reducedMotion,
                               releaseAnimation: releaseAnimation,
                               width: width,
                               corner: screenCorner,
                               motion: motion,
                               safeArea: safeArea,
                               drawerHosted: drawerHosted,
                               contentHosted: contentHosted,
                               onScrimTap: { closeFromScrim() })
            // 容器 + 键盘安全区一次性忽略（SafeAreaRegions.all 含 container 与 keyboard）。
            // 聊天卡片的键盘避让由卡片层自己监听键盘 frame 计算并只施加给卡片内容。
            .ignoresSafeArea(.all, edges: .all)
            .onAppear {
                safeArea.refresh()
                motion.prepareInitial(isPresented: isPresented)
            }
            .task { @MainActor in
                safeArea.refresh()
                // 冷启动预热触感：错过首帧/Node 启动竞争，不放在首滑临界路径里。
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled else { return }
                HMHaptics.prepare()
            }
            .onChange(of: isPresented) { _, open in
                motion.handlePresentationChange(open: open, animation: releaseAnimation)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { safeArea.refresh() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                safeArea.refresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
                safeArea.refresh()
            }
            .onDisappear {
                motion.reset()
                isPresented = false
            }
    }

    private func closeFromScrim() {
        let binding = $isPresented
        motion.closeFromScrim(isPresented: isPresented,
                              animation: releaseAnimation) { open in
            binding.wrappedValue = open
        }
    }
}

/// 根壳交互层：只在这里持有 `@GestureState dragActive` 并挂抽屉手势。
/// 拖动起止只重算本视图；宿主盒子引用不变 → 两个 UIHostingController 不被更新、不重设 rootView。
private struct HMDrawerSurface: View {
    @Binding var isPresented: Bool
    let reducedMotion: Bool
    let releaseAnimation: Animation?
    let width: CGFloat
    let corner: CGFloat
    let motion: HMDrawerMotionModel
    let safeArea: HMDrawerSafeAreaProvider
    let drawerHosted: HMDrawerHosted
    let contentHosted: HMDrawerHosted
    let onScrimTap: () -> Void
    @GestureState private var dragActive = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            // 柔性撑满：Color.clear 让根 ZStack 高度随容器伸缩，单个 ignoresSafeArea(.all) 才会把根固定在物理窗口；
            // 根固定后两个固定尺寸图层（抽屉/卡片）原点恒为窗口左上角，键盘只盖住抽屉列表。
            Color.clear
            HMDrawerLayer(motion: motion,
                          safeArea: safeArea,
                          width: width,
                          isPresented: isPresented,
                          reducedMotion: reducedMotion,
                          hosted: drawerHosted)
            HMDrawerCardLayer(motion: motion,
                              safeArea: safeArea,
                              width: width,
                              corner: corner,
                              isPresented: isPresented,
                              onScrimTap: onScrimTap,
                              hosted: contentHosted)
        }
        .simultaneousGesture(rootDrag(width: width))
        .onChange(of: dragActive) { _, active in
            if !active && motion.activeDrag {
                motion.cancelDrag(isPresented: isPresented, animation: releaseAnimation)
            }
        }
    }

    private func rootDrag(width: CGFloat) -> some Gesture {
        return DragGesture(minimumDistance: 8, coordinateSpace: .local)
            .onChanged { value in
                guard isPresented || value.startLocation.x <= 28,
                      abs(value.translation.height) < abs(value.translation.width) else { return }
                // 拖动帧只发布到 motion，不触碰根 @State；首滑不再临时 prepare 触感。
                motion.updateDrag(translation: value.translation.width,
                                  predicted: value.predictedEndTranslation.width,
                                  width: width)
            }
            .updating($dragActive) { value, state, _ in
                guard isPresented || value.startLocation.x <= 28,
                      abs(value.translation.height) < abs(value.translation.width) else { return }
                state = true
            }
            .onEnded { _ in
                let binding = $isPresented
                motion.finishDrag(width: width,
                                  isPresented: isPresented,
                                  animation: releaseAnimation) { open in
                    binding.wrappedValue = open
                }
            }
    }
}

/// 内容卡片的键盘避让容器：子 UIHostingController 包在原生 UIView 里，
/// 键盘通知在 UIKit 层直接改子宿主 frame（UIView.animate 或交互式逐帧），
/// 不重设 SwiftUI hosting root；根 SwiftUI 树不订阅逐帧键盘位置。
private final class HMDrawerKeyboardContainer: UIView {
    private var hosting: UIView
    private var drawerOwnsKeyboard: () -> Bool
    private var reducedMotion: Bool
    private var observers: [NSObjectProtocol] = []
    private var overlap: CGFloat = 0
    private var isTracking = false
    private var animationGeneration = 0

    init(hosting: UIView,
         drawerOwnsKeyboard: @escaping () -> Bool,
         reducedMotion: Bool) {
        self.hosting = hosting
        self.drawerOwnsKeyboard = drawerOwnsKeyboard
        self.reducedMotion = reducedMotion || UIAccessibility.isReduceMotionEnabled
        super.init(frame: .zero)
        backgroundColor = .clear
        addSubview(hosting)
        let center = NotificationCenter.default
        for name in [
            UIResponder.keyboardWillChangeFrameNotification,
            UIResponder.keyboardWillShowNotification,
            UIResponder.keyboardDidChangeFrameNotification,
        ] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    self?.handleKeyboardFrame(HMDrawerKeyboardContainer.dockedKeyboardOverlap(from: note), note: note)
                }
            })
        }
        for name in [UIResponder.keyboardWillHideNotification, UIResponder.keyboardDidHideNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated { self?.handleKeyboardHide(note: note) }
            })
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { invalidateObservers() }

    func invalidate() {
        invalidateObservers()
        drawerOwnsKeyboard = { false }
    }

    private func invalidateObservers() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
    }

    func update(drawerOwnsKeyboard: (() -> Bool)?, reducedMotion: Bool) {
        self.drawerOwnsKeyboard = drawerOwnsKeyboard ?? { false }
        self.reducedMotion = reducedMotion || UIAccessibility.isReduceMotionEnabled
        syncDrawerState()
    }

    /// 当前可用高度：优先 bounds.height；未布局为 0 时兜底 window.bounds.height。
    private var baseHeight: CGFloat {
        let height = bounds.height
        return height > 0 ? height : (HMDrawerSafeAreaProvider.keyWindow?.bounds.height ?? 0)
    }

    private var prefersReducedMotion: Bool {
        reducedMotion || UIAccessibility.isReduceMotionEnabled
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        hosting.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, baseHeight - overlap))
    }

    /// 抽屉接管/同步时落位到 full（无动画、不受动画 guard 限制）；没有重叠/跟踪时不重复落位与布局。
    func syncDrawerState() {
        // 已经无重叠且不在跟踪时无需再落位/触发布局：避免每次宿主 update 都做一次 layoutIfNeeded。
        guard drawerOwnsKeyboard(), isTracking || overlap > 0.5 else { return }
        resetOverlap()
    }

    private func resetOverlap() {
        animationGeneration &+= 1
        overlap = 0
        isTracking = false
        layoutHostImmediately()
    }

    private func layoutHost() {
        hosting.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, baseHeight - overlap))
        setNeedsLayout()
    }

    private func layoutHostImmediately() {
        layoutHost()
        layoutIfNeeded()
    }

    private func handleKeyboardFrame(_ next: CGFloat, note: Notification) {
        if drawerOwnsKeyboard() {
            if next <= 0.5 || isTracking {
                // 抽屉接管期间不新建键盘避让；若聊天键盘正在收起（拖动中误触发收键盘），让它平滑收完，
                // 不要瞬间跳回全高（同步 update 路径仍由 syncDrawerState 落位）。
                handleKeyboardHide(note: note)
            } else if overlap > 0.5 {
                resetOverlap()
            }
            return
        }
        if next <= 0.5 {
            handleKeyboardHide(note: note)
            return
        }
        if !isTracking {
            // 只跟踪属于内容宿主的键盘：抽屉搜索的第一响应者不在 host.view 内，绝不缩小卡片。
            guard Self.firstResponderIsInside(hosting) else { return }
            isTracking = true
        }
        applyOverlap(next, note: note)
    }

    private func handleKeyboardHide(note: Notification) {
        guard isTracking || overlap > 0.5 else { return }
        let duration = HMKeyboardAnimation.duration(from: note)
        guard !prefersReducedMotion, duration > 0 else {
            resetOverlap()
            return
        }
        animateOverlap(0, duration: duration, note: note)
    }

    private func applyOverlap(_ next: CGFloat, note: Notification) {
        let clamped = max(0, min(next, max(0, baseHeight - 44)))
        guard abs(clamped - overlap) > 0.5 else { return }
        let duration = HMKeyboardAnimation.duration(from: note)
        // duration <= 0（交互式下滑/立即收起）直接按目标 frame 落位，不进入动画块卡住。
        guard !prefersReducedMotion, duration > 0 else {
            animationGeneration &+= 1
            overlap = clamped
            layoutHostImmediately()
            return
        }
        animateOverlap(clamped, duration: duration, note: note)
    }

    private func animateOverlap(_ target: CGFloat, duration: TimeInterval, note: Notification) {
        animationGeneration &+= 1
        let generation = animationGeneration
        overlap = target
        if target <= 0.5 { isTracking = false }
        let options: UIView.AnimationOptions = [.beginFromCurrentState,
                                                HMKeyboardAnimation.curveOption(from: note)]
        UIView.animate(withDuration: duration, delay: 0, options: options, animations: { [weak self] in
            guard let self else { return }
            self.hosting.frame = CGRect(x: 0, y: 0,
                                        width: self.bounds.width,
                                        height: max(0, self.baseHeight - self.overlap))
        }, completion: { [weak self] _ in
            // 只处理最新一次布局意图，避免快速 show→hide→show 时旧 completion 造成中途中跳。
            guard let self, self.animationGeneration == generation else { return }
            self.layoutHost()
        })
    }

    /// 用公开 API 判定第一响应者是否位于内容宿主内，不依赖私有 UIResponder.current。
    private static func firstResponderIsInside(_ view: UIView) -> Bool {
        guard view.window != nil else { return false }
        func hasFirstResponder(_ candidate: UIView) -> Bool {
            if candidate.isFirstResponder { return true }
            for subview in candidate.subviews where hasFirstResponder(subview) { return true }
            return false
        }
        return hasFirstResponder(view)
    }

    /// 键盘与屏幕底部重叠高度：仅贴住底边的停靠键盘生效；浮动/外接/收起键盘返回 0。
    private static func dockedKeyboardOverlap(from note: Notification) -> CGFloat {
        guard let rawFrame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let window = HMDrawerSafeAreaProvider.keyWindow else { return 0 }
        let frame = window.convert(rawFrame, from: nil)
        let screenHeight = window.bounds.height
        guard screenHeight > 1 else { return 0 }
        guard frame.maxY >= screenHeight - 1, frame.minY < screenHeight - 1 else { return 0 }
        let overlap = screenHeight - frame.minY
        // 外接键盘的快捷栏/极小浮动条不视为软件键盘，overlap 归零。
        return overlap > 120 ? min(overlap, screenHeight) : 0
    }
}

/// 标准 containment 容器：controller.view 内可选嵌入键盘避让 UIView，
/// 再通过 addChild/didMove 托管 UIHostingController，不做跨 superview 的异步 reparenting。
private final class HMDrawerHostController<Root: View>: UIViewController {
    let host: UIHostingController<Root>
    private(set) var keyboardContainer: HMDrawerKeyboardContainer?
    private(set) var scrollGate: HMDrawerScrollGate?
    private var backgroundColor: UIColor

    init(root: Root,
         backgroundColor: UIColor,
         tracksContentKeyboard: Bool,
         drawerOwnsKeyboard: @escaping () -> Bool,
         reducedMotion: Bool,
         motion: HMDrawerMotionModel?) {
        self.backgroundColor = backgroundColor
        let host = UIHostingController(rootView: root)
        host.safeAreaRegions = .container
        host.sizingOptions = []
        host.view.backgroundColor = backgroundColor
        host.view.insetsLayoutMarginsFromSafeArea = false
        self.host = host
        if tracksContentKeyboard {
            self.keyboardContainer = HMDrawerKeyboardContainer(
                hosting: host.view,
                drawerOwnsKeyboard: drawerOwnsKeyboard,
                reducedMotion: reducedMotion)
        }
        super.init(nibName: nil, bundle: nil)
        if let motion {
            let gate = HMDrawerScrollGate()
            scrollGate = gate
            motion.registerScrollGate(gate)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = backgroundColor
        let container: UIView = keyboardContainer ?? view
        if let keyboardContainer {
            keyboardContainer.frame = view.bounds
            keyboardContainer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(keyboardContainer)
        }
        addChild(host)
        host.view.frame = container.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(host.view)
        host.didMove(toParent: self)
        scrollGate?.attach(root: container)
    }

    func update(root: Root,
                backgroundColor: UIColor,
                drawerOwnsKeyboard: (() -> Bool)?,
                reducedMotion: Bool) {
        self.backgroundColor = backgroundColor
        view.backgroundColor = backgroundColor
        host.rootView = root
        host.safeAreaRegions = .container
        host.sizingOptions = []
        host.view.backgroundColor = backgroundColor
        host.view.insetsLayoutMarginsFromSafeArea = false
        keyboardContainer?.update(drawerOwnsKeyboard: drawerOwnsKeyboard,
                                  reducedMotion: reducedMotion)
    }
}

/// 独立 UIHostingController 宿主：safeAreaRegions=.container、sizingOptions=[]、insetsLayoutMarginsFromSafeArea=false。
/// 仅 content 宿主启用键盘跟踪；drawer 宿主不监听键盘，避免搜索键盘推动卡片。
private struct HMDrawerHostingView<Root: View>: UIViewControllerRepresentable {
    let root: Root
    let backgroundColor: UIColor
    var tracksContentKeyboard: Bool = false
    var drawerOwnsKeyboard: (() -> Bool)? = nil
    var reducedMotion: Bool = false
    var motion: HMDrawerMotionModel? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var keyboardContainer: HMDrawerKeyboardContainer?
        var scrollGate: HMDrawerScrollGate?
        weak var motion: HMDrawerMotionModel?
    }

    func makeUIViewController(context: Context) -> HMDrawerHostController<Root> {
        let controller = HMDrawerHostController(root: root,
                                                backgroundColor: backgroundColor,
                                                tracksContentKeyboard: tracksContentKeyboard,
                                                drawerOwnsKeyboard: drawerOwnsKeyboard ?? { false },
                                                reducedMotion: reducedMotion,
                                                motion: motion)
        context.coordinator.keyboardContainer = controller.keyboardContainer
        context.coordinator.scrollGate = controller.scrollGate
        context.coordinator.motion = motion
        return controller
    }

    func updateUIViewController(_ controller: HMDrawerHostController<Root>, context: Context) {
        controller.update(root: root,
                          backgroundColor: backgroundColor,
                          drawerOwnsKeyboard: drawerOwnsKeyboard,
                          reducedMotion: reducedMotion)
        context.coordinator.keyboardContainer = controller.keyboardContainer
        context.coordinator.scrollGate = controller.scrollGate
        context.coordinator.motion = motion
    }

    static func dismantleUIViewController(_ controller: HMDrawerHostController<Root>, coordinator: Coordinator) {
        // 正常移除 child controller；这里只注销键盘观察者并清空 coordinator 引用。
        coordinator.keyboardContainer?.invalidate()
        coordinator.keyboardContainer = nil
        if let gate = coordinator.scrollGate {
            coordinator.motion?.unregisterScrollGate(gate)
        }
        coordinator.scrollGate = nil
        coordinator.motion = nil
    }
}

/// 宿主子树的稳定包装：只有盒子换了（根 body 真正重建）才重算 body/更新 representable；
/// 图层观察 progress 逐帧重算时 `==` 命中同一盒子，SwiftUI 跳过其子树，不再每帧重设 UIHostingController.rootView。
private struct HMDrawerHosted: View, Equatable {
    let box: HMDrawerHostedBox

    static func == (lhs: HMDrawerHosted, rhs: HMDrawerHosted) -> Bool {
        lhs.box === rhs.box
    }

    var body: some View { box.view }
}

/// 引用盒：根 body 每次重建时新建（触发一次宿主更新），图层重算复用同一盒（跳过）。
private final class HMDrawerHostedBox {
    let view: AnyView

    init(_ view: AnyView) {
        self.view = view
    }
}

/// 固定全屏抽屉图层：只订阅 progress/activeDrag 做轻量缩放，内容由独立 UIHostingController 托管。
private struct HMDrawerLayer: View {
    @ObservedObject var motion: HMDrawerMotionModel
    @ObservedObject var safeArea: HMDrawerSafeAreaProvider
    let width: CGFloat
    let isPresented: Bool
    let reducedMotion: Bool
    let hosted: HMDrawerHosted

    var body: some View {
        let p = motion.progress
        return ZStack(alignment: .topLeading) {
            HMDrawerColor.canvas
            hosted.equatable()
                .frame(width: width, height: safeArea.screenSize.height, alignment: .topLeading)
        }
        .frame(width: safeArea.screenSize.width, height: safeArea.screenSize.height, alignment: .topLeading)
        .scaleEffect(reducedMotion ? 1 : (0.96 + 0.04 * p), anchor: .center)
        .allowsHitTesting(isPresented && !motion.activeDrag)
        .accessibilityHidden(!isPresented)
    }
}

/// 聊天卡片图层：只订阅 progress/activeDrag 做平移 + 遮罩透明度。
/// 聊天内容由独立 UIHostingController 托管（safeAreaRegions=.container，无自动键盘避让）；
/// 抽屉打开/拖动时卡片保持固定，关闭时由内容宿主的 HMDrawerKeyboardContainer 直接动画
/// 子 hosting view 的 frame 做一层底部避让；卡片自身不再叠 SwiftUI keyboardOverlap padding。
/// 内容自身不再垫 safeArea.bottom，ChatView 的 .ignoresSafeArea(.container, .bottom) 生效，统计条贴底。
private struct HMDrawerCardLayer: View {
    @ObservedObject var motion: HMDrawerMotionModel
    @ObservedObject var safeArea: HMDrawerSafeAreaProvider
    let width: CGFloat
    let corner: CGFloat
    let isPresented: Bool
    let onScrimTap: () -> Void
    let hosted: HMDrawerHosted

    var body: some View {
        let p = motion.progress
        return ZStack(alignment: .topLeading) {
            HMDrawerColor.canvas
            hosted.equatable()
                .allowsHitTesting(!isPresented && !motion.activeDrag)
                .accessibilityHidden(isPresented)
            // 遮罩常驻渲染、仅 opacity 随 progress 连续变化：不按开合/拖动插入移除，消除灰闪。
            HMDrawerScrim.color
                .opacity(p)
                .contentShape(Rectangle())
                .onTapGesture { onScrimTap() }
                .allowsHitTesting(isPresented)
                .accessibilityLabel("关闭会话列表")
                .accessibilityAddTraits(.isButton)
                .accessibilityHidden(!isPresented)
        }
        .frame(width: safeArea.screenSize.width, height: safeArea.screenSize.height, alignment: .topLeading)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: corner,
                                          bottomLeadingRadius: corner,
                                          bottomTrailingRadius: corner,
                                          topTrailingRadius: corner,
                                          style: .continuous))
        .offset(x: p * width)
    }
}
