import Foundation
import UIKit

// HMNativeRevealCoordinator.swift — 原生时间线流式揭示协调器（纯 UIKit/Foundation；无 SwiftUI、无 Store/ChatView/ChatMessage 依赖）
//
// 全文 TextKit 布局固定，表控制器按已揭示行底投影正文占高。本协调器只把现有纯状态机
// `HMStreamRevealBox`（内部 `HMStreamRevealQueue` + `HMStreamRevealPolicy`）驱动的全局揭示游标，
// 映射成 `HMNativeMarkdownContainerView.applyReveal(_:)` / `HMNativeRowCell.applyReveal` 消费的
// `[String: Int]?` 揭示快照：
//   - nil = 全部显示（仅「已落定」：非流式且无未揭示字符）；
//   - 字典缺少某 unit id = 隐藏；
//   - 字典存在值 N = 该可揭示 unit 已揭示 N 个字符（grapheme 数，与 revealUnits.charCount 同口径）；
//   - 原子块（code/table/rule，charCount == 0）写 0 = 整块显示完成（container 负责首次淡入）。
//
// 设计要点：
// 1) 每个 messageID 一个 `HMStreamRevealBox`（稳定身份，跨 cell 复用/滚出屏幕保留），由本协调器按 LRU 持有；
//    不放进 `HMChatRowDisclosureStore.revealBox(for:)`（那是 SwiftUI 路径缓存：无 LRU、随 store reset 清空，
//    且旧路径 `HMStreamRevealProse.onDisappear → box.noteDisappear(unitID:) → queue.snapAll()` 会在 cell
//    复用/滚出屏幕时把未揭示全文瞬间放出；`HMStreamRevealBox.frame(isTail: false)` 同样会 snap）。
//    本协调器**从不**调用 `noteDisappear`、cell 生命周期不回传任何事件、tick 恒以 `isTail: true` 调
//    `box.frame`；`isTail == false` 只在 `updateMessage` / `setTailMessage` 里按现有队列策略处理（新消息到达
//    时旧尾条立即对齐全文），与 cell 可见性完全无关。
// 2) 单条共享 30fps `CADisplayLink`：仅当至少一条 tracked 消息仍有未揭示字符（`box.isRevealing`）时运行；
//    全部追平/落定/无活跃消息即停止（空闲零回调）。追平后等待下一 chunk 时时钟停（对齐旧
//    `HMStreamRevealProse` 的 settledCount 暂停语义，避免空转）；下一次 `updateMessage` 自动重启。
// 3) 测试入口：`tick(now:)`（@MainActor）直接注入单调时钟（秒，> 0）；构造参数 `drivesDisplayLink: false`
//    可禁用真实 CADisplayLink，完全由测试手动 tick（活跃性用 `hasActiveReveal` 断言，真实时钟用
//    `isClockRunning` 断言）。注意首帧只建时间基准（dt = 0，沿用 `HMStreamRevealPolicy.advance`：首次推进或
//    间隔 > resumeGap 时），之后每帧最多揭示 1 字（maxCharsPerFrame = 1）且 carry 累积——默认 18cps 约
//    2 帧 1 字、30cps 也因浮点 carry 常需 2 帧，测试请循环 tick 足够帧数，不要假设固定 1 字/帧。
//    `updateMessage(..., now:)` 的 now 仅记录到条目用于诊断/LRU 语境，不参与游标推进。
// 4) tick 只读 `box.revealed` + units 计算字典（O(units)），不触发 TextKit 重排；由控制器在换行时合并高度事务。
// 5) nil 语义收紧：nil 只在「已落定」时发出。流式追平（revealed == totalChars 但 isStreaming）时仍发
//    「已到达 unit 的完整字典」（所有 unit 已到达，值均完整），而不是 nil——因为
//    `HMNativeMarkdownContainerView.applyReveal(nil)` 会重置 `appearedAtomicIDs`，若追平期间发 nil，
//    下一 chunk 到达后再发字典会让**已显示的原子块二次淡入**。字典规则始终是「游标已到达的 unit 才出现，
//    未到达的 unit 缺 key 隐藏」。
// 6) 历史行短路 + 尾行清理：未跟踪且 `isStreaming == false` 的 `updateMessage` 直接返回 nil（不建盒、不回调、
//    不占 LRU）——桥接每次重建对所有行模型的顶层 `.markdown` 循环调用也零负担，`onSettled` 只属于曾在流式
//    阶段建盒的消息。`setTailMessage(nil)`（桥接 `streamTailMessageID = snapshot.lastMessageID`，nil ⇔ 无消息）
//    静默清理全部 box / 待派发事件并停表，不发送任何「全部显示」回调（尾行消失不误放全文）。
//
// 与桥接（Kimi WP-8 / HMNativeTimelineTableController）的推荐接线：
//   let coordinator = HMNativeRevealCoordinator()
//   coordinator.rate = typewriterRate                 // 慢 12 / 标准 18 / 快 26（HMStreamRevealPolicy 默认 18）
//   coordinator.reduceMotion = reduceMotion || typewriterSpeed.isInstant
//   coordinator.onRevealUpdate = { [weak controller] id, state in
//       controller?.updateStreamingReveal(messageID: id, reveal: state)   // 缓存 + 可见 cell 即时应用 + 跨行投影
//   }
//   coordinator.onSettled = { [weak self] id in /* 刷新该行 footer（revealSettledByID）/ reconfigure 行模型 */ }
//   // 每次行模型重建后（可对所有行循环；历史行被 O(1) 短路）：
//   let state = coordinator.updateMessage(messageID: id, document: doc, isStreaming: isStreaming,
//                                         isTail: message.id == lastMessageID, now: now)
//   coordinator.setTailMessage(lastMessageID, now: now)   // 新消息到达 → 旧尾条对齐；无消息(nil) → 静默清理
//   // 行模型构建：revealSettledByID = coordinator.settledStates（未跟踪消息缺省 = true）
//   // 配置/重配 cell：container.applyReveal(coordinator.revealState(for: id))；顶层 `.markdown` 唯一。
//   // 会话切换/离开：coordinator.attachSession(scope / nil)；显式清表用 reset()，不保留游标。
//
// 多 markdown section 说明：当前 mapper 每个 message row 顶层 `.markdown` section 唯一（id "markdown"；
// 过程步骤 markdown 嵌在 `.flowItem` 的 member.body.markdown 内，是静态文档）。因此按 messageID 输出聚合
// 字典即可，不需要按 sectionID 分组。桥接只应把该字典应用在**顶层 `.markdown` 的正文容器**上（不要传入
// 过程步骤等其它 markdown 文档，否则 `prose-0` 之类的 unit id 会碰撞）。注意进入排水（drain）阶段后行模型
// 里该 section 的 `isStreaming` 可能已变 false，但协调器状态仍是非 nil 字典；判断「是否应用揭示」请用
// `revealState(for:) != nil` / `isSettled(_:) == false`，不要用 section 的 `isStreaming` 开关。
//
// 线程/时钟安全：`@MainActor`；回调与 tick 都在主线程同步执行（状态先提交、再按入队顺序派发；回调里重入
// 公共 API 会被安全地排到本轮派发之后）。不 import SwiftUI、不引用 Store/ChatView/ChatMessage。

// MARK: - 共享时钟代理

/// CADisplayLink 目标代理（弱引用协调器，避免 run loop → link → target 的强引用环）。
/// 回调只由主 run loop 触发；`MainActor.assumeIsolated` 对齐仓库既有做法（ChatTimelineWindow.swift）。
private final class HMNativeRevealDisplayLinkProxy: NSObject {
    weak var coordinator: HMNativeRevealCoordinator?

    @objc func handleDisplayLink(_ link: CADisplayLink) {
        MainActor.assumeIsolated {
            coordinator?.handleDisplayLinkTick(link)
        }
    }
}

// MARK: - 协调器

@MainActor
final class HMNativeRevealCoordinator {

    // MARK: 回调（主线程同步；仅状态变化时派发）

    /// 揭示快照变化：`(messageID, state)`。state == nil 仅表示「已落定 → 全部显示」；非 nil 时按冻结语义。
    /// 新跟踪且立即落定的消息不会先发 nil（没有视觉变化）；由 `onSettled` 通知 footer。
    var onRevealUpdate: ((UUID, [String: Int]?) -> Void)?

    /// 揭示完全落定（非流式且无未揭示字符）：每条**曾被跟踪**的消息每次「流式/排水 → 落定」只回调一次；
    /// footer 可显形。从未进入流式、首次观察即完成的纯历史消息不会触发（直接全显，footer 缺省已显形）。
    var onSettled: ((UUID) -> Void)?

    // MARK: 运行时档位（随设置注入；变化立即作用于所有 tracked 消息）

    /// 当前打字机速率（字符/秒）：默认 `HMStreamRevealPolicy.baseRate`（18 = 标准档）；慢 12 / 快 26 由上层注入。
    /// 写入时合法化（非有限/非正回退标准档，超过 `rateCeiling` 30 封顶），并重同步所有 box 的 policy 速率。
    var rate: Double {
        get { storedRate }
        set {
            let normalized = HMStreamRevealPolicy.normalizedRate(newValue)
            guard normalized != storedRate else { return }
            storedRate = normalized
            resyncAllEntries()
        }
    }

    /// 立即对齐全文（系统 reduceMotion 或「打字机速度 = 直接显示」）：等价旧 `effectiveReduceMotion`。
    /// 置 true 时所有 tracked 消息立即 snap（流式期间状态变为完整字典、非流式立即落定）；置 false 后
    /// 已 snap 的消息不重播，后续新 chunk 继续按正常节奏揭示。
    var reduceMotion: Bool = false {
        didSet {
            guard oldValue != reduceMotion else { return }
            resyncAllEntries()
        }
    }

    // MARK: 内部状态

    struct SessionScope: Hashable {
        let backend: String
        let sessionKey: String
    }

    /// 只转移仍在生成的尾条队列，绝不共享活动盒。原生路径从不用 box.prefix，不缓存正文、文档、视图或时钟。
    /// 主线程串行取走后由新 Entry 独占；新 Entry 的首次 evaluate 必须重新发快照给新表。
    private struct ParkedTail {
        let scope: SessionScope
        let messageID: UUID
        let turn: Int?
        let box: HMStreamRevealBox
    }
    private static var parkedTails: [ParkedTail] = []
    private static let parkedLimit = 8
    private var sessionScope: SessionScope?

    func attachSession(_ scope: SessionScope?) {
        guard sessionScope != scope else { return }
        parkStreamingTail()
        clearEntries()
        sessionScope = scope
    }

    private func parkStreamingTail() {
        if let previous = sessionScope, !previous.sessionKey.isEmpty,
           let tail = entries.values.first(where: { $0.isTail && $0.isStreaming }) {
            Self.parkedTails.removeAll { $0.scope == previous }
            Self.parkedTails.append(ParkedTail(scope: previous, messageID: tail.messageID,
                                               turn: tail.turn, box: tail.box))
            if Self.parkedTails.count > Self.parkedLimit { Self.parkedTails.removeFirst() }
        }
    }

    private func takeParkedTail(messageID: UUID, turn: Int?) -> ParkedTail? {
        guard let scope = sessionScope, !scope.sessionKey.isEmpty,
              let index = Self.parkedTails.firstIndex(where: { $0.scope == scope }) else { return nil }
        let parked = Self.parkedTails.remove(at: index)
        guard parked.messageID == messageID else { return nil }
        if let turn, let oldTurn = parked.turn, oldTurn != turn { return nil }
        return parked
    }

    /// 单条消息的揭示盒与已同步的单元映射。`units` 必须与传给 `box.sync` 的数组逐项一致
    /// （字典映射按文档传入顺序累加可揭示 charCount 求 startOffset，与 `HMStreamRevealQueue.rebuildOffsets` 同源）。
    private final class Entry {
        let messageID: UUID
        let box: HMStreamRevealBox
        var turn: Int?
        var units: [HMStreamRevealUnit]
        var isStreaming: Bool
        var isTail: Bool
        /// LRU 顺序（越大越新）。
        var lastAccessOrder: Int = 0
        /// 最近一次 updateMessage / tick 传入的调用方时钟（诊断用；游标推进时钟由 policy 自管）。
        var lastEventNow: TimeInterval = 0
        /// 是否已向桥接通知过揭示状态（首次为 nil 的落定态不通知，避免无意义回调）。
        var hasEmittedState = false
        var lastEmittedState: [String: Int]?
        /// 本轮是否已派发 settled；流式/未追平会重新武装。
        var settledNotified = false

        init(messageID: UUID, units: [HMStreamRevealUnit], isStreaming: Bool, isTail: Bool,
             turn: Int?, box: HMStreamRevealBox) {
            self.messageID = messageID
            self.box = box
            self.turn = turn
            self.units = units
            self.isStreaming = isStreaming
            self.isTail = isTail
        }

        /// 仍活跃（当前尾条 / 仍有未揭示字符）：LRU 淘汰与窗口裁剪不得丢弃，避免重播或尾行被误清。
        /// 流式但已非尾条的条目在 `sync` 时已按现有策略对齐全文（不再 revealing），可被回收；
        /// 尾条即使已追平也保留盒（下一 chunk / 同批收口可续接，不重播）。
        var isPinned: Bool { isTail || box.isRevealing }

        /// 已落定：非流式且无未揭示字符。
        var isSettled: Bool { !isStreaming && !box.isRevealing }
    }

    private enum Event {
        case update(UUID, [String: Int]?)
        case settled(UUID)
    }

    private var storedRate: Double = HMStreamRevealPolicy.baseRate
    private var entries: [UUID: Entry] = [:]
    private var accessCounter: Int = 0
    private var pendingEvents: [Event] = []
    private var isFlushingEvents = false
    private var displayLink: CADisplayLink?
    private var displayLinkProxy: HMNativeRevealDisplayLinkProxy?

    /// 最近 N 条消息保留 box（LRU；活跃条目永不被淘汰，极端情况下可临时超过该上限）。
    private let maxRetainedMessages: Int
    /// false = 不创建 CADisplayLink（unhosted 单测用 `tick(now:)` 手动驱动）。
    private let drivesDisplayLink: Bool

    /// 诊断：最近一次 `updateMessage` 传入的 `totalCharacters` 与 units 推导总值不一致的累计次数。
    /// 游标与揭示快照**始终**以 units 推导值为准（与 `HMStreamRevealQueue` 同源）；该计数仅用于发现桥接口径偏差。
    private(set) var totalCharactersMismatchCount = 0

    // MARK: 初始化 / 释放

    /// - Parameters:
    ///   - maxRetainedMessages: 保留 box 的最近消息条数（LRU；默认 16，至少 1）。活跃/流式/尾条条目不会被淘汰。
    ///   - drivesDisplayLink: false 时禁用共享 CADisplayLink（测试注入 `tick(now:)` 用）；默认 true。
    init(maxRetainedMessages: Int = 16, drivesDisplayLink: Bool = true) {
        self.maxRetainedMessages = max(1, maxRetainedMessages)
        self.drivesDisplayLink = drivesDisplayLink
    }

    deinit {
        displayLink?.invalidate()
    }

    // MARK: - 只读查询（供桥接配置 cell / 行模型 footer）

    /// 某消息当前揭示快照：nil = 全部显示（未跟踪 / 已落定）；字典按冻结语义（缺 key=隐藏）。
    func revealState(for messageID: UUID) -> [String: Int]? {
        // evaluate 在同步回调之前已写入快照，复用其 COW 存储，避免同一帧再遍历整份 units。
        entries[messageID]?.lastEmittedState
    }

    /// 只用于首次装表/切会话。包含空字典（隐藏全部），不包含 nil（已落定）。
    var activeStates: [UUID: [String: Int]] { entries.compactMapValues { $0.lastEmittedState } }

    /// 是否已落定（footer 可显形）：未跟踪消息视为 true（历史 / 尚未建立揭示态）。
    func isSettled(_ messageID: UUID) -> Bool {
        guard let entry = entries[messageID] else { return true }
        return entry.isSettled
    }

    /// 是否仍有未揭示字符（含排水；不含「流式但已追平」）。
    func isRevealing(_ messageID: UUID) -> Bool {
        entries[messageID]?.box.isRevealing ?? false
    }

    /// 所有 tracked 消息的落定状态，可直接传 `HMNativeStoreRowAdapter.buildBundle(revealSettledByID:)`：
    /// 未跟踪消息不出现在字典里（mapper 缺省 `revealSettled ?? true` = 历史/已完成消息 footer 正常显示）。
    var settledStates: [UUID: Bool] {
        var result: [UUID: Bool] = [:]
        result.reserveCapacity(entries.count)
        for (id, entry) in entries {
            result[id] = entry.isSettled
        }
        return result
    }

    /// 当前被跟踪的消息 ID（LRU 内，含完成态）。
    var trackedMessageIDs: Set<UUID> { Set(entries.keys) }

    /// 当前保留的 box 数（测试/诊断）。
    var trackedMessageCount: Int { entries.count }

    /// 是否仍有活跃揭示（共享时钟应运行的条件）。
    var hasActiveReveal: Bool {
        entries.values.contains { $0.box.isRevealing }
    }

    /// 共享 30fps CADisplayLink 是否正在运行（`drivesDisplayLink == false` 时恒为 false）。
    var isClockRunning: Bool { displayLink != nil }

    // MARK: - 消息级生命周期（主入口）

    /// 为一正在流式 / 刚落定 / 仍被跟踪的消息建立或更新揭示状态（幂等；同一 messageID 稳定复用同一个 box）。
    ///
    /// 调用时机：每次该消息 markdown 文档内容/单元变化（流式 chunk flush 后）或 `isStreaming` / `isTail` 变化时。
    /// 桥接可以安全地对**所有**行模型循环调用：未跟踪且 `isStreaming == false` 的消息（纯历史 / 首见即完成）
    /// 会被 O(1) 短路——不建盒、不发 `onSettled`、不占 LRU，`revealState(for:)` 返回 nil、`isSettled` 返回 true。
    /// **必须**在流式期间（首个流式快照起）持续调用，协调器才能从 0 逐字；若首次观察到该消息时已是非流式，
    /// 则按历史语义直接全显（不补播打字机、不补发 settled）。
    ///
    /// - Parameters:
    ///   - messageID: 消息稳定 UUID（= box 的 revealID，cell 复用/重排不丢）。
    ///   - units: 该消息**唯一正文 markdown 文档**的 `HMNativeMarkdownDocumentLayout.revealUnits`（按文档顺序）。
    ///     unit id 在文档内必须唯一（布局保证）；若重复，字典语义取后出现者（与 queue.indexByID 一致），
    ///     调用方应保证唯一。
    ///   - totalCharacters: 可选交叉校验值；游标总量始终由可揭示 units 的 charCount 之和推导
    ///     （与 `HMStreamRevealQueue` 完全一致），不一致只累计诊断计数，不改变行为。
    ///   - isStreaming: 该消息是否仍在生成（由 mapper 的流式判定注入；生成结束后必须再调用一次 false，
    ///     未打完的剩余字符进入排水继续逐字，排水完才落定）。
    ///   - isTail: 该消息是否是时间线当前最后一条消息（新消息到达 → 旧尾条 false，按现有队列策略立即对齐
    ///     全文）。**不要**用 cell 是否可见/滚出屏幕来传 false；cell 生命周期与本协调器无关。
    ///   - now: 调用方单调时钟（秒，> 0；仅记录用于诊断，不参与游标推进；tick 用 tick 自己的时间）。
    /// - Returns: 本次更新后的当前揭示快照（等价于随后调用 `revealState(for:)`）。
    @discardableResult
    func updateMessage(messageID: UUID,
                       units: [HMNativeMarkdownRevealUnit],
                       totalCharacters: Int? = nil,
                       isStreaming: Bool,
                       isTail: Bool,
                       turn: Int? = nil,
                       now: TimeInterval) -> [String: Int]? {
        // 未跟踪且非流式 = 纯历史行 / 首见即完成：无需揭示状态。
        // 桥接（ChatView+NativeTimeline）每次重建都会对全部行模型的顶层 `.markdown` 调用 updateMessage；
        // 这里 O(1) 短路避免历史行建盒、反复触发 onSettled / scheduleRebuild，或挤占 LRU。
        // 曾在流式阶段建盒的消息（含排水中的「刚完成」消息）不受影响，继续走下方同步 / 落定逻辑。
        if let turn, let oldTurn = entries[messageID]?.turn, oldTurn != turn { removeMessage(messageID) }
        if !isStreaming, entries[messageID] == nil {
            // 离开期间已结束的回复按历史语义全显，不延续打字机排水。
            if isTail, let scope = sessionScope {
                Self.parkedTails.removeAll { $0.scope == scope && $0.messageID == messageID }
            }
            return nil
        }
        let converted = units.map {
            HMStreamRevealUnit(id: $0.id, isRevealable: $0.isRevealable, charCount: $0.charCount)
        }
        let derivedTotal = Self.totalCharacters(of: converted)
        if let totalCharacters, totalCharacters != derivedTotal {
            totalCharactersMismatchCount += 1
        }
        let entry: Entry
        if let existing = entries[messageID] {
            entry = existing
            if let turn { entry.turn = turn }
            entry.units = converted
            entry.isStreaming = isStreaming
            entry.isTail = isTail
        } else {
            let restored = isTail && isStreaming ? takeParkedTail(messageID: messageID, turn: turn) : nil
            let created = Entry(messageID: messageID, units: converted, isStreaming: isStreaming,
                                isTail: isTail, turn: turn ?? restored?.turn, box: restored?.box ?? HMStreamRevealBox())
            entries[messageID] = created
            entry = created
        }
        touch(entry, now: now)
        evictIfNeeded(protecting: messageID)
        syncEntry(entry)
        let result = entry.lastEmittedState
        updateClock()
        flushEvents()
        return result
    }

    /// 便捷重载：直接传该消息正文的 markdown 文档布局（取 `document.revealUnits`）。
    @discardableResult
    func updateMessage(messageID: UUID,
                       document: HMNativeMarkdownDocumentLayout,
                       isStreaming: Bool,
                       isTail: Bool,
                       turn: Int? = nil,
                       now: TimeInterval) -> [String: Int]? {
        updateMessage(messageID: messageID,
                      units: document.revealUnits,
                      totalCharacters: nil,
                      isStreaming: isStreaming,
                      isTail: isTail,
                      turn: turn,
                      now: now)
    }

    /// 流式结束但文本/单元未变化时的便捷入口：等价于带同一 units 再调一次 `updateMessage(..., isStreaming: false, ...)`。
    /// 有未揭示字符 → 进入/继续排水（仍逐字，之后落定）；已追平 → 立即落定并回调 `onSettled`。
    func endStreaming(messageID: UUID, now: TimeInterval) {
        guard let entry = entries[messageID], entry.isStreaming else { return }
        entry.isStreaming = false
        touch(entry, now: now)
        syncEntry(entry)
        updateClock()
        flushEvents()
    }

    /// 时间线尾条变化（新消息到达 / 尾行消失）：
    /// - 非 nil：除该 id 外的已跟踪条目 `isTail = false`，按现有队列策略立即对齐全文（并通知）；若旧尾条
    ///   还在流式，仍需由桥接在生成结束时以 `isStreaming: false` 更新一次才会落定（与旧 SwiftUI
    ///   `notifySettledIfNeeded` 要求 `!isStreaming` 一致）。
    /// - `nil`：按当前桥接约定 `streamTailMessageID = snapshot.lastMessageID`（`all.last?.id`），nil ⇔ 时间线
    ///   没有任何消息行（尾行消失 / 清空）。此时静默清理全部 box、待派发事件并停止共享时钟，**不**发送任何
    ///   「全部显示」回调——清盒不等于误放全文。若调用方在仍有消息时想表达「暂无流式尾条」，请传入实际最后一条
    ///   消息 id（或不要调用本方法），不要把 nil 当作「不 snap」的哨兵。
    /// 若单条尾条消息被移出时间线而时间线仍有其它消息，也可用 `removeMessage(_:)` 丢弃其盒（不发全显）。
    func setTailMessage(_ tailMessageID: UUID?, now: TimeInterval) {
        guard let tailMessageID else {
            // 导航时可能先收到一次空快照，再收到新 scope / tearDown；仍只留游标，不保留活动盒或时钟。
            parkStreamingTail()
            entries.removeAll()
            pendingEvents.removeAll()
            stopClock()
            return
        }
        for entry in Array(entries.values) {
            let shouldBeTail = entry.messageID == tailMessageID
            guard entry.isTail != shouldBeTail else { continue }
            entry.isTail = shouldBeTail
            touch(entry, now: now)
            syncEntry(entry)
        }
        updateClock()
        flushEvents()
    }

    /// 立即对齐全文并停表（仅供明确的「直接显示 / reduceMotion / 跳过排水」场景；**禁止**用于 cell 复用、
    /// 滚出屏幕、尾行临时离屏等生命周期事件）。流式未结束时状态变为完整字典；非流式则立即落定并回调。
    func snapMessage(_ messageID: UUID, now: TimeInterval) {
        guard let entry = entries[messageID] else { return }
        touch(entry, now: now)
        entry.box.snapAll()
        _ = entry.box.consumeSettledEdge()
        evaluate(entry)
        updateClock()
        flushEvents()
    }

    /// 行被移出时间线（窗口裁剪 / 消息删除）：丢弃 box 与待派发事件，**不**发送「全部显示」——清盒不等于
    /// 可见行该放全文。若该行仍可见且仍需揭示，请不要调用本方法（由 LRU 保留进度）。
    func removeMessage(_ messageID: UUID) {
        guard entries.removeValue(forKey: messageID) != nil else { return }
        pendingEvents.removeAll { event in
            switch event {
            case .update(let id, _), .settled(let id):
                return id == messageID
            }
        }
        updateClock()
    }

    /// 窗口裁剪：只丢弃「不在保留集合内且非活跃（非尾条且未揭示）」的 box；尾条与仍在揭示的条目
    /// 即使暂时不在保留集合内也保留，避免滚回时从 0 重播。不发送任何全显回调。
    func pruneMessages(keeping messageIDs: Set<UUID>) {
        var removedAny = false
        for messageID in Array(entries.keys) where !messageIDs.contains(messageID) {
            guard let entry = entries[messageID], !entry.isPinned else { continue }
            entries.removeValue(forKey: messageID)
            removedAny = true
        }
        if removedAny { updateClock() }
    }

    /// 切会话 / 时间线 reset：清空全部 box、停止共享时钟、丢弃待派发事件与诊断计数。
    /// **不**触发任何 `onRevealUpdate` / `onSettled`（不要在会话切换时把未揭示全文当「全显」推给可见行）。
    func reset() {
        if let scope = sessionScope { Self.parkedTails.removeAll { $0.scope == scope } }
        clearEntries()
    }

    private func clearEntries() {
        entries.removeAll()
        pendingEvents.removeAll()
        totalCharactersMismatchCount = 0
        stopClock()
    }

    // MARK: - 时钟推进

    /// 每帧推进（共享 CADisplayLink 回调与单测共用）。`now` 为单调递增时钟（秒，> 0）。
    /// - 只推进 `box.isRevealing` 的条目：调用 `HMStreamRevealBox.frame(unitID: activeUnitID, now:, isStreaming:,
    ///   isTail: true, ...)`（沿用其 queue.advance / policy.advance 逻辑；恒以 isTail true 避免误 snap）；
    /// - 用 `box.revealed` + units 重算字典，状态变化才回调；
    /// - 全部追平/落定后停止共享时钟。
    /// 首帧只建时间基准（dt = 0），与 `HMStreamRevealPolicy` 既有语义一致（首帧不补吐）。
    func tick(now: TimeInterval) {
        guard now.isFinite, now > 0 else { return }
        for entry in Array(entries.values) where entry.box.isRevealing {
            guard let activeUnitID = entry.box.activeUnitID else { continue }
            let previous = entry.box.revealed
            _ = entry.box.frame(unitID: activeUnitID,
                                now: now,
                                isStreaming: entry.isStreaming,
                                isTail: true,
                                onBoundary: {},
                                onFinished: {})
            entry.lastEventNow = now
            if entry.box.revealed != previous { evaluate(entry) }
        }
        updateClock()
        flushEvents()
    }

    /// CADisplayLink 回调（fileprivate：仅本文件代理调用）。
    fileprivate func handleDisplayLinkTick(_ link: CADisplayLink) {
        let now = link.timestamp
        guard now.isFinite, now > 0 else { return }
        tick(now: now)
    }

    // MARK: - 内部：同步 / 求值 / 映射

    /// 把当前 units / isStreaming / isTail / rate / reduceMotion 同步进 box 队列（内部含重分类锚定、
    /// 非尾条/ reduceMotion snap、收口排水与 wasStreaming 粘性），随后求值状态与落定边沿。
    private func syncEntry(_ entry: Entry) {
        entry.box.sync(units: entry.units,
                       revealID: entry.messageID.uuidString,
                       isStreaming: entry.isStreaming,
                       reduceMotion: reduceMotion,
                       isTail: entry.isTail,
                       rate: storedRate)
        // 清掉 box 内部 snap 边沿（本协调器直接用 isStreaming + isRevealing 推导，边沿仅用于防陈旧状态）
        _ = entry.box.consumeSettledEdge()
        evaluate(entry)
    }

    /// 重算并排队状态变化 / 落定事件（不直接回调，由 flushEvents 统一派发）。
    private func evaluate(_ entry: Entry) {
        let state = computeState(for: entry)
        if entry.hasEmittedState {
            if entry.lastEmittedState != state {
                entry.lastEmittedState = state
                pendingEvents.append(.update(entry.messageID, state))
            }
        } else {
            entry.hasEmittedState = true
            entry.lastEmittedState = state
            // 首次即落定的消息（历史/首见即完成）没有视觉变化，不发 nil；只由 onSettled 通知 footer。
            if state != nil {
                pendingEvents.append(.update(entry.messageID, state))
            }
        }
        if entry.isSettled {
            if !entry.settledNotified {
                entry.settledNotified = true
                pendingEvents.append(.settled(entry.messageID))
            }
        } else {
            entry.settledNotified = false
        }
    }

    /// 全局游标 → 每 unit 揭示快照（冻结语义）。
    ///
    /// 规则（与 `HMStreamRevealQueue.progress(of:)` 同口径）：
    /// - 按文档顺序累加**可揭示** unit 的 charCount 得每个 unit 的 startOffset（原子 unit 不消耗字符）；
    /// - 可揭示 unit：`revealed >= startOffset` 才出现，值 = `min(charCount, revealed - startOffset)`（0...charCount）；
    ///   未到达（revealed < startOffset）缺 key 隐藏；
    /// - 原子 unit：`revealed >= startOffset` 才出现，值 0 = 显示完成（glyph 不裁剪，container 首次淡入）；
    /// - 已落定（!isStreaming && !isRevealing）→ nil（全部显示）；
    /// - 流式期间即使已追平（revealed == totalChars）也返回字典（所有已到达 unit 值完整），不返回 nil，
    ///   避免 container 的 appearedAtomicIDs 被 nil 重置导致已有原子块二次淡入。
    private func computeState(for entry: Entry) -> [String: Int]? {
        if entry.isSettled { return nil }
        let revealed = entry.box.revealed
        var state: [String: Int] = [:]
        state.reserveCapacity(min(entry.units.count, (entry.lastEmittedState?.count ?? 0) + 1))
        var offset = 0
        for unit in entry.units {
            guard revealed >= offset else { break }
            if unit.isRevealable {
                state[unit.id] = min(unit.charCount, revealed - offset)
                offset += unit.charCount
            } else {
                state[unit.id] = 0
            }
        }
        return state
    }

    /// 可揭示 units 的字符总量（与 `HMStreamRevealQueue.rebuildOffsets` 的 totalChars 同式）。
    private static func totalCharacters(of units: [HMStreamRevealUnit]) -> Int {
        var total = 0
        for unit in units where unit.isRevealable {
            total += unit.charCount
        }
        return total
    }

    // MARK: - 内部：LRU / 时钟 / 事件派发

    private func touch(_ entry: Entry, now: TimeInterval) {
        accessCounter &+= 1
        entry.lastAccessOrder = accessCounter
        entry.lastEventNow = now
    }

    /// 超出保留上限时按 LRU 淘汰已落定条目；活跃（流式/未追平/尾条）与新保护条目不淘汰，必要时允许临时超限。
    private func evictIfNeeded(protecting protectedID: UUID) {
        guard entries.count > maxRetainedMessages else { return }
        let evictable = entries.values
            .filter { $0.messageID != protectedID && !$0.isPinned }
            .sorted { $0.lastAccessOrder < $1.lastAccessOrder }
        for candidate in evictable {
            guard entries.count > maxRetainedMessages else { break }
            entries.removeValue(forKey: candidate.messageID)
        }
    }

    /// 运行时的 rate / reduceMotion 改变后重同步所有 tracked 消息（幂等；不重置游标、不重播）。
    private func resyncAllEntries() {
        guard !entries.isEmpty else { return }
        for entry in Array(entries.values) {
            syncEntry(entry)
        }
        updateClock()
        flushEvents()
    }

    /// 共享时钟：仅当存在未追平条目时运行；空闲立即 invalidate。
    private func updateClock() {
        if entries.values.contains(where: { $0.box.isRevealing }) {
            startClockIfNeeded()
        } else {
            stopClock()
        }
    }

    private func startClockIfNeeded() {
        guard drivesDisplayLink, displayLink == nil else { return }
        let proxy = HMNativeRevealDisplayLinkProxy()
        proxy.coordinator = self
        let link = CADisplayLink(target: proxy, selector: #selector(HMNativeRevealDisplayLinkProxy.handleDisplayLink(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        displayLink = link
        displayLinkProxy = proxy
    }

    private func stopClock() {
        displayLink?.invalidate()
        displayLink = nil
        displayLinkProxy = nil
    }

    /// 按入队顺序派发回调（主线程同步）。回调内重入公共 API 产生的新事件会追加进队列并继续派发；
    /// 回调内调用 `reset()` 会清空队列并结束本轮派发。
    private func flushEvents() {
        guard !isFlushingEvents else { return }
        isFlushingEvents = true
        defer { isFlushingEvents = false }
        while !pendingEvents.isEmpty {
            let event = pendingEvents.removeFirst()
            switch event {
            case .update(let messageID, let state):
                onRevealUpdate?(messageID, state)
            case .settled(let messageID):
                onSettled?(messageID)
            }
        }
    }
}
