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

/// 全屏图片预览：纯黑背景 + fit 全图 + 右侧实底操作列（关闭 / 分享 / 保存到相册）。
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

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 10)
                    .padding(.top, 62)
                    .padding(.bottom, 84)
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

            VStack(spacing: 10) {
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
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(.top, 58)
            .padding(.trailing, 12)
        }
        .overlay(alignment: .bottom) {
            if let feedback {
                Text(feedback)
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
                    .padding(.horizontal, 20)
                    .padding(.bottom, 26)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if image == nil { image = UIImage(data: item.data) }
        }
        .sheet(isPresented: $showShare) {
            if let image {
                ImageShareSheet(image: image)
                    .ignoresSafeArea()
            }
        }
    }

    private func previewActionButton(title: String, icon: String, busy: Bool, action: @escaping () -> Void) -> some View {
        return Button(action: action) {
            VStack(spacing: 4) {
                if busy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color.white)
                        .frame(height: 20)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 17, weight: .semibold))
                        .frame(height: 20)
                }
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.white)
            .frame(width: 54, height: 60)
            .background(Color(red: 0.14, green: 0.14, blue: 0.15),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(busy)
        .accessibilityLabel(title)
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
