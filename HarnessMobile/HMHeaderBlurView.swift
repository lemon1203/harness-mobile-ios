import SwiftUI
import UIKit

/// 私有 Core Animation `variableBlur` 滤镜探测与实例化（对齐 OpenCode `PrivateAPI.instantiateVariableBlurFilter`）。
/// 拼接类名/selector，避免把私有 API 字面量直接写进二进制；不可用时返回 nil，调用方回退 canvas 渐变。
internal enum HMHeaderBlurPrivateAPI {
    private static let supported: Bool = instantiateVariableBlurFilter() != nil

    static var isAvailable: Bool { supported }

    static func makeVariableBlurFilter() -> NSObject? {
        guard supported else { return nil }
        return instantiateVariableBlurFilter()
    }

    private static func instantiateVariableBlurFilter() -> NSObject? {
        guard let filterType = NSClassFromString(["CA", "Filter"].joined()) as? NSObject.Type else { return nil }
        let selector = NSSelectorFromString(["filter", "With", "Type:"].joined())
        guard filterType.responds(to: selector) else { return nil }
        return filterType.perform(selector, with: "variableBlur")?.takeUnretainedValue() as? NSObject
    }
}

/// 顶部渐进模糊 UIView：`UIVisualEffectView + CAFilter(type: "variableBlur") + 1px 灰度 ramp mask`。
/// `strengths` 自上而下，1 = 全强度模糊、0 = 不模糊；与 OpenCode `SessionHeaderBackdrop.VariableBlurView` 同构。
/// 每次参数变化都挂新的 filter 对象（原地改 KVC 会被 Core Animation 忽略），并隐藏 effect 自带 tint，
/// 避免深色下 material 把黑色 canvas 抬成灰带。
internal final class HMVariableBlurView: UIVisualEffectView {
    private static let radiusStep: CGFloat = 0.5
    private static let colorSpace = CGColorSpaceCreateDeviceRGB()

    /// 本 App 在所有 OS 版本都用此 view 画顶部/底部渐进模糊（OpenCode 仅在 iOS<27 用它，iOS27 走系统边缘）。
    /// effect 的 tint/vibrancy 在主题/对比度变化时会以硬边灰板形式回来，因此一律 outright 隐藏并在这些 trait 上重隐藏，
    /// 不依赖「只置 alpha=0」——iOS26/27 都可能出现 tint 灰带。
    private static let reassertsHiddenTint: Bool = true

    static let isAvailable: Bool = HMHeaderBlurPrivateAPI.isAvailable

    private(set) var appliedFilter: NSObject?
    private var radius: CGFloat = 0
    private var strengths: [Double] = []
    private var maskImage: CGImage?

    init() {
        super.init(effect: UIBlurEffect(style: .regular))
        isUserInteractionEnabled = false
        backgroundColor = .clear
        hideTint()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
            (view: HMVariableBlurView, _) in
            view.applyFilter()
            view.hideTint()
            view.setNeedsLayout()
        }
        // 没有 filter 时 effect view 会画成整块全强度模糊：直接隐藏。
        guard Self.isAvailable, subviews.first != nil else {
            isHidden = true
            return
        }
        applyFilter()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        hideTint()
        // 按屏幕 scale 采样 mask，否则模糊边缘会像素化。
        if window != nil {
            subviews.first?.layer.setValue(traitCollection.displayScale, forKey: "scale")
        }
        restoreFilterIfReplaced()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        hideTint()
        restoreFilterIfReplaced()
    }

    /// 只保留 backdrop 模糊，隐藏 effect 的 tint/vibrancy 子视图（否则出现硬边灰带）。
    private func hideTint() {
        for view in subviews.dropFirst() where view !== contentView {
            if view.alpha != 0 { view.alpha = 0 }
            if Self.reassertsHiddenTint, !view.isHidden { view.isHidden = true }
        }
    }

    private func disableFilterFallback() {
        appliedFilter = nil
        subviews.first?.layer.filters = nil
        isHidden = true
    }

    /// UIVisualEffectView 可能在 trait 变化时把自己默认的 filters 放回去。
    private func restoreFilterIfReplaced() {
        guard Self.isAvailable, let backdrop = subviews.first?.layer else {
            disableFilterFallback()
            return
        }
        let current = backdrop.filters?.first as? NSObject
        if current == nil || current !== appliedFilter { applyFilter() }
    }

    /// 赋新 filter 数组；KVC 参数必须在赋给 layer 前设置。
    private func applyFilter() {
        hideTint()
        guard Self.isAvailable, let backdrop = subviews.first?.layer, let filter = Self.makeFilter() else {
            disableFilterFallback()
            return
        }
        filter.setValue(radius, forKey: "inputRadius")
        filter.setValue(true, forKey: "inputNormalizeEdges")
        if let maskImage = maskImage { filter.setValue(maskImage, forKey: "inputMaskImage") }
        appliedFilter = filter
        backdrop.filters = [filter]
    }

    func update(radius requested: CGFloat, strengths: [Double]) {
        guard Self.isAvailable else {
            disableFilterFallback()
            return
        }
        let radius = Self.drawnRadius(requested)
        var changed = radius != self.radius
        if strengths != self.strengths {
            self.strengths = strengths
            maskImage = Self.maskImage(strengths)
            changed = true
        }
        self.radius = radius
        if changed { applyFilter() } else { restoreFilterIfReplaced() }
        isHidden = radius <= 0 || maskImage == nil || appliedFilter == nil
    }

    private static func drawnRadius(_ radius: CGFloat) -> CGFloat {
        guard radius > 0 else { return 0 }
        return (radius / radiusStep).rounded() * radiusStep
    }

    private static func makeFilter() -> NSObject? {
        HMHeaderBlurPrivateAPI.makeVariableBlurFilter()
    }

    /// 1px 宽、strengths.count 高的灰度 ramp：r=g=b=0，alpha=strength，自上而下。
    private static func maskImage(_ strengths: [Double]) -> CGImage? {
        guard !strengths.isEmpty else { return nil }
        let count = strengths.count
        var pixels = [UInt8](repeating: 0, count: count * 4)
        for index in 0..<count {
            pixels[index * 4 + 3] = UInt8((min(max(strengths[index], 0), 1) * 255).rounded())
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: 1, height: count, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }
}

/// SwiftUI 桥接：`safeTop` 为安全区顶部的 point 值，view 高度应为 `safeTop + max(fadeStart, fadeEnd)`，
/// 并由调用方 `.offset(y: -safeTop)` 对齐到屏幕顶端；strengths 按「距 safeTop 的距离」采样。
internal struct HMHeaderProgressiveBlurView: UIViewRepresentable {
    let safeTop: CGFloat
    let fadeStart: CGFloat
    let fadeEnd: CGFloat
    let radius: CGFloat

    func makeUIView(context: Context) -> HMVariableBlurView { HMVariableBlurView() }

    func updateUIView(_ uiView: HMVariableBlurView, context: Context) {
        let end = max(fadeStart, fadeEnd)
        let height = safeTop + end
        let mask: [Double]
        if height > 0 {
            mask = (0...32).map { index in
                Self.strength(at: height * CGFloat(index) / 32 - safeTop, fadeStart: fadeStart, fadeEnd: end)
            }
        } else {
            mask = []
        }
        uiView.update(radius: radius, strengths: mask)
    }

    /// 1 到 fadeStart，smoothstep 到 fadeEnd（与 OpenCode `Appearance.strength` 一致）。
    static func strength(at y: CGFloat, fadeStart: CGFloat, fadeEnd: CGFloat) -> Double {
        guard y > fadeStart else { return 1 }
        guard fadeEnd > fadeStart, y < fadeEnd else { return 0 }
        let t = Double((y - fadeStart) / (fadeEnd - fadeStart))
        return 1 - t * t * (3 - 2 * t)
    }
}

/// 底部 composer 列的渐进模糊桥（对齐 OpenCode 浮动 composer 下方的柔和边缘）：
/// mask 自上而下 0→1（smoothstep），顶缘渐隐、底部全强度，让滚到输入栏下方的文本被柔和模糊而非黑底遮挡。
/// 1px 灰度 ramp 按归一化比例采样，拉伸到任意高度都成立，因此 composer 列高度变化（提示条/多行/键盘）
/// 无需重新采样或重算 SwiftUI——CAFilter 把 mask 拉伸到 layer bounds。
internal struct HMComposerProgressiveBlurView: UIViewRepresentable {
    let radius: CGFloat

    func makeUIView(context: Context) -> HMVariableBlurView { HMVariableBlurView() }

    func updateUIView(_ uiView: HMVariableBlurView, context: Context) {
        let strengths = (0...32).map { index -> Double in
            let u = Double(index) / 32
            let s = min(max((u - 1.0 / 6.0) / (5.0 / 6.0), 0), 1)
            return s * s * (3 - 2 * s)
        }
        // 顶部 1/6 保持 0 强度（不模糊），之后按位置 smoothstep 到全强度；避免整列文本被一律糊掉。
        uiView.update(radius: radius, strengths: strengths)
    }
}
