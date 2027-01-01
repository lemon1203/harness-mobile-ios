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
        case .unified: return "本机手机与远程电脑共用同一套工作过程显示/四档步骤展示、折叠后回复与用量显示口径。"
        case .separate: return "本机手机与远程电脑各存一套工作过程显示/四档步骤展示、折叠后回复与用量显示口径，只影响对应端，互不影响。"
        }
    }
}

/// 发送行为设置的作用范围：统一（远程默认跟随本机 DSH 引擎的 busyEnter）或分开（本机引擎值 + 远程 App 偏好各一套）。
enum SendingBehaviorScope: String, CaseIterable, Identifiable, Hashable {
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
        case .unified:
            return "本机与远程共用同一套生成中发送方式：远程默认跟随本机 DSH 引擎的繁忙发送设置。"
        case .separate:
            return "本机沿用 DSH 引擎设置，远程单独保存一套；远程偏好只保存在本机 App，随每次远程发送下发，不改电脑端 DSH 设置。"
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

/// 对话中网页链接的默认打开位置（对齐官方 Chat `linkOpening`：sidebar / new-tab；默认应用内侧边栏）。
enum LinkOpenMode: String, CaseIterable, Identifiable, Hashable {
    case inAppSidebar
    case defaultBrowser

    var id: String { rawValue }

    var title: String {
        switch self {
        case .inAppSidebar: return "应用内侧边栏"
        case .defaultBrowser: return "默认浏览器"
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
    static let showWorkProcessKey = "harness-mobile.settings.show-work-process.v1"
    static let workStepsModeKey = "harness-mobile.settings.work-steps-mode.v1"
    static let localShowWorkProcessKey = "harness-mobile.settings.show-work-process-local.v1"
    static let remoteShowWorkProcessKey = "harness-mobile.settings.show-work-process-remote.v1"
    static let localWorkStepsModeKey = "harness-mobile.settings.work-steps-mode-local.v1"
    static let remoteWorkStepsModeKey = "harness-mobile.settings.work-steps-mode-remote.v1"
    static let foldedRepliesKey = "harness-mobile.settings.folded-replies.v1"
    static let localFoldedRepliesKey = "harness-mobile.settings.folded-replies-local.v1"
    static let remoteFoldedRepliesKey = "harness-mobile.settings.folded-replies-remote.v1"
    static let collapseTimingKey = "harness-mobile.settings.collapse-timing.v1"
    static let localCollapseTimingKey = "harness-mobile.settings.collapse-timing-local.v1"
    static let remoteCollapseTimingKey = "harness-mobile.settings.collapse-timing-remote.v1"
    static let linkOpenModeKey = "harness-mobile.settings.link-open-mode.v1"
    /// 打字机速度（build 135）：全局（本机 / 远程共用）；key 字面量统一定义在 `TypewriterSpeed.defaultsKey`。
    static let typewriterSpeedKey = TypewriterSpeed.defaultsKey
    static let sendingBehaviorScopeKey = "harness-mobile.settings.sending-behavior-scope.v1"
    static let remoteBusyEnterModeKey = "harness-mobile.settings.remote-busy-enter.v1"
    static let separateRemoteBusyEnterModeKey = "harness-mobile.settings.remote-busy-enter-separate.v1"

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

    /// 运行中图案选择（持久化 "whale" / "symbol:<name>" / "custom"）；非法或资源缺失时内存回退 .whale，不改写原 UserDefaults。
    @Published var runningGlyph: HMRunningGlyphChoice {
        didSet {
            defaults.set(runningGlyph.rawValue, forKey: HMRunningGlyphImage.defaultsKey)
            syncRunningGlyphImage()
        }
    }

    /// 预加载的自定义单色剪影（仅 runningGlyph == .custom 时非空）；视图直接读取，不在 body 内做磁盘解码。
    @Published private(set) var runningGlyphImage: UIImage?

    /// 官方四档工作步骤展示 + 独立“显示工作过程”开关（承接旧 hidden）；统一配置基准值。
    @Published var showWorkProcess: Bool {
        didSet { defaults.set(showWorkProcess, forKey: Self.showWorkProcessKey) }
    }

    @Published var workStepsMode: OfficialWorkStepsMode {
        didSet { defaults.set(workStepsMode.rawValue, forKey: Self.workStepsModeKey) }
    }

    @Published private var localShowWorkProcessOverride: Bool? {
        didSet {
            if let value = localShowWorkProcessOverride { defaults.set(value, forKey: Self.localShowWorkProcessKey) }
            else { defaults.removeObject(forKey: Self.localShowWorkProcessKey) }
        }
    }

    @Published private var remoteShowWorkProcessOverride: Bool? {
        didSet {
            if let value = remoteShowWorkProcessOverride { defaults.set(value, forKey: Self.remoteShowWorkProcessKey) }
            else { defaults.removeObject(forKey: Self.remoteShowWorkProcessKey) }
        }
    }

    @Published private var localWorkStepsModeOverride: OfficialWorkStepsMode? {
        didSet { persistOptional(localWorkStepsModeOverride?.rawValue, key: Self.localWorkStepsModeKey) }
    }

    @Published private var remoteWorkStepsModeOverride: OfficialWorkStepsMode? {
        didSet { persistOptional(remoteWorkStepsModeOverride?.rawValue, key: Self.remoteWorkStepsModeKey) }
    }

    /// 手机默认仅保留最终回答；可切回官方默认“全部回复”。
    @Published var foldedReplies: OfficialFoldedReplies {
        didSet { defaults.set(foldedReplies.rawValue, forKey: Self.foldedRepliesKey) }
    }

    @Published private var localFoldedRepliesOverride: OfficialFoldedReplies? {
        didSet { persistOptional(localFoldedRepliesOverride?.rawValue, key: Self.localFoldedRepliesKey) }
    }

    @Published private var remoteFoldedRepliesOverride: OfficialFoldedReplies? {
        didSet { persistOptional(remoteFoldedRepliesOverride?.rawValue, key: Self.remoteFoldedRepliesKey) }
    }

    /// 官方默认「回答结束后」自动收起；「下次有新消息时」在 detailed 下延迟收起最新完成轮次。
    @Published var collapseTiming: OfficialCollapseTiming {
        didSet { defaults.set(collapseTiming.rawValue, forKey: Self.collapseTimingKey) }
    }

    @Published private var localCollapseTimingOverride: OfficialCollapseTiming? {
        didSet { persistOptional(localCollapseTimingOverride?.rawValue, key: Self.localCollapseTimingKey) }
    }

    @Published private var remoteCollapseTimingOverride: OfficialCollapseTiming? {
        didSet { persistOptional(remoteCollapseTimingOverride?.rawValue, key: Self.remoteCollapseTimingKey) }
    }

    /// 对话中网页链接默认打开方式：默认官方 `sidebar` = 应用内侧边栏（应用内 SFSafariViewController）；可切默认浏览器。
    @Published var linkOpenMode: LinkOpenMode {
        didSet { defaults.set(linkOpenMode.rawValue, forKey: Self.linkOpenModeKey) }
    }

    /// 打字机速度（build 135）：仅影响流式回复的逐字显示；全局设置（本机 / 远程共用，不涉及 DSH 设置）。
    /// 默认标准 = build 134 旧 baseRate 18（行为不变）；直接显示档走 reduceMotion-effective → 立即对齐全文。
    @Published var typewriterSpeed: TypewriterSpeed {
        didSet { defaults.set(typewriterSpeed.rawValue, forKey: Self.typewriterSpeedKey) }
    }

    /// 发送行为作用范围：默认统一；切换只写 scope key，不清除已保存的本机引擎设置或远程偏好。
    @Published var sendingBehaviorScope: SendingBehaviorScope {
        didSet { defaults.set(sendingBehaviorScope.rawValue, forKey: Self.sendingBehaviorScopeKey) }
    }

    /// 远程默认生成中发送方式的有效值（queue / steer）：保存在本机 App，随每次远程忙时发送以 mode 下发。
    /// 统一作用域下由本机引擎 `busyEnterMode` 镜像（ChatView / 发送行为页同步）；分开作用域下由
    /// `separateRemoteBusyEnterMode` 同步而来（仅作有效值与设置首页摘要，不是分开态偏好的存储）。
    @Published var remoteBusyEnterMode: BusyEnterMode {
        didSet { defaults.set(remoteBusyEnterMode.rawValue, forKey: Self.remoteBusyEnterModeKey) }
    }

    /// 分开作用域下远程的独立偏好：只有分开态「远程」组读写；统一态镜像引擎 / 切回统一都只写
    /// `remoteBusyEnterMode`，绝不动这里，因此「统一 → 再切分开」能恢复之前保存的远程偏好。
    @Published var separateRemoteBusyEnterMode: BusyEnterMode {
        didSet { defaults.set(separateRemoteBusyEnterMode.rawValue, forKey: Self.separateRemoteBusyEnterModeKey) }
    }

    /// 远程发送实际使用的默认生成中发送方式（RemoteChatView 监听它）：统一态取引擎镜像值，分开态取独立偏好。
    var effectiveRemoteBusyEnterMode: BusyEnterMode {
        sendingBehaviorScope == .separate ? separateRemoteBusyEnterMode : remoteBusyEnterMode
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.runningGlyph = HMRunningGlyphImage.resolvedChoice(
            rawValue: defaults.string(forKey: HMRunningGlyphImage.defaultsKey),
            defaults: defaults
        )
        self.runningGlyphImage = nil
        self.appearance = AppAppearance(rawValue: defaults.string(forKey: Self.appearanceKey) ?? "") ?? .system
        self.chatTextSize = ChatTextSize(rawValue: defaults.string(forKey: Self.chatTextSizeKey) ?? "") ?? .standard
        let legacyVisibility = ActivityVisibility(rawValue: defaults.string(forKey: Self.activityVisibilityKey) ?? "") ?? .full
        let legacyExpansion = ActivityExpansion(rawValue: defaults.string(forKey: Self.activityExpansionKey) ?? "") ?? .collapsed
        self.activityVisibility = legacyVisibility
        self.activityExpansion = legacyExpansion
        self.activityDisplayScope = ActivityDisplayScope(rawValue: defaults.string(forKey: Self.activityDisplayScopeKey) ?? "") ?? .unified
        let oldLocalVisibility = defaults.string(forKey: Self.localActivityVisibilityKey).flatMap { ActivityVisibility(rawValue: $0) }
        let oldLocalExpansion = defaults.string(forKey: Self.localActivityExpansionKey).flatMap { ActivityExpansion(rawValue: $0) }
        let oldRemoteVisibility = defaults.string(forKey: Self.remoteActivityVisibilityKey).flatMap { ActivityVisibility(rawValue: $0) }
        let oldRemoteExpansion = defaults.string(forKey: Self.remoteActivityExpansionKey).flatMap { ActivityExpansion(rawValue: $0) }
        self.localActivityVisibilityOverride = oldLocalVisibility
        self.localActivityExpansionOverride = oldLocalExpansion
        self.remoteActivityVisibilityOverride = oldRemoteVisibility
        self.remoteActivityExpansionOverride = oldRemoteExpansion
        self.usageDetail = UsageDetail(rawValue: defaults.string(forKey: Self.usageDetailKey) ?? "") ?? .detailed
        self.localUsageDetailOverride = defaults.string(forKey: Self.localUsageDetailKey).flatMap { UsageDetail(rawValue: $0) }
        self.remoteUsageDetailOverride = defaults.string(forKey: Self.remoteUsageDetailKey).flatMap { UsageDetail(rawValue: $0) }
        self.imageSendQuality = ImageSendQuality(rawValue: defaults.string(forKey: Self.imageQualityKey) ?? "") ?? .high

        // 旧三档/展开方式只用于一次性迁移；新键存在后一律以新模型为准。
        // 新装（从未写过旧键）按官方默认 detailed；已有旧键的升级仍按旧三档迁移（不改坏迁移路径）。
        let hasLegacyModeKeys = defaults.object(forKey: Self.activityVisibilityKey) != nil
            || defaults.object(forKey: Self.activityExpansionKey) != nil
        let migratedBase: (show: Bool, mode: OfficialWorkStepsMode) = hasLegacyModeKeys
            ? Self.migrate(visibility: legacyVisibility, expansion: legacyExpansion)
            : (show: true, mode: OfficialWorkStepsMode.detailed)
        let storedShow = defaults.object(forKey: Self.showWorkProcessKey) as? Bool
        let storedMode = defaults.string(forKey: Self.workStepsModeKey).flatMap { OfficialWorkStepsMode(rawValue: $0) }
        self.showWorkProcess = storedShow ?? migratedBase.show
        self.workStepsMode = storedMode ?? migratedBase.mode

        let storedLocalShow = defaults.object(forKey: Self.localShowWorkProcessKey) as? Bool
        let storedLocalMode = defaults.string(forKey: Self.localWorkStepsModeKey).flatMap { OfficialWorkStepsMode(rawValue: $0) }
        if storedLocalShow != nil || storedLocalMode != nil {
            self.localShowWorkProcessOverride = storedLocalShow
            self.localWorkStepsModeOverride = storedLocalMode
        } else if oldLocalVisibility != nil || oldLocalExpansion != nil {
            let migrated = Self.migrate(visibility: oldLocalVisibility ?? legacyVisibility,
                                        expansion: oldLocalExpansion ?? legacyExpansion)
            self.localShowWorkProcessOverride = migrated.show
            self.localWorkStepsModeOverride = migrated.mode
        } else {
            self.localShowWorkProcessOverride = nil
            self.localWorkStepsModeOverride = nil
        }

        let storedRemoteShow = defaults.object(forKey: Self.remoteShowWorkProcessKey) as? Bool
        let storedRemoteMode = defaults.string(forKey: Self.remoteWorkStepsModeKey).flatMap { OfficialWorkStepsMode(rawValue: $0) }
        if storedRemoteShow != nil || storedRemoteMode != nil {
            self.remoteShowWorkProcessOverride = storedRemoteShow
            self.remoteWorkStepsModeOverride = storedRemoteMode
        } else if oldRemoteVisibility != nil || oldRemoteExpansion != nil {
            let migrated = Self.migrate(visibility: oldRemoteVisibility ?? legacyVisibility,
                                        expansion: oldRemoteExpansion ?? legacyExpansion)
            self.remoteShowWorkProcessOverride = migrated.show
            self.remoteWorkStepsModeOverride = migrated.mode
        } else {
            self.remoteShowWorkProcessOverride = nil
            self.remoteWorkStepsModeOverride = nil
        }

        self.foldedReplies = defaults.string(forKey: Self.foldedRepliesKey)
            .flatMap { OfficialFoldedReplies(rawValue: $0) } ?? .all
        self.localFoldedRepliesOverride = defaults.string(forKey: Self.localFoldedRepliesKey)
            .flatMap { OfficialFoldedReplies(rawValue: $0) }
        self.remoteFoldedRepliesOverride = defaults.string(forKey: Self.remoteFoldedRepliesKey)
            .flatMap { OfficialFoldedReplies(rawValue: $0) }
        self.collapseTiming = defaults.string(forKey: Self.collapseTimingKey)
            .flatMap { OfficialCollapseTiming(rawValue: $0) } ?? .completion
        self.localCollapseTimingOverride = defaults.string(forKey: Self.localCollapseTimingKey)
            .flatMap { OfficialCollapseTiming(rawValue: $0) }
        self.remoteCollapseTimingOverride = defaults.string(forKey: Self.remoteCollapseTimingKey)
            .flatMap { OfficialCollapseTiming(rawValue: $0) }
        self.linkOpenMode = defaults.string(forKey: Self.linkOpenModeKey)
            .flatMap { LinkOpenMode(rawValue: $0) } ?? .inAppSidebar
        // 缺失 / 非法值一律回退标准档（保持 build 134 行为；不改写 UserDefaults）。
        self.typewriterSpeed = TypewriterSpeed.resolved(rawValue: defaults.string(forKey: Self.typewriterSpeedKey))
        self.sendingBehaviorScope = SendingBehaviorScope(rawValue: defaults.string(forKey: Self.sendingBehaviorScopeKey) ?? "") ?? .unified
        let storedRemoteBusyRaw = defaults.string(forKey: Self.remoteBusyEnterModeKey)
        self.remoteBusyEnterMode = storedRemoteBusyRaw.flatMap { BusyEnterMode(rawValue: $0) } ?? .queue
        // 分开态远程偏好：新键存在则只认新键（非法→queue）；新键缺失（旧版本升级）时迁移旧共享键的合法值，否则默认 queue。
        // 迁移只在内存中生效，不主动写盘；只有用户下次在分开态修改远程偏好时才写入新键（切到分开态不写）。
        let storedSeparateRaw = defaults.string(forKey: Self.separateRemoteBusyEnterModeKey)
        let resolvedSeparateRemote: BusyEnterMode
        if let storedSeparateRaw {
            resolvedSeparateRemote = BusyEnterMode(rawValue: storedSeparateRaw) ?? .queue
        } else if let legacyRemote = storedRemoteBusyRaw.flatMap({ BusyEnterMode(rawValue: $0) }) {
            resolvedSeparateRemote = legacyRemote
        } else {
            resolvedSeparateRemote = .queue
        }
        self.separateRemoteBusyEnterMode = resolvedSeparateRemote
        syncRunningGlyphImage()
    }

    private static func migrate(visibility: ActivityVisibility,
                                expansion: ActivityExpansion) -> (show: Bool, mode: OfficialWorkStepsMode) {
        switch visibility {
        case .hidden: return (false, .standard)
        case .compact: return (true, .compact)
        case .full:
            switch expansion {
            case .collapsed: return (true, .standard)
            case .auto: return (true, .detailed)
            case .expanded: return (true, .verbose)
            }
        }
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

    /// 统一配置：是否渲染工作过程（旧消费方读取新总开关）。
    var showsActivityBlock: Bool { showWorkProcess }

    /// 统一配置：是否允许展开/收起过程详情（仅“完整”模式）。
    var allowsActivityExpansion: Bool { activityVisibility == .full }

    // MARK: - 按本机/远程读取的有效配置（Phase B 起聊天渲染按 backend 取用）

    /// 统一范围下两端都用统一配置；分开范围下优先各自已保存值，缺失（nil）继承当前统一配置。
    /// 旧读取方（过渡兼容）从新模型反推，不再作为存储或设置项。
    func activityVisibility(for backend: ActivityDisplayBackend) -> ActivityVisibility {
        guard showsWorkProcess(for: backend) else { return .hidden }
        return workStepsMode(for: backend) == .compact ? .compact : .full
    }

    func activityExpansion(for backend: ActivityDisplayBackend) -> ActivityExpansion {
        switch workStepsMode(for: backend) {
        case .detailed: return .auto
        case .verbose: return .expanded
        default: return .collapsed
        }
    }

    func showsActivityBlock(for backend: ActivityDisplayBackend) -> Bool { showsWorkProcess(for: backend) }

    func allowsActivityExpansion(for backend: ActivityDisplayBackend) -> Bool {
        showsWorkProcess(for: backend)
    }

    func showsWorkProcess(for backend: ActivityDisplayBackend) -> Bool {
        guard activityDisplayScope == .separate else { return showWorkProcess }
        switch backend {
        case .local: return localShowWorkProcessOverride ?? showWorkProcess
        case .remote: return remoteShowWorkProcessOverride ?? showWorkProcess
        }
    }

    func workStepsMode(for backend: ActivityDisplayBackend) -> OfficialWorkStepsMode {
        guard activityDisplayScope == .separate else { return workStepsMode }
        switch backend {
        case .local: return localWorkStepsModeOverride ?? workStepsMode
        case .remote: return remoteWorkStepsModeOverride ?? workStepsMode
        }
    }

    func foldedReplies(for backend: ActivityDisplayBackend) -> OfficialFoldedReplies {
        guard activityDisplayScope == .separate else { return foldedReplies }
        switch backend {
        case .local: return localFoldedRepliesOverride ?? foldedReplies
        case .remote: return remoteFoldedRepliesOverride ?? foldedReplies
        }
    }

    func collapseTiming(for backend: ActivityDisplayBackend) -> OfficialCollapseTiming {
        guard activityDisplayScope == .separate else { return collapseTiming }
        switch backend {
        case .local: return localCollapseTimingOverride ?? collapseTiming
        case .remote: return remoteCollapseTimingOverride ?? collapseTiming
        }
    }

    /// 官方 ChatPresentationPolicy（mode × collapseTiming × foldedReplies）；视图只消费该策略。
    func presentationPolicy(for backend: ActivityDisplayBackend) -> OfficialPresentationPolicy {
        workStepsMode(for: backend).policy(collapseTiming: collapseTiming(for: backend),
                                           foldedReplies: foldedReplies(for: backend))
    }

    func setShowWorkProcess(_ value: Bool, for backend: ActivityDisplayBackend) {
        guard activityDisplayScope == .separate else { showWorkProcess = value; return }
        switch backend {
        case .local: localShowWorkProcessOverride = value
        case .remote: remoteShowWorkProcessOverride = value
        }
    }

    func setWorkStepsMode(_ value: OfficialWorkStepsMode, for backend: ActivityDisplayBackend) {
        guard activityDisplayScope == .separate else { workStepsMode = value; return }
        switch backend {
        case .local: localWorkStepsModeOverride = value
        case .remote: remoteWorkStepsModeOverride = value
        }
    }

    func setFoldedReplies(_ value: OfficialFoldedReplies, for backend: ActivityDisplayBackend) {
        guard activityDisplayScope == .separate else { foldedReplies = value; return }
        switch backend {
        case .local: localFoldedRepliesOverride = value
        case .remote: remoteFoldedRepliesOverride = value
        }
    }

    func setCollapseTiming(_ value: OfficialCollapseTiming, for backend: ActivityDisplayBackend) {
        guard activityDisplayScope == .separate else { collapseTiming = value; return }
        switch backend {
        case .local: localCollapseTimingOverride = value
        case .remote: remoteCollapseTimingOverride = value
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

// MARK: - 运行中图案持久化与自定义文件

extension AppSettings {
    /// UserDefaults 中原始持久化字符串（用于检测「内存已回退 whale、磁盘仍是 custom」的不一致）。
    var storedRunningGlyphRawValue: String? {
        defaults.string(forKey: HMRunningGlyphImage.defaultsKey)
    }

    /// 设置首页入口显示的当前选择摘要（已考虑资源缺失回退）。
    var runningGlyphSummary: String {
        if runningGlyph == .custom { return runningGlyphImage != nil ? "自定义图片" : "官方鱼尾" }
        return runningGlyph.displayTitle
    }

    func selectRunningGlyph(_ choice: HMRunningGlyphChoice) {
        if choice == .custom {
            guard HMRunningGlyphImage.loadCustomImage(defaults: defaults) != nil else {
                runningGlyph = .whale
                return
            }
            runningGlyph = .custom
            return
        }
        // 切回内置图案即删除自定义图片文件，保护用户相册隐私并释放存储。
        HMRunningGlyphImage.removeCustomImage(defaults: defaults)
        runningGlyph = choice
    }

    func saveCustomRunningGlyph(_ image: UIImage) throws {
        try HMRunningGlyphImage.writeCustomImage(image, defaults: defaults)
        // 赋值触发 didSet 持久化 choice 并同步 runningGlyphImage（即使原本已是 .custom）。
        runningGlyph = .custom
    }

    func removeCustomRunningGlyph() {
        selectRunningGlyph(.whale)
    }

    private func syncRunningGlyphImage() {
        if runningGlyph == .custom {
            runningGlyphImage = HMRunningGlyphImage.loadCustomImage(defaults: defaults)
        } else {
            runningGlyphImage = nil
        }
    }
}
