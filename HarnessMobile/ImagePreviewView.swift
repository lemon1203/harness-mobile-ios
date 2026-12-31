import SwiftUI
import UIKit
import Photos
import Combine

struct ChatImagePreviewItem: Identifiable {
    let id = UUID()
    let data: Data
    let name: String?
}

/// 会话级图片画廊的打开请求：从被点击的图片在「当前会话全部图片」中的索引开始。
struct ChatImagePreviewGalleryRequest: Identifiable {
    let id = UUID()
    let initialIndex: Int
}

/// 待发送缩略图与已发送图片共用的全屏预览入口（关闭 / 分享 / 保存到相册）。
@MainActor
final class ChatImagePreviewCoordinator: ObservableObject {
    @Published var item: ChatImagePreviewItem?
    @Published var galleryRequest: ChatImagePreviewGalleryRequest?

    func present(data: Data, name: String? = nil) {
        item = ChatImagePreviewItem(data: data, name: name)
    }

    func presentGallery(initialIndex: Int) {
        galleryRequest = ChatImagePreviewGalleryRequest(initialIndex: initialIndex)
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
/// 双击在 1x 与 2.6x 间切换；旋转时重新适配并回到 1x。
/// 未放大（zoomScale≈1）时向下滑动可跟随手指下移并触发 dismiss，放大后仍由系统滚动拖动查看细节。
struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage
    var onDismiss: (() -> Void)? = nil
    var onDragProgress: ((CGFloat) -> Void)? = nil
    var onPageDelta: ((Int) -> Void)? = nil
    var onSingleTap: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> ZoomingScrollView {
        let scroll = ZoomingScrollView()
        scroll.backgroundColor = .clear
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
        // 1x 时禁用 UIScrollView 内置 pan，确保 imageView 上的自定义 pan 确定接管
        // 「下滑关闭 / 横向翻页」；捏合、双击与放大后的拖动由 zoom 状态动态切换（见 Coordinator）。
        scroll.panGestureRecognizer.isEnabled = false

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .clear
        imageView.isUserInteractionEnabled = true
        scroll.addSubview(imageView)
        context.coordinator.imageView = imageView
        context.coordinator.scrollView = scroll

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = context.coordinator
        scroll.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.delegate = context.coordinator
        singleTap.require(toFail: doubleTap)
        scroll.addGestureRecognizer(singleTap)

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.delegate = context.coordinator
        imageView.addGestureRecognizer(pan)
        context.coordinator.customPan = pan

        scroll.onBoundsChange = { [weak scroll, weak coordinator = context.coordinator] size in
            guard let scroll, let coordinator else { return }
            coordinator.resetLayout(size: size, in: scroll)
        }
        return scroll
    }

    func updateUIView(_ scroll: ZoomingScrollView, context: Context) {
        context.coordinator.imageView?.image = image
        context.coordinator.onDismiss = onDismiss
        context.coordinator.onDragProgress = onDragProgress
        context.coordinator.onPageDelta = onPageDelta
        context.coordinator.onSingleTap = onSingleTap
        if scroll.bounds.width > 0, scroll.bounds.height > 0, !context.coordinator.didInitialLayout {
            context.coordinator.resetLayout(size: scroll.bounds.size, in: scroll)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        weak var scrollView: UIScrollView?
        weak var imageView: UIImageView?
        weak var customPan: UIPanGestureRecognizer?
        var onDismiss: (() -> Void)?
        var onDragProgress: ((CGFloat) -> Void)?
        var onPageDelta: ((Int) -> Void)?
        var onSingleTap: (() -> Void)?
        private var lastSize: CGSize = .zero
        var didInitialLayout: Bool { lastSize != .zero }

        /// 1x：自定义 pan 接管翻页/下滑关闭，禁用内置 pan（保留 pinch 与双击）；
        /// >1x：启用内置 pan 拖动查看放大细节，禁用自定义 pan。
        private func syncPanOwnership(zoomed: Bool, scrollView: UIScrollView) {
            if scrollView.panGestureRecognizer.isEnabled != zoomed {
                scrollView.panGestureRecognizer.isEnabled = zoomed
            }
            if let customPan, customPan.isEnabled == zoomed {
                customPan.isEnabled = !zoomed
            }
        }

        func resetLayout(size: CGSize, in scrollView: UIScrollView) {
            guard let imageView, size.width > 0, size.height > 0, size != lastSize else { return }
            lastSize = size
            scrollView.minimumZoomScale = 1
            scrollView.maximumZoomScale = 6
            scrollView.setZoomScale(1, animated: false)
            syncPanOwnership(zoomed: false, scrollView: scrollView)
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
            syncPanOwnership(zoomed: scrollView.zoomScale > 1.01, scrollView: scrollView)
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
                syncPanOwnership(zoomed: false, scrollView: scrollView)
                return
            }
            let targetScale: CGFloat = 2.6
            let w = scrollView.bounds.width / targetScale
            let h = scrollView.bounds.height / targetScale
            let point = gesture.location(in: scrollView)
            let rect = CGRect(x: point.x - w * 0.5, y: point.y - h * 0.5, width: w, height: h)
            scrollView.zoom(to: rect, animated: true)
        }

        @objc func handleSingleTap() {
            onSingleTap?()
        }

        // 只在 1x 且向下滑动时接管；放大后交给 UIScrollView 原生拖动查看图片细节。
        // 画廊模式（onPageDelta != nil）下 1x 的横向滑动也由本手势接管翻页。
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer is UITapGestureRecognizer { return true }
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let scrollView, scrollView.zoomScale <= 1.01 else { return false }
            let velocity = pan.velocity(in: scrollView)
            if velocity.y > 0 && velocity.y > abs(velocity.x) * 1.2 { return true }
            if onPageDelta != nil, abs(velocity.x) > abs(velocity.y) * 1.2 { return true }
            return false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            return false
        }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let scrollView, let imageView else { return }
            switch gesture.state {
            case .began, .changed:
                let translation = gesture.translation(in: scrollView)
                if onPageDelta != nil, abs(translation.x) > abs(translation.y) * 1.2 {
                    // 横向翻页预演：带阻尼跟手，不缩放/不关闭；换页后由 SwiftUI 重建视图复位。
                    imageView.transform = CGAffineTransform(translationX: translation.x * 0.55, y: 0)
                    onDragProgress?(0)
                } else {
                    let dy = max(0, translation.y)
                    let progress = min(1, dy / 160)
                    let scale = max(0.6, 1 - progress * 0.4)
                    imageView.transform = CGAffineTransform(translationX: 0, y: dy).scaledBy(x: scale, y: scale)
                    onDragProgress?(progress)
                }
            case .ended, .cancelled:
                let translation = gesture.translation(in: scrollView)
                let dx = translation.x
                let dy = translation.y
                let velocity = gesture.velocity(in: scrollView)
                if gesture.state == .ended, let onPageDelta,
                   abs(dx) > abs(dy) * 1.2,
                   (abs(dx) > 80 || abs(velocity.x) > 500) {
                    // 横向主导且超过阈值：左滑下一张、右滑上一张。
                    onDragProgress?(0)
                    onPageDelta(dx < 0 ? 1 : -1)
                    return
                }
                if gesture.state == .ended && (dy > 120 || (dy > 40 && velocity.y > 600)) {
                    onDragProgress?(1)
                    onDismiss?()
                } else {
                    UIView.animate(withDuration: 0.24, delay: 0,
                                   usingSpringWithDamping: 0.85, initialSpringVelocity: 0,
                                   options: [.allowUserInteraction, .beginFromCurrentState]) {
                        imageView.transform = .identity
                    }
                    onDragProgress?(0)
                }
            default:
                break
            }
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

/// OpenCode 默认全屏查看器 chrome：右上 44pt 圆形玻璃关闭、顶部居中真实文件名、
/// 右下 48pt 高玻璃胶囊（保存 → 分享两个 44×44 图标位）与顶部反馈横幅。
/// 隐藏时不挂载 chrome（VoiceOver 强制可见）；下滑拖拽时淡出并禁用交互。
private struct ImageViewerChrome: ViewModifier {
    let visible: Bool
    let dragProgress: CGFloat
    let title: String?
    let canAct: Bool
    let isSaving: Bool
    let feedback: String?
    let feedbackIsError: Bool
    let onClose: () -> Void
    let onSave: () -> Void
    let onShare: () -> Void

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var showsChrome: Bool { (visible || voiceOver) && dragProgress <= 0.001 }

    func body(content: Content) -> some View {
        return content
            .overlay {
                if showsChrome {
                    chromeOverlay
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: showsChrome)
            .statusBar(hidden: !(visible || voiceOver))
    }

    private var chromeOverlay: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                HStack {
                    Spacer(minLength: 0)
                    HMGlassChromeButton(systemName: "xmark", label: "关闭", size: 44) {
                        HMHaptics.tap()
                        onClose()
                    }
                    .padding(.trailing, 16)
                }
                if let title, !title.isEmpty {
                    Text(title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .padding(.horizontal, 76)
                        .allowsHitTesting(false)
                }
            }
            .padding(.top, 8)

            if let feedback {
                feedbackBanner(feedback)
                    .padding(.top, 8)
                    .padding(.horizontal, 24)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            Spacer(minLength: 0)
            actionCapsule
                .padding(.trailing, 16)
                .padding(.bottom, 16)
        }
    }

    private var actionCapsule: some View {
        return HStack(spacing: 4) {
            Button {
                onSave()
            } label: {
                Image(systemName: isSaving ? "ellipsis" : "square.and.arrow.down")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canAct || isSaving)
            .opacity((!canAct || isSaving) ? 0.35 : 1)
            .accessibilityLabel("保存到相册")

            Button {
                onShare()
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canAct)
            .opacity(canAct ? 1 : 0.35)
            .accessibilityLabel("分享")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .frame(height: 48)
        .modifier(ImageViewerGlassCapsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("图片操作")
    }

    private func feedbackBanner(_ text: String) -> some View {
        return Text(text)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background((feedbackIsError ? HMColor.danger : HMColor.success).opacity(0.32), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.8))
    }
}

private struct ImageViewerGlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        return Group {
            if #available(iOS 26.0, *) {
                content.glassEffect(.regular.interactive(), in: Capsule())
            } else {
                content.background(.ultraThinMaterial, in: Capsule())
            }
        }
    }
}

private func viewerDisplayName(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
    return trimmed
}

/// 整屏图片预览：黑底全屏，图片按整屏可用区域 aspect-fit 完整显示（不裁上下），
/// 支持捏合/双击缩放、单击切换 chrome、1x 时下滑关闭；chrome 采用 OpenCode 默认全屏查看器布局。
/// 不修改草稿；关闭仅退出预览。保存使用 PHPhotoLibrary add-only 权限，拒绝或错误都有中文提示。
struct ChatImagePreviewView: View {
    let item: ChatImagePreviewItem
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?
    @State private var isSaving = false
    @State private var showShare = false
    @State private var dragProgress: CGFloat = 0
    @State private var controlsVisible = true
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
                ZoomableImageView(
                    image: image,
                    onDismiss: { dismiss() },
                    onDragProgress: { dragProgress = $0 },
                    onSingleTap: toggleControls
                )
                    .ignoresSafeArea()
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                    Text("图片无法解码")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { toggleControls() }
            }
        }
        .modifier(ImageViewerChrome(
            visible: controlsVisible,
            dragProgress: dragProgress,
            title: viewerDisplayName(item.name),
            canAct: image != nil,
            isSaving: isSaving,
            feedback: feedback,
            feedbackIsError: feedbackIsError,
            onClose: { dismiss() },
            onSave: saveToPhotos,
            onShare: shareImage
        ))
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showShare) {
            if let image {
                ImageShareSheet(image: image)
                    .ignoresSafeArea()
            }
        }
    }

    private func toggleControls() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            controlsVisible.toggle()
        }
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
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            feedback = text
            feedbackIsError = error
        }
        if !error {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
                guard feedbackToken == token else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { feedback = nil }
            }
        }
    }
}

// MARK: - 会话级图片画廊（左右翻页 + 1x 下滑关闭 + OpenCode 默认全屏 chrome）

/// 按 `store.messages` 时间顺序与消息内图片顺序覆盖当前会话全部已发送/历史图片；
/// 历史图片仍在加载或失败时显示占位页（ConversationStore 会自动回填 data / failed），不错位不崩。
struct ChatImageGalleryView<Store: ConversationStoreProtocol>: View {
    @ObservedObject var store: Store
    let initialIndex: Int
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var currentIndex: Int
    @State private var dragProgress: CGFloat = 0
    @State private var controlsVisible = false
    @State private var decodedImage: UIImage?
    @State private var isSaving = false
    @State private var showShare = false
    @State private var feedback: String?
    @State private var feedbackIsError = false
    @State private var feedbackToken = 0
    @State private var saveToken = 0

    init(store: Store, initialIndex: Int) {
        self._store = ObservedObject(wrappedValue: store)
        self.initialIndex = initialIndex
        _currentIndex = State(initialValue: max(0, initialIndex))
    }

    private var allImages: [ChatImageAttachment] {
        store.messages.flatMap { $0.images }
    }

    private var currentAttachment: ChatImageAttachment? {
        guard currentIndex >= 0, currentIndex < allImages.count else { return nil }
        return allImages[currentIndex]
    }

    /// 只在附件身份/字节数/失败态变化时解码一次，避免拖动翻页每帧重复解码。
    private var imageDecodeKey: String {
        guard let attachment = currentAttachment else { return "none" }
        return "\(attachment.id)|\(attachment.data?.count ?? 0)|\(attachment.data?.hashValue ?? 0)|\(attachment.failed)"
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let attachment = currentAttachment {
                if let uiImage = decodedImage {
                    ZoomableImageView(
                        image: uiImage,
                        onDismiss: { dismiss() },
                        onDragProgress: { dragProgress = $0 },
                        onPageDelta: { delta in
                            let next = currentIndex + delta
                            guard next >= 0, next < allImages.count else { return }
                            HMHaptics.select()
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                                currentIndex = next
                            }
                        },
                        onSingleTap: toggleControls
                    )
                    // 每张图独立视图身份：换页自动重置缩放/拖动状态，不残留上一页的放大或位移。
                    .id(attachment.id)
                    .ignoresSafeArea()
                } else {
                    placeholder(for: attachment)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture { toggleControls() }
                }
            }
        }
        .modifier(ImageViewerChrome(
            visible: controlsVisible,
            dragProgress: dragProgress,
            title: viewerDisplayName(currentAttachment?.name),
            canAct: decodedImage != nil,
            isSaving: isSaving,
            feedback: feedback,
            feedbackIsError: feedbackIsError,
            onClose: { dismiss() },
            onSave: saveToPhotos,
            onShare: shareImage
        ))
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .onChange(of: imageDecodeKey, initial: true) { _, _ in
            decodedImage = currentAttachment?.data.flatMap { UIImage(data: $0) }
        }
        .onChange(of: currentIndex) { _, _ in
            // 换页时清除上一页的保存中/反馈状态，避免提示串页。
            isSaving = false
            saveToken &+= 1
            feedback = nil
            feedbackToken &+= 1
            dragProgress = 0
        }
        .sheet(isPresented: $showShare) {
            if let uiImage = decodedImage {
                ImageShareSheet(image: uiImage)
                    .ignoresSafeArea()
            }
        }
    }

    private func toggleControls() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            controlsVisible.toggle()
        }
    }

    @ViewBuilder
    private func placeholder(for attachment: ChatImageAttachment) -> some View {
        VStack(spacing: 10) {
            if attachment.failed {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                Text("图片暂不可用")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
            } else {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                Text("图片加载中…")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
    }

    private func shareImage() {
        HMHaptics.tap()
        guard decodedImage != nil else {
            showFeedback("图片尚未加载或无法解码，无法分享。", error: true)
            return
        }
        showShare = true
    }

    private func saveToPhotos() {
        guard !isSaving else { return }
        HMHaptics.tap()
        guard let uiImage = decodedImage else {
            showFeedback("图片尚未加载或无法解码，无法保存。", error: true)
            return
        }
        let usageKey = (Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !usageKey.isEmpty else {
            showFeedback("未配置相册写入说明（NSPhotoLibraryAddUsageDescription），无法保存到相册。请更新工程配置后重试。", error: true)
            return
        }
        saveToken &+= 1
        let token = saveToken
        isSaving = true
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            DispatchQueue.main.async {
                guard self.saveToken == token else { return }
                switch status {
                case .authorized, .limited:
                    PHPhotoLibrary.shared().performChanges({
                        PHAssetChangeRequest.creationRequestForAsset(from: uiImage)
                    }) { success, error in
                        DispatchQueue.main.async {
                            guard self.saveToken == token else { return }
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
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            feedback = text
            feedbackIsError = error
        }
        if !error {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
                guard feedbackToken == token else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { feedback = nil }
            }
        }
    }
}
