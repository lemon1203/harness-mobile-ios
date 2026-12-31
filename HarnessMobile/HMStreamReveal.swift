import SwiftUI

// MARK: - 流式揭示（B2）
//
// 机制借自 OpenCode iOS ArrivingText / TranscriptTextReveal 的「完整文本先布局、只改绘制」：
// - 已收到的全文照常解析与布局，未揭示的 glyph 只是不绘制（仍参与排版），因此不重排、不跳行；
// - 只有当前流式消息的最后一段 prose 挂一个 30fps 的 TimelineView 时钟，按字符前沿推进；
// - 新到达的块（代码 / 表格 / 列表 / 引用 / 后续段落）只做一次性 opacity 淡入，已存在的块不动；
// - 完成 / reduceMotion / 离屏 / 消息身份变化 → 立即对齐全文并停表；历史消息不挂任何时钟。
//
// 注意：不改 `message.text` 真值、不改 SSE / 75ms 批窗、不做每帧 Markdown 重解析（解析仍只在
// `HMMarkdownText.onChange(of: text)` 触发一次；本文件只读已解析好的 AttributedString）。

// MARK: - 纯逻辑策略（Foundation-only，可 unhosted XCTest）

/// 流式揭示前沿策略：`update` 在文本 / 状态变化时调用，`advance(now:)` 每帧调用并返回应显示字符数。
///
/// 规则：
/// - 消息身份变化（含首次 update）：重置并立即对齐 `revealed = received`，不重播旧动画；
/// - `isStreaming == false` 或 `reduceMotion`：立即对齐全文并停表（active = false，advance 零开销）；
/// - 正常流式：前沿以 `baseRate`（34 字符/秒）推进；backlog 超过 `maxLag`（0.28s）时按截止时间提速，
///   保证任何字符最多落后 `maxLag`，不会无限落后，也不会整段突然弹出；
/// - 单调不回退、永远不超过 received；received 回退（文本被重写）时同步收敛。
struct HMStreamRevealPolicy {
    /// 正常揭示速度（字符/秒），落在 30–40 的设计区间内。
    static let baseRate: Double = 34
    /// 单个未揭示字符的最大停留时间（秒）：250–300ms 区间取 0.28。
    static let maxLag: Double = 0.28
    /// 单帧最大时间步长（秒）：暂停 / 后台恢复后不会一帧吞掉整段。
    static let maxStep: Double = 0.1

    private(set) var messageID: String?
    private(set) var received: Int = 0
    private(set) var revealed: Int = 0
    private(set) var isActive: Bool = false
    /// 当前 backlog 开始的时间（调用方时钟，秒）；0 表示无 backlog。
    private(set) var backlogSince: TimeInterval = 0
    private(set) var lastTick: TimeInterval = 0
    private var carry: Double = 0

    /// 记录收到的字符数与运行状态；返回当前应显示的字符数。
    @discardableResult
    mutating func update(received newReceived: Int, messageID newMessageID: String,
                         isStreaming: Bool, reduceMotion: Bool) -> Int {
        let clamped = max(0, newReceived)
        if newMessageID != messageID {
            // 新消息（含首次 update）：重置并直接对齐，不重播旧动画。
            messageID = newMessageID
            received = clamped
            revealed = clamped
            isActive = false
            backlogSince = 0
            lastTick = 0
            carry = 0
        }
        received = clamped
        if revealed > clamped { revealed = clamped }
        if !isStreaming || reduceMotion {
            isActive = false
            revealed = clamped
            backlogSince = 0
            carry = 0
            return revealed
        }
        isActive = true
        return revealed
    }

    /// 每帧推进。`now` 为单调递增的墙钟秒（TimelineView 的 `context.date.timeIntervalSinceReferenceDate`）。
    /// 距上一帧超过 `maxLag` 的首帧只建时间基准（dt = 0），不把停顿时间算进推进；
    /// 其余帧按 `min(gap, maxStep)` 推进（低帧率也逐帧前进，单帧步长封顶 `maxStep`）。
    /// 返回值单调不减、不超过 received。
    @discardableResult
    mutating func advance(now: TimeInterval) -> Int {
        guard isActive else { return revealed }
        guard received > revealed else {
            backlogSince = 0
            carry = 0
            lastTick = now
            return revealed
        }
        let previous = lastTick
        lastTick = now
        if backlogSince == 0 || now < backlogSince { backlogSince = now }
        let elapsed = now - backlogSince
        if elapsed >= Self.maxLag {
            // 截止时间到：直接对齐（只在跳帧 / 时钟跳跃时触发；正常帧内由下面的提速在截止前收敛）。
            revealed = received
            backlogSince = 0
            carry = 0
            return revealed
        }
        // 首帧只建时间基准：previous == 0（刚对齐 / 刚 settle）或距上一帧超过 maxLag（离屏回来、
        // 追平暂停后恢复、大跳帧）时 dt = 0 —— 不把整段停顿算进第一帧，避免一次放掉一大段积压
        // （例如 settle 后 10 秒回来、2000 字积压：旧写法首帧 0.1s × 提速速率 ≈ 714 字）。
        // 其余帧按 min(gap, maxStep) 推进：10–30fps 正常逐帧，低帧率（如 8.3fps，gap≈0.12s）也每帧
        // 推进且单帧步长封顶 maxStep，不会退化成每帧 dt=0、只能靠 0.28s 截止整段跳字。
        let gap = now - previous
        let dt: Double = previous > 0 && gap > 0 ? (gap > Self.maxLag ? 0 : min(gap, Self.maxStep)) : 0
        let backlog = received - revealed
        let remaining = max(Self.maxLag - elapsed, 0.016)
        // 截止时间内需要的最小速度；与基础速度取大 → 正常匀速、积压时平滑提速。
        let rate = max(Self.baseRate, Double(backlog) / remaining)
        let amount = dt * rate + carry
        let whole = Int(amount)
        carry = amount - Double(whole)
        if whole > 0 {
            revealed = min(received, revealed + whole)
        }
        if revealed >= received {
            backlogSince = 0
            carry = 0
        }
        return revealed
    }
}

// MARK: - 每帧状态盒（引用语义）

/// TimelineView 的闭包在 body 求值期间推进 policy：用引用盒承接可变状态，
/// 不写 SwiftUI `@State`（避免 "Modifying state during view update"），也不触发额外视图失效。
/// 只被主线程上的单个 `HMStreamRevealProse` 持有，无全局单例、无定时器。
final class HMStreamRevealBox {
    private var policy = HMStreamRevealPolicy()

    /// 推进一帧并返回应显示的字符数；首次 / 换消息 / reduceMotion 由 policy 对齐全文。
    func advance(received: Int, messageID: String, now: TimeInterval, reduceMotion: Bool) -> Int {
        policy.update(received: received, messageID: messageID, isStreaming: true, reduceMotion: reduceMotion)
        return policy.advance(now: now)
    }

    /// 立即对齐全文并停表（离屏 / 视图消失）；回到屏幕后只揭示新到的增长，不重播旧动画。
    func settle(received: Int, messageID: String) {
        policy.update(received: received, messageID: messageID, isStreaming: false, reduceMotion: false)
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
/// 调用方（`HMMarkdownText.streamingChunkedText`）把流式文本按 ≤32 字符切块并打上
/// `HMStreamRevealChunk` 标签，因此前沿 run 很小：每帧绘制调用数 ≈ 已揭示块数 + ≤32，
/// 不会随长段落退化成 O(已揭示字符数) 次逐字绘制。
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

// MARK: - 最后一段 prose 的揭示视图

/// 最后一段 prose 的流式揭示视图：完整 AttributedString 照常布局，只按字符前沿绘制。
/// 仅在 `HMMarkdownText` 的「流式最后 prose」分支挂载；完成即切回普通 Text（全文、可选中）。
/// 时钟只属于这一个 Text：`.animation(minimumInterval: 1/30, paused:)`，不驱动整条时间线。
struct HMStreamRevealProse: View {
    /// 已按 ≤32 字符切块、带 `HMStreamRevealChunk` 标签的完整文本（含尾部 lineHold）。
    /// 完整文本由调用方一次构造（每次 flush 一次）；每帧只换 renderer 的 revealed，不重建 Text。
    let text: Text
    /// 可见字符数（不含尾部 lineHold 的零宽字符）：policy 的 received。
    let visibleCount: Int
    let revealID: String
    let lineSpacing: CGFloat
    let reduceMotion: Bool
    @State private var box = HMStreamRevealBox()
    @State private var onScreen = true
    /// 已追平的 `visibleCount`：与当前 `visibleCount` 相等时暂停 30fps 时钟，避免等待下一批 token /
    /// 工具调用期间空转重绘。文本再增长时 `visibleCount` 变化 → 立即恢复时钟；
    /// 追平翻转只异步写一次 @State（不是每帧），不参与逐帧逻辑。
    @State private var settledCount = -1

    private var running: Bool { onScreen && !reduceMotion && settledCount != visibleCount }

    /// 显式 internal init：`@State private` 存储属性会让合成的 memberwise init 变成 private，
    /// 这里只暴露渲染所需的输入（box / onScreen / settledCount 走默认值）。
    init(text: Text, visibleCount: Int, revealID: String,
         lineSpacing: CGFloat, reduceMotion: Bool) {
        self.text = text
        self.visibleCount = visibleCount
        self.revealID = revealID
        self.lineSpacing = lineSpacing
        self.reduceMotion = reduceMotion
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !running)) { context in
            let now = context.date.timeIntervalSinceReferenceDate
            let revealed = box.advance(received: visibleCount,
                                       messageID: revealID,
                                       now: now,
                                       reduceMotion: reduceMotion)
            let _ = scheduleSettledIfNeeded(revealed: revealed)
            text
                .lineSpacing(lineSpacing)
                .textRenderer(HMStreamFrontierRenderer(revealed: revealed))
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 流式期间这一段不可选中（避免选中尚未绘制的 glyph）；完成切回普通 Text 后随外层恢复可选中。
        .textSelection(.disabled)
        .onAppear { onScreen = true }
        .onDisappear {
            onScreen = false
            box.settle(received: visibleCount, messageID: revealID)
        }
        .onChange(of: revealID) { _, newValue in
            box.settle(received: visibleCount, messageID: newValue)
        }
    }

    /// 追平翻转时异步写一次 `settledCount`（不是每帧、不在 body 求值期写状态），让时钟暂停。
    /// 捕获的 `visibleCount` 若已过期（又来了新文本），下轮 `running` 仍为 true，会自动继续。
    private func scheduleSettledIfNeeded(revealed: Int) {
        guard revealed >= visibleCount, settledCount != visibleCount else { return }
        DispatchQueue.main.async {
            if settledCount != visibleCount { settledCount = visibleCount }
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
