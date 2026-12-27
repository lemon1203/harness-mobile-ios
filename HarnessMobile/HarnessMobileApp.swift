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
                // 键盘避让只在最外层根声明一次：抽屉与聊天内容由独立 UIHostingController(safeAreaRegions = [])
                // 固定窗口 bounds，聊天卡片只经 HMDrawerCardLayer 一层手动 keyboardOverlap 避让；
                // 抽屉搜索栏/列表/底部胶囊不随键盘移动。
                .ignoresSafeArea(.keyboard, edges: .bottom)
        }
    }
}

/// 把外观选择同步到所在窗口的 `overrideUserInterfaceStyle`。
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
        }

        func applyStyle() {
            window?.overrideUserInterfaceStyle = style
        }
    }
}
