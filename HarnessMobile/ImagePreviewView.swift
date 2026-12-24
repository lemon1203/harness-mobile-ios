import SwiftUI
import UIKit
import Photos
import Combine

struct ChatImagePreviewItem: Identifiable {
    let id = UUID()
    let data: Data
    let name: String?
}

/// 待发送缩略图与已发送图片共用的全屏预览入口（关闭 / 分享 / 保存到相册）。
@MainActor
final class ChatImagePreviewCoordinator: ObservableObject {
    @Published var item: ChatImagePreviewItem?

    func present(data: Data, name: String? = nil) {
        item = ChatImagePreviewItem(data: data, name: name)
    }
}

private struct ImageShareSheet: UIViewControllerRepresentable {
    let image: UIImage

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [image], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// 真正铺满屏幕的 UIKit 图片查看器：aspect-fit 填满全屏可用区域，原生 pinch 缩放 / 放大后拖动 /
/// 双击在 1x 与 2.6x 间切换；旋转时重新适配并回到 1x。黑色背景延伸到全部安全区外。
struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> ZoomingScrollView {
        let scroll = ZoomingScrollView()
        scroll.backgroundColor = .black
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 6
        scroll.bouncesZoom = true
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.alwaysBounceVertical = false
        scroll.alwaysBounceHorizontal = false
        scroll.decelerationRate = .fast

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .clear
        imageView.isUserInteractionEnabled = true
        scroll.addSubview(imageView)
        context.coordinator.imageView = imageView
        context.coordinator.scrollView = scroll

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)

        scroll.onBoundsChange = { [weak scroll, weak coordinator = context.coordinator] size in
            guard let scroll, let coordinator else { return }
            coordinator.resetLayout(size: size, in: scroll)
        }
        return scroll
    }

    func updateUIView(_ scroll: ZoomingScrollView, context: Context) {
        context.coordinator.imageView?.image = image
        if scroll.bounds.width > 0, scroll.bounds.height > 0, !context.coordinator.didInitialLayout {
            context.coordinator.resetLayout(size: scroll.bounds.size, in: scroll)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var scrollView: UIScrollView?
        weak var imageView: UIImageView?
        private var lastSize: CGSize = .zero
        var didInitialLayout: Bool { lastSize != .zero }

        func resetLayout(size: CGSize, in scrollView: UIScrollView) {
            guard let imageView, size.width > 0, size.height > 0, size != lastSize else { return }
            lastSize = size
            scrollView.minimumZoomScale = 1
            scrollView.maximumZoomScale = 6
            scrollView.setZoomScale(1, animated: false)
            imageView.transform = .identity
            imageView.frame = CGRect(origin: .zero, size: size)
            scrollView.contentSize = size
            scrollView.contentInset = .zero
            centerImage(in: scrollView)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            centerImage(in: scrollView)
        }

        private func centerImage(in scrollView: UIScrollView) {
            let bounds = scrollView.bounds
            let content = scrollView.contentSize
            let dx = max(0, (bounds.width - content.width) * 0.5)
            let dy = max(0, (bounds.height - content.height) * 0.5)
            scrollView.contentInset = UIEdgeInsets(top: dy, left: dx, bottom: dy, right: dx)
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView else { return }
            if scrollView.zoomScale > 1.01 {
                scrollView.setZoomScale(1, animated: true)
                return
            }
            let targetScale: CGFloat = 2.6
            let w = scrollView.bounds.width / targetScale
            let h = scrollView.bounds.height / targetScale
            let point = gesture.location(in: scrollView)
            let rect = CGRect(x: point.x - w * 0.5, y: point.y - h * 0.5, width: w, height: h)
            scrollView.zoom(to: rect, animated: true)
        }
    }
}

/// 自带 bounds 变化回调的 UIScrollView，确保首帧与旋转后都能重新适配全屏。
final class ZoomingScrollView: UIScrollView {
    var onBoundsChange: ((CGSize) -> Void)?
    private var lastLaidOutSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size.width > 0, size.height > 0, size != lastLaidOutSize else { return }
        lastLaidOutSize = size
        onBoundsChange?(size)
    }
}

/// 整屏图片预览：黑底铺满全屏、图片按整屏可用区域最大化显示并可捏合/双击缩放与拖动；
/// 操作改为底部横向一排「关闭 / 分享 / 保存」实底胶囊（单手可达、不挡主体、热区≥48pt）。
/// 不修改草稿；关闭仅退出预览。保存使用 PHPhotoLibrary add-only 权限，拒绝或错误都有中文提示。
struct ChatImagePreviewView: View {
    let item: ChatImagePreviewItem
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var isSaving = false
    @State private var showShare = false
    @State private var feedback: String?
    @State private var feedbackIsError = false
    @State private var feedbackToken = 0

    init(item: ChatImagePreviewItem) {
        self.item = item
        self._image = State(initialValue: UIImage(data: item.data))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                ZoomableImageView(image: image)
                    .ignoresSafeArea()
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.82))
                    Text("图片无法解码")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.82))
                }
            }

            VStack(spacing: 0) {
                if let feedback {
                    feedbackBanner(feedback)
                        .padding(.top, 6)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                Spacer(minLength: 0)
                actionBar
                    .padding(.bottom, 8)
            }
            .padding(.horizontal, 12)
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showShare) {
            if let image {
                ImageShareSheet(image: image)
                    .ignoresSafeArea()
            }
        }
    }

    private var actionBar: some View {
        HStack(spacing: 8) {
            previewActionButton(title: "关闭", icon: "xmark", busy: false) {
                HMHaptics.tap()
                dismiss()
            }
            previewActionButton(title: "分享", icon: "square.and.arrow.up", busy: false) {
                shareImage()
            }
            previewActionButton(title: "保存", icon: "square.and.arrow.down", busy: isSaving) {
                saveToPhotos()
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(Color(red: 0.08, green: 0.08, blue: 0.09), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8))
        .shadow(color: Color.black.opacity(0.45), radius: 14, x: 0, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("图片操作")
    }

    private func previewActionButton(title: String, icon: String, busy: Bool, action: @escaping () -> Void) -> some View {
        return Button(action: action) {
            HStack(spacing: 6) {
                if busy {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Color.white)
                        .frame(width: 16, height: 18)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 16, height: 18)
                }
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, 12)
            .frame(minWidth: 70, minHeight: 48)
            .background(Color(red: 0.15, green: 0.15, blue: 0.16), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
            .contentShape(Capsule())
        }
        .buttonStyle(HMScaleButtonStyle(pressedScale: 0.94))
        .disabled(busy)
        .accessibilityLabel(title)
    }

    private func feedbackBanner(_ text: String) -> some View {
        return Text(text)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Color.white)
            .multilineTextAlignment(.center)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(feedbackIsError
                        ? Color(red: 0.36, green: 0.10, blue: 0.11)
                        : Color(red: 0.08, green: 0.27, blue: 0.19),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
    }

    private func shareImage() {
        HMHaptics.tap()
        guard image != nil else {
            showFeedback("图片无法解码，无法分享。", error: true)
            return
        }
        showShare = true
    }

    private func saveToPhotos() {
        guard !isSaving else { return }
        HMHaptics.tap()
        guard let uiImage = image else {
            showFeedback("图片无法解码，无法保存。", error: true)
            return
        }
        let usageKey = (Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !usageKey.isEmpty else {
            showFeedback("未配置相册写入说明（NSPhotoLibraryAddUsageDescription），无法保存到相册。请更新工程配置后重试。", error: true)
            return
        }
        isSaving = true
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            DispatchQueue.main.async {
                switch status {
                case .authorized, .limited:
                    PHPhotoLibrary.shared().performChanges({
                        PHAssetChangeRequest.creationRequestForAsset(from: uiImage)
                    }) { success, error in
                        DispatchQueue.main.async {
                            isSaving = false
                            if success {
                                HMHaptics.success()
                                showFeedback("已保存到相册。", error: false)
                            } else {
                                HMHaptics.error()
                                showFeedback("保存到相册失败：\(error?.localizedDescription ?? "未知错误")", error: true)
                            }
                        }
                    }
                case .denied, .restricted, .notDetermined:
                    isSaving = false
                    HMHaptics.warning()
                    showFeedback("没有相册「仅添加」权限。请在 系统设置 > 隐私与安全性 > 照片 中允许本 App 添加照片后重试。", error: true)
                @unknown default:
                    isSaving = false
                    showFeedback("当前无法获取相册写入权限，请稍后重试。", error: true)
                }
            }
        }
    }

    private func showFeedback(_ text: String, error: Bool) {
        feedbackToken &+= 1
        let token = feedbackToken
        withAnimation(.easeOut(duration: 0.18)) {
            feedback = text
            feedbackIsError = error
        }
        if !error {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
                guard feedbackToken == token else { return }
                withAnimation(.easeOut(duration: 0.18)) { feedback = nil }
            }
        }
    }
}
