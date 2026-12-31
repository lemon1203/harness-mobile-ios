import Foundation

/// 远端 `session/queue` 帧的排队位置（插件 `host-bridge/event-synthesis.js` 的 `queueItems`）。
/// 只有 `queued`（宿主 inbox `next-turn`）进入排队条；`steering`（`next-step`）只是插话回执，不进入排队列表。
enum AIHubQueuePlacement: String, Equatable {
    case queued
    case steering
}

/// `session/queue` 帧里的一条待发项（已归一化，可安全上屏/定位）。
/// 字段形状来自插件 `queueItems`：`{ id, placement, message: { id, content, source?, clientMessageId? } }`。
struct AIHubQueuedMessage: Identifiable, Equatable {
    /// 宿主 inbox 行 id，也是 `POST session/queue/update` 的 `itemId`。
    let id: String
    /// 排队项正文：仅拼接 text 块（与插件 `blocksToText` 同口径，剥照片说明行）。
    let text: String
    /// 真实 placement 字段（`queued` / `steering`），不推断、不补默认状态。
    let placement: AIHubQueuePlacement
    /// 投递身份：显式 `clientMessageId` 或 `source.rpcId` 的 `mobile:<clientMessageId>`；用于与本地乐观待发项去重。
    let clientMessageID: String?
    /// 正文里的 image 块数量。
    let imageCount: Int
    /// 是否含 text/image 之外的块（未知块保守处理，不给编辑入口）。
    let hasOtherBlocks: Bool

    var isQueued: Bool { placement == .queued }

    /// 宿主 `updateQueue` 的 edit 只接受 text 块；含图片/其他块的项不提供编辑（避免编辑丢图）。
    var canEditText: Bool { imageCount == 0 && !hasOtherBlocks }

    /// 排队条单行预览：无正文时按真实附件类型给文案，不编造内容。
    var previewText: String {
        if !text.isEmpty { return text }
        if imageCount > 0 { return "图片 ×\(imageCount)" }
        return hasOtherBlocks ? "附件消息" : "消息"
    }
}

/// `POST /api/mobile/v1/session/queue/update` 的动作体（插件 `sessions.js` `handleQueueUpdate` → 宿主 `updateQueue`）。
enum AIHubQueueUpdateAction: Equatable {
    /// `{kind:'edit', content:[{type:'text', text}]}`（宿主仅接受非空白 text 内容）。
    case edit(text: String)
    /// `{kind:'remove'}`。
    case remove
    /// `{kind:'steer'}`（仅运行中、仅 next-turn 排队项；宿主否则报 `session/steer-unavailable`）。
    case steer

    /// 线上 `action` 字段原文。
    var body: JSONObject {
        switch self {
        case .edit(let text):
            return [
                "kind": "edit",
                "content": [["type": "text", "text": text] as JSONObject],
            ]
        case .remove:
            return ["kind": "remove"]
        case .steer:
            return ["kind": "steer"]
        }
    }

    /// 该动作对某条排队项是否可发起（真实支持面）：edit/remove 对任意已识别项；steer 仅运行中且 queued（由调用方再查运行态）。
    func isAllowed(for item: AIHubQueuedMessage) -> Bool {
        switch self {
        case .edit:
            return item.canEditText
        case .remove:
            return true
        case .steer:
            return item.isQueued
        }
    }

    /// 用户可见动作名（错误/进度文案统一用）。
    var displayName: String {
        switch self {
        case .edit: return "编辑排队消息"
        case .remove: return "撤回排队消息"
        case .steer: return "提前插话"
        }
    }
}

/// `session/queue` 帧的纯规则：解析 items、按真实 placement 分流、按 clientMessageId 与本地乐观待发项对账。
/// 不触碰 UI/网络；`AIHubQueueRulesTests` 直接覆盖。
enum AIHubQueueRules {

    static let mobilePromptPrefix = "mobile:"
    static let photoCaptionSentinel = "\u{2063}"

    /// 归一化投递身份：去空白、剥 `mobile:` 前缀；空串为 nil（对齐 Swift 侧 `normalizedClientMessageID`）。
    static func normalizedClientMessageID(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if value.hasPrefix(mobilePromptPrefix) {
            value.removeFirst(mobilePromptPrefix.count)
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value.isEmpty ? nil : value
    }

    /// 解析一帧 `session/queue` 的 `items`（非数组/坏行静默跳过，不编造 id 或状态）。
    static func parseItems(_ raw: Any?) -> [AIHubQueuedMessage] {
        guard let rows = raw as? [Any] else { return [] }
        var result: [AIHubQueuedMessage] = []
        for case let row as JSONObject in rows {
            guard let id = nonEmptyString(row["id"]),
                  let placementRaw = nonEmptyString(row["placement"]),
                  let placement = AIHubQueuePlacement(rawValue: placementRaw),
                  let message = row["message"] as? JSONObject else { continue }
            let content = parseContent(message["content"])
            let source = message["source"] as? JSONObject
            result.append(AIHubQueuedMessage(id: id,
                                             text: content.text,
                                             placement: placement,
                                             clientMessageID: clientMessageID(message: message, source: source),
                                             imageCount: content.imageCount,
                                             hasOtherBlocks: content.hasOtherBlocks))
        }
        return result
    }

    /// 对账结果：排队条只展示 queued；命中的本地乐观待发项由调用方从 `pendingBusySends` 移除（队列项取代它）。
    struct Reconciliation: Equatable {
        let queued: [AIHubQueuedMessage]
        let steering: [AIHubQueuedMessage]
        let consumedLocalIDs: Set<String>
    }

    /// 一帧权威队列 + 本地乐观待发项 id 列表（clientMessageId，即 `PendingBusySend.id`）。
    /// - queued 按宿主顺序去重（同 id 只保留首条）；
    /// - steering 仅回执：不进入排队条、不消费本地 `steer` 乐观项（本地项等到 user/message 回声再消失，避免空窗）；
    /// - 仅 queued 项按 clientMessageId 消费本地乐观项；无 cid 的队列项不猜测文本匹配。
    static func reconcile(items: [AIHubQueuedMessage], localPendingIDs: [String]) -> Reconciliation {
        var queued: [AIHubQueuedMessage] = []
        var steering: [AIHubQueuedMessage] = []
        var seenQueuedIDs = Set<String>()
        var queuedClientIDs = Set<String>()
        for item in items {
            if item.isQueued {
                guard !seenQueuedIDs.contains(item.id) else { continue }
                seenQueuedIDs.insert(item.id)
                queued.append(item)
                if let cid = item.clientMessageID { queuedClientIDs.insert(cid) }
            } else {
                steering.append(item)
            }
        }
        let consumed = Set(localPendingIDs.filter { queuedClientIDs.contains($0) })
        return Reconciliation(queued: queued, steering: steering, consumedLocalIDs: consumed)
    }

    /// 本地乐观项里仍应显示的（剔除已被权威队列项取代的）。
    static func localPendingIDsToKeep(localPendingIDs: [String], consumedLocalIDs: Set<String>) -> [String] {
        localPendingIDs.filter { !consumedLocalIDs.contains($0) }
    }

    // MARK: - 解析辅助

    private struct ParsedContent {
        var text: String = ""
        var imageCount: Int = 0
        var hasOtherBlocks: Bool = false
    }

    private static func parseContent(_ raw: Any?) -> ParsedContent {
        if let string = raw as? String {
            return ParsedContent(text: stripPhotoCaptionLines(string), imageCount: 0, hasOtherBlocks: false)
        }
        guard let blocks = raw as? [Any] else { return ParsedContent() }
        var texts: [String] = []
        var images = 0
        var hasOther = false
        for case let block as JSONObject in blocks {
            let type = block["type"] as? String ?? ""
            if type == "text" {
                if let text = block["text"] as? String { texts.append(text) }
            } else if type == "image" {
                images += 1
            } else {
                hasOther = true
            }
        }
        return ParsedContent(text: stripPhotoCaptionLines(texts.joined(separator: "\n")),
                             imageCount: images,
                             hasOtherBlocks: hasOther)
    }

    /// 对齐插件 `userVisibleText`：剥掉以照片说明哨兵开头的整行并去首尾空行（只用于用户消息展示文本）。
    private static func stripPhotoCaptionLines(_ text: String) -> String {
        guard text.contains(photoCaptionSentinel) else { return text }
        let lines = text.components(separatedBy: "\n").filter { !$0.hasPrefix(photoCaptionSentinel) }
        var joined = lines.joined(separator: "\n")
        while joined.hasPrefix("\n") { joined.removeFirst() }
        while joined.hasSuffix("\n") { joined.removeLast() }
        return joined
    }

    private static func clientMessageID(message: JSONObject, source: JSONObject?) -> String? {
        if let id = normalizedClientMessageID(message["clientMessageId"] as? String) { return id }
        if let id = normalizedClientMessageID(source?["clientMessageId"] as? String) { return id }
        if let rpc = source?["rpcId"] as? String, rpc.hasPrefix(mobilePromptPrefix) {
            return normalizedClientMessageID(rpc)
        }
        if let rpc = message["rpcId"] as? String, rpc.hasPrefix(mobilePromptPrefix) {
            return normalizedClientMessageID(rpc)
        }
        return nil
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
