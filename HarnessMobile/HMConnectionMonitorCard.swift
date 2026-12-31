import Foundation
import SwiftUI

/// Hero 连接监控卡的状态色调：纯展示值，不绑定具体连接状态机，便于设置页多电脑列表复用。
enum HMConnectionMonitorTone: Equatable {
    /// 在线且延迟正常。
    case online
    /// 在线但延迟偏高（波形更宽、间隔更长）。
    case degraded
    /// 连接中 / 自动选线中 / 切换中等过渡态（墨色或珍珠色波形 + 掉拍）。
    case active
    /// 离线 / 连接失败（告警红平线 + 断续掉拍，不画假心跳）。
    case offline
    /// 凭据失效、需重新配对（警告橙、稀疏掉拍）。
    case repair
    /// 未连接 / 未就绪（低调灰平线待机）。
    case idle

    var statusTint: Color {
        switch self {
        case .online: return HMColor.success
        case .degraded, .repair: return HMColor.warning
        case .active, .idle: return HMColor.textSecondary
        case .offline: return HMColor.danger
        }
    }

    var traceTint: Color {
        switch self {
        case .online: return HMColor.success
        case .degraded, .repair: return HMColor.warning
        case .active: return HMColor.textPrimary
        case .offline: return HMColor.danger
        case .idle: return HMColor.textSecondary
        }
    }

    var defaultSymbol: String {
        switch self {
        case .online: return "waveform.path.ecg"
        case .degraded: return "tortoise.fill"
        case .active: return "arrow.triangle.2.circlepath"
        case .offline: return "network.slash"
        case .repair: return "lock.slash"
        case .idle: return "network.slash"
        }
    }
}

/// 共享 Hero 连接监控卡：大圆角卡 + 内嵌凹槽点阵 EKG + 电脑名/真实状态 + 地址/线路名。
///
/// 全部输入为纯值，不读取 `RemoteConnectionState`，可在「网络线路」Sheet 与后续
/// 设置页「远程连接」多电脑列表中直接复用。右上「重新测速」仅在传入 `onMeasure` 时出现。
struct HMConnectionMonitorCard: View {
    let computerName: String
    let address: String
    let routeName: String
    let statusText: String
    let tone: HMConnectionMonitorTone
    let latencySamples: [Int]
    let baselineLatencyMS: Int?
    let statusSymbol: String?
    let isMeasuring: Bool
    /// 外层 ScrollView 非 `.idle` 时置 true：暂停 EKG 时钟，避免滚动期间与手势/惯性帧争抢主线程。
    let isScrolling: Bool
    let onMeasure: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let cornerRadius: CGFloat = 26
    private static let boxInset: CGFloat = 6
    private static let wellRadius: CGFloat = 20

    init(
        computerName: String,
        address: String,
        routeName: String,
        statusText: String,
        tone: HMConnectionMonitorTone,
        latencySamples: [Int] = [],
        baselineLatencyMS: Int? = nil,
        statusSymbol: String? = nil,
        isMeasuring: Bool = false,
        isScrolling: Bool = false,
        onMeasure: (() -> Void)? = nil
    ) {
        self.computerName = computerName
        self.address = address
        self.routeName = routeName
        self.statusText = statusText
        self.tone = tone
        self.latencySamples = latencySamples
        self.baselineLatencyMS = baselineLatencyMS
        self.statusSymbol = statusSymbol
        self.isMeasuring = isMeasuring
        self.isScrolling = isScrolling
        self.onMeasure = onMeasure
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
    }

    private var wellShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Self.wellRadius, style: .continuous)
    }

    private var wellFill: Color {
        colorScheme == .dark ? HMColor.canvas : HMColor.surfaceMuted
    }

    private var wellEdge: Color {
        contrast == .increased ? HMColor.textTertiary : HMColor.hairline
    }

    var body: some View {
        return VStack(alignment: .leading, spacing: 0) {
            well
                .frame(height: 104)
                .background(wellFill, in: wellShape)
                .overlay {
                    wellShape.strokeBorder(wellEdge, lineWidth: contrast == .increased ? 1.2 : 0.8)
                }
                .padding(.top, Self.boxInset)
                .padding(.horizontal, Self.boxInset)

            textBlock
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 15)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.surface, in: cardShape)
        .overlay {
            cardShape.strokeBorder(HMColor.hairline, lineWidth: contrast == .increased ? 1.2 : 0.8)
        }
    }

    private var well: some View {
        return ZStack(alignment: .topTrailing) {
            HMConnectionEKGScopeView(
                samples: latencySamples,
                baselineLatencyMS: baselineLatencyMS,
                tone: tone,
                isScrolling: isScrolling
            )
            .equatable()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            if let onMeasure {
                Button(action: onMeasure) {
                    measureButtonLabel
                }
                .buttonStyle(.plain)
                .disabled(isMeasuring)
                .accessibilityLabel("重新测速")
            }
        }
    }

    private var measureButtonLabel: some View {
        return ZStack {
            if isMeasuring {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                    .tint(HMColor.textSecondary)
            } else {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
            }
        }
        .frame(width: 30, height: 30)
        .background(HMColor.surface, in: Circle())
        .overlay {
            Circle().strokeBorder(HMColor.hairline, lineWidth: 0.8)
        }
        // 外框 44×44 承载完整触控热区，视觉圆钮向内缩 7pt 对齐凹槽内边距。
        .frame(width: 44, height: 44)
        .contentShape(Circle())
    }

    private var textBlock: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let nameLine = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        return VStack(alignment: .leading, spacing: 3) {
            nameLine {
                Text(computerName)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(stacked ? 2 : 1)
                    .truncationMode(.tail)
                    .frame(maxWidth: stacked ? nil : .infinity, alignment: .leading)
                statusLabel(stacked: stacked)
            }
            addressLine(stacked: stacked)
        }
        .accessibilityElement(children: .combine)
    }

    private func statusLabel(stacked: Bool) -> some View {
        return HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: statusSymbol ?? tone.defaultSymbol)
                .font(.system(size: 12, weight: .semibold))
                .accessibilityHidden(true)
            Text(statusText)
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(tone.statusTint)
        .fixedSize(horizontal: !stacked, vertical: false)
        .layoutPriority(1)
    }

    @ViewBuilder
    private func addressLine(stacked: Bool) -> some View {
        if routeName.isEmpty {
            Text(address)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(stacked ? 2 : 1)
                .truncationMode(.middle)
        } else {
            let line = stacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 0))
            line {
                Text(address)
                    .font(.system(size: 12, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(HMColor.textSecondary)
                if !stacked {
                    Text(verbatim: " · ")
                        .font(.system(size: 12))
                        .foregroundStyle(HMColor.textTertiary)
                }
                Text(routeName)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .layoutPriority(1)
                    .foregroundStyle(HMColor.textTertiary)
            }
        }
    }
}

/// 凹槽内的点阵 EKG / 延迟扫描：纯 SwiftUI `Canvas` + `TimelineView`，无需 Metal。
///
/// - 波形只由真实延迟样本驱动：P–R 间期与波群宽度随样本 ms 增大而拉长，滚动均值微调基线位置。
/// - 经典示波器扫描：笔从左到右推进，前方擦除带、后方余晖衰减；每列做子采样防止窄 R 峰漏采。
/// - 无样本时画平坦基线（不编造心跳）；离线画断续红平线；连接/选线中画掉拍波形；Reduce Motion 完全静止。
private struct HMConnectionEKGScopeView: View, Equatable {
    let samples: [Int]
    let baselineLatencyMS: Int?
    let tone: HMConnectionMonitorTone
    let isScrolling: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var clockOffset: TimeInterval = 0
    @State private var pausedWallTime: TimeInterval?

    private static let pitch: CGFloat = 7.0
    private static let sweepSeconds: Double = 4.6
    private static let beatInterval: Double = 1.28
    private static let frameInterval: Double = 1.0 / 20.0
    private static let subSamples = 6
    /// Reduce Motion / 后台暂停时固定在一段有完整 QRS 波的相位（4.6s 周期的 ~81%）。
    private static let stillTime: TimeInterval = 3.75
    private static let thresholds: [Double] = [0.18, 0.36, 0.56, 0.76, 0.90]
    private static let opacities: [Double] = [0.28, 0.45, 0.64, 0.82, 1.0]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.samples == rhs.samples
            && lhs.baselineLatencyMS == rhs.baselineLatencyMS
            && lhs.tone == rhs.tone
            && lhs.isScrolling == rhs.isScrolling
    }

    private var staticPause: Bool {
        reduceMotion || scenePhase != .active
    }

    private var isPaused: Bool {
        staticPause || isScrolling
    }

    var body: some View {
        return TimelineView(.animation(minimumInterval: Self.frameInterval, paused: isPaused)) { timeline in
            Canvas(rendersAsynchronously: true) { context, size in
                let time = displayTime(timelineDate: timeline.date)
                draw(context: &context, size: size, time: time)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: isPaused) { _, paused in
            let now = Date().timeIntervalSinceReferenceDate
            if paused {
                if pausedWallTime == nil { pausedWallTime = now }
            } else if let start = pausedWallTime {
                clockOffset += now - start
                pausedWallTime = nil
            }
        }
    }

    /// 滚动暂停时冻结在按下瞬间的相位（不跳 stillTime），恢复时用 clockOffset 补偿暂停时长、相位连续。
    private func displayTime(timelineDate: Date) -> TimeInterval {
        if staticPause { return Self.stillTime }
        if let pausedWallTime { return pausedWallTime - clockOffset }
        return timelineDate.timeIntervalSinceReferenceDate - clockOffset
    }

    private func gauss(_ x: Double, _ sigma: Double) -> Double {
        let s = max(0.0001, sigma)
        return exp(-(x * x) / (2 * s * s))
    }

    /// 单个延迟样本映射成一次 P–QRS–T 波：延迟越高，PR 间期越长、QRS 波群越宽。
    private func beatValue(after d: Double, milliseconds: Int) -> Double {
        guard d >= 0, d < Self.beatInterval else { return 0 }
        let rtt = Double(max(1, milliseconds))
        let w = 1.0 + min(1.15, rtt / 320.0)
        let p = 0.15 + min(0.20, rtt / 1100.0)
        let r = 1.0 / (0.80 + 0.20 * w)
        var v = 0.13 * gauss(d - 0.065, 0.026)
        v += -0.11 * gauss(d - (p - 0.012 * w), 0.009 * w)
        v += r * gauss(d - p, 0.0105 * w)
        v += -0.25 * r * gauss(d - (p + 0.023 * w), 0.011 * w)
        v += 0.20 * gauss(d - (p + 0.17 + 0.055 * w), 0.048 * w)
        return v
    }

    private func signal(at time: Double) -> Double {
        guard !samples.isEmpty else { return 0 }
        let beatIndex = Int(floor(time / Self.beatInterval))
        let local = time - Double(beatIndex) * Self.beatInterval
        let ms = samples[abs(beatIndex) % samples.count]
        return beatValue(after: local, milliseconds: ms)
    }

    /// 一列覆盖 `span` 秒：在列内取 6 个子采样中最强的一个，窄 R 峰不会掉到列缝之间。
    private func columnValue(centerTime: Double, span: Double) -> Double {
        var best = 0.0
        let halfSpan = span * 0.5
        let step = span / Double(Self.subSamples)
        for k in 0..<Self.subSamples {
            let t = centerTime - halfSpan + Double(k) * step
            let v = signal(at: t)
            if abs(v) > abs(best) { best = v }
        }
        return best
    }

    private func draw(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        guard size.width > 0, size.height > 0 else { return }
        let pitch = Self.pitch
        let columns = max(4, Int((size.width - 24) / pitch) + 1)
        let rows = max(7, Int((size.height - 20) / pitch) + 1)
        let originX = (size.width - CGFloat(columns - 1) * pitch) * 0.5
        let originY = (size.height - CGFloat(rows - 1) * pitch) * 0.5

        var intensities = [Double](repeating: 0, count: columns * rows)
        fillGrid(
            into: &intensities,
            columns: columns,
            rows: rows,
            time: time
        )

        let xPositions: [CGFloat] = (0..<columns).map { originX + CGFloat($0) * pitch }

        // 1. 单趟扫描把全部点分桶到底点 + 5 个亮度 Path（替代原先 6 趟全网格重复扫描与逐帧数组分配）。
        var basePath = Path()
        let baseRadius: CGFloat = contrast == .increased ? 1.25 : 1.1
        var bucketPaths = [Path](repeating: Path(), count: Self.thresholds.count)
        let thresholds = Self.thresholds

        for row in 0..<rows {
            let rowBase = row * columns
            let cy = originY + CGFloat(row) * pitch
            for col in 0..<columns {
                let v = intensities[rowBase + col]
                let cx = xPositions[col]
                if v < thresholds[0] {
                    basePath.addEllipse(in: CGRect(x: cx - baseRadius, y: cy - baseRadius,
                                                   width: baseRadius * 2, height: baseRadius * 2))
                } else {
                    let bucket: Int
                    if v < thresholds[1] {
                        bucket = 0
                    } else if v < thresholds[2] {
                        bucket = 1
                    } else if v < thresholds[3] {
                        bucket = 2
                    } else if v < thresholds[4] {
                        bucket = 3
                    } else {
                        bucket = 4
                    }
                    let radius: CGFloat = bucket >= 3 ? 1.5 : 1.4
                    bucketPaths[bucket].addEllipse(in: CGRect(x: cx - radius, y: cy - radius,
                                                               width: radius * 2, height: radius * 2))
                }
            }
        }
        let baseAlpha = colorScheme == .dark ? 0.24 : 0.28
        let baseTint = contrast == .increased ? baseAlpha + 0.12 : baseAlpha
        context.fill(basePath, with: .color(HMColor.textTertiary.opacity(baseTint)))

        // 2. 按亮度分桶点亮 LED 点（5 次批量 fill，分桶边界/半径/透明度与原实现一致）。
        let traceTint = tone.traceTint
        for bucket in 0..<Self.thresholds.count where !bucketPaths[bucket].isEmpty {
            context.fill(bucketPaths[bucket], with: .color(traceTint.opacity(Self.opacities[bucket])))
        }

        // 3. 扫描笔尖：柔和光晕 + 亮点核心（离线时不画活跃笔尖，只留衰减平线）。
        if tone != .offline && tone != .idle {
            let n = columns
            let phase = (time / Self.sweepSeconds).truncatingRemainder(dividingBy: 1)
            let head = (phase < 0 ? phase + 1 : phase) * Double(n)
            let penCol = min(n - 1, max(0, Int(head)))
            let penRow = penRowPosition(
                from: intensities, columns: columns, rows: rows, column: penCol
            )
            let px = originX + CGFloat(penCol) * pitch
            let py = originY + CGFloat(penRow) * pitch
            let halo = CGRect(x: px - 4.6, y: py - 4.6, width: 9.2, height: 9.2)
            context.fill(Path(ellipseIn: halo), with: .color(traceTint.opacity(0.16)))
            let core = CGRect(x: px - 1.9, y: py - 1.9, width: 3.8, height: 3.8)
            context.fill(Path(ellipseIn: core), with: .color(traceTint.opacity(0.96)))
        }
    }

    private func penRowPosition(from intensities: [Double], columns: Int, rows: Int, column: Int) -> Double {
        var bestRow = Int((Double(rows - 1) * 0.62).rounded())
        var bestValue = -1.0
        for row in 0..<rows {
            let v = intensities[row * columns + column]
            if v > bestValue {
                bestValue = v
                bestRow = row
            }
        }
        return Double(bestRow)
    }

    private func fillGrid(
        into intensities: inout [Double],
        columns n: Int,
        rows: Int,
        time t: TimeInterval
    ) {
        let gap = max(3, Int((Double(n) * 0.055).rounded()))
        let rawPhase = (t / Self.sweepSeconds).truncatingRemainder(dividingBy: 1)
        let phase = rawPhase < 0 ? rawPhase + 1 : rawPhase
        let head = phase * Double(n)
        let span = Self.sweepSeconds / Double(n)

        let baseMS = Double(baselineLatencyMS ?? averageSample() ?? 60)
        let sagRows = min(1.0, max(-0.8, (baseMS - 80.0) / 220.0))
        // 四舍五入到整数行，保证平坦基线是干净的一行点而不是相邻两行各亮一半。
        let centerRow = ((Double(rows - 1) * 0.62).rounded() + sagRows).rounded()
        let ampRows = Double(rows - 1) * 0.46

        var ys = [Double](repeating: centerRow, count: n)
        var light = [Double](repeating: 0, count: n)

        for i in 0..<n {
            let behind = (head - Double(i) + Double(n)).truncatingRemainder(dividingBy: Double(n))
            if behind > Double(n) - Double(gap) {
                ys[i] = centerRow
                light[i] = 0
                continue
            }
            let tw = t - behind / Double(n) * Self.sweepSeconds
            var value = 0.0
            var brightnessScale = 1.0
            var blank = false

            switch tone {
            case .online, .degraded:
                value = columnValue(centerTime: tw, span: span)
            case .active:
                let beatIndex = Int(floor(tw / Self.beatInterval))
                if abs(beatIndex) % 3 == 1 {
                    value = 0
                    brightnessScale = 0.30
                } else {
                    value = columnValue(centerTime: tw, span: span) * 0.9
                    brightnessScale = 0.78
                }
            case .offline:
                value = 0
                let segment = Int(floor(tw / 0.36))
                if abs(segment) % 4 == 1 { blank = true }
                brightnessScale = 0.58
            case .repair:
                let beatIndex = Int(floor(tw / Self.beatInterval))
                if abs(beatIndex) % 2 == 1 {
                    value = 0
                    brightnessScale = 0.28
                } else {
                    value = columnValue(centerTime: tw, span: span) * 0.85
                    brightnessScale = 0.72
                }
            case .idle:
                value = 0
                brightnessScale = 0.48
            }

            let age = behind / Double(n) * Self.sweepSeconds
            let fade = exp(-age / 1.55)
            let edgeFade = min(1.0, Double(min(i + 1, n - i)) / 4.0)
            let brightness = (0.24 + 0.76 * fade) * brightnessScale * edgeFade

            if blank {
                ys[i] = centerRow
                light[i] = 0
            } else {
                ys[i] = min(Double(rows - 2), max(1.0, centerRow - value * ampRows))
                light[i] = brightness
            }
        }

        for i in 0..<n where light[i] > 0 {
            let y = ys[i]
            let before = i > 0 && light[i - 1] > 0 ? (y + ys[i - 1]) * 0.5 : y
            let after = i + 1 < n && light[i + 1] > 0 ? (y + ys[i + 1]) * 0.5 : y
            let lo = min(y, min(before, after))
            let hi = max(y, max(before, after))
            let j0 = max(0, Int((lo - 1.5).rounded(.down)))
            let j1 = min(rows - 1, Int((hi + 1.5).rounded(.up)))
            guard j0 <= j1 else { continue }
            for j in j0...j1 {
                let fj = Double(j)
                let d = fj < lo ? lo - fj : (fj > hi ? fj - hi : 0)
                let v = exp(-(d * d) / 0.48) * light[i]
                if v > intensities[j * n + i] {
                    intensities[j * n + i] = v
                }
            }
        }
    }

    private func averageSample() -> Int? {
        guard !samples.isEmpty else { return nil }
        return samples.reduce(0, +) / samples.count
    }
}
