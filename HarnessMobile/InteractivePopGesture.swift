import Combine
import SwiftUI
import UIKit

/// 统一的左边缘右滑返回（native UIKit interactive pop）：
/// NavigationStack 在隐藏原生导航条/使用自定义返回按钮时会把 UINavigationController.interactivePopGestureRecognizer
/// 的 delegate 换回内部实现而禁止手势；这里在根内容上桥接一个轻量 UIViewController，找到所属导航控制器并
/// 将同一个 coordinator 设为 interactivePopGestureRecognizer.delegate，保留 UIKit 原生跟手进度、取消回弹与转场。
extension View {
    func hmEnableInteractivePop() -> some View {
        return self.background(
            HMInteractivePopBridge()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        )
    }

    /// 全屏工具页（fullScreenCover 根页）的左缘右滑交互关闭：
    /// 只在所属 NavigationStack 处于根页（stack.count == 1）时接管左缘手势，跟手平移整页，
    /// 松手未过阈值/被取消时弹簧回弹；过阈值/快速轻扫时动画滑出并通过 SwiftUI dismiss 关闭。
    /// 根页 push 了子页后自动让位给系统原生 interactivePop，子页右滑先 pop 回根页。
    /// 若外层提供了 `hmDismissScreenAction`（自管全屏 overlay），则走该自定义退出，避免系统 cover 向下弹回。
    func hmInteractiveDismissOnSwipe() -> some View {
        return HMInteractiveDismissContainer { self }
    }
}

// MARK: - 全屏根页交互关闭

private struct HMInteractiveDismissModelKey: EnvironmentKey {
    static let defaultValue: HMInteractiveDismissModel? = nil
}

private struct HMDismissScreenActionKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

private struct HMDismissDisabledKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    var hmInteractiveDismissModel: HMInteractiveDismissModel? {
        get { self[HMInteractiveDismissModelKey.self] }
        set { self[HMInteractiveDismissModelKey.self] = newValue }
    }

    /// 自管全屏 overlay 的退出动作（向右滑出）；nil 时回退到 SwiftUI `@Environment(\.dismiss)`。
    var hmDismissScreenAction: (() -> Void)? {
        get { self[HMDismissScreenActionKey.self] }
        set { self[HMDismissScreenActionKey.self] = newValue }
    }

    /// 配对进行中等场景临时禁用左缘右滑退出（不影响内层原生 pop）。
    var hmDismissDisabled: Bool {
        get { self[HMDismissDisabledKey.self] }
        set { self[HMDismissDisabledKey.self] = newValue }
    }
}

/// 全屏根页左缘右滑状态：只发布 0...1 的 progress，由外层容器平移整页；不介入业务页面状态。
final class HMInteractiveDismissModel: ObservableObject {
    @Published private(set) var progress: CGFloat = 0
    @Published private(set) var dragWidth: CGFloat = 0

    private(set) var isDismissing = false
    var reduceMotion = false
    var dismissDisabled = false
    private var dismissAction: (() -> Void)?
    private var isTracking = false

    var offsetX: CGFloat {
        progress * dragWidth
    }

    func configure(dismiss: @escaping () -> Void, reduceMotion: Bool) {
        dismissAction = dismiss
        self.reduceMotion = reduceMotion
    }

    func begin(width: CGFloat) {
        guard !isDismissing, !dismissDisabled else { return }
        dragWidth = max(width, 1)
        isTracking = true
        progress = 0
    }

    func update(translation: CGFloat) {
        guard isTracking, !isDismissing else { return }
        let width = max(dragWidth, 1)
        let clamped = min(max(translation, 0), width)
        let next = clamped / width
        if next != progress { progress = next }
    }

    func finish(translation: CGFloat, velocity: CGFloat) {
        guard isTracking, !isDismissing, !dismissDisabled else { return }
        isTracking = false
        let width = max(dragWidth, 1)
        let clamped = min(max(translation, 0), width)
        let projected = clamped + max(velocity, 0) * 0.18
        let distanceThreshold = min(140, width * 0.3)
        let shouldDismiss = clamped >= distanceThreshold
            || projected >= width * 0.4
            || velocity >= 900
        guard shouldDismiss else {
            cancel()
            return
        }
        isDismissing = true
        let animation: Animation? = reduceMotion ? nil : .easeOut(duration: 0.2)
        withAnimation(animation) { progress = 1 }
        let delay = reduceMotion ? 0.02 : 0.2
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.isDismissing else { return }
            if let dismissAction = self.dismissAction {
                dismissAction()
            } else {
                self.resetAfterMissingDismiss()
            }
        }
    }

    func cancel() {
        guard !isDismissing else { return }
        isTracking = false
        let animation: Animation? = reduceMotion
            ? nil
            : .spring(response: 0.32, dampingFraction: 0.86)
        withAnimation(animation) { progress = 0 }
    }

    private func resetAfterMissingDismiss() {
        isDismissing = false
        progress = 0
    }
}

private struct HMInteractiveDismissContainer<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hmDismissScreenAction) private var dismissScreen
    @Environment(\.hmDismissDisabled) private var dismissDisabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var model = HMInteractiveDismissModel()

    var body: some View {
        content
            .environment(\.hmInteractiveDismissModel, model)
            .offset(x: model.offsetX)
            .onAppear {
                model.configure(dismiss: { dismissScreen?() ?? dismiss() }, reduceMotion: reduceMotion)
                model.dismissDisabled = dismissDisabled
            }
            .onChange(of: reduceMotion) { _, newValue in
                model.reduceMotion = newValue
            }
            .onChange(of: dismissDisabled) { _, newValue in
                model.dismissDisabled = newValue
            }
    }
}

/// 挂在全屏根页所属 UINavigationController.view 上的左缘手势：
/// - stack.count == 1：根页，左缘右滑驱动 SwiftUI 平移/关闭 fullScreenCover；
/// - stack.count > 1：push 子页，手势禁用，由原有 HMInteractivePopCoordinator 走系统原生 pop。
final class HMInteractiveDismissGestureHandler: NSObject, UIGestureRecognizerDelegate {
    weak var navigation: UINavigationController?
    weak var gesture: UIScreenEdgePanGestureRecognizer?
    let model: HMInteractiveDismissModel
    private var observer: NSObjectProtocol?

    init(navigation: UINavigationController, model: HMInteractiveDismissModel) {
        self.navigation = navigation
        self.model = model
        super.init()
        let pan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgePan(_:)))
        pan.edges = .left
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delegate = self
        navigation.view.addGestureRecognizer(pan)
        gesture = pan
        observer = NotificationCenter.default.addObserver(
            forName: Notification.Name("UINavigationControllerDidShowViewControllerNotification"),
            object: navigation,
            queue: .main
        ) { [weak self] _ in
            self?.updateEnabled()
        }
        updateEnabled()
    }

    func tearDown() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        if let gesture, let view = gesture.view {
            view.removeGestureRecognizer(gesture)
        }
        gesture = nil
    }

    func updateEnabled() {
        guard let navigation else {
            gesture?.isEnabled = false
            return
        }
        let isRoot = navigation.viewControllers.count == 1
        gesture?.isEnabled = isRoot && !model.isDismissing && !model.dismissDisabled
    }

    @objc private func handleEdgePan(_ recognizer: UIScreenEdgePanGestureRecognizer) {
        guard let view = recognizer.view else { return }
        let translation = recognizer.translation(in: view).x
        switch recognizer.state {
        case .began:
            model.begin(width: view.bounds.width)
            model.update(translation: translation)
        case .changed:
            model.update(translation: translation)
        case .ended:
            model.finish(translation: translation,
                         velocity: recognizer.velocity(in: view).x)
        case .cancelled, .failed:
            model.cancel()
        default:
            break
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let navigation, let pan = gestureRecognizer as? UIScreenEdgePanGestureRecognizer else { return false }
        // 仅全屏根页响应；push 子页禁用让系统原生 pop 接管。
        guard navigation.viewControllers.count == 1 else { return false }
        guard navigation.transitionCoordinator == nil else { return false }
        guard !navigation.isBeingPresented, !navigation.isBeingDismissed else { return false }
        guard navigation.view.window != nil, navigation.presentedViewController == nil else { return false }
        guard !model.isDismissing else { return false }
        guard !model.dismissDisabled else { return false }
        let translation = pan.translation(in: navigation.view)
        if translation != .zero, abs(translation.y) > abs(translation.x) { return false }
        let velocity = pan.velocity(in: navigation.view)
        if velocity != .zero, abs(velocity.y) > abs(velocity.x) { return false }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // 与列表/ScrollView 的普通 pan 并存：横向左缘手势优先，纵向滚动仍由对方的滚动识别器处理。
        guard !(otherGestureRecognizer is UIScreenEdgePanGestureRecognizer) else { return false }
        return otherGestureRecognizer is UIPanGestureRecognizer
    }
}

private struct HMInteractivePopBridge: UIViewControllerRepresentable {
    @Environment(\.hmInteractiveDismissModel) private var dismissModel: HMInteractiveDismissModel?

    func makeUIViewController(context: Context) -> HMInteractivePopBridgeController {
        let controller = HMInteractivePopBridgeController()
        controller.dismissModel = dismissModel
        return controller
    }

    func updateUIViewController(_ controller: HMInteractivePopBridgeController, context: Context) {
        controller.dismissModel = dismissModel
        controller.attachIfNeeded()
    }

    static func dismantleUIViewController(_ controller: HMInteractivePopBridgeController, coordinator: ()) {
        controller.detachDismissGesture()
    }
}

final class HMInteractivePopBridgeController: UIViewController {
    private weak var attachedNavigation: UINavigationController?
    var dismissModel: HMInteractiveDismissModel?
    private var dismissHandler: HMInteractiveDismissGestureHandler?

    override func loadView() {
        let probe = UIView()
        probe.backgroundColor = .clear
        probe.isUserInteractionEnabled = false
        view = probe
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        attachIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        attachIfNeeded()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        attachIfNeeded()
    }

    func attachIfNeeded() {
        guard let navigation = resolveNavigationController() else { return }
        let gesture = navigation.interactivePopGestureRecognizer
        if attachedNavigation !== navigation
            || gesture?.delegate !== HMInteractivePopCoordinator.shared
            || gesture?.isEnabled != true {
            attachedNavigation = navigation
            HMInteractivePopCoordinator.shared.install(on: navigation)
        }
        syncDismissGesture(on: navigation)
    }

    private func syncDismissGesture(on navigation: UINavigationController) {
        guard let dismissModel else {
            detachDismissGesture()
            return
        }
        if let existing = dismissHandler,
           existing.navigation === navigation,
           existing.model === dismissModel {
            existing.updateEnabled()
            return
        }
        dismissHandler?.tearDown()
        dismissHandler = HMInteractiveDismissGestureHandler(navigation: navigation, model: dismissModel)
    }

    func detachDismissGesture() {
        dismissHandler?.tearDown()
        dismissHandler = nil
    }

    /// 优先沿 UIViewController.parent / navigationController 查找；SwiftUI 的 hosting controller
    /// 若不在直接父链上，再沿 view 的 responder chain 向上找到所属 UINavigationController。
    private func resolveNavigationController() -> UINavigationController? {
        var current: UIViewController? = self
        var guardCount = 0
        while let controller = current, guardCount < 24 {
            if let navigation = controller as? UINavigationController { return navigation }
            if let navigation = controller.navigationController { return navigation }
            current = controller.parent
            guardCount += 1
        }
        var responder: UIResponder? = view
        var hopCount = 0
        while let currentResponder = responder, hopCount < 48 {
            if let navigation = currentResponder as? UINavigationController { return navigation }
            if let controller = currentResponder as? UIViewController,
               let navigation = controller.navigationController {
                return navigation
            }
            responder = currentResponder.next
            hopCount += 1
        }
        return nil
    }
}

/// 所有被桥接的 NavigationStack 共用同一个原生交互手势 delegate。
/// 只替换 delegate（不替换手势 target/action、不绘制自造拖拽）：条件允许时完全走系统原生 pop。
final class HMInteractivePopCoordinator: NSObject, UIGestureRecognizerDelegate {
    static let shared = HMInteractivePopCoordinator()

    private struct WeakNavigation {
        weak var value: UINavigationController?
    }

    private var navigationByGesture: [ObjectIdentifier: WeakNavigation] = [:]
    private var hookedNavigations: [ObjectIdentifier: WeakNavigation] = [:]
    private var observers: [NSObjectProtocol] = []

    private override init() {
        super.init()
        let center = NotificationCenter.default
        // SwiftUI/UIKit 在 push/pop 时会重新配置导航条；每次 didShow 后再次确保隐藏导航条场景下手势仍是启用状态。
        // The Xcode 27 SDK does not expose the Swift static for this UIKit notification;
        // use the documented Objective-C notification name so this still builds and fires.
        observers.append(center.addObserver(forName: Notification.Name("UINavigationControllerDidShowViewControllerNotification"), object: nil, queue: .main) { [weak self] note in
            guard let self, let navigation = note.object as? UINavigationController else { return }
            guard self.hookedNavigations[ObjectIdentifier(navigation)]?.value === navigation else { return }
            self.apply(to: navigation)
        })
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func install(on navigation: UINavigationController) {
        hookedNavigations[ObjectIdentifier(navigation)] = WeakNavigation(value: navigation)
        apply(to: navigation)
        pruneDeadEntries()
    }

    private func apply(to navigation: UINavigationController) {
        guard let gesture = navigation.interactivePopGestureRecognizer else { return }
        navigationByGesture[ObjectIdentifier(gesture)] = WeakNavigation(value: navigation)
        if gesture.delegate !== self {
            gesture.delegate = self
        }
        gesture.isEnabled = true
    }

    private func pruneDeadEntries() {
        hookedNavigations = hookedNavigations.filter { $0.value.value != nil }
        navigationByGesture = navigationByGesture.filter { $0.value.value != nil }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // 键盘可见不再作为拒绝条件：输入中左缘右滑仍走系统原生交互返回；
        // 滚动手势与返回手势的并存由下面的同时识别代理及 ChatView 的拖拽判断处理。
        guard let navigation = navigationByGesture[ObjectIdentifier(gestureRecognizer)]?.value else { return false }
        // 根页 / sheet 根页（stack == 1）不响应；只有真正 pushed 页面才允许原生返回。
        guard navigation.viewControllers.count > 1 else { return false }
        guard navigation.transitionCoordinator == nil else { return false }
        guard !navigation.isBeingPresented, !navigation.isBeingDismissed else { return false }
        return true
    }

    /// 允许系统边缘返回手势与消息/设置列表的滚动手势、SwiftUI 拖拽手势并存：
    /// 边缘返回只从屏幕最左侧开始并处理横向进度，是否暂停聊天跟随仍由 ChatView 的纵向/横向比例判断。
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        let isPop = navigationByGesture[ObjectIdentifier(gestureRecognizer)]?.value != nil
        let isOtherPop = navigationByGesture[ObjectIdentifier(otherGestureRecognizer)]?.value != nil
        return isPop || isOtherPop
    }
}
