import Foundation
import ImageIO
import UIKit

enum ImageAttachmentPreparer {
    // 2000² = 4,000,000 pixels, within the official 4,194,304-pixel
    // normalization budget. 720 KiB leaves headroom below the default pi-ai
    // per-image request target (768 KiB).
    static let thumbnailMaxPixelSize = 2000
    static let targetByteCount = 720 * 1024
    private static let compressionQualities: [CGFloat] = [0.82, 0.72, 0.62, 0.52, 0.42]

    /// 按设置的图片档位预处理为 JPEG。默认 `.high` 与之前完全一致（2000px / ≤720KiB）；
    /// `.standard` 使用 1600px / ≤420KiB 的阶梯。两档都留在官方 4MP 与单图预算以内，不发“原图直传”。
    static func jpeg(from data: Data, quality: ImageSendQuality = .high) -> Data? {
        let maxPixelSize = quality.maxPixelSize
        let byteBudget = quality.targetByteCount
        let ladder = quality.compressionQualities
        return autoreleasepool {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let size = CGSize(width: CGFloat(thumbnail.width), height: CGFloat(thumbnail.height))
            guard size.width >= 1, size.height >= 1 else { return nil }

            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            format.preferredRange = .standard
            let bounds = CGRect(origin: .zero, size: size)
            let rendered = UIGraphicsImageRenderer(size: size, format: format).image { context in
                context.cgContext.setFillColor(UIColor.white.cgColor)
                context.cgContext.fill(bounds)
                UIImage(cgImage: thumbnail).draw(in: bounds)
            }

            var smallest: Data?
            for level in ladder {
                guard let encoded = rendered.jpegData(compressionQuality: level) else { continue }
                if encoded.count <= byteBudget { return encoded }
                if let current = smallest {
                    if encoded.count < current.count { smallest = encoded }
                } else {
                    smallest = encoded
                }
            }
            return smallest
        }
    }
}

/// 附件缩略图缓存：用 ImageIO 直接降采样到展示尺寸，避免输入栏/消息网格同时解码 20 张全尺寸 JPEG。
private let hmThumbnailCache = NSCache<NSNumber, UIImage>()

enum HMAttachmentThumbnail {
    static func image(for data: Data, maxPixelSize: Int = 220) -> UIImage? {
        let key = NSNumber(value: data.hashValue)
        if let cached = hmThumbnailCache.object(forKey: key) { return cached }
        return autoreleasepool {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceShouldCacheImmediately: true,
                  ] as CFDictionary) else { return nil }
            let image = UIImage(cgImage: cg)
            hmThumbnailCache.setObject(image, forKey: key)
            return image
        }
    }
}
