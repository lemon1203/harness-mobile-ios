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
}

private struct HMInteractivePopBridge: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> HMInteractivePopBridgeController {
        HMInteractivePopBridgeController()
    }

    func updateUIViewController(_ controller: HMInteractivePopBridgeController, context: Context) {
        controller.attachIfNeeded()
    }
}

final class HMInteractivePopBridgeController: UIViewController {
    private weak var attachedNavigation: UINavigationController?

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
        if attachedNavigation === navigation,
           gesture?.delegate === HMInteractivePopCoordinator.shared,
           gesture?.isEnabled == true {
            return
        }
        attachedNavigation = navigation
        HMInteractivePopCoordinator.shared.install(on: navigation)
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
    private var keyboardVisible = false
    private var observers: [NSObjectProtocol] = []

    private override init() {
        super.init()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { [weak self] _ in
            self?.keyboardVisible = true
        })
        observers.append(center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
            self?.keyboardVisible = false
        })
        observers.append(center.addObserver(forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main) { [weak self] _ in
            self?.keyboardVisible = false
        })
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
        // 键盘显示时不抢编辑/收键盘手势，避免输入中从边缘误 pop。
        guard !keyboardVisible else { return false }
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
