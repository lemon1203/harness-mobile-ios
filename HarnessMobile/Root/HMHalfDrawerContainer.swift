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

    func prepareInitial(isPresented: Bool) {
        activeDrag = false
        skipPresentationSync = false
        progress = isPresented ? 1 : 0
    }

    func updateDrag(translation: CGFloat, predicted: CGFloat, width: CGFloat) {
        if !activeDrag {
            activeDrag = true
            dragStartProgress = progress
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
        if !open && isPresented { HMDrawerKeyboard.dismiss() }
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
    @GestureState private var dragActive = false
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
        // 宿主视图在根节点构造并作为 AnyView 传入轻量变换层：拖动帧只改 transform/opacity，
        // 不重建 drawer/content，也不在逐帧 body 中重设 UIHostingController.rootView。
        // 宿主 safeAreaRegions = .container：只排除 keyboard，容器安全区由 UIKit 原生提供；
        // 不再手动 padding(insets)，避免与 ChatView 的 .ignoresSafeArea(.container, .bottom) 双算抬高统计条。
        let drawerHosted = AnyView(
            HMDrawerHostingView(
                root: drawer
                    .environmentObject(settings)
                    .environmentObject(taskNotificationPreferences)
                    .environmentObject(taskNotifications)
                    .environment(\.scenePhase, scenePhase)
                    .ignoresSafeArea(.keyboard),
                backgroundColor: .clear
            )
        )
        let contentHosted = AnyView(
            HMDrawerHostingView(
                root: content
                    .environmentObject(settings)
                    .environmentObject(taskNotificationPreferences)
                    .environmentObject(taskNotifications)
                    .environment(\.scenePhase, scenePhase)
                    .ignoresSafeArea(.keyboard),
                backgroundColor: HMDrawerColor.uiCanvas
            )
        )
        return ZStack(alignment: .topLeading) {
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
                              corner: screenCorner,
                              isPresented: isPresented,
                              onScrimTap: closeFromScrim,
                              hosted: contentHosted)
        }
        // 容器 + 键盘安全区一次性忽略（SafeAreaRegions.all 含 container 与 keyboard）。
        // 聊天卡片的键盘避让由卡片层自己监听键盘 frame 计算并只施加给卡片内容。
        .ignoresSafeArea(.all, edges: .all)
        .simultaneousGesture(rootDrag(width: width))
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
        .onChange(of: dragActive) { _, active in
            if !active && motion.activeDrag {
                motion.cancelDrag(isPresented: isPresented, animation: releaseAnimation)
            }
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

    private func closeFromScrim() {
        let binding = $isPresented
        motion.closeFromScrim(isPresented: isPresented,
                              animation: releaseAnimation) { open in
            binding.wrappedValue = open
        }
    }
}

/// 独立 UIHostingController 宿主：固定窗口 bounds，safeAreaRegions=.container 只排除键盘安全区、
/// 保留容器安全区（对齐 OpenCode contentHost 口径），sizingOptions=[] 禁止自动尺寸/安全区伸缩。
private struct HMDrawerHostingView<Root: View>: UIViewControllerRepresentable {
    let root: Root
    let backgroundColor: UIColor

    func makeUIViewController(context: Context) -> UIHostingController<Root> {
        let host = UIHostingController(rootView: root)
        host.safeAreaRegions = .container
        host.sizingOptions = []
        host.view.backgroundColor = backgroundColor
        host.view.insetsLayoutMarginsFromSafeArea = false
        return host
    }

    func updateUIViewController(_ host: UIHostingController<Root>, context: Context) {
        host.rootView = root
        host.safeAreaRegions = .container
        host.sizingOptions = []
        host.view.backgroundColor = backgroundColor
    }
}

/// 固定全屏抽屉图层：只订阅 progress/activeDrag 做轻量缩放，内容由独立 UIHostingController 托管。
private struct HMDrawerLayer: View {
    @ObservedObject var motion: HMDrawerMotionModel
    @ObservedObject var safeArea: HMDrawerSafeAreaProvider
    let width: CGFloat
    let isPresented: Bool
    let reducedMotion: Bool
    let hosted: AnyView

    var body: some View {
        let p = motion.progress
        return ZStack(alignment: .topLeading) {
            HMDrawerColor.canvas
            hosted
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
/// 抽屉打开/拖动时卡片保持固定，关闭时由本层监听键盘 frame，
/// 把键盘与屏幕底部的重叠高度作为唯一一层底部 inset 加给卡片内容；
/// 内容自身不再垫 safeArea.bottom，ChatView 的 .ignoresSafeArea(.container, .bottom) 生效，统计条贴底。
private struct HMDrawerCardLayer: View {
    @ObservedObject var motion: HMDrawerMotionModel
    @ObservedObject var safeArea: HMDrawerSafeAreaProvider
    let width: CGFloat
    let corner: CGFloat
    let isPresented: Bool
    let onScrimTap: () -> Void
    let hosted: AnyView

    @State private var keyboardOverlap: CGFloat = 0

    private var drawerOwnsKeyboard: Bool {
        isPresented || motion.activeDrag || motion.progress > 0.001
    }

    var body: some View {
        let p = motion.progress
        let extraKeyboardBottom = drawerOwnsKeyboard ? 0 : max(0, keyboardOverlap)
        return ZStack(alignment: .topLeading) {
            HMDrawerColor.canvas
            hosted
                .padding(.bottom, extraKeyboardBottom)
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
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            applyKeyboardOverlap(Self.dockedKeyboardOverlap(from: note), note: note)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            applyKeyboardOverlap(Self.dockedKeyboardOverlap(from: note), note: note)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidChangeFrameNotification)) { note in
            applyKeyboardOverlap(Self.dockedKeyboardOverlap(from: note), note: note)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { note in
            applyKeyboardOverlap(0, note: note)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            applyKeyboardOverlap(0, note: nil)
        }
        .onChange(of: isPresented) { _, open in
            // 只有抽屉真正提交打开（此时会收起键盘）才清零；拖动开始/取消不清零，
            // 保证聊天键盘仍在时取消拖动能恢复原避让。
            if open { keyboardOverlap = 0 }
        }
    }

    private func applyKeyboardOverlap(_ next: CGFloat, note: Notification?) {
        guard !drawerOwnsKeyboard else { return }
        let clamped = max(0, next)
        guard abs(clamped - keyboardOverlap) > 0.5 else { return }
        if let note, let animation = Self.keyboardAnimation(from: note) {
            withAnimation(animation) { keyboardOverlap = clamped }
        } else {
            keyboardOverlap = clamped
        }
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

    private static func keyboardAnimation(from note: Notification) -> Animation? {
        guard let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double,
              duration > 0 else { return nil }
        let curveRaw = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int)
            ?? UIView.AnimationCurve.easeInOut.rawValue
        switch UIView.AnimationCurve(rawValue: curveRaw) ?? .easeInOut {
        case .easeInOut: return .easeInOut(duration: duration)
        case .easeIn: return .easeIn(duration: duration)
        case .easeOut: return .easeOut(duration: duration)
        case .linear: return .linear(duration: duration)
        default: return .easeOut(duration: duration)
        }
    }
}
