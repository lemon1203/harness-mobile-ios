import SwiftUI

/// 会话页主体排版令牌：对齐 OpenCode iOS TranscriptTunables / TranscriptMetrics。
/// 字号与行距 helper 统一乘 settings.chatFontScale，保留动态字号能力。
enum HMChatMetrics {
    // Typography
    static let bodySize: CGFloat = 17
    static let bodyLeading: CGFloat = 4.5
    static let bodyTone: Double = 0.92
    static let h1Size: CGFloat = 22
    static let h2Size: CGFloat = 20
    static let h3Size: CGFloat = 18
    static let paragraphGap: CGFloat = 16

    // Column & user bubble
    static let contentGutter: CGFloat = 16
    static let readableWidth: CGFloat = HMMetrics.readableWidth
    static let bubbleCornerRadius: CGFloat = 18
    static let bubbleTail: CGFloat = 6
    static let bubbleHorizontal: CGFloat = 14
    static let bubbleVertical: CGFloat = 10
    static let bubbleLineSpacing: CGFloat = 2
    static let bubbleMaxWidthFraction: CGFloat = 0.78

    // Surfaces & code
    static let cardCornerRadius: CGFloat = 14
    static let controlCornerRadius: CGFloat = 10
    static let codeSize: CGFloat = 15
    static let codeLeading: CGFloat = 3
    static let codePadding: CGFloat = 12

    // Vertical rhythm
    static let compact: CGFloat = 4
    static let clustered: CGFloat = 8
    static let standard: CGFloat = 12
    static let flowGap: CGFloat = 16
    static let turnGap: CGFloat = 20

    static func scaled(_ base: CGFloat, by scale: CGFloat) -> CGFloat {
        base * scale
    }

    static func bodyFont(scale: CGFloat) -> Font {
        .system(size: scaled(bodySize, by: scale))
    }

    static func bodyLineSpacing(scale: CGFloat) -> CGFloat {
        scaled(bodyLeading, by: scale)
    }

    static func codeFont(scale: CGFloat) -> Font {
        .system(size: scaled(codeSize, by: scale), design: .monospaced)
    }

    static func codeLineSpacing(scale: CGFloat) -> CGFloat {
        scaled(codeLeading, by: scale)
    }
}
