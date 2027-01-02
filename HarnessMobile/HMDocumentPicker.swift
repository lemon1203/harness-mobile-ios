import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 系统“文件”选择器（UIKit UIDocumentPickerViewController）。
/// 用 `asCopy: true` 让系统先把 iCloud / 第三方 provider 的文件下载成 App 可读副本，
/// 安全作用域的开关、复制及失败回滚均由实际读取 URL 的导入任务负责，选择器不删除源文件。
/// 避开 SwiftUI `.fileImporter` 与正在 dismiss 的附件 sheet 同链呈现时的回调丢失。
@MainActor
enum HMDocumentPickerLauncher {
    private static weak var activeDelegate: PickerDelegate?
    private static var requestToken: UInt64 = 0
    private static var delegateKey: UInt8 = 0

    private struct Callbacks {
        let onPick: ([URL]) -> Void
        let onCancel: () -> Void
        let onFinish: () -> Void
        let onPresentationFailed: () -> Void
    }

    @MainActor
    private final class PickerDelegate: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        let requestID: UUID
        private let token: UInt64
        private var callbacks: Callbacks?
        private var selection: [URL]?
        private var presentationCheck: Task<Void, Never>?
        weak var picker: UIDocumentPickerViewController?

        init(requestID: UUID, token: UInt64, callbacks: Callbacks) {
            self.requestID = requestID
            self.token = token
            self.callbacks = callbacks
            super.init()
        }

        private var isCurrent: Bool {
            HMDocumentPickerLauncher.activeDelegate === self && HMDocumentPickerLauncher.requestToken == token
        }

        var isDetached: Bool {
            guard let picker else { return true }
            guard !picker.isBeingPresented, !picker.isBeingDismissed else { return false }
            guard picker.presentingViewController?.presentedViewController === picker else { return true }
            // 选择器自己的 provider 子面板可能暂时挡住它，不能仅凭 window 为空判为残留。
            return presentationCheck == nil && picker.presentedViewController == nil && picker.viewIfLoaded?.window == nil
        }

        func watchPresentation() {
            // UIKit 拒绝 present 时可能不执行 completion，甚至直接释放 picker。核验前有界持有请求。
            presentationCheck = Task { @MainActor [self] in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                verifyPresentation()
            }
        }

        func verifyPresentation() {
            guard isCurrent, presentationCheck != nil, let callbacks else { return }
            guard let picker, let presenter = picker.presentingViewController,
                  presenter.presentedViewController === picker, picker.viewIfLoaded?.window != nil else {
                HMDocumentPickerLauncher.cancelActive(requestID: requestID)
                callbacks.onPresentationFailed()
                return
            }
            stopCheckingPresentation()
        }

        private func stopCheckingPresentation() {
            presentationCheck?.cancel()
            presentationCheck = nil
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            complete(controller, urls: urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            complete(controller, urls: [])
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            guard isCurrent, presentationController.presentedViewController === picker else { return }
            stopCheckingPresentation()
            // 交互式下拉不一定经过 documentPickerWasCancelled；给同轮选择回调优先权。
            Task { @MainActor [self] in finish() }
        }

        private func complete(_ controller: UIDocumentPickerViewController, urls: [URL]) {
            guard isCurrent, controller === picker, callbacks != nil, selection == nil else { return }
            stopCheckingPresentation()
            selection = urls
            // 系统有时已经开始或完成了关闭动画。不要再次 dismiss 正在退出的控制器；
            // 完成闭包强持有本次请求，直到 finish 核验身份并且只交付一次。
            if controller.isBeingDismissed {
                if let transition = controller.transitionCoordinator,
                   transition.animate(alongsideTransition: nil, completion: { [self] _ in finish() }) { return }
                finish()
            } else if controller.presentingViewController != nil {
                controller.dismiss(animated: true) { [self] in finish() }
            } else {
                finish()
            }
        }

        private func finish() {
            guard isCurrent, let callbacks else { return }
            let urls = selection ?? []
            // 回调可以同步发起下一次选择；不能在回调返回后才清理全局请求。
            HMDocumentPickerLauncher.activeDelegate = nil
            invalidate(dismiss: false)
            if urls.isEmpty { callbacks.onCancel() } else { callbacks.onPick(urls) }
            // 若 onPick / onCancel 已重入，新请求的面板不能由旧 onFinish 关闭。
            guard HMDocumentPickerLauncher.requestToken == token else { return }
            callbacks.onFinish()
        }

        func invalidate(dismiss: Bool) {
            stopCheckingPresentation()
            callbacks = nil
            selection = nil
            guard let picker else { return }
            self.picker = nil
            picker.delegate = nil
            picker.presentationController?.delegate = nil
            objc_setAssociatedObject(picker, &HMDocumentPickerLauncher.delegateKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            if dismiss, !picker.isBeingDismissed, picker.presentingViewController?.presentedViewController === picker {
                picker.dismiss(animated: false)
            }
        }
    }

    /// 外层切换会话或关闭面板时，失效旧请求，不向已经离开的页面交付取消/完成回调。
    static func cancelActive(requestID: UUID? = nil) {
        guard let delegate = activeDelegate, requestID == nil || requestID == delegate.requestID else { return }
        activeDelegate = nil
        requestToken &+= 1
        delegate.invalidate(dismiss: true)
    }

    static func present(requestID: UUID, onPick: @escaping ([URL]) -> Void,
                        onCancel: @escaping () -> Void = {},
                        onFinish: @escaping () -> Void,
                        onPresentationFailed: @escaping () -> Void) {
        // 已脱离呈现树的旧 picker 不能挡住重开；真正的在途请求不覆盖，也不关新面板。
        if activeDelegate?.isDetached == true { cancelActive() }
        guard activeDelegate == nil, let top = topViewController(), top.viewIfLoaded?.window != nil,
              !top.isBeingDismissed, !top.isBeingPresented, !(top is UIDocumentPickerViewController) else {
            onPresentationFailed()
            return
        }
        requestToken &+= 1
        let callbacks = Callbacks(onPick: onPick, onCancel: onCancel, onFinish: onFinish, onPresentationFailed: onPresentationFailed)
        let delegate = PickerDelegate(requestID: requestID, token: requestToken, callbacks: callbacks)
        activeDelegate = delegate
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        // UIKit 的两个 delegate 都是 weak。让本次 picker 持有请求而非全局强引用，
        // 即使整页被外层移除且没有 delegate 回调，也不会永久保留旧 ChatView 或阻塞重开。
        objc_setAssociatedObject(picker, &delegateKey, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        delegate.picker = picker
        picker.delegate = delegate
        delegate.watchPresentation()
        top.present(picker, animated: true) { [weak delegate] in
            delegate?.verifyPresentation()
        }
        if activeDelegate === delegate { picker.presentationController?.delegate = delegate }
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
