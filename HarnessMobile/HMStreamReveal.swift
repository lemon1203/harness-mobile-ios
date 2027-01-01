import SwiftUI

// MARK: - 流式揭示（build 125：整条消息全局顺序揭示 + 稳态打字节奏 + build 127：已揭示前缀布局 + build 134：全程匀速 / 每帧 ≤1 字 + build 135：运行时档位速率）
//
// 布局机制（build 127）：只有已揭示前缀参与布局，未揭示文本不占位：
// - 揭示单元每帧按 revealed 字符数取 `AttributedString` 前缀 `Text(attributed[..<prefixEnd])`，
//   前缀增长多少布局就长多少，行随揭示出现（不再全文布局 + TextRenderer 只画前缀 glyph 的预占空白）；
// - 字符边界索引按同一文本缓存（`HMStreamRevealPrefixCache`，引用语义、随状态盒存活），每帧只做前缀切片；
// - 整条流式消息是一条全局顺序揭示队列（`HMStreamRevealQueue`）：按最终渲染顺序依次揭示
//   每个 prose 段 / 列表每一行 / 引用；代码 / 表格 / 分隔线是原子块，游标轮到才出现；
// - 只有「当前揭示单元」挂 30fps TimelineView 时钟，按字符前沿推进；块完成后父视图按边界重绘一次，
//   上一块切回普通 Text（与最终高度一致），下一块从 0 开始逐字；旧块不再 snap 全文；
// - 新到达的块（代码 / 表格 / 分隔线）在游标轮到时做一次性 opacity 淡入；
// - 生成中：全程匀速，速率为「打字机速度」档位（build 135：慢 12 / 标准 18 / 快 26 字符/秒，默认 18），
//   不做 backlog/elapsed 追赶加速；硬约束单帧最多揭示 1 字（maxCharsPerFrame=1，carry 封顶 <1）：
//   掉帧/低帧率时宁可慢也不跳；
// - 生成结束：未打完的剩余字符（跨块全局总量）进入排水（drain）阶段，同样按当前档位速率匀速
//   依次打完所有剩余块再切普通 Text（不再冲 60 字/秒）；
// - reduceMotion / 「直接显示」档 / 离屏 / 消息替换 / 新消息到达 → 立即对齐全文并切普通 Text（不排水、不挂时钟）；
// - 历史消息不挂任何时钟、零额外开销。
//
// 注意：不改 `message.text` 真值、不改 SSE / 75ms 批窗、不做每帧 Markdown 重解析（解析仍只在
// `HMMarkdownText` 的 blocks 状态变化时更新；本文件只读已解析好的 AttributedString）。

// MARK: - 纯逻辑策略（Foundation-only，可 unhosted XCTest）

/// 流式揭示前沿策略：`update` 在文本 / 状态变化时调用，`advance(now:)` 每帧调用并返回应显示字符数。
///
/// 节奏参数（build 134：全程匀速；build 135：速率随「打字机速度」档位运行时注入，默认仍 18）：
/// - `baseRate` 18 字符/秒：标准档 / 默认速率（30fps 下约 0.6 字/帧，均匀一字一字）；
///   实例 `rate` 默认 = `baseRate`，由 `setRate` 在档位变化时更新（慢 12 / 标准 18 / 快 26，均 ≤30）；
///   `instant`（直接显示）不由本策略逐字：上层以 reduceMotion-effective 让队列 snap 立即对齐全文；
///   不做 backlog / elapsed 追赶加速（旧的 maxRate / maxLag 已删除，不再有「后段变快」）；
/// - `maxCharsPerFrame` 1：硬约束单次 advance 最多揭示 1 个字符；`maxCarry` 0.999：单帧余量封顶 <1，
///   掉帧（dt 封顶 maxStep=0.1s）或低帧率时宁可慢（每帧 1 字）也不一次补吐多字；
/// - 排水（drain）：生成结束后 `drainRate` 固定等于当前 `rate`（不再按 backlog 定速、不再冲 60 字/秒），
///   把剩余字符匀速打完；排水期间切档时 `drainRate` 同步到新档速率（仍全程匀速）；
/// - 极端保护：积压 > `hardBacklogLimit`（20,000 字）或排水阶段等待 > `hardLag`（600s）才强制对齐；
///   流式阶段不因等待时间硬截（长积压交给排水按当前档位速率打，超过 hardLag 才由极端保护兜底对齐）。
///
/// 首帧：
/// - 首次观察（messageID nil → id）且正在流式：build 128 起一律从 0 逐字（含大首包 / 中途进入正在流式的消息）；
///   旧的「received > 120 只留尾部 2 字」attach 启发式已移除（相关死常量一并删除）；
/// - 消息替换（非首次的 messageID 变化）、历史（isStreaming == false）、reduceMotion → 立即对齐全文；
/// - 同一消息内换新的揭示目标（新 prose 段 / 新列表行）→ `restart` 从 0 开始。
struct HMStreamRevealPolicy {
    enum Phase {
        case idle
        case streaming
        case draining
    }

    /// 标准 / 默认打字速度（字符/秒）：build 132 调慢 28→18；build 134 起流式与收尾排水全程统一用它
    /// （30fps 下每帧约 0.6 字），不做 backlog / elapsed 追赶加速；build 135 起作为默认参数与标准档，
    /// 运行时档位速率见实例 `rate`（慢 12 / 快 26 / 标准 18）。
    static let baseRate: Double = 18
    /// 运行时速率上限（字符/秒）：30fps 下平均 ≤1 字/帧；超过即封顶（另有 maxCharsPerFrame=1 硬封顶）。
    static let rateCeiling: Double = 30
    /// 单次 advance 最多揭示的字符数（build 134 硬约束：掉帧 / 低帧率也绝不单帧多字）。
    static let maxCharsPerFrame: Int = 1
    /// 单帧余量（carry）上限（build 134 硬约束：封顶 <1，避免后续帧一次性补吐 2 个）。
    static let maxCarry: Double = 0.999
    /// 单帧最大时间步长（秒）。
    static let maxStep: Double = 0.1
    /// 距上一帧超过该间隔（秒）视为离屏 / 暂停回来：首帧只建时间基准（dt = 0）。
    static let resumeGap: Double = 0.5
    /// 极端积压保护：积压超过该字符数才强制对齐（远大于正常回复）。
    static let hardBacklogLimit: Int = 20_000
    /// 极端积压保护：排水阶段自进入排水起等待超过该秒数才强制对齐（build 134 120→600：
    /// 18cps 匀速收尾下长积压不再在 2 分钟处突然整块对齐；流式阶段不因等待时间硬截）。
    static let hardLag: Double = 600

    /// 当前运行时速率（字符/秒）：build 135 起由「打字机速度」档位注入（默认 `baseRate` = 18 = 标准档，旧行为）。
    /// 变化只影响后续帧的推进量与排水速率，不回退游标、不重置首帧基准。
    private(set) var rate: Double
    private(set) var messageID: String?
    private(set) var received: Int = 0
    private(set) var revealed: Int = 0
    private(set) var phase: Phase = .idle
    /// 当前 backlog 开始的时间（调用方时钟，秒）；0 表示无 backlog（build 134 起仅记录，不参与提速）。
    private(set) var backlogSince: TimeInterval = 0
    private(set) var lastTick: TimeInterval = 0
    /// 排水阶段速率（build 134：固定等于当前档位速率，不再按积压定速；保留属性供测试 / 诊断读取）。
    private(set) var drainRate: Double = 0
    /// 进入排水阶段的时刻（调用方时钟）；0 = 尚未开始。hardLag 在排水阶段从此刻起算，
    /// 而不是从最老未揭示字符的到达时间起算（长高速流下后者天然超 hardLag，会在排水首帧整块对齐）。
    private(set) var drainSince: TimeInterval = 0
    private var carry: Double = 0

    var isActive: Bool { phase != .idle }
    var isDraining: Bool { phase == .draining }
    var hasBacklog: Bool { revealed < received }

    init(rate: Double = HMStreamRevealPolicy.baseRate) {
        self.rate = Self.normalizedRate(rate)
    }

    /// 速率合法化：非有限 / 非正数回退标准档；超过 `rateCeiling`（30）封顶。
    static func normalizedRate(_ value: Double) -> Double {
        guard value.isFinite, value > 0 else { return baseRate }
        return min(value, rateCeiling)
    }

    /// 运行时切换档位速率（设置改变立即生效）：更新 `rate`；若正在排水，`drainRate` 同步到同一速率
    /// （保持全程匀速）。已累积 carry 保留，不额外补吐、不回退游标、不改阶段 / 首帧基准。
    mutating func setRate(_ newRate: Double) {
        let normalized = Self.normalizedRate(newRate)
        rate = normalized
        if phase == .draining && drainRate > 0 { drainRate = normalized }
    }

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
                // build 128：首次观察一律从 0 逐字。旧 attach 启发式在首包 >120 字时直接
                // revealed=received-2，前缀布局下等于整段瞬现（远程大 chunk / 新草稿首帧必现）。
                revealed = 0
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

    /// 生成结束：还有未揭示字符 → 进入排水（按当前档位速率匀速打完）；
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
            // build 134：全程匀速——不再按积压 / drainTarget 定速，也不冲 60；
            // build 135：排水速率固定等于当前档位速率（默认 baseRate 18；慢 12 / 快 26）。
            drainRate = rate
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
        let backlog = received - revealed
        // 极端保护：
        // - 积压超过 hardBacklogLimit（20,000 字）→ 任何阶段都强制对齐；
        // - hardLag（600s）只在排水阶段、从进入排水的时刻起算：屏幕内流式（streaming）不因等待时间硬截 ——
        //   上游再快也只是保持当前档位速率匀速打字，剩余积压交给生成结束后的排水，不在等待期间整块跳出。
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
        // build 134：全程匀速——流式与排水同一速率，不再有 backlog / elapsed 追赶加速；
        // build 135：流式用当前档位 `rate`，排水用进入排水时锁定的 `drainRate`（同为该档速率，切档时同步）。
        let activeRate: Double = phase == .draining && drainRate > 0 ? drainRate : rate
        let amount = dt * activeRate + carry
        // 硬约束：单次 advance 最多揭示 maxCharsPerFrame（1）个字符；carry 封顶 <1，避免后续帧一次性补吐多字。
        let whole = min(Self.maxCharsPerFrame, Int(amount))
        carry = min(amount - Double(whole), Self.maxCarry)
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
    /// 本条消息是否曾经流式（粘性，直到换消息/首次观察重置）：同消息收口（true→false）伴随的新增文本
    /// 要继续排水，不能因旧队列刚好追平（wasRevealing=false）而 snap 整段；也兼容旧 blocks 一拍滞后时
    /// 先旧 units 非流式 sync、下一拍新 units sync 的双拍情况。
    private var wasStreaming = false

    var revealed: Int { policy.revealed }
    /// 仍有未揭示字符（流式 / 排水进行中）→ true；全部对齐 / 非流式 → false。
    var isRevealing: Bool { policy.revealed < totalChars }
    var isDraining: Bool { policy.isDraining }
    /// 当前运行时速率（字符/秒）：默认 `HMStreamRevealPolicy.baseRate`（18 / 标准档）。
    var rate: Double { policy.rate }

    /// 运行时切换档位速率（不透传队列状态：只改策略速率；见 `HMStreamRevealPolicy.setRate`）。
    mutating func setRate(_ newRate: Double) {
        policy.setRate(newRate)
    }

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
    /// - 消息身份变化 / 首次观察：交给 `policy.update`（首次流式一律从 0；替换 / 历史对齐全文）；
    /// - reduceMotion / 非尾条（新消息到达）：立即对齐全文；
    /// - 流式中：保留已揭示进度，只更新 received；
    /// - 生成结束且此前仍在揭示：进入 / 继续排水（按当前档位速率匀速）；
    /// - 本来已对齐的非流式消息（历史文本原地更新）：直接对齐到新全文，不误触发动画。
    /// - `rate`（build 135）：当前「打字机速度」档位速率（字符/秒），默认 `HMStreamRevealPolicy.baseRate`（18 = 标准档，
    ///   旧调用 / 旧测试行为不变）；每次 sync 都写入策略（档位修改立即生效，不重置游标 / 首帧基准）。
    mutating func sync(units newUnits: [HMStreamRevealUnit], revealID newID: String,
                       isStreaming: Bool, reduceMotion: Bool, isTail: Bool,
                       rate: Double = HMStreamRevealPolicy.baseRate) {
        policy.setRate(rate)
        let replaced = !hasSynced || newID != revealID
        let wasRevealing = policy.revealed < totalChars
        let wasStreaming = self.wasStreaming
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
            self.wasStreaming = isStreaming
            return
        }
        policy.reanchor(revealed: mappedRevealed(anchor))
        if reduceMotion || !isTail {
            policy.snap(received: totalChars, messageID: newID)
        } else if isStreaming {
            policy.update(received: totalChars, messageID: newID, isStreaming: true, reduceMotion: false)
        } else if wasRevealing || wasStreaming {
            // build 128：上一拍还在流式（即便已追平旧文本）→ 收口同批新增的全文走排水逐字打完，不 snap。
            policy.finish(received: totalChars, messageID: newID, reduceMotion: false)
        } else {
            policy.snap(received: totalChars, messageID: newID)
        }
        self.wasStreaming = self.wasStreaming || isStreaming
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
    private let prefixCache = HMStreamRevealPrefixCache()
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
    /// 当前运行时速率（字符/秒）：默认 18（标准档）；由 `sync(rate:)` 注入。
    var rate: Double { queue.rate }

    func progress(of unitID: String) -> HMStreamRevealUnitProgress { queue.progress(of: unitID) }

    /// 当前揭示单元的已揭示前缀（布局只含该前缀；同一文本的字符边界索引缓存复用）。
    func prefix(of attributed: AttributedString, revealed: Int) -> AttributedString {
        prefixCache.prefix(of: attributed, revealed: revealed)
    }

    /// 由 `HMMarkdownText` 在 body 求值时同步整个队列（幂等；不写 SwiftUI 状态）。
    /// `rate`（build 135）：当前「打字机速度」档位速率；默认 `HMStreamRevealPolicy.baseRate`（18 = 标准档）。
    /// 「直接显示」档不传 0：由上层把 `reduceMotion` 置 true（reduceMotion-effective）→ 队列直接 snap、不挂时钟。
    func sync(units: [HMStreamRevealUnit], revealID: String, isStreaming: Bool,
              reduceMotion: Bool, isTail: Bool,
              rate: Double = HMStreamRevealPolicy.baseRate) {
        let wasRevealing = queue.isRevealing
        queue.sync(units: units, revealID: revealID, isStreaming: isStreaming,
                   reduceMotion: reduceMotion, isTail: isTail, rate: rate)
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
    /// `rate` 默认 `HMStreamRevealPolicy.baseRate`（18）；运行时档位速率在该参数传入。
    func advance(proseKey: String, received: Int, messageID: String, now: TimeInterval, reduceMotion: Bool,
                 rate: Double = HMStreamRevealPolicy.baseRate) -> Int {
        legacyPrepare(key: proseKey, received: received, messageID: messageID,
                      isStreaming: true, reduceMotion: reduceMotion, rate: rate)
        return queue.advance(isStreaming: true, now: now)
    }

    /// 生成结束后的排水：按限速把剩余字符打完；revealed >= received（或 reduceMotion）时结束揭示。
    func drain(proseKey: String, received: Int, messageID: String, now: TimeInterval, reduceMotion: Bool,
               rate: Double = HMStreamRevealPolicy.baseRate) -> Int {
        legacyPrepare(key: proseKey, received: received, messageID: messageID,
                      isStreaming: false, reduceMotion: reduceMotion, rate: rate)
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
                               isStreaming: Bool, reduceMotion: Bool, rate: Double) {
        let unit = HMStreamRevealUnit(id: key, isRevealable: true, charCount: received)
        let keyChanged = legacyKey != nil && legacyKey != key
        let messageChanged = !queue.hasSynced || queue.revealID != messageID
        legacyKey = key
        queue.sync(units: [unit], revealID: messageID, isStreaming: isStreaming,
                   reduceMotion: reduceMotion, isTail: true, rate: rate)
        if keyChanged && !messageChanged && !reduceMotion {
            queue.restart()
        }
    }
}

// MARK: - 已揭示前缀（build 127：布局=已揭示前缀，未揭示文本不占位）

/// 已揭示字符数 → 前缀字符数（clamp 到 0...total）：纯 helper，便于 XCTest 覆盖边界。
enum HMStreamRevealPrefix {
    static func length(revealed: Int, total: Int) -> Int {
        min(max(revealed, 0), max(total, 0))
    }
}

/// 字符边界索引缓存（引用语义，由 `HMStreamRevealBox` 持有、跨帧存活；不在 body 求值期写 SwiftUI 状态）。
/// 同一文本只构建一次 `[AttributedString.Index]`，每帧 O(1) 取前缀边界并切片；
/// 文本变化（新 chunk 到达 / 换单元）才重建。文本相等性比较每帧一次（只读线性，远小于 Text 布局成本）。
final class HMStreamRevealPrefixCache {
    private var text = AttributedString()
    private var boundaries: [AttributedString.Index] = []

    /// 返回 `attributed` 前 `revealed` 个字符的前缀（按 grapheme 边界，不切在字符中间）。
    func prefix(of attributed: AttributedString, revealed: Int) -> AttributedString {
        if boundaries.isEmpty || text != attributed {
            text = attributed
            rebuildBoundaries()
        }
        let clamped = HMStreamRevealPrefix.length(revealed: revealed, total: boundaries.count - 1)
        return AttributedString(text[text.startIndex..<boundaries[clamped]])
    }

    private func rebuildBoundaries() {
        boundaries.removeAll(keepingCapacity: true)
        boundaries.reserveCapacity(text.characters.count + 1)
        var index = text.startIndex
        boundaries.append(index)
        while index < text.endIndex {
            index = text.characters.index(after: index)
            boundaries.append(index)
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
    /// 该单元可见字符数（= attributed 字符数）。
    let charCount: Int
    let isStreaming: Bool
    let reduceMotion: Bool
    /// 当前单元完成、父视图需要切到下一块（或显示尾部原子块）时异步回调一次。
    let onBoundary: () -> Void
    /// 排水全部完成（或已对齐全文）时异步回调一次。
    let onFinished: () -> Void
}

/// 一段可揭示文本：`reveal == nil` 时走普通 Text（历史 / 完成 / 非揭示目标）；
/// 否则走「已揭示前缀」布局（前缀随游标增长撑出高度，未揭示文本不占位）。
struct HMStreamRevealText: View {
    let attributed: AttributedString
    let lineSpacing: CGFloat
    let reveal: HMStreamRevealParams?

    var body: some View {
        if let reveal {
            HMStreamRevealProse(attributed: attributed,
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
}

// MARK: - 揭示视图（当前揭示单元）

/// 当前揭示单元的流式视图：布局只包含已揭示前缀（前缀增长多少布局就长多少，行随揭示出现）。
/// 由 `HMMarkdownText` 只挂载到「当前揭示单元」（全局顺序队列的游标所在块）；
/// 块完成后父视图把它切回普通 Text（边界处内容 / 样式与最终文本一致），并给下一块挂载新的揭示视图。
/// 时钟只属于这一个 Text：`.animation(minimumInterval: 1/30, paused:)`，不驱动整条时间线。
struct HMStreamRevealProse: View {
    /// 该单元完整文本（解析 / 行内样式缓存给出，块边界或 flush 时更新一次）。
    let attributed: AttributedString
    /// 该单元可见字符数（= attributed 字符数）：追平后暂停时钟 + 排水完成判定。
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
    init(attributed: AttributedString, charCount: Int, revealID: String, trackedTailID: UUID?, proseKey: String,
         lineSpacing: CGFloat, reduceMotion: Bool, isStreaming: Bool, box: HMStreamRevealBox,
         onBoundary: @escaping () -> Void, onFinished: @escaping () -> Void) {
        self.attributed = attributed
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
            Text(box.prefix(of: attributed, revealed: revealed))
                .lineSpacing(lineSpacing)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 流式 / 排水期间这一段不可选中（未揭示文本不布局、不进入选区）；切回普通 Text 后恢复可选中。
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

// MARK: - 原子块到达的淡入（code/table/rule；逐字揭示类块不淡入）

/// 流式期间记录已出现过的**原子块**渲染项 id（引用语义，避免 body 求值写 SwiftUI 状态）。
/// 调用方（HMMarkdownText.renderedBlocks）只对 `.table/.code/.rule` 调用 `arrive`；
/// `.prose/.list/.quote` 逐字揭示块直接显示，不进入 tracker。
final class HMStreamArrivalTracker {
    private var seen: Set<String> = []

    /// 返回 true 表示该原子块首次出现（仅流式期间）；非流式 / 已见过返回 false。
    func arrive(_ id: String, streaming: Bool) -> Bool {
        guard streaming else { return false }
        return seen.insert(id).inserted
    }

    func reset() { seen.removeAll() }
}

/// 新到达**原子块**的一次性淡入：仅 opacity（0→1，0.18s）与 2pt 视觉偏移，不改布局；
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
