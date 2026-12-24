import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 系统“文件”选择器（UIKit UIDocumentPickerViewController）。
/// 用 `asCopy: true` 让系统先把 iCloud / 第三方 provider 的文件下载成 App 可读副本，
/// 再交给 ChatView 异步复制进工作区 uploads/；多选与取消都经 delegate 明确回调，
/// 避开 SwiftUI `.fileImporter` 与正在 dismiss 的附件 sheet 同链呈现时的回调丢失。
@MainActor
enum HMDocumentPickerLauncher {
    private static var activeDelegate: PickerDelegate?

    private final class PickerDelegate: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        let onCancel: () -> Void
        let onFinish: () -> Void

        init(onPick: @escaping ([URL]) -> Void,
             onCancel: @escaping () -> Void,
             onFinish: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
            self.onFinish = onFinish
            super.init()
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            let presenter = controller.presentingViewController
            HMDocumentPickerLauncher.activeDelegate = nil
            controller.dismiss(animated: true) {
                Task { @MainActor in
                    self.onPick(urls)
                    self.finish(presenter: presenter)
                }
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            let presenter = controller.presentingViewController
            HMDocumentPickerLauncher.activeDelegate = nil
            controller.dismiss(animated: true) {
                Task { @MainActor in
                    self.onCancel()
                    self.finish(presenter: presenter)
                }
            }
        }

        private func finish(presenter: UIViewController?) {
            // 若选择器是从附件 sheet 上呈现的，先由 UIKit 顺序收起它，再同步 SwiftUI 的 sheet 状态。
            if let presenter, presenter.presentedViewController == nil {
                presenter.dismiss(animated: true) { [weak self] in
                    self?.onFinish()
                }
            } else {
                onFinish()
            }
        }
    }

    static func present(onPick: @escaping ([URL]) -> Void,
                        onCancel: @escaping () -> Void = {},
                        onFinish: @escaping () -> Void = {}) {
        guard let top = topViewController() else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        let delegate = PickerDelegate(onPick: onPick, onCancel: onCancel, onFinish: onFinish)
        // UIDocumentPickerViewController.delegate 是 weak，必须强引用到选择器关闭。
        activeDelegate = delegate
        picker.delegate = delegate
        top.present(picker, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        guard let scene = UIApplication.shared.connectedScenes
                .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
              let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return nil }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        return top
    }
}
