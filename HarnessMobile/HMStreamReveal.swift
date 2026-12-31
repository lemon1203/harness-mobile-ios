import SwiftUI

// MARK: - 流式揭示（build 125：整条消息全局顺序揭示 + 稳态打字节奏 + 生成结束排水）
//
// 机制借自 OpenCode iOS ArrivingText / TranscriptTextReveal 的「完整文本先布局、只改绘制」：
// - 已收到的全文照常解析与布局，未揭示的 glyph 只是不绘制（仍参与排版），因此不重排、不跳行；
// - 整条流式消息是一条全局顺序揭示队列（`HMStreamRevealQueue`）：按最终渲染顺序依次揭示
//   每个 prose 段 / 列表每一行 / 引用；代码 / 表格 / 分隔线是原子块，游标轮到才出现；
// - 只有「当前揭示单元」挂 30fps TimelineView 时钟，按字符前沿推进；块完成后父视图按边界重绘一次，
//   上一块切回普通 Text（完整高度一致），下一块从 0 开始带 hold 逐字；旧块不再 snap 全文；
// - 新到达的块（代码 / 表格 / 分隔线）在游标轮到时做一次性 opacity 淡入；
// - 生成中：稳态 baseRate=28 字符/秒，追赶封顶 maxRate=60 字符/秒（30fps 下每帧 ≤2 字；掉帧时 dt 封顶 0.1s，单帧最多 6 字），
//   不再按 backlog/0.28s 无限提速，也不再到点硬截；
// - 生成结束：未打完的剩余字符（跨块全局总量）进入排水（drain）阶段，按 ≤drainMaxRate 依次打完所有剩余块再切普通 Text；
// - reduceMotion / 离屏 / 消息替换 / 新消息到达 → 立即对齐全文并切普通 Text（不排水）；
// - 历史消息不挂任何时钟、零额外开销。
//
// 注意：不改 `message.text` 真值、不改 SSE / 75ms 批窗、不做每帧 Markdown 重解析（解析仍只在
// `HMMarkdownText` 的 blocks 状态变化时更新；本文件只读已解析好的 AttributedString）。

// MARK: - 纯逻辑策略（Foundation-only，可 unhosted XCTest）

/// 流式揭示前沿策略：`update` 在文本 / 状态变化时调用，`advance(now:)` 每帧调用并返回应显示字符数。
///
/// 节奏参数：
/// - `baseRate` 28 字符/秒：稳态打字速度（30fps 下每帧约 0.9 字，均匀一字一字）；
/// - `maxRate` 60 字符/秒：流式追赶上限（30fps 下每帧 ≤2 字；掉帧时 dt 封顶 0.1s，单帧最多 6 字），不按 backlog 无限提速；
/// - `maxLag` 1.5s：追赶窗口（软目标），到点不再硬截，只保持 maxRate 继续打；
/// - 排水（drain）：生成结束后按 `drainRate`（finish 时按 backlog / drainTarget 定速，封顶 drainMaxRate）
///   把剩余字符稳定打完；
/// - 极端保护：积压 > `hardBacklogLimit`（20,000 字）或最老未揭示字符等待 > `hardLag`（120s）才强制对齐。
///
/// 首帧 / attach：
/// - 首次观察（messageID nil → id）且正在流式：received ≤ `attachThreshold`（120）→ 从 0 开始逐字；
///   received 更大（中途进入一个正在流式的消息）→ 只留尾部 `attachTail`（2）个字从当前位置打完，不重播整段；
/// - 消息替换（非首次的 messageID 变化）、历史（isStreaming == false）、reduceMotion → 立即对齐全文；
/// - 同一消息内换新的揭示目标（新 prose 段 / 新列表行）→ `restart` 从 0 开始。
struct HMStreamRevealPolicy {
    enum Phase {
        case idle
        case streaming
        case draining
    }

    /// 稳态打字速度（字符/秒）。
    static let baseRate: Double = 28
    /// 流式追赶上限（字符/秒）：30fps 下每帧 ≤2 字；掉帧时单帧步长封顶 maxStep=0.1s（单帧最多 6 字）。
    static let maxRate: Double = 60
    /// 追赶窗口（秒，软目标）：超过后保持 maxRate，不硬截。
    static let maxLag: Double = 1.5
    /// 单帧最大时间步长（秒）。
    static let maxStep: Double = 0.1
    /// 距上一帧超过该间隔（秒）视为离屏 / 暂停回来：首帧只建时间基准（dt = 0）。
    static let resumeGap: Double = 0.5
    /// 首次观察时 received 超过该值视为「中途 attach」，不从头重播。
    static let attachThreshold: Int = 120
    /// 中途 attach 时只留尾部这几个字从当前位置打完。
    static let attachTail: Int = 2
    /// 生成结束后排水剩余字符的目标时长（秒）。
    static let drainTarget: Double = 2.0
    /// 排水速率上限（字符/秒）：30fps 下每帧 ≤4 字；掉帧时单帧步长封顶 maxStep=0.1s（单帧最多 12 字）。
    static let drainMaxRate: Double = 120
    /// 极端积压保护：积压超过该字符数才强制对齐（远大于正常回复）。
    static let hardBacklogLimit: Int = 20_000
    /// 极端积压保护：最老未揭示字符等待超过该秒数才强制对齐。
    static let hardLag: Double = 120

    private(set) var messageID: String?
    private(set) var received: Int = 0
    private(set) var revealed: Int = 0
    private(set) var phase: Phase = .idle
    /// 当前 backlog 开始的时间（调用方时钟，秒）；0 表示无 backlog。
    private(set) var backlogSince: TimeInterval = 0
    private(set) var lastTick: TimeInterval = 0
    /// 排水阶段的固定速率（进入排水时按 backlog / drainTarget 定速）。
    private(set) var drainRate: Double = 0
    /// 进入排水阶段的时刻（调用方时钟）；0 = 尚未开始。hardLag 在排水阶段从此刻起算，
    /// 而不是从最老未揭示字符的到达时间起算（长高速流下后者天然 >120s，会在排水首帧整块对齐）。
    private(set) var drainSince: TimeInterval = 0
    private var carry: Double = 0

    var isActive: Bool { phase != .idle }
    var isDraining: Bool { phase == .draining }
    var hasBacklog: Bool { revealed < received }

    /// 记录收到的字符数与运行状态；返回当前应显示的字符数。
    @discardableResult
    mutating func update(received newReceived: Int, messageID newMessageID: String,
                         isStreaming: Bool, reduceMotion: Bool) -> Int {
        let clamped = max(0, newReceived)
        if newMessageID != messageID {
            let firstObservation = messageID == nil
            messageID = newMessageID
            received = clamped
            phase = .idle
            backlogSince = 0
            lastTick = 0
            carry = 0
            drainRate = 0
            drainSince = 0
            if firstObservation && isStreaming && !reduceMotion {
                // 正常新消息从 0 逐字；首次观察就有大段文本（中途进入正在流式的消息）→
                // 只留尾部少量字从当前位置打完，不重播整段。
                revealed = clamped > Self.attachThreshold ? max(0, clamped - Self.attachTail) : 0
                phase = .streaming
                return revealed
            }
            revealed = clamped
        } else {
            received = clamped
            if revealed > clamped { revealed = clamped }
        }
        if reduceMotion {
            revealed = clamped
            phase = .idle
            backlogSince = 0
            carry = 0
            drainRate = 0
            drainSince = 0
            return revealed
        }
        if isStreaming {
            phase = .streaming
            return revealed
        }
        // 非流式（历史 / 已完成且未走排水）：立即对齐全文。
        revealed = clamped
        phase = .idle
        backlogSince = 0
        carry = 0
        drainRate = 0
        drainSince = 0
        return revealed
    }

    /// 同一消息内出现新的揭示目标（新 prose 段 / 新列表行）：从 0 开始逐字，不套用中途 attach 启发式。
    mutating func restart(received newReceived: Int, messageID newMessageID: String) {
        messageID = newMessageID
        received = max(0, newReceived)
        revealed = 0
        phase = .streaming
        backlogSince = 0
        lastTick = 0
        carry = 0
        drainRate = 0
        drainSince = 0
    }

    /// 生成结束：还有未揭示字符 → 进入排水（限速打完，约 drainTarget 秒）；
    /// reduceMotion / 已对齐 / 消息替换 → 立即对齐并停表。
    @discardableResult
    mutating func finish(received newReceived: Int, messageID newMessageID: String, reduceMotion: Bool) -> Int {
        let clamped = max(0, newReceived)
        if newMessageID != messageID {
            messageID = newMessageID
            received = clamped
            revealed = clamped
            phase = .idle
            backlogSince = 0
            lastTick = 0
            carry = 0
            drainRate = 0
            drainSince = 0
            return revealed
        }
        received = clamped
        if revealed > clamped { revealed = clamped }
        if reduceMotion || revealed >= clamped {
            revealed = clamped
            phase = .idle
            backlogSince = 0
            carry = 0
            drainRate = 0
            drainSince = 0
            return revealed
        }
        if phase != .draining {
            phase = .draining
            drainSince = 0
            // 进入排水时定速：剩余积压 / drainTarget，下限 baseRate、上限 drainMaxRate。
            // 之后不再按积压重算（线性打完，不会因分母变小而指数拖尾）。
            drainRate = min(Self.drainMaxRate,
                            max(Self.baseRate, Double(clamped - revealed) / Self.drainTarget))
        }
        return revealed
    }

    /// 立即对齐全文并停表（离屏 / reduceMotion / 切会话 / 新消息 / 消息替换）。
    mutating func snap(received newReceived: Int, messageID newMessageID: String) {
        messageID = newMessageID
        received = max(0, newReceived)
        revealed = received
        phase = .idle
        backlogSince = 0
        lastTick = 0
        carry = 0
        drainRate = 0
        drainSince = 0
    }

    /// 仅移动已揭示游标（Markdown 重分类后把全局游标锚定到新揭示单元边界）；不改变阶段 / 速率。
    /// 游标到达 received 时清理积压计时与 carry（排水阶段随之停表）。
    mutating func reanchor(revealed newRevealed: Int) {
        let clamped = min(received, max(0, newRevealed))
        guard clamped != revealed else { return }
        revealed = clamped
        carry = 0
        if revealed >= received {
            backlogSince = 0
            if phase == .draining {
                phase = .idle
                drainRate = 0
                drainSince = 0
            }
        }
    }

    /// 每帧推进。`now` 为单调递增的墙钟秒（TimelineView 的 `context.date.timeIntervalSinceReferenceDate`）。
    /// 距上一帧超过 `resumeGap` 的首帧只建时间基准（dt = 0）；其余帧按 min(gap, maxStep) 推进。
    /// 返回值单调不减、不超过 received。
    @discardableResult
    mutating func advance(now: TimeInterval) -> Int {
        guard phase != .idle else { return revealed }
        guard received > revealed else {
            backlogSince = 0
            carry = 0
            lastTick = now
            if phase == .draining {
                phase = .idle
                drainRate = 0
                drainSince = 0
            }
            return revealed
        }
        let previous = lastTick
        lastTick = now
        if backlogSince == 0 || now < backlogSince { backlogSince = now }
        if phase == .draining && drainSince == 0 { drainSince = now }
        let elapsed = now - backlogSince
        let backlog = received - revealed
        // 极端保护：
        // - 积压超过 hardBacklogLimit（20,000 字）→ 任何阶段都强制对齐；
        // - hardLag（120s）只在排水阶段、从进入排水的时刻起算：屏幕内流式（streaming）不因等待时间硬截 ——
        //   上游再快也只是保持 maxRate 限速打字，剩余积压交给生成结束后的排水，不在第 120 秒整块跳出。
        if backlog > Self.hardBacklogLimit
            || (phase == .draining && drainSince > 0 && now - drainSince > Self.hardLag) {
            revealed = received
            backlogSince = 0
            carry = 0
            drainRate = 0
            drainSince = 0
            phase = .idle
            return revealed
        }
        // 首帧只建时间基准：previous == 0（刚对齐 / 刚 snap / 新目标 restart）或距上一帧超过 resumeGap
        // （离屏回来、暂停后恢复、大跳帧）时 dt = 0 —— 不把整段停顿算进第一帧。
        // 其余帧按 min(gap, maxStep) 推进：低帧率（如 8.3fps，gap≈0.12s）也每帧推进且单帧步长封顶。
        let gap = now - previous
        let dt: Double = previous > 0 && gap > 0 ? (gap > Self.resumeGap ? 0 : min(gap, Self.maxStep)) : 0
        let rate: Double
        switch phase {
        case .streaming:
            // 追赶窗口内按积压平滑提速到上限；超过窗口后保持 maxRate（不硬截、不再提速）。
            let remaining = max(Self.maxLag - elapsed, 0.25)
            rate = min(Self.maxRate, max(Self.baseRate, Double(backlog) / remaining))
        case .draining:
            // 排水：进入排水时已定速（见 finish），仍限速，不一帧倒完整段。
            rate = drainRate > 0 ? drainRate : Self.baseRate
        case .idle:
            rate = Self.baseRate
        }
        let amount = dt * rate + carry
        let whole = Int(amount)
        carry = amount - Double(whole)
        if whole > 0 {
            revealed = min(received, revealed + whole)
        }
        if revealed >= received {
            backlogSince = 0
            carry = 0
            if phase == .draining {
                phase = .idle
                drainRate = 0
                drainSince = 0
            }
        }
        return revealed
    }
}

// MARK: - 跨块全局揭示队列（纯逻辑，可 unhosted XCTest）

/// 揭示队列单元：按最终渲染顺序排列。
/// - 可揭示单元（prose / 列表每行 / 引用）：`charCount` 为可见字符数，逐字揭示；
/// - 原子单元（代码块 / 表格 / 分隔线）：`charCount = 0`，游标轮到（`revealed >= startOffset`）时整块出现。
struct HMStreamRevealUnit: Equatable {
    let id: String
    let isRevealable: Bool
    let charCount: Int

    init(id: String, isRevealable: Bool, charCount: Int = 0) {
        self.id = id
        self.isRevealable = isRevealable
        self.charCount = max(0, charCount)
    }
}

/// 单元在当前全局游标下的状态：未轮到（不渲染）/ 正在逐字（挂揭示视图）/ 已完成（普通 Text / 整块可见）。
enum HMStreamRevealUnitProgress: Equatable {
    case hidden
    case revealing
    case complete
}

/// 整条流式消息的全局顺序揭示队列（纯逻辑，Foundation-only，可 unhosted XCTest）。
///
/// 设计（build 125，替换「只追最后一个可揭示块」模型）：
/// - 所有可揭示单元共享同一条全局字符流：`received` = 所有可揭示单元字符总数，
///   `revealed` = 全局已揭示字符数；节奏 / 首帧 / attach / 排水 / 极端保护全部沿用 `HMStreamRevealPolicy`；
/// - 跨块 backlog = `received - revealed`（全部未揭示字符总量），不会只看当前块；
/// - 游标之前的单元完整显示；当前单元按 `revealed - startOffset` 逐字；之后的单元不显示；
/// - 原子单元不消耗字符，`revealed >= startOffset`（游标轮到）时整块出现，不提前、不跳过；
/// - 新块到达 / 文本追加只增长 `received`，已揭示进度保持不变（旧块不再 snap 全文）；
/// - snap（reduceMotion / 离屏 / 新消息到达 / 历史 / 消息身份变化）→ `revealed = received`，全文立即可见。
struct HMStreamRevealQueue {
    private(set) var units: [HMStreamRevealUnit] = []
    private(set) var startOffsets: [Int] = []
    private(set) var indexByID: [String: Int] = [:]
    private(set) var totalChars: Int = 0
    private(set) var policy = HMStreamRevealPolicy()
    private(set) var revealID: String = ""
    private(set) var hasSynced = false

    var revealed: Int { policy.revealed }
    /// 仍有未揭示字符（流式 / 排水进行中）→ true；全部对齐 / 非流式 → false。
    var isRevealing: Bool { policy.revealed < totalChars }
    var isDraining: Bool { policy.isDraining }

    /// 当前应逐字揭示的单元 id（第一个尚未完成的 revealable 单元）；全部完成时为 nil。
    var activeUnitID: String? {
        let cursor = policy.revealed
        guard cursor < totalChars else { return nil }
        for (index, unit) in units.enumerated() where unit.isRevealable && unit.charCount > 0 {
            if startOffsets[index] + unit.charCount > cursor { return unit.id }
        }
        return nil
    }

    func startOffset(of unitID: String) -> Int? {
        guard let index = indexByID[unitID] else { return nil }
        return startOffsets[index]
    }

    /// 单元内已揭示字符数（0...charCount）；原子单元恒为 0。
    func revealedInUnit(_ unitID: String) -> Int {
        guard let index = indexByID[unitID] else { return 0 }
        let unit = units[index]
        guard unit.isRevealable else { return 0 }
        return min(unit.charCount, max(0, policy.revealed - startOffsets[index]))
    }

    /// 单元进度：原子单元只可能 hidden / complete；可揭示单元三段式。
    func progress(of unitID: String) -> HMStreamRevealUnitProgress {
        guard let index = indexByID[unitID] else { return .complete }
        let unit = units[index]
        let start = startOffsets[index]
        guard unit.isRevealable else {
            return policy.revealed >= start ? .complete : .hidden
        }
        // 先判是否轮到（游标到达 start），再判 0 字 / 已打完：
        // 零字可揭示单元在游标到达前不得提前渲染（否则后置的列表 marker 等会提前露出）。
        if policy.revealed < start { return .hidden }
        if unit.charCount <= 0 || policy.revealed >= start + unit.charCount { return .complete }
        return .revealing
    }

    /// 旧单元映射下的锚点：最后一个已揭示字符所在的可揭示单元（含该单元内进度与起始偏移）。
    private struct Anchor {
        let id: String
        let intra: Int
        let start: Int
    }

    /// 旧映射下最后一个已揭示字符所在的可揭示单元；revealed == 0 → nil。
    private func currentAnchor() -> Anchor? {
        let cursor = policy.revealed
        guard cursor > 0 else { return nil }
        var anchor: Anchor?
        for (index, unit) in units.enumerated() where unit.isRevealable && unit.charCount > 0 {
            let start = startOffsets[index]
            guard start < cursor else { break }
            anchor = Anchor(id: unit.id, intra: min(unit.charCount, cursor - start), start: start)
        }
        return anchor
    }

    /// 把旧游标映射到新单元映射：
    /// - 锚定单元仍在 → 保留单元内进度并贴到其新长度（不溢出到下一单元，新单元从 0 开始）；
    /// - 锚定单元被重分类替换 → 回落到旧锚点之前的已揭示前缀（`anchor.start`），
    ///   保证重分类后新出现的单元不继承别人的已揭示字数。
    private func mappedRevealed(_ anchor: Anchor?) -> Int {
        guard let anchor else { return 0 }
        if let index = indexByID[anchor.id], units[index].isRevealable {
            return startOffsets[index] + min(anchor.intra, units[index].charCount)
        }
        return min(anchor.start, totalChars)
    }

    /// 同步队列（由 `HMMarkdownText` 在 body 求值时调用；幂等，不写 SwiftUI 状态）。
    /// - 消息身份变化 / 首次观察：交给 `policy.update`（首次流式从 0 或只留尾部 attach；替换 / 历史对齐全文）；
    /// - reduceMotion / 非尾条（新消息到达）：立即对齐全文；
    /// - 流式中：保留已揭示进度，只更新 received；
    /// - 生成结束且此前仍在揭示：进入 / 继续排水（按全局积压定速）；
    /// - 本来已对齐的非流式消息（历史文本原地更新）：直接对齐到新全文，不误触发动画。
    mutating func sync(units newUnits: [HMStreamRevealUnit], revealID newID: String,
                       isStreaming: Bool, reduceMotion: Bool, isTail: Bool) {
        let replaced = !hasSynced || newID != revealID
        let wasRevealing = policy.revealed < totalChars
        // 游标锚定（P2-1）：Markdown 重分类会改变单元列表与字符总量；
        // 只存全局整数会让新出现的单元继承别人的已揭示字数（例如列表首行提前露出前 2 字）。
        let anchor = replaced ? nil : currentAnchor()
        units = newUnits
        rebuildOffsets()
        if replaced {
            revealID = newID
            hasSynced = true
            policy.update(received: totalChars, messageID: newID, isStreaming: isStreaming, reduceMotion: reduceMotion)
            if reduceMotion || !isTail {
                policy.snap(received: totalChars, messageID: newID)
            }
            return
        }
        policy.reanchor(revealed: mappedRevealed(anchor))
        if reduceMotion || !isTail {
            policy.snap(received: totalChars, messageID: newID)
        } else if isStreaming {
            policy.update(received: totalChars, messageID: newID, isStreaming: true, reduceMotion: false)
        } else if wasRevealing {
            policy.finish(received: totalChars, messageID: newID, reduceMotion: false)
        } else {
            policy.snap(received: totalChars, messageID: newID)
        }
    }

    /// 每帧推进全局字符前沿；`isStreaming == false` 时走排水（finish + 限速打完）。返回全局 revealed。
    @discardableResult
    mutating func advance(isStreaming: Bool, now: TimeInterval) -> Int {
        guard hasSynced else { return policy.revealed }
        if isStreaming {
            policy.update(received: totalChars, messageID: revealID, isStreaming: true, reduceMotion: false)
        } else {
            policy.finish(received: totalChars, messageID: revealID, reduceMotion: false)
        }
        return policy.advance(now: now)
    }

    /// 立即对齐全文并停表（离屏 / 新消息到达）。
    mutating func snapAll() {
        guard hasSynced else { return }
        policy.snap(received: totalChars, messageID: revealID)
    }

    /// 同一消息内新的揭示目标从 0 重新开始（仅兼容单目标路径；队列路径直接使用全局游标）。
    mutating func restart() {
        guard hasSynced else { return }
        policy.restart(received: totalChars, messageID: revealID)
    }

    private mutating func rebuildOffsets() {
        startOffsets.removeAll(keepingCapacity: true)
        indexByID.removeAll(keepingCapacity: true)
        var offset = 0
        for (index, unit) in units.enumerated() {
            startOffsets.append(offset)
            indexByID[unit.id] = index
            if unit.isRevealable { offset += unit.charCount }
        }
        totalChars = offset
    }
}

// MARK: - 每帧状态盒（引用语义）

/// 每帧状态盒（引用语义）：由 `HMMarkdownText` 以 @State 持有，跨「流式 → 排水 → 普通 Text」存活。
/// TimelineView 闭包在 body 求值期间推进队列，不写 SwiftUI `@State`（避免
/// "Modifying state during view update"），也不触发额外视图失效。无全局单例、无定时器。
/// 队列 / 游标由纯逻辑 `HMStreamRevealQueue` 承载；本类只负责回调去重与异步通知。
final class HMStreamRevealBox {
    private var queue = HMStreamRevealQueue()
    private var finishedNotified = false
    private var boundaryScheduled = false
    private var settledEdge = false
    private var legacyKey: String?

    /// 是否仍有未揭示字符（流式 / 排水）；全部对齐后为 false。
    var isRevealing: Bool { queue.isRevealing }
    /// 全局已揭示字符数（跨所有可揭示单元）。
    var revealed: Int { queue.revealed }
    /// 当前应逐字揭示的单元 id；全部完成为 nil。
    var activeUnitID: String? { queue.activeUnitID }

    func progress(of unitID: String) -> HMStreamRevealUnitProgress { queue.progress(of: unitID) }

    /// 由 `HMMarkdownText` 在 body 求值时同步整个队列（幂等；不写 SwiftUI 状态）。
    func sync(units: [HMStreamRevealUnit], revealID: String, isStreaming: Bool,
              reduceMotion: Bool, isTail: Bool) {
        let wasRevealing = queue.isRevealing
        queue.sync(units: units, revealID: revealID, isStreaming: isStreaming,
                   reduceMotion: reduceMotion, isTail: isTail)
        // body 级 snap 边沿（排水期间切 reduceMotion / 新消息到达 / 消息身份变化 / 重分类追平）：
        // 没有 isStreaming 变化也没有 revealTick，父视图据此补一次 settled 通知。
        if wasRevealing && !queue.isRevealing { settledEdge = true }
        boundaryScheduled = false
        if isStreaming || queue.isRevealing { finishedNotified = false }
    }

    /// 消费一次「revealing → 落定」边沿（每次同步最多一次；由 `HMMarkdownText` 在 body 同步后调用）。
    func consumeSettledEdge() -> Bool {
        let edge = settledEdge
        settledEdge = false
        return edge
    }

    /// 当前揭示单元每帧调用：推进全局字符前沿并返回该单元已揭示字符数。
    /// - 离屏 / 新消息到达（`isTail == false`）→ 整条消息立即对齐全文并通知父视图重绘；
    /// - 当前单元完成（activeUnitID 变化）→ 异步通知父视图切下一块（或显示尾部原子块）；
    /// - 排水排完（activeUnitID == nil 且 !isStreaming）→ 异步通知 `onFinished`。
    func frame(unitID: String, now: TimeInterval, isStreaming: Bool, isTail: Bool,
               onBoundary: @escaping () -> Void, onFinished: @escaping () -> Void) -> Int {
        if !isTail {
            queue.snapAll()
            scheduleBoundary(onBoundary)
            return queue.revealedInUnit(unitID)
        }
        guard unitID == queue.activeUnitID else { return queue.revealedInUnit(unitID) }
        let before = queue.activeUnitID
        queue.advance(isStreaming: isStreaming, now: now)
        if queue.activeUnitID != before {
            if queue.activeUnitID == nil, !isStreaming {
                notifyFinishedOnce(onFinished)
            } else {
                scheduleBoundary(onBoundary)
            }
        }
        return queue.revealedInUnit(unitID)
    }

    /// 揭示视图离屏：仅当消失的正是当前揭示单元时整条消息对齐全文并通知父视图重绘。
    /// 完成切块导致的旧视图消失（activeUnitID 已前进）不会触发，旧块不 snap。
    func noteDisappear(unitID: String, onBoundary: @escaping () -> Void) {
        guard unitID == queue.activeUnitID else { return }
        queue.snapAll()
        scheduleBoundary(onBoundary)
    }

    /// 立即对齐全文并停表（揭示器每帧回调里的 reduceMotion 兜底；不依赖父视图先重绘）。
    /// 若此前仍在揭示，留下一次 settled 边沿：即使没有 isStreaming 变化 / revealTick，
    /// 父视图（HMMarkdownText）下一次 body 同步或 onChange(reduceMotion) 仍会补 onRevealSettled。
    /// 已落定后重复调用不重复置边沿；`finishedNotified` 保持不变（排水未走完时由该边沿承担收尾，
    /// 后续流式恢复会由 `sync` 重新武装通知）。
    func snapAll() {
        let wasRevealing = queue.isRevealing
        queue.snapAll()
        if wasRevealing && !queue.isRevealing { settledEdge = true }
    }

    private func scheduleBoundary(_ handler: @escaping () -> Void) {
        guard !boundaryScheduled else { return }
        boundaryScheduled = true
        DispatchQueue.main.async(execute: handler)
    }

    /// 排水完成通知（异步、仅一次）：父视图据此把揭示内容切回普通 Text。
    func notifyFinishedOnce(_ handler: @escaping () -> Void) {
        guard !finishedNotified else { return }
        finishedNotified = true
        DispatchQueue.main.async(execute: handler)
    }

    // MARK: - 兼容单目标 API（既有纯逻辑测试 / 单目标调用）

    /// 流式推进单个目标。`proseKey` 变化（同一消息内新的揭示目标）→ 从 0 重新逐字。
    func advance(proseKey: String, received: Int, messageID: String, now: TimeInterval, reduceMotion: Bool) -> Int {
        legacyPrepare(key: proseKey, received: received, messageID: messageID,
                      isStreaming: true, reduceMotion: reduceMotion)
        return queue.advance(isStreaming: true, now: now)
    }

    /// 生成结束后的排水：按限速把剩余字符打完；revealed >= received（或 reduceMotion）时结束揭示。
    func drain(proseKey: String, received: Int, messageID: String, now: TimeInterval, reduceMotion: Bool) -> Int {
        legacyPrepare(key: proseKey, received: received, messageID: messageID,
                      isStreaming: false, reduceMotion: reduceMotion)
        return queue.advance(isStreaming: false, now: now)
    }

    /// 立即对齐全文并停表（只作用于状态盒当前服务的目标；旧目标的延迟调用不会打回新目标）。
    func snap(proseKey: String, received: Int, messageID: String) {
        guard legacyKey == nil || legacyKey == proseKey else { return }
        legacyKey = proseKey
        queue.sync(units: [HMStreamRevealUnit(id: proseKey, isRevealable: true, charCount: received)],
                   revealID: messageID, isStreaming: false, reduceMotion: true, isTail: true)
    }

    private func legacyPrepare(key: String, received: Int, messageID: String,
                               isStreaming: Bool, reduceMotion: Bool) {
        let unit = HMStreamRevealUnit(id: key, isRevealable: true, charCount: received)
        let keyChanged = legacyKey != nil && legacyKey != key
        let messageChanged = !queue.hasSynced || queue.revealID != messageID
        legacyKey = key
        queue.sync(units: [unit], revealID: messageID, isStreaming: isStreaming,
                   reduceMotion: reduceMotion, isTail: true)
        if keyChanged && !messageChanged && !reduceMotion {
            queue.restart()
        }
    }
}

// MARK: - glyph 前沿渲染器

/// 流式 prose 的 run 分块标签（每 ≤32 字符一块）：只让 `TextRenderer` 看到小块 run，不参与排版。
/// 属性值不同才会拆 run，所以带 index。
nonisolated struct HMStreamRevealChunk: TextAttribute {
    var index: Int
}

/// 只绘制读序前 `revealed` 个 glyph / run slice 的 `TextRenderer`。
/// 布局仍由完整文本决定（未揭示的 glyph 不绘制但占位），每帧只换 `revealed` 一个 Int：
/// 不重建 AttributedString、不重排、不触发 Markdown 重解析。
/// 已完全揭示的 run 走 `draw(run)` 快路径；只有前沿所在的单个 run 逐 slice 绘制。
/// 调用方（`HMStreamChunkedText`）把流式文本按 ≤32 字符切块并打上 `HMStreamRevealChunk` 标签，
/// 因此前沿 run 很小：每帧绘制调用数 ≈ 已揭示块数 + ≤32，不会随长段落退化成 O(已揭示字符数) 次逐字绘制。
nonisolated struct HMStreamFrontierRenderer: TextRenderer {
    var revealed: Int

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        guard revealed > 0 else { return }
        var seen = 0
        for line in layout {
            for run in line {
                let count = run.count
                if seen + count <= revealed {
                    context.draw(run)
                    seen += count
                    continue
                }
                guard seen < revealed else { return }
                var remaining = revealed - seen
                for slice in run {
                    guard remaining > 0 else { break }
                    context.draw(slice)
                    remaining -= 1
                }
                return
            }
        }
    }
}

// MARK: - 公共输入 / 文本渲染

/// 流式揭示的公共输入：由 `HMMarkdownText` 组装，正文 / 列表行 / 引用共用。
struct HMStreamRevealParams {
    let box: HMStreamRevealBox
    let revealID: String
    /// 该条 ChatMessage 的 UUID（仅 MessageBubble 路径提供）：用于「新消息到达 → 立即结束排水」判定。
    let trackedTailID: UUID?
    /// 揭示单元身份：prose / 引用用渲染项 id，列表用 "渲染项 id#行号"（全局队列中的单元 id）。
    let key: String
    /// 该单元在全局字符流中的起始偏移（由 `HMMarkdownText` 的渲染计划计算）。
    let startOffset: Int
    /// 该单元可见字符数（不含尾部 lineHold）。
    let charCount: Int
    let isStreaming: Bool
    let reduceMotion: Bool
    /// 当前单元完成、父视图需要切到下一块（或显示尾部原子块）时异步回调一次。
    let onBoundary: () -> Void
    /// 排水全部完成（或已对齐全文）时异步回调一次。
    let onFinished: () -> Void
}

/// 尾行 hold：6 组 ZWSP + WORD JOINER（零宽）。只追加在渲染串尾部，不改写 `text` 原文与缓存键。
enum HMStreamLineHold {
    static let text = String(repeating: "\u{200B}\u{2060}", count: 6)
    /// 由 `text` 推导的 grapheme 数（6 组 × 2 = 12），用于从可见字符数里扣减。
    static let characterCount = HMStreamLineHold.text.count
}

/// 把 AttributedString 按 chunkSize 个字符切成带 `HMStreamRevealChunk` 标签的片段，再平衡拼接成一个 Text。
/// 目的：让 `TextRenderer` 看到的 run 以 ≤ chunkSize 字符为界 —— 已揭示的 run 一次 `draw(run)`，
/// 只有前沿所在的小 run 逐 slice 绘制，避免长段落每帧 O(已揭示字符数) 次逐字绘制。
/// 文本内容与排版属性（字体 / 颜色 / 行内代码底 / 链接）原样保留。
enum HMStreamChunkedText {
    static func make(_ attributed: AttributedString, chunkSize: Int = 32) -> Text {
        let characters = attributed.characters
        guard !characters.isEmpty else { return Text(verbatim: "") }
        var parts: [Text] = []
        parts.reserveCapacity(characters.count / chunkSize + 1)
        var cursor = characters.startIndex
        var chunk = 0
        while cursor < characters.endIndex {
            let next = characters.index(cursor, offsetBy: chunkSize, limitedBy: characters.endIndex) ?? characters.endIndex
            parts.append(Text(AttributedString(attributed[cursor..<next]))
                .customAttribute(HMStreamRevealChunk(index: chunk)))
            cursor = next
            chunk += 1
        }
        return concatenated(parts)
    }

    /// 平衡拼接（两两合并）。SwiftUI 的 Text 拼接是嵌套解析的：逐个折叠会形成与片段数同深的链，
    /// 长回复可能压爆主线程 1MB 栈（对齐 OpenCode `Text.concatenated` 的修复）；两两合并深度 log2(n)。
    static func concatenated(_ parts: [Text]) -> Text {
        guard !parts.isEmpty else { return Text(verbatim: "") }
        var level = parts
        while level.count > 1 {
            var next: [Text] = []
            next.reserveCapacity((level.count + 1) / 2)
            var index = level.startIndex
            while index < level.endIndex {
                let after = level.index(after: index)
                if after < level.endIndex {
                    next.append(Text("\(level[index])\(level[after])"))
                } else {
                    next.append(level[index])
                }
                index = level.index(index, offsetBy: 2, limitedBy: level.endIndex) ?? level.endIndex
            }
            level = next
        }
        return level[0]
    }
}

/// 一段可揭示文本：`reveal == nil` 时走普通 Text（历史 / 完成 / 非揭示目标）；否则走 glyph 前沿揭示。
/// 揭示时在渲染串尾部追加零宽 hold（字体与正文一致，只稳定尾行折行、不改布局度量）。
struct HMStreamRevealText: View {
    let attributed: AttributedString
    let lineSpacing: CGFloat
    let holdFont: Font
    let reveal: HMStreamRevealParams?

    var body: some View {
        if let reveal {
            HMStreamRevealProse(text: HMStreamChunkedText.make(held()),
                                charCount: reveal.charCount,
                                revealID: reveal.revealID,
                                trackedTailID: reveal.trackedTailID,
                                proseKey: reveal.key,
                                lineSpacing: lineSpacing,
                                reduceMotion: reveal.reduceMotion,
                                isStreaming: reveal.isStreaming,
                                box: reveal.box,
                                onBoundary: reveal.onBoundary,
                                onFinished: reveal.onFinished)
        } else {
            Text(attributed)
                .lineSpacing(lineSpacing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 尾部追加零宽 hold：必须显式用正文同一字体，否则 Text 会退回环境默认 `.body`
    /// （17pt 且随 Dynamic Type 缩放），小号字号或大号 Dynamic Type 下会把尾行撑高、完成帧回落。
    private func held() -> AttributedString {
        var result = attributed
        var hold = AttributedString(HMStreamLineHold.text)
        hold.font = holdFont
        result.append(hold)
        return result
    }
}

// MARK: - 揭示视图（当前揭示单元）

/// 当前揭示单元的流式视图：完整 Text 照常布局，只按字符前沿绘制。
/// 由 `HMMarkdownText` 只挂载到「当前揭示单元」（全局顺序队列的游标所在块）；
/// 块完成后父视图把它切回普通 Text，并给下一块挂载新的揭示视图（父视图只按块边界重绘一次）。
/// 时钟只属于这一个 Text：`.animation(minimumInterval: 1/30, paused:)`，不驱动整条时间线。
struct HMStreamRevealProse: View {
    /// 已按 ≤32 字符切块、带 `HMStreamRevealChunk` 标签的完整文本（含尾部 lineHold）。
    /// 完整文本由调用方每次块边界 / flush 构造一次；每帧只换 renderer 的 revealed，不重建 Text。
    let text: Text
    /// 该单元可见字符数（不含尾部 lineHold 的零宽字符）：追平后暂停时钟 + 排水完成判定。
    let charCount: Int
    let revealID: String
    let trackedTailID: UUID?
    let proseKey: String
    let lineSpacing: CGFloat
    let reduceMotion: Bool
    /// true：生成中（流式推进）；false：生成已结束（排水剩余字符，完成后回调 onFinished）。
    let isStreaming: Bool
    let box: HMStreamRevealBox
    let onBoundary: () -> Void
    let onFinished: () -> Void
    /// 时间线最后一条消息 id（ChatView 注入）：不是尾条（新消息到达）时立即对齐、结束排水。
    @Environment(\.hmStreamTailMessageID) private var streamTailMessageID
    @State private var onScreen = true
    /// 已追平的 `charCount`：与当前 `charCount` 相等时暂停 30fps 时钟，避免等待下一批 token /
    /// 工具调用期间空转重绘。文本再增长时 `charCount` 变化 → 立即恢复时钟；
    /// 追平翻转只异步写一次 @State（不是每帧），不参与逐帧逻辑。
    @State private var settledCount = -1

    /// 时钟是否运行：追平后暂停（不空转）；但生成结束（`isStreaming == false`）时即使已追平也要跑，
    /// 保证完成帧至少执行一次排水推进（零积压时立即通知父视图切回普通 Text）。
    private var running: Bool {
        onScreen && !reduceMotion && (settledCount != charCount || !isStreaming)
    }

    private var isTail: Bool {
        guard let tail = streamTailMessageID, let tracked = trackedTailID else { return true }
        return tail == tracked
    }

    /// 显式 internal init：`@State private` 存储属性会让合成的 memberwise init 变成 private，
    /// 这里只暴露渲染所需的输入（onScreen / settledCount 走默认值）。
    init(text: Text, charCount: Int, revealID: String, trackedTailID: UUID?, proseKey: String,
         lineSpacing: CGFloat, reduceMotion: Bool, isStreaming: Bool, box: HMStreamRevealBox,
         onBoundary: @escaping () -> Void, onFinished: @escaping () -> Void) {
        self.text = text
        self.charCount = charCount
        self.revealID = revealID
        self.trackedTailID = trackedTailID
        self.proseKey = proseKey
        self.lineSpacing = lineSpacing
        self.reduceMotion = reduceMotion
        self.isStreaming = isStreaming
        self.box = box
        self.onBoundary = onBoundary
        self.onFinished = onFinished
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !running)) { context in
            let now = context.date.timeIntervalSinceReferenceDate
            let revealed = revealValue(now: now)
            let _ = scheduleSettledIfNeeded(revealed: revealed)
            text
                .lineSpacing(lineSpacing)
                .textRenderer(HMStreamFrontierRenderer(revealed: revealed))
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 流式 / 排水期间这一段不可选中（避免选中尚未绘制的 glyph）；切回普通 Text 后恢复可选中。
        .textSelection(.disabled)
        .onAppear { onScreen = true }
        .onDisappear {
            onScreen = false
            // 仅当消失的正是当前揭示单元（离屏 / 被移除）才整条对齐；完成切块导致的旧视图消失不触发。
            box.noteDisappear(unitID: proseKey, onBoundary: onBoundary)
        }
        .onChange(of: isStreaming) { _, streaming in
            guard !streaming else { return }
            // 生成结束：不等暂停中的 TimelineView 是否重算内容闭包，立刻推进一次排水；
            // 零积压时这次调用直接通知父视图切普通 Text，有积压则交由 30fps 时钟继续打完。
            let value = revealValue(now: Date().timeIntervalSinceReferenceDate)
            if value >= charCount { box.notifyFinishedOnce(onFinished) }
        }
    }

    /// 每帧取值：流式推进 / 生成结束排水；reduceMotion 或新消息到达（本消息不再是尾条）→ 立即对齐。
    private func revealValue(now: TimeInterval) -> Int {
        if reduceMotion {
            box.snapAll()
            return charCount
        }
        let value = box.frame(unitID: proseKey, now: now, isStreaming: isStreaming, isTail: isTail,
                              onBoundary: onBoundary, onFinished: onFinished)
        if value >= charCount, !isStreaming {
            box.notifyFinishedOnce(onFinished)
        }
        return value
    }

    /// 追平翻转时异步写一次 `settledCount`（不是每帧、不在 body 求值期写状态），让时钟暂停。
    /// 捕获的 `charCount` 若已过期（又来了新文本），下轮 `running` 仍为 true，会自动继续。
    private func scheduleSettledIfNeeded(revealed: Int) {
        guard revealed >= charCount, settledCount != charCount else { return }
        DispatchQueue.main.async {
            if settledCount != charCount { settledCount = charCount }
        }
    }
}

// MARK: - 新到达块的淡入

/// 流式期间记录已出现过的渲染项 id（引用语义，避免 body 求值写 SwiftUI 状态）。
final class HMStreamArrivalTracker {
    private var seen: Set<String> = []

    /// 返回 true 表示该渲染项首次出现（仅流式期间）；非流式 / 已见过返回 false。
    func arrive(_ id: String, streaming: Bool) -> Bool {
        guard streaming else { return false }
        return seen.insert(id).inserted
    }

    func reset() { seen.removeAll() }
}

/// 新到达块的一次性淡入：仅 opacity（0→1，0.18s）与 2pt 视觉偏移，不改布局；
/// 已存在块（arriving == false）不触发任何动画；reduceMotion 时直接显示。
struct HMBlockArrivalFade<Content: View>: View {
    let arriving: Bool
    let reduceMotion: Bool
    @ViewBuilder let content: () -> Content
    @State private var settled = false

    init(arriving: Bool, reduceMotion: Bool, @ViewBuilder content: @escaping () -> Content) {
        self.arriving = arriving
        self.reduceMotion = reduceMotion
        self.content = content
    }

    var body: some View {
        content()
            .opacity(arriving && !settled && !reduceMotion ? 0 : 1)
            .offset(y: arriving && !settled && !reduceMotion ? 2 : 0)
            .onAppear {
                guard arriving, !reduceMotion, !settled else {
                    settled = true
                    return
                }
                withAnimation(.easeOut(duration: 0.18)) { settled = true }
            }
    }
}

// MARK: - 时间线尾条（环境值）

extension EnvironmentValues {
    /// 时间线最后一条消息 id（ChatMessage UUID）：已结束的排水在新消息到达时立即 snap 切普通 Text。
    /// 仅 MessageBubble 路径提供 `trackedTailID`；其它调用点（reasoning / 表单）不读取，保持 nil。
    @Entry var hmStreamTailMessageID: UUID? = nil
}
