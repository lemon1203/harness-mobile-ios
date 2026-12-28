import SwiftUI
import UIKit

@main
struct HarnessMobileApp: App {
    @UIApplicationDelegateAdaptor(TaskNotificationAppDelegate.self) private var taskNotificationDelegate
    @StateObject private var settings = AppSettings()
    @StateObject private var taskNotificationPreferences = TaskNotificationPreferences.shared
    @StateObject private var taskNotifications = TaskNotificationCoordinator.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(settings)
                .environmentObject(taskNotificationPreferences)
                .environmentObject(taskNotifications)
                .preferredColorScheme(settings.preferredColorScheme)
                .background(HMWindowAppearance(style: settings.appearance.interfaceStyle))
                .tint(HMColor.accent)
                // 键盘避让只在最外层根声明一次，并由 HMWindowAppearance 探针把 WindowGroup 根
                // UIHostingController 的 safeAreaRegions 固定为 .container（排除 keyboard）；
                // 抽屉与聊天内容独立托管，聊天卡片只经 HMDrawerCardLayer 一层手动 keyboardOverlap 避让。
                .ignoresSafeArea(.keyboard, edges: .bottom)
        }
    }
}

/// 泛型 UIHostingController 的 safeAreaRegions 协议擦除：只用于根控制器排除键盘区域。
@MainActor
protocol HMHostingSafeAreaAdjustable: AnyObject {
    var safeAreaRegions: SafeAreaRegions { get set }
}

extension UIHostingController: HMHostingSafeAreaAdjustable {}

/// 把外观选择同步到所在窗口的 `overrideUserInterfaceStyle`，并锁定 WindowGroup 根 hosting controller
/// 的键盘安全区（只排除 .keyboard、保留 .container）。
/// `.preferredColorScheme(nil)` 在部分系统版本上不会把已覆盖的窗口恢复为跟随系统，
/// 这里直接在窗口层写入，确保背景、动态颜色、底部 Tab 与已呈现的 sheet 都即时切换。
private struct HMWindowAppearance: UIViewRepresentable {
    let style: UIUserInterfaceStyle

    func makeUIView(context: Context) -> HMWindowProbe {
        HMWindowProbe(style: style)
    }

    func updateUIView(_ view: HMWindowProbe, context: Context) {
        view.style = style
        view.applyStyle()
    }

    final class HMWindowProbe: UIView {
        var style: UIUserInterfaceStyle

        init(style: UIUserInterfaceStyle) {
            self.style = style
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            applyStyle()
            applyRootKeyboardSafeArea()
            NotificationCenter.default.removeObserver(self)
            if window != nil {
                let center = NotificationCenter.default
                center.addObserver(self, selector: #selector(handleKeyboardChange),
                                   name: UIResponder.keyboardWillShowNotification, object: nil)
                center.addObserver(self, selector: #selector(handleKeyboardChange),
                                   name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
                center.addObserver(self, selector: #selector(handleKeyboardChange),
                                   name: UIResponder.keyboardWillHideNotification, object: nil)
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            applyRootKeyboardSafeArea()
        }

        func applyStyle() {
            window?.overrideUserInterfaceStyle = style
        }

        @objc private func handleKeyboardChange() {
            applyRootKeyboardSafeArea()
        }

        /// SwiftUI WindowGroup 的根 UIHostingController 默认 safeAreaRegions = .all（含 keyboard），
        /// 键盘弹出时会把整棵根视图顶进状态栏/灵动岛，并与 HMDrawerCardLayer 的手动避让双算。
        /// 仅遍历 window.rootViewController 及其 children（不进 presentedViewController/sheet 树），
        /// 把根链上所有 SwiftUI hosting controller 设为 .container（保留 container 安全区）。
        /// drawer/content 自建宿主本来就是 .container，重复赋值无害。
        private func applyRootKeyboardSafeArea() {
            guard let root = window?.rootViewController else { return }
            var stack: [UIViewController] = [root]
            while !stack.isEmpty {
                let vc = stack.removeLast()
                if let host = vc as? HMHostingSafeAreaAdjustable,
                   host.safeAreaRegions != .container {
                    host.safeAreaRegions = .container
                }
                stack.append(contentsOf: vc.children)
            }
        }
    }
}
