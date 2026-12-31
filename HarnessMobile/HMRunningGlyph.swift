import Foundation
import ImageIO
import UIKit

/// 运行中图案选择：持久化为字符串（"whale" / "symbol:<name>" / "custom"）。
/// 解析层只校验格式；运行时有效性（SF Symbol 是否存在、自定义文件是否可读）由 `HMRunningGlyphImage.resolvedChoice` 裁决。
enum HMRunningGlyphChoice: Equatable, Hashable {
    case whale
    case symbol(String)
    case custom

    static let symbolPrefix = "symbol:"

    var rawValue: String {
        switch self {
        case .whale: return "whale"
        case .symbol(let name): return Self.symbolPrefix + name
        case .custom: return "custom"
        }
    }

    init?(rawValue: String) {
        switch rawValue {
        case "whale":
            self = .whale
        case "custom":
            self = .custom
        default:
            guard rawValue.hasPrefix(Self.symbolPrefix) else { return nil }
            let name = String(rawValue.dropFirst(Self.symbolPrefix.count))
            guard Self.isValidSymbolName(name) else { return nil }
            self = .symbol(name)
        }
    }

    static func symbolChoice(_ name: String) -> HMRunningGlyphChoice {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidSymbolName(trimmed) else { return .whale }
        return .symbol(trimmed)
    }

    /// 仅允许常规 SF Symbol 字符集（字母/数字/点/下划线），拒绝路径分隔符与控制字符。
    static func isValidSymbolName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 80 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._")
        return name.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    var displayTitle: String {
        switch self {
        case .whale: return "官方鱼尾"
        case .symbol(let name): return HMRunningGlyphPreset.title(forSymbol: name)
        case .custom: return "自定义图片"
        }
    }
}

/// 内置 SF Symbol 精选（均为 iOS 13+ 标准符号；设置与运行时再用 UIImage(systemName:) 校验）。
struct HMRunningGlyphPreset: Identifiable, Equatable, Hashable {
    let symbol: String
    let title: String
    let detail: String

    var id: String { symbol }
    var choice: HMRunningGlyphChoice { .symbol(symbol) }

    static let presets: [HMRunningGlyphPreset] = [
        HMRunningGlyphPreset(symbol: "sparkles", title: "星光", detail: "sparkles · 轻脉冲星光"),
        HMRunningGlyphPreset(symbol: "waveform", title: "声波", detail: "waveform · 律动声波"),
        HMRunningGlyphPreset(symbol: "ellipsis.bubble", title: "思考气泡", detail: "ellipsis.bubble · 对话省略气泡"),
        HMRunningGlyphPreset(symbol: "bolt", title: "闪电", detail: "bolt · 迅捷闪电"),
        HMRunningGlyphPreset(symbol: "moon.stars", title: "星月", detail: "moon.stars · 月亮与星")
    ]

    static func title(forSymbol symbol: String) -> String {
        presets.first(where: { $0.symbol == symbol })?.title ?? symbol
    }
}

enum HMRunningGlyphImageError: LocalizedError {
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .encodingFailed: return "自定义图案编码失败"
        }
    }
}

/// 自定义图案文件读写、持久化校验与单色剪影准备（纯本地处理，不联网、不进 Caches）。
enum HMRunningGlyphImage {
    static let defaultsKey = "harness-mobile.settings.running-glyph.v1"
    static let customFileDefaultsKey = "harness-mobile.settings.running-glyph-custom-file.v1"
    static let defaultCustomFileName = "custom.png"
    static let maxPixelSide: CGFloat = 256

    static var customDirectoryURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("harness-mobile/running-glyph", isDirectory: true)
    }

    private static func customDirectory(create: Bool, fileManager: FileManager) throws -> URL {
        let url = customDirectoryURL
        if create {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return url
    }

    private static func isValidFileName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        return (name as NSString).lastPathComponent == name && !name.contains("/")
    }

    static func customFileURL(fileName: String) -> URL? {
        guard isValidFileName(fileName) else { return nil }
        return customDirectoryURL.appendingPathComponent(fileName, isDirectory: false)
    }

    static func customFileName(defaults: UserDefaults = .standard) -> String {
        if let stored = defaults.string(forKey: customFileDefaultsKey), isValidFileName(stored) {
            return stored
        }
        return defaultCustomFileName
    }

    /// 读取已保存的剪影 PNG（仅读 Application Support，≤4MB 防御性上限）。
    static func loadCustomImage(defaults: UserDefaults = .standard) -> UIImage? {
        guard let url = customFileURL(fileName: customFileName(defaults: defaults)),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count > 0, data.count <= 4 * 1024 * 1024,
              let image = UIImage(data: data), image.cgImage != nil else { return nil }
        return image.withRenderingMode(.alwaysTemplate)
    }

    /// 解析并校验选择：未知字符串、系统中不存在的 symbol、自定义文件缺失/损坏均回退 `.whale`。
    /// 注意：只返回回退后的有效选择，不覆写 UserDefaults 原值（由调用方决定是否保留原设置）。
    static func resolvedChoice(rawValue: String?, defaults: UserDefaults = .standard) -> HMRunningGlyphChoice {
        guard let rawValue, let parsed = HMRunningGlyphChoice(rawValue: rawValue) else { return .whale }
        switch parsed {
        case .whale:
            return .whale
        case .symbol(let name):
            return UIImage(systemName: name) != nil ? .symbol(name) : .whale
        case .custom:
            return loadCustomImage(defaults: defaults) != nil ? .custom : .whale
        }
    }

    /// 生成单色剪影：ImageIO 直接降采样到最长边 ≤256px（含 EXIF 方向纠正），不做全尺寸解码。
    /// - 带真实透明通道的图（>2% 像素 alpha < 128）：保留原 alpha，RGB 置为纯白（premultiplied）。
    /// - 不透明照片（常见白底 JPEG）：按 Rec.709 亮度计算 alpha，暗色主体不透明（L≤0.50 → α=1），
    ///   亮色背景透明（L≥0.76 → α=0），中间线性过渡抗锯齿（阈值中点约 0.63）。
    /// 输出纯白 + alpha 的模板图，渲染时由 `.renderingMode(.template)` + `foregroundStyle(tint)` 统一着色。
    static func prepareSilhouette(from data: Data) -> UIImage? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxPixelSide),
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }
        let bytesPerRow = width * 4
        let byteCount = bytesPerRow * height
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

        var sourcePixels = [UInt8](repeating: 0, count: byteCount)
        let drewSource: Bool = sourcePixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let context = CGContext(data: base, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                          space: colorSpace, bitmapInfo: bitmapInfo) else { return false }
            context.interpolationQuality = .high
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drewSource else { return nil }

        var transparentCount = 0
        for i in stride(from: 3, to: byteCount, by: 4) where sourcePixels[i] < 128 {
            transparentCount += 1
        }
        let hasCutoutAlpha = Double(transparentCount) / Double(width * height) > 0.02

        var outPixels = [UInt8](repeating: 0, count: byteCount)
        var hasVisiblePixel = false
        for pixelIndex in 0..<(width * height) {
            let offset = pixelIndex * 4
            let alpha = Double(sourcePixels[offset + 3])
            guard alpha > 0 else { continue }
            let outAlpha: Double
            if hasCutoutAlpha {
                outAlpha = alpha
            } else {
                let r = min(255.0, Double(sourcePixels[offset]) * 255.0 / alpha) / 255.0
                let g = min(255.0, Double(sourcePixels[offset + 1]) * 255.0 / alpha) / 255.0
                let b = min(255.0, Double(sourcePixels[offset + 2]) * 255.0 / alpha) / 255.0
                let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
                let factor = max(0, min(1, (0.76 - luminance) / 0.26))
                outAlpha = (factor * alpha).rounded()
            }
            let byte = UInt8(max(0, min(255, Int(outAlpha))))
            if byte > 8 { hasVisiblePixel = true }
            outPixels[offset] = byte
            outPixels[offset + 1] = byte
            outPixels[offset + 2] = byte
            outPixels[offset + 3] = byte
        }
        guard hasVisiblePixel else { return nil }

        return outPixels.withUnsafeMutableBytes { raw -> UIImage? in
            guard let base = raw.baseAddress,
                  let context = CGContext(data: base, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                          space: colorSpace, bitmapInfo: bitmapInfo),
                  let image = context.makeImage() else { return nil }
            return UIImage(cgImage: image, scale: 1, orientation: .up).withRenderingMode(.alwaysTemplate)
        }
    }

    /// 原子写自定义剪影 PNG：临时文件写入后替换/移动，记录纯文件名到 UserDefaults。
    static func writeCustomImage(_ image: UIImage,
                                 defaults: UserDefaults = .standard,
                                 fileManager: FileManager = .default) throws {
        guard let data = image.pngData() else { throw HMRunningGlyphImageError.encodingFailed }
        let directory = try customDirectory(create: true, fileManager: fileManager)
        let url = directory.appendingPathComponent(defaultCustomFileName, isDirectory: false)
        let temp = directory.appendingPathComponent(".\(defaultCustomFileName).tmp-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: temp) }
        try data.write(to: temp, options: .atomic)
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.replaceItemAt(url, withItemAt: temp, backupItemName: nil, options: [])
        } else {
            try fileManager.moveItem(at: temp, to: url)
        }
        defaults.set(defaultCustomFileName, forKey: customFileDefaultsKey)
    }

    /// 删除自定义文件（含默认名兜底）并移除文件名键；不回改 choice 键（由调用方设置新 choice）。
    static func removeCustomImage(defaults: UserDefaults = .standard, fileManager: FileManager = .default) {
        let names = [customFileName(defaults: defaults), defaultCustomFileName]
        for name in names {
            if let url = customFileURL(fileName: name) {
                try? fileManager.removeItem(at: url)
            }
        }
        defaults.removeObject(forKey: customFileDefaultsKey)
    }
}
