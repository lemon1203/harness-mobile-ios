import SwiftUI
import UIKit

/// 系统相机拍摄封装：只拍照（不录像/不裁剪），拍完把原图 JPEG 数据交给回调，
/// 由 ChatView 复用 ImageAttachmentPreparer 与现有草稿/预览/发送链路。
/// 相机权限由 `NSCameraUsageDescription` 触发系统弹窗；用户拒绝或相机不可用时由外层给出中文提示。
struct HMCameraPicker: UIViewControllerRepresentable {
    let onCapture: (Data) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCapture: onCapture)
    }

    func makeUIViewController(context: Context) -> HMCameraHostController {
        let host = HMCameraHostController()
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.allowsEditing = false
        picker.mediaTypes = ["public.image"]
        picker.delegate = context.coordinator
        host.embed(picker)
        context.coordinator.host = host
        return host
    }

    func updateUIViewController(_ uiViewController: HMCameraHostController, context: Context) {
        context.coordinator.host = uiViewController
    }

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let onCapture: (Data) -> Void
        weak var host: HMCameraHostController?

        init(onCapture: @escaping (Data) -> Void) {
            self.onCapture = onCapture
            super.init()
        }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage,
               let data = image.jpegData(compressionQuality: 1.0) {
                onCapture(data)
            }
            dismissCamera()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            dismissCamera()
        }

        /// 相机是 host 的子控制器：由 host 向 SwiftUI 的 fullScreenCover 发起关闭，避免直接 dismiss 子控制器无效。
        private func dismissCamera() {
            guard let host else { return }
            if let presenter = host.parent ?? host.presentingViewController {
                presenter.dismiss(animated: true)
            } else {
                host.dismiss(animated: true)
            }
        }
    }
}

/// 全屏相机容器：整页纯黑画布（覆盖上下安全区）+ 深色状态栏；系统相机作为子控制器铺满整个 bounds。
final class HMCameraHostController: UIViewController {
    override func loadView() {
        let root = UIView()
        root.backgroundColor = .black
        root.isOpaque = true
        view = root
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    override var prefersStatusBarHidden: Bool { false }

    func embed(_ picker: UIImagePickerController) {
        loadViewIfNeeded()
        view.backgroundColor = .black
        view.isOpaque = true
        overrideUserInterfaceStyle = .dark
        modalPresentationCapturesStatusBarAppearance = true

        addChild(picker)
        picker.view.backgroundColor = .black
        picker.view.frame = view.bounds
        picker.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(picker.view)
        picker.didMove(toParent: self)
        setNeedsStatusBarAppearanceUpdate()
    }
}
