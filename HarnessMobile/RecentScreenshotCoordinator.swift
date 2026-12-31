import Foundation
import Combine
import Photos
import SwiftUI
import UIKit

/// 最新系统截屏候选（只在本地读取缩略图，点击后才读取原图，绝不自动上传）。
struct RecentScreenshotCandidate: Identifiable {
    let id: String
    let asset: PHAsset
    let thumbnail: UIImage?
    let createdAt: Date?
}

/// 读取 Photos 中最新一张截屏（mediaSubtypes 含 .photoScreenshot）：
/// - iOS 不允许监听其它 App 截屏，因此在聊天页出现、App 回前台、`userDidTakeScreenshotNotification`
///   以及已授权时的 `PHPhotoLibraryChangeObserver` 相册变更时刷新；
/// - 用 `PHAsset.localIdentifier` 去重并持久化已见/已忽略基线，避免旧截屏反复弹出；
/// - 首启授权后把当前最新截屏记为基线，只提示之后新产生的截屏；
/// - 权限拒绝/受限时静默降级，不反复弹权限框、不阻塞聊天。
final class RecentScreenshotCoordinator: NSObject, ObservableObject, PHPhotoLibraryChangeObserver {
    @Published private(set) var candidate: RecentScreenshotCandidate?

    private let seenKey = "harness-mobile.recent-screenshot.seen-id.v1"
    private let requestedKey = "harness-mobile.recent-screenshot.requested.v1"
    private var lastSeenID: String? {
        get { UserDefaults.standard.string(forKey: seenKey) }
        set { UserDefaults.standard.set(newValue, forKey: seenKey) }
    }
    private var hasRequestedAuthorization: Bool {
        get { UserDefaults.standard.bool(forKey: requestedKey) }
        set { UserDefaults.standard.set(true, forKey: requestedKey) }
    }

    private var refreshToken = 0
    private var lastOfferedID: String?
    private var isObservingPhotos = false

    deinit {
        if isObservingPhotos {
            PHPhotoLibrary.shared().unregisterChangeObserver(self)
        }
    }

    /// 相册内容变化（含新截屏写入）在后台队列回调，切回主线程刷新并发布 @Published candidate。
    func photoLibraryDidChange(_ changeInstance: PHChange) {
        DispatchQueue.main.async { [weak self] in
            self?.refresh()
        }
    }

    private func ensureObservingPhotos() {
        guard !isObservingPhotos else { return }
        isObservingPhotos = true
        PHPhotoLibrary.shared().register(self)
    }

    func refresh() {
        refreshToken &+= 1
        let token = refreshToken
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch status {
        case .authorized, .limited:
            ensureObservingPhotos()
            fetchLatestScreenshotInBackground(token: token)
        case .notDetermined:
            // 只在首次进入聊天页/回前台时请求一次；拒绝后不再自动弹窗。
            guard !hasRequestedAuthorization else { return }
            hasRequestedAuthorization = true
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] newStatus in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if newStatus == .authorized || newStatus == .limited {
                        self.refresh()
                    }
                }
            }
        case .denied, .restricted:
            candidate = nil
        @unknown default:
            candidate = nil
        }
    }

    func ignore() {
        if let candidate { lastSeenID = candidate.id }
        self.candidate = nil
    }

    /// 点击缩略图时才读取原图数据；成功/失败都清除提示并记下该截屏 id，避免重复弹。
    func importCandidate(_ completion: @escaping (Data?) -> Void) {
        guard let candidate else { completion(nil); return }
        PHImageManager.default().requestImageDataAndOrientation(for: candidate.asset, options: nil) { [weak self] data, _, _, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.lastSeenID = candidate.id
                self.candidate = nil
                completion(data)
            }
        }
    }

    /// Photos 查询放后台队列；拿到 newest 后回主线程完成 token 校验、去重与 @Published 发布。
    private func fetchLatestScreenshotInBackground(token: Int) {
        DispatchQueue.global(qos: .userInitiated).async {
            let options = PHFetchOptions()
            options.predicate = NSPredicate(
                format: "(mediaSubtypes & %d) != 0",
                Int(PHAssetMediaSubtype.photoScreenshot.rawValue)
            )
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            options.fetchLimit = 10
            let assets = PHAsset.fetchAssets(with: .image, options: options)
            guard let newest = assets.firstObject as? PHAsset else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.refreshToken == token else { return }

                // 首次授权：把当前最新截屏记为基线，不弹旧截屏。
                if lastSeenID == nil {
                    lastSeenID = newest.localIdentifier
                    candidate = nil
                    return
                }
                guard newest.localIdentifier != lastSeenID,
                      newest.localIdentifier != lastOfferedID else { return }
                lastOfferedID = newest.localIdentifier

                let request = PHImageRequestOptions()
                request.deliveryMode = .opportunistic
                request.resizeMode = .fast
                request.isNetworkAccessAllowed = false
                PHImageManager.default().requestImage(
                    for: newest,
                    targetSize: CGSize(width: 160, height: 160),
                    contentMode: .aspectFill,
                    options: request
                ) { [weak self] image, _ in
                    DispatchQueue.main.async {
                        guard let self, self.refreshToken == token,
                              self.lastOfferedID == newest.localIdentifier else { return }
                        self.candidate = RecentScreenshotCandidate(
                            id: newest.localIdentifier,
                            asset: newest,
                            thumbnail: image,
                            createdAt: newest.creationDate
                        )
                    }
                }
            }
        }
    }
}
