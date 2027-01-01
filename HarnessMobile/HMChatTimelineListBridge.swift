// UIKit 时间线桥接层：定义 item/config/callbacks/command 与 UIViewControllerRepresentable 泛型薄壳（VC 本体非泛型）。
import SwiftUI
import UIKit
import Combine

enum HMChatListSection: Hashable {
    case main
}

enum HMChatListItem: Hashable {
    case historyBar
    case emptyState
    case message(UUID)
    case liveActivity
    case runningStatus
    case bottomAnchor

    var messageID: UUID? {
        if case .message(let id) = self { return id }
        return nil
    }

    var swiftIdentity: String {
        switch self {
        case .historyBar: return "hm-history-bar"
        case .emptyState: return "hm-empty-state"
        case .message(let id): return "hm-msg-\(id.uuidString)"
        case .liveActivity: return "hm-live-activity"
        case .runningStatus: return "hm-running-status"
        case .bottomAnchor: return "hm-bottom-anchor"
        }
    }
}

/// 类型擦除的 Equatable diff token：避免要求 ChatMessage / 行 token 实现 Hashable。
final class HMChatRowDiffToken {
    let box: Any
    let compare: (Any) -> Bool

    init<T: Equatable>(_ value: T) {
        box = value
        compare = { other in
            guard let rhs = other as? T else { return false }
            return value == rhs
        }
    }

    func isEqual(to other: HMChatRowDiffToken?) -> Bool {
        guard let other else { return false }
        if self === other { return true }
        return compare(other.box)
    }
}

enum HMChatListCommand: Equatable {
    case scrollToBottom(animated: Bool)
    case revealInitialBottom
    case jumpToMessage(UUID)
    case retryLoadOlder
}

struct HMChatListCommandRequest: Equatable {
    let serial: Int
    let command: HMChatListCommand

    init(serial: Int, command: HMChatListCommand) {
        self.serial = serial
        self.command = command
    }
}

/// 状态回调由 VC 异步（DispatchQueue.main.async）派发，调用方闭包内可直接写 SwiftUI @State，无需再自行包 async。
struct HMChatListCallbacks {
    var loadOlderHistory: () async -> Bool
    var manualLoadOlder: () -> Void
    var onFollowBottomChange: (Bool) -> Void
    var onScrollingChange: (Bool) -> Void
    var onJumpCompleted: (UUID, Bool) -> Void
    var onPullArmedChange: (Bool) -> Void

    init(loadOlderHistory: @escaping () async -> Bool = { false },
         manualLoadOlder: @escaping () -> Void = {},
         onFollowBottomChange: @escaping (Bool) -> Void = { _ in },
         onScrollingChange: @escaping (Bool) -> Void = { _ in },
         onJumpCompleted: @escaping (UUID, Bool) -> Void = { _, _ in },
         onPullArmedChange: @escaping (Bool) -> Void = { _ in }) {
        self.loadOlderHistory = loadOlderHistory
        self.manualLoadOlder = manualLoadOlder
        self.onFollowBottomChange = onFollowBottomChange
        self.onScrollingChange = onScrollingChange
        self.onJumpCompleted = onJumpCompleted
        self.onPullArmedChange = onPullArmedChange
    }
}

/// 不可变输入快照。参数声明顺序即 init 调用顺序（Swift 带默认值的参数仍须按声明顺序传 label）。
/// - contentBuilder：返回完整一行内容（Wave2 在此构建行视图）。VC 会在外层统一补 topGap、.id(item.swiftIdentity)、高度自报告；
///   若需追加 R1 环境（environmentObject(settings)、hmDayStart、hmStreamTailMessageID 等），可在 contentBuilder 内完成，
///   或放进 decorateContent（VC 在 HMChatCellRootView 外层调用 decorateContent，适合放跨行共享环境）。
/// - canLoadOlderHistory：hasMore && !isLoading && error==nil && pendingBusy 可用（由 Wave2 计算）。
struct HMChatListConfiguration {
    var sessionKey: String
    var items: [HMChatListItem]
    var contentBuilder: (HMChatListItem) -> AnyView
    var itemDiffKeys: [HMChatListItem: HMChatRowDiffToken]
    var reloadItems: Set<HMChatListItem>
    var topGaps: [HMChatListItem: CGFloat]
    var pinsToBottom: Bool
    var topContentInset: CGFloat
    var topPaddingConstant: CGFloat
    var bottomObstruction: CGFloat
    var hasMoreHistory: Bool
    var canLoadOlderHistory: Bool
    var reduceMotion: Bool
    var decorateContent: (AnyView) -> AnyView
    /// 影响行高的设置/环境签名（会话字号、工作过程档位与收起策略等）；同 epoch + 同宽度 + 同 diffToken 才可复用跨 cell 高度缓存。
    var layoutEpoch: String
    /// 行内 disclosure（展开/收起等）变更通知：触发即清空跨 cell 高度缓存，避免行内自观察重排未走 config 重建时复用旧高度。
    var heightCacheInvalidationPublisher: AnyPublisher<Void, Never>?

    init(sessionKey: String,
         items: [HMChatListItem],
         contentBuilder: @escaping (HMChatListItem) -> AnyView,
         itemDiffKeys: [HMChatListItem: HMChatRowDiffToken] = [:],
         reloadItems: Set<HMChatListItem> = [],
         topGaps: [HMChatListItem: CGFloat] = [:],
         pinsToBottom: Bool = true,
         topContentInset: CGFloat = 0,
         topPaddingConstant: CGFloat = 12,
         bottomObstruction: CGFloat = 0,
         hasMoreHistory: Bool = false,
         canLoadOlderHistory: Bool = false,
         reduceMotion: Bool = false,
         decorateContent: @escaping (AnyView) -> AnyView = { $0 },
         layoutEpoch: String = "",
         heightCacheInvalidationPublisher: AnyPublisher<Void, Never>? = nil) {
        self.sessionKey = sessionKey
        self.items = items
        self.contentBuilder = contentBuilder
        self.itemDiffKeys = itemDiffKeys
        self.reloadItems = reloadItems
        self.topGaps = topGaps
        self.pinsToBottom = pinsToBottom
        self.topContentInset = topContentInset
        self.topPaddingConstant = topPaddingConstant
        self.bottomObstruction = bottomObstruction
        self.hasMoreHistory = hasMoreHistory
        self.canLoadOlderHistory = canLoadOlderHistory
        self.reduceMotion = reduceMotion
        self.decorateContent = decorateContent
        self.layoutEpoch = layoutEpoch
        self.heightCacheInvalidationPublisher = heightCacheInvalidationPublisher
    }

    static var empty: HMChatListConfiguration {
        HMChatListConfiguration(sessionKey: "", items: [], contentBuilder: { _ in AnyView(EmptyView()) })
    }
}

struct HMChatTimelineRepresentable<Store: ConversationStoreProtocol>: UIViewControllerRepresentable {
    let store: Store
    var configuration: HMChatListConfiguration
    var callbacks: HMChatListCallbacks?
    var headerReveal: HMChatHeaderReveal?
    var commandRequest: HMChatListCommandRequest?

    init(store: Store,
         configuration: HMChatListConfiguration,
         callbacks: HMChatListCallbacks? = nil,
         headerReveal: HMChatHeaderReveal? = nil,
         commandRequest: HMChatListCommandRequest? = nil) {
        self.store = store
        self.configuration = configuration
        self.callbacks = callbacks
        self.headerReveal = headerReveal
        self.commandRequest = commandRequest
    }

    func makeUIViewController(context: Context) -> HMChatListViewController {
        let controller = HMChatListViewController(nibName: nil, bundle: nil)
        controller.applyInitial(configuration: configuration,
                                callbacks: resolvedCallbacks(),
                                headerReveal: headerReveal)
        return controller
    }

    func updateUIViewController(_ uiViewController: HMChatListViewController, context: Context) {
        uiViewController.update(configuration: configuration,
                                callbacks: resolvedCallbacks(),
                                headerReveal: headerReveal)
        if let request = commandRequest, request.serial != uiViewController.lastHandledCommandSerial {
            uiViewController.lastHandledCommandSerial = request.serial
            uiViewController.executeExternalCommand(request.command)
        }
    }

    private func resolvedCallbacks() -> HMChatListCallbacks {
        if let callbacks { return callbacks }
        let currentStore = store
        return HMChatListCallbacks(
            loadOlderHistory: { await currentStore.loadOlderHistory() },
            manualLoadOlder: {
                Task { @MainActor in
                    _ = await currentStore.loadOlderHistory()
                }
            }
        )
    }
}
