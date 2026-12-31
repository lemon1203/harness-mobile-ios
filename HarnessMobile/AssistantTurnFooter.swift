import SwiftUI
import Foundation
import Combine

// MARK: - 共享「日切令牌」（单一时钟源）

/// 日切令牌环境值：当前本地日的起点（`Calendar.startOfDay(for:)`），只在跨天时变化。
/// 由 ChatView 唯一的 `HMDayChangeClock` 写入；HMAssistantTurnFooter 读取它重算时间文案，
/// 因此 MessageBubble（本机）与 ConversationRows 富行（远程/历史）共用同一个时钟源，不在每条消息上挂时钟。
/// 默认 nil：未注入（预览 / 独立使用）时退回 `Date()` 的旧行为。
private struct HMDayStartKey: EnvironmentKey {
    static let defaultValue: Date? = nil
}

extension EnvironmentValues {
    /// 当前本地日零点（共享日切令牌）。跨天时变化一次，footer 随之立刻重算「今天 / M月d日 / yyyy年M月d日」。
    var hmDayStart: Date? {
        get { self[HMDayStartKey.self] }
        set { self[HMDayStartKey.self] = newValue }
    }
}

/// 共享日切时钟：每个聊天页只创建一个（ChatView `@StateObject`），用**单个非重复 Timer** 排到下一个本地午夜；
/// 触发后发布新的 `dayStart` 并重排下一次。不做秒级/帧级轮询，令牌不变时不发送 `objectWillChange`。
/// 后台挂起期间 Timer 不触发，回前台由 ChatView 的 `scenePhase == .active` 调 `refresh()` 对齐。
final class HMDayChangeClock: ObservableObject {
    /// 当前本地日的起点；只有跨天（或时区变化后 `refresh()`）才会变。
    @Published private(set) var dayStart: Date
    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private let calendar: Calendar

    init(calendar: Calendar = .autoupdatingCurrent) {
        self.calendar = calendar
        self.dayStart = calendar.startOfDay(for: Date())
        // 系统日切 / 时区变化通知：Timer 之外的兜底（Timer 被推迟或跨时区时不漏日切）。
        for name in [Notification.Name.NSCalendarDayChanged, Notification.Name.NSSystemTimeZoneDidChange] {
            NotificationCenter.default.publisher(for: name)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refresh() }
                .store(in: &cancellables)
        }
        scheduleNextBoundary()
    }

    deinit {
        timer?.invalidate()
    }

    /// 回前台 / 手动兜底：立刻对齐当前本地日（变了才发布），并重排下一次午夜。
    func refresh() {
        syncDayStart()
        scheduleNextBoundary()
    }

    private func scheduleNextBoundary() {
        timer?.invalidate()
        timer = nil
        let now = Date()
        guard let boundary = nextMidnight(after: now) else { return }
        let timer = Timer(timeInterval: max(0.05, boundary.timeIntervalSince(now)),
                          repeats: false) { [weak self] _ in
            self?.dayBoundaryFired()
        }
        timer.tolerance = 0
        // .common：滚动追踪等 RunLoop 模式下也按时换日（午夜瞬间用户在滑动也不延迟）。
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// 下一次本地午夜（00:00:00，按 `autoupdatingCurrent` 日历，时区/夏令时自动跟随）。
    private func nextMidnight(after date: Date) -> Date? {
        calendar.nextDate(after: date,
                          matching: DateComponents(hour: 0, minute: 0, second: 0),
                          matchingPolicy: .nextTime)
    }

    private func dayBoundaryFired() {
        syncDayStart()
        scheduleNextBoundary()
    }

    /// 只有本地日真的变了才写 `@Published`（令牌不变不触发任何视图刷新）。
    private func syncDayStart() {
        let current = calendar.startOfDay(for: Date())
        if current != dayStart {
            dayStart = current
        }
    }
}

/// 助手回合尾部配置：本机 MessageBubble 与远程富行共用同一组真实 footer / 复制入口。
struct HMAssistantTurnFooterConfig {
    var footer: TurnUsageFooter?
    var showsCopy: Bool = false
    var copied: Bool = false
    var onCopy: (() -> Void)? = nil
}

/// 官方 IconActions 助手尾部单行：复制 → 用量 pill（>480pt 才显示文案）→ 时间。
/// `footer == nil` 时只渲染复制兜底行（无 footer 时间不伪造 `Date()`）；按钮 label 负 padding 保持 28×44 命中区不撑布局。
struct HMAssistantTurnFooter: View {
    private let footer: TurnUsageFooter?
    private let showsCopy: Bool
    private let copied: Bool
    private let onCopy: (() -> Void)?
    private let usageDetail: UsageDetail
    /// 共享日切令牌（ChatView 唯一时钟写入）：跨天时环境值变化 → footer 重算时间文案。
    @Environment(\.hmDayStart) private var dayStart
    @State private var usageDetailItem: TurnUsageDetailSnapshot? = nil
    @State private var footerRowWidth: CGFloat = 0

    init(footer: TurnUsageFooter?,
         showsCopy: Bool = false,
         copied: Bool = false,
         onCopy: (() -> Void)? = nil,
         usageDetail: UsageDetail) {
        self.footer = footer
        self.showsCopy = showsCopy
        self.copied = copied
        self.onCopy = onCopy
        self.usageDetail = usageDetail
    }

    var body: some View {
        Group {
            if let footer {
                footerRow(footer)
            } else if showsCopy {
                copyOnlyRow
            }
        }
        .sheet(item: $usageDetailItem) { item in
            TurnUsageDetailSheet(totalTokens: item.totalTokens, time: item.time)
        }
    }

    private func footerRow(_ footer: TurnUsageFooter) -> some View {
        return HStack(alignment: .center, spacing: 12) {
            if showsCopy {
                copyButton
            }
            if footer.totalTokens > 0, usageDetail == .detailed {
                Button {
                    usageDetailItem = TurnUsageDetailSnapshot(totalTokens: footer.totalTokens, time: footer.time)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "cylinder.split.1x2")
                            .font(.system(size: 15, weight: .regular))
                            .frame(width: 16, height: 16)
                        if footerRowWidth > 480 {
                            Text("用量 \(HMStatsFormat.compact(footer.totalTokens)) tok")
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(HMColor.textTertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 14)
                    .contentShape(Rectangle())
                    .padding(.horizontal, -6)
                    .padding(.vertical, -14)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("本轮用量 \(HMStatsFormat.exactCount(footer.totalTokens)) tok，轻点查看详情")
            }
            Text(hmFormatMessageClock(footer.time, now: dayStart ?? Date()))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(HMColor.textTertiary)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 0)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { footerRowWidth = $0 }
    }

    private var copyOnlyRow: some View {
        HStack(spacing: 12) {
            copyButton
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 0)
        .padding(.vertical, 6)
    }

    private var copyButton: some View {
        Button {
            onCopy?()
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(copied ? HMColor.success : HMColor.textTertiary)
                .frame(width: 16, height: 16)
                .padding(.horizontal, 6)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
                .padding(.horizontal, -6)
                .padding(.vertical, -14)
        }
        .buttonStyle(.plain)
        .disabled(onCopy == nil)
        .accessibilityLabel(copied ? "已复制回复" : "复制回复")
    }
}

/// 用量详情弹窗的数据快照：footer/isTurnTail 后续迁移或清空不影响已打开的 sheet。
struct TurnUsageDetailSnapshot: Identifiable {
    let id = UUID()
    let totalTokens: Int
    let time: Date
}

/// 本轮用量详情 sheet：只呈现真实存在的 totalTokens 与时间，不伪造 input/output/cache/route 明细。
struct TurnUsageDetailSheet: View {
    let totalTokens: Int
    let time: Date
    /// sheet 继承呈现方（HMAssistantTurnFooter）的环境：保持打开跨天也会重算。
    @Environment(\.hmDayStart) private var dayStart

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "cylinder.split.1x2")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .accessibilityHidden(true)
                Text("本轮用量")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                Spacer(minLength: 8)
                Text("\(HMStatsFormat.exactCount(totalTokens)) tok")
                    .font(.system(size: 17, weight: .semibold).monospacedDigit())
                    .foregroundStyle(HMColor.textPrimary)
            }
            HMDivider()
            HStack {
                Text("时间")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                Spacer(minLength: 8)
                Text(hmFormatMessageClock(time, now: dayStart ?? Date()))
                    .font(.system(size: 14, weight: .regular).monospacedDigit())
                    .foregroundStyle(HMColor.textPrimary)
            }
        }
        .padding(.horizontal, HMSheetMetrics.pageHorizontalPadding)
        .padding(.top, HMSheetMetrics.pageTopPadding)
        .padding(.bottom, HMSheetMetrics.pageBottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(HMColor.canvas)
        .presentationDetents([.height(130)])
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
    }
}

/// 官方 `formatMessageClock`：今天 `HH:mm`（24h 补零），同年非今天 `M月d日 HH:mm`，跨年 `yyyy年M月d日 HH:mm`。
/// `now` 由调用方传入共享日切令牌（当天本地零点）；未注入时退回当前时刻。
/// 「今天 / 同年 / 跨年」只看 `now` 所在的本地日与年，令牌跨天变化时 footer 立刻重算。
func hmFormatMessageClock(_ date: Date, now: Date = Date()) -> String {
    let calendar = Calendar.current
    let hour = calendar.component(.hour, from: date)
    let minute = calendar.component(.minute, from: date)
    let clock = String(format: "%02d:%02d", hour, minute)
    if calendar.isDate(date, inSameDayAs: now) {
        return clock
    }
    let year = calendar.component(.year, from: date)
    let month = calendar.component(.month, from: date)
    let day = calendar.component(.day, from: date)
    if year == calendar.component(.year, from: now) {
        return String(format: "%d月%d日 %@", month, day, clock)
    }
    return String(format: "%d年%d月%d日 %@", year, month, day, clock)
}
