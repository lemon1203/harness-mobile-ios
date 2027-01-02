import SwiftUI
import UIKit
import ImageIO

/// 系统相机只拍照（不录像/不裁剪）。交回可由 ImageIO 读取的数据，最终 JPEG 档位与预算
/// 仍由 ChatView 的 ImageAttachmentPreparer 统一处理。
/// 相机权限由 `NSCameraUsageDescription` 触发系统弹窗；用户拒绝或相机不可用时由外层给出中文提示。
struct HMCameraPicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    /// 仅拍摄完成后回调，nil 表示准备失败；主动取消不触发导入。
    let onCapture: (Data?) -> Void

    init(onCapture: @escaping (Data?) -> Void) {
        self.onCapture = onCapture
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onCapture: onCapture, dismiss: dismiss)
    }

    func makeUIViewController(context: Context) -> HMCameraHostController {
        let host = HMCameraHostController()
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.allowsEditing = false
        picker.mediaTypes = ["public.image"]
        picker.delegate = context.coordinator
        context.coordinator.picker = picker
        host.embed(picker)
        return host
    }

    func updateUIViewController(_ uiViewController: HMCameraHostController, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: HMCameraHostController, coordinator: Coordinator) {
        coordinator.invalidate()
    }

    @MainActor
    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        weak var picker: UIImagePickerController?
        private var onCapture: ((Data?) -> Void)?
        private let dismiss: DismissAction
        private var preparation: Task<Void, Never>?

        init(onCapture: @escaping (Data?) -> Void, dismiss: DismissAction) {
            self.onCapture = onCapture
            self.dismiss = dismiss
            super.init()
        }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            guard self.picker === picker, onCapture != nil, preparation == nil else { return }
            let url = info[.imageURL] as? URL
            let image = info[.originalImage] as? UIImage
            // 不把 picker / info 整体带进后台。保留当前 cover 到交接给草稿租约，防止
            // 先关闭后用户重新拍摄，旧任务才回写到一次新的选择。
            preparation = Task { @MainActor [weak self] in
                let data = await HMCameraImageWorker.shared.prepare(url: url, image: image)
                guard !Task.isCancelled, let self else { return }
                self.preparation = nil
                self.finish(data)
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            guard self.picker === picker else { return }
            invalidate()
            dismiss()
        }

        func invalidate() {
            onCapture = nil
            preparation?.cancel()
            preparation = nil
            picker?.delegate = nil
            picker = nil
        }

        private func finish(_ data: Data?) {
            guard let onCapture else { return }
            invalidate()
            onCapture(data)
            dismiss()
        }
    }
}

/// 原始 HEIC / JPEG 直接交给下游 ImageIO 做带方向变换的降采样。系统只给 UIImage 时，
/// 用 draw(in:) 应用旋转和镜像，最高只生成一个高质量档尺寸的中间 JPEG，不编码全尺寸原图。
private actor HMCameraImageWorker {
    static let shared = HMCameraImageWorker()

    func prepare(url: URL?, image: UIImage?) -> Data? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            if let url, let data = originalData(at: url, orientation: image?.imageOrientation) { return data }
            guard !Task.isCancelled, let image else { return nil }
            let width = image.size.width * image.scale
            let height = image.size.height * image.scale
            guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
            let limit = CGFloat(ImageSendQuality.high.maxPixelSize)
            let scale = min(1, limit / max(width, height))
            let size = CGSize(width: max(1, (width * scale).rounded()), height: max(1, (height * scale).rounded()))
            let source = scale < 1 ? image.preparingThumbnail(of: size) ?? image : image
            guard !Task.isCancelled else { return nil }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            format.preferredRange = .standard
            let renderer = UIGraphicsImageRenderer(size: size, format: format)
            let data = renderer.jpegData(withCompressionQuality: 1) { _ in
                source.draw(in: CGRect(origin: .zero, size: size))
            }
            return data.isEmpty || Task.isCancelled ? nil : data
        }
    }

    private func originalData(at url: URL, orientation: UIImage.Orientation?) -> Data? {
        guard url.isFileURL else { return nil }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !Task.isCancelled,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0, CGImageSourceGetStatus(source) == .statusComplete else { return nil }
        if let orientation, orientation != .up {
            // 若只有 UIImage 携带正确方向，直接传文件会丢掉旋转或镜像。
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            guard let exif = properties?[kCGImagePropertyOrientation] as? NSNumber,
                  exif.uint32Value == exifOrientation(orientation)?.rawValue else { return nil }
        }
        return data
    }

    // UIImage.Orientation 与 CGImagePropertyOrientation 的 rawValue 顺序不同。
    private func exifOrientation(_ orientation: UIImage.Orientation) -> CGImagePropertyOrientation? {
        switch orientation {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return nil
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
