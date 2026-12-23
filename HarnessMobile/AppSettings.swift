import Foundation
import Combine
import SwiftUI
import UIKit

// MARK: - 本机偏好设置（纯前端、UserDefaults 持久化）
//
// 外观、会话字号、工作步骤展示与用量详细度保存在本机，不写入 DSH 设置、不上传。
// 默认值保持与 build 19 一致的观感；唯一影响引擎设置的“新会话默认权限”由 ChatStore
// 走官方 settings/update（permission.defaultPreset）持久化，不在此类中。

enum AppAppearance: String, CaseIterable, Identifiable, Hashable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.stars.fill"
        }
    }

    var detail: String {
        switch self {
        case .system: return "自动跟随系统的浅色 / 深色外观"
        case .light: return "始终使用浅色外观"
        case .dark: return "始终使用深色外观"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// 同步到承载窗口的 UIKit 外观，确保动态 UIColor（HMColor）与已弹出的 sheet 立即跟随。
    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum ChatTextSize: String, CaseIterable, Identifiable, Hashable {
    case small
    case standard
    case large
    case extraLarge

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: return "小"
        case .standard: return "标准"
        case .large: return "大"
        case .extraLarge: return "特大"
        }
    }

    var scale: CGFloat {
        switch self {
        case .small: return 0.92
        case .standard: return 1.0
        case .large: return 1.1
        case .extraLarge: return 1.22
        }
    }
}

enum ActivityVisibility: String, CaseIterable, Identifiable, Hashable {
    case full
    case compact
    case hidden

    var id: String { rawValue }

    var title: String {
        switch self {
        case .full: return "完整"
        case .compact: return "简洁"
        case .hidden: return "隐藏"
        }
    }

    var detail: String {
        switch self {
        case .full: return "显示过程块，可展开查看思考过程与工具步骤"
        case .compact: return "只保留一行运行 / 完成状态摘要，不展开详情"
        case .hidden: return "不显示过程块，只显示最终回复（用时与用量仍保留）"
        }
    }
}

enum ActivityExpansion: String, CaseIterable, Identifiable, Hashable {
    case collapsed
    case auto
    case expanded

    var id: String { rawValue }

    var title: String {
        switch self {
        case .collapsed: return "默认折叠"
        case .auto: return "自动收起"
        case .expanded: return "始终展开"
        }
    }

    var detail: String {
        switch self {
        case .collapsed: return "过程块默认收起，轻点标题行展开或收起"
        case .auto: return "生成中自动展开，完成后自动收起；仍可轻点手动覆盖"
        case .expanded: return "默认展开思考过程与工具步骤，轻点可收起"
        }
    }
}

enum UsageDetail: String, CaseIterable, Identifiable, Hashable {
    case concise
    case detailed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .concise: return "简洁"
        case .detailed: return "详细"
        }
    }

    var detail: String {
        switch self {
        case .concise: return "底部统计只显示轮次、步数与总 token；每轮只显示完成时间"
        case .detailed: return "显示 tok/s、缓存命中、上下文占用，以及每轮 token 用量与时间"
        }
    }
}

/// 发送图片前的本地预处理档位（都留在官方单图预算内：≤2000px、≤720KiB；不提供“原图直传”）。
enum ImageSendQuality: String, CaseIterable, Identifiable, Hashable {
    case standard
    case high

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return "标准"
        case .high: return "高质量"
        }
    }

    var menuTitle: String {
        switch self {
        case .standard: return "标准 · 省流量（≤1600px / 420KB）"
        case .high: return "高质量 · 更清晰（≤2000px / 720KB）"
        }
    }

    var detail: String {
        switch self {
        case .standard: return "最长边 1600px、单图约 ≤420KB，适合聊天记录与快速传输"
        case .high: return "最长边 2000px、单图约 ≤720KB，保留更多细节（默认，与之前行为一致）"
        }
    }

    var maxPixelSize: Int {
        switch self {
        case .standard: return 1600
        case .high: return 2000
        }
    }

    var targetByteCount: Int {
        switch self {
        case .standard: return 420 * 1024
        case .high: return 720 * 1024
        }
    }

    var compressionQualities: [CGFloat] {
        switch self {
        case .standard: return [0.76, 0.68, 0.60, 0.52, 0.44, 0.36]
        case .high: return [0.82, 0.72, 0.62, 0.52, 0.42]
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    static let appearanceKey = "harness-mobile.settings.appearance.v1"
    static let chatTextSizeKey = "harness-mobile.settings.chat-text-size.v1"
    static let activityVisibilityKey = "harness-mobile.settings.activity-visibility.v1"
    static let activityExpansionKey = "harness-mobile.settings.activity-expansion.v1"
    static let usageDetailKey = "harness-mobile.settings.usage-detail.v1"
    static let imageQualityKey = "harness-mobile.settings.image-quality.v1"
    static let glassMaterialKey = "harness-mobile.settings.glass-material.v1"

    private let defaults: UserDefaults

    @Published var appearance: AppAppearance {
        didSet { defaults.set(appearance.rawValue, forKey: Self.appearanceKey) }
    }

    @Published var chatTextSize: ChatTextSize {
        didSet { defaults.set(chatTextSize.rawValue, forKey: Self.chatTextSizeKey) }
    }

    @Published var activityVisibility: ActivityVisibility {
        didSet { defaults.set(activityVisibility.rawValue, forKey: Self.activityVisibilityKey) }
    }

    @Published var activityExpansion: ActivityExpansion {
        didSet { defaults.set(activityExpansion.rawValue, forKey: Self.activityExpansionKey) }
    }

    @Published var usageDetail: UsageDetail {
        didSet { defaults.set(usageDetail.rawValue, forKey: Self.usageDetailKey) }
    }

    @Published var imageSendQuality: ImageSendQuality {
        didSet { defaults.set(imageSendQuality.rawValue, forKey: Self.imageQualityKey) }
    }

    /// 「液态玻璃 Tab」开关（默认开启，持久化键沿用兼容旧偏好）：只控制底部 Tab 使用系统原生液态玻璃或固定实底；
    /// 非 Tab 的界面统一实底卡片；系统降低透明度/增强对比度时 Tab 也自动回退实底。
    @Published var glassMaterialEnabled: Bool {
        didSet { defaults.set(glassMaterialEnabled, forKey: Self.glassMaterialKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.appearance = AppAppearance(rawValue: defaults.string(forKey: Self.appearanceKey) ?? "") ?? .system
        self.chatTextSize = ChatTextSize(rawValue: defaults.string(forKey: Self.chatTextSizeKey) ?? "") ?? .standard
        self.activityVisibility = ActivityVisibility(rawValue: defaults.string(forKey: Self.activityVisibilityKey) ?? "") ?? .full
        self.activityExpansion = ActivityExpansion(rawValue: defaults.string(forKey: Self.activityExpansionKey) ?? "") ?? .collapsed
        self.usageDetail = UsageDetail(rawValue: defaults.string(forKey: Self.usageDetailKey) ?? "") ?? .detailed
        self.imageSendQuality = ImageSendQuality(rawValue: defaults.string(forKey: Self.imageQualityKey) ?? "") ?? .high
        if defaults.object(forKey: Self.glassMaterialKey) == nil {
            self.glassMaterialEnabled = true
        } else {
            self.glassMaterialEnabled = defaults.bool(forKey: Self.glassMaterialKey)
        }
    }

    /// 应用到根视图的 `preferredColorScheme`；nil 表示跟随系统。
    var preferredColorScheme: ColorScheme? { appearance.colorScheme }

    /// 会话正文字号缩放系数（标准 = 1.0）。
    var chatFontScale: CGFloat { chatTextSize.scale }

    /// 是否渲染工作过程块（ActivityBlock）。
    var showsActivityBlock: Bool { activityVisibility != .hidden }

    /// 是否允许展开/收起过程详情（仅“完整”模式）。
    var allowsActivityExpansion: Bool { activityVisibility == .full }
}
