import Foundation
import Combine
import SwiftUI
import UIKit

// MARK: - 本机偏好设置（纯前端、UserDefaults 持久化）
//
// 外观、会话字号、工作步骤展示与用量详细度保存在本机，不写入 DSH 设置、不上传。
// 默认值保持与 build 19 一致的观感；唯一影响引擎设置的“新会话默认权限”由 ConversationStore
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
        case .auto: return "自动开合"
        case .expanded: return "始终展开"
        }
    }

    var detail: String {
        switch self {
        case .collapsed: return "过程块默认收起，轻点标题行展开或收起"
        case .auto: return "运行中自动展开，结束后自动收起（运行中最多先显示最近 6 步）；仍可轻点标题行手动覆盖"
        case .expanded: return "默认展开思考过程与工具步骤，轻点可收起"
        }
    }
}

/// 会话显示设置的作用范围：统一（本机/远程共用）或分开（各存一套）。
enum ActivityDisplayScope: String, CaseIterable, Identifiable, Hashable {
    case unified
    case separate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .unified: return "统一设置"
        case .separate: return "本机、远程分开"
        }
    }

    var detail: String {
        switch self {
        case .unified: return "本机手机与远程电脑共用同一套工作步骤、展开方式与用量显示口径。"
        case .separate: return "本机手机与远程电脑各存一套工作步骤、展开方式与用量显示口径，只影响对应端，互不影响。"
        }
    }
}

/// 会话显示设置的消费端：本机手机 / 远程电脑。
enum ActivityDisplayBackend: String, CaseIterable, Identifiable, Hashable {
    case local
    case remote

    var id: String { rawValue }

    var title: String {
        switch self {
        case .local: return "本机手机"
        case .remote: return "远程电脑"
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
        case .concise: return "底部统计只显示速度、缓存命中与上下文占用；每轮只显示完成时间"
        case .detailed: return "显示轮次、步数、速度、总 token、缓存命中与上下文占用，以及每轮 token 用量与时间"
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
    static let activityDisplayScopeKey = "harness-mobile.settings.activity-display-scope.v1"
    static let localActivityVisibilityKey = "harness-mobile.settings.activity-local-visibility.v1"
    static let localActivityExpansionKey = "harness-mobile.settings.activity-local-expansion.v1"
    static let remoteActivityVisibilityKey = "harness-mobile.settings.activity-remote-visibility.v1"
    static let remoteActivityExpansionKey = "harness-mobile.settings.activity-remote-expansion.v1"
    static let usageDetailKey = "harness-mobile.settings.usage-detail.v1"
    static let localUsageDetailKey = "harness-mobile.settings.usage-detail-local.v1"
    static let remoteUsageDetailKey = "harness-mobile.settings.usage-detail-remote.v1"
    static let imageQualityKey = "harness-mobile.settings.image-quality.v1"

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

    /// 作用范围：默认统一；切换只写 scope key，不清除已保存的本机/远程独立配置。
    @Published var activityDisplayScope: ActivityDisplayScope {
        didSet { defaults.set(activityDisplayScope.rawValue, forKey: Self.activityDisplayScopeKey) }
    }

    /// 分开设置的本机/远程覆盖值：nil = 首次或键缺失，继承当前统一配置（且不写回独立 key）。
    @Published private var localActivityVisibilityOverride: ActivityVisibility? {
        didSet { persistOptional(localActivityVisibilityOverride?.rawValue, key: Self.localActivityVisibilityKey) }
    }

    @Published private var localActivityExpansionOverride: ActivityExpansion? {
        didSet { persistOptional(localActivityExpansionOverride?.rawValue, key: Self.localActivityExpansionKey) }
    }

    @Published private var remoteActivityVisibilityOverride: ActivityVisibility? {
        didSet { persistOptional(remoteActivityVisibilityOverride?.rawValue, key: Self.remoteActivityVisibilityKey) }
    }

    @Published private var remoteActivityExpansionOverride: ActivityExpansion? {
        didSet { persistOptional(remoteActivityExpansionOverride?.rawValue, key: Self.remoteActivityExpansionKey) }
    }

    @Published var usageDetail: UsageDetail {
        didSet { defaults.set(usageDetail.rawValue, forKey: Self.usageDetailKey) }
    }

    /// 分开设置时本机/远程的用量显示覆盖值：nil 继承当前统一 usageDetail，不写回独立 key。
    @Published private var localUsageDetailOverride: UsageDetail? {
        didSet { persistOptional(localUsageDetailOverride?.rawValue, key: Self.localUsageDetailKey) }
    }

    @Published private var remoteUsageDetailOverride: UsageDetail? {
        didSet { persistOptional(remoteUsageDetailOverride?.rawValue, key: Self.remoteUsageDetailKey) }
    }

    @Published var imageSendQuality: ImageSendQuality {
        didSet { defaults.set(imageSendQuality.rawValue, forKey: Self.imageQualityKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.appearance = AppAppearance(rawValue: defaults.string(forKey: Self.appearanceKey) ?? "") ?? .system
        self.chatTextSize = ChatTextSize(rawValue: defaults.string(forKey: Self.chatTextSizeKey) ?? "") ?? .standard
        self.activityVisibility = ActivityVisibility(rawValue: defaults.string(forKey: Self.activityVisibilityKey) ?? "") ?? .full
        self.activityExpansion = ActivityExpansion(rawValue: defaults.string(forKey: Self.activityExpansionKey) ?? "") ?? .collapsed
        self.activityDisplayScope = ActivityDisplayScope(rawValue: defaults.string(forKey: Self.activityDisplayScopeKey) ?? "") ?? .unified
        self.localActivityVisibilityOverride = defaults.string(forKey: Self.localActivityVisibilityKey).flatMap { ActivityVisibility(rawValue: $0) }
        self.localActivityExpansionOverride = defaults.string(forKey: Self.localActivityExpansionKey).flatMap { ActivityExpansion(rawValue: $0) }
        self.remoteActivityVisibilityOverride = defaults.string(forKey: Self.remoteActivityVisibilityKey).flatMap { ActivityVisibility(rawValue: $0) }
        self.remoteActivityExpansionOverride = defaults.string(forKey: Self.remoteActivityExpansionKey).flatMap { ActivityExpansion(rawValue: $0) }
        self.usageDetail = UsageDetail(rawValue: defaults.string(forKey: Self.usageDetailKey) ?? "") ?? .detailed
        self.localUsageDetailOverride = defaults.string(forKey: Self.localUsageDetailKey).flatMap { UsageDetail(rawValue: $0) }
        self.remoteUsageDetailOverride = defaults.string(forKey: Self.remoteUsageDetailKey).flatMap { UsageDetail(rawValue: $0) }
        self.imageSendQuality = ImageSendQuality(rawValue: defaults.string(forKey: Self.imageQualityKey) ?? "") ?? .high
    }

    private func persistOptional(_ rawValue: String?, key: String) {
        if let rawValue {
            defaults.set(rawValue, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    /// 应用到根视图的 `preferredColorScheme`；nil 表示跟随系统。
    var preferredColorScheme: ColorScheme? { appearance.colorScheme }

    /// 会话正文字号缩放系数（标准 = 1.0）。
    var chatFontScale: CGFloat { chatTextSize.scale }

    /// 统一配置：是否渲染工作过程块（旧消费方/统一模式）。
    var showsActivityBlock: Bool { activityVisibility != .hidden }

    /// 统一配置：是否允许展开/收起过程详情（仅“完整”模式）。
    var allowsActivityExpansion: Bool { activityVisibility == .full }

    // MARK: - 按本机/远程读取的有效配置（Phase B 起聊天渲染按 backend 取用）

    /// 统一范围下两端都用统一配置；分开范围下优先各自已保存值，缺失（nil）继承当前统一配置。
    func activityVisibility(for backend: ActivityDisplayBackend) -> ActivityVisibility {
        guard activityDisplayScope == .separate else { return activityVisibility }
        switch backend {
        case .local: return localActivityVisibilityOverride ?? activityVisibility
        case .remote: return remoteActivityVisibilityOverride ?? activityVisibility
        }
    }

    func activityExpansion(for backend: ActivityDisplayBackend) -> ActivityExpansion {
        guard activityDisplayScope == .separate else { return activityExpansion }
        switch backend {
        case .local: return localActivityExpansionOverride ?? activityExpansion
        case .remote: return remoteActivityExpansionOverride ?? activityExpansion
        }
    }

    func showsActivityBlock(for backend: ActivityDisplayBackend) -> Bool {
        activityVisibility(for: backend) != .hidden
    }

    func allowsActivityExpansion(for backend: ActivityDisplayBackend) -> Bool {
        activityVisibility(for: backend) == .full
    }

    /// 分开设置时只写对应端的覆盖值；统一配置与另一端不受影响。
    func setActivityVisibility(_ value: ActivityVisibility, for backend: ActivityDisplayBackend) {
        switch backend {
        case .local: localActivityVisibilityOverride = value
        case .remote: remoteActivityVisibilityOverride = value
        }
    }

    func setActivityExpansion(_ value: ActivityExpansion, for backend: ActivityDisplayBackend) {
        switch backend {
        case .local: localActivityExpansionOverride = value
        case .remote: remoteActivityExpansionOverride = value
        }
    }

    /// 用量显示口径与过程显示共用同一作用域：统一时两端都用 usageDetail；
    /// 分开时各读自己的覆盖值，缺失则继承当前统一值。
    func usageDetail(for backend: ActivityDisplayBackend) -> UsageDetail {
        guard activityDisplayScope == .separate else { return usageDetail }
        switch backend {
        case .local: return localUsageDetailOverride ?? usageDetail
        case .remote: return remoteUsageDetailOverride ?? usageDetail
        }
    }

    /// 分开设置时只写对应端的用量口径覆盖值，统一配置与另一端不受影响。
    func setUsageDetail(_ value: UsageDetail, for backend: ActivityDisplayBackend) {
        switch backend {
        case .local: localUsageDetailOverride = value
        case .remote: remoteUsageDetailOverride = value
        }
    }
}
