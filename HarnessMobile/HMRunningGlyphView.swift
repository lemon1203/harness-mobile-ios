import SwiftUI
import UIKit

/// 运行中图案统一渲染：官方鱼尾（轻微浮动摆动） / 内置 SF Symbol / 自定义单色剪影。
/// 所有分支统一使用 `.renderingMode(.template)`（SF Symbol 另加 monochrome）与同一 `tint` 着色。
struct HMRunningGlyphView: View {
    let choice: HMRunningGlyphChoice
    var customImage: UIImage? = nil
    var tint: Color = HMColor.textSecondary
    var size: CGFloat = 16

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var whaleFloating = false

    private var effectiveChoice: HMRunningGlyphChoice {
        switch choice {
        case .whale:
            return .whale
        case .symbol(let name):
            return UIImage(systemName: name) != nil ? .symbol(name) : .whale
        case .custom:
            return customImage != nil ? .custom : .whale
        }
    }

    var body: some View {
        glyphContent
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var glyphContent: some View {
        switch effectiveChoice {
        case .whale:
            whaleGlyph
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: size * 0.86, weight: .medium))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(tint)
                .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
        case .custom:
            customGlyph
        }
    }

    private var whaleGlyph: some View {
        Image("OfficialRunningWhale")
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .foregroundStyle(tint)
            .offset(y: reduceMotion ? 0 : (whaleFloating ? 1.2 : -1.2))
            .rotationEffect(.degrees(reduceMotion ? 0 : (whaleFloating ? 3 : -3)))
            .onAppear { updateWhaleMotion() }
            .onDisappear { whaleFloating = false }
            .onChange(of: reduceMotion) { _, _ in updateWhaleMotion() }
    }

    private func updateWhaleMotion() {
        if reduceMotion {
            withAnimation(.easeOut(duration: 0.15)) { whaleFloating = false }
        } else if !whaleFloating {
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                whaleFloating = true
            }
        }
    }

    private var customGlyph: some View {
        Group {
            if let customImage {
                Image(uiImage: customImage)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(tint)
            } else {
                whaleGlyph
            }
        }
    }
}
