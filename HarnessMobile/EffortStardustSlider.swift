import SwiftUI

/// 原生 SwiftUI 重写的「推理等级」滑条（独立实现，仅参考 dsh-codex-effort-slider 的交互思路）：
/// - 不使用系统 Slider：连续拖动圆角矩形 thumb，拖动中只改预览档位，松手才回调 onCommit；
/// - 手势被系统中断/取消时自动撤销预览，回到已提交档位；
/// - 轨道为蓝 → 紫 → 暖色渐变，随进度/档位显色；拖动或进入最高档时由 Canvas + TimelineView
///   自绘星尘、拖尾与最高档短促星光迸发；`accessibilityReduceMotion` 开启时完全禁用粒子与迸发。
struct HMEffortSlider: View {
    let efforts: [String]
    @Binding var index: Double
    let committedIndex: Int
    let onCommit: (Int) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var gestureActive = false
    @State private var dragFraction: CGFloat?
    @State private var pendingCommitStep: Int?
    @State private var isBursting = false
    @State private var burstToken = 0
    @State private var burstStart: TimeInterval = 0
    @State private var lastBurstStep: Int?

    private let thumbWidth: CGFloat = 18
    private let thumbHeight: CGFloat = 28
    private let trackHeight: CGFloat = 6
    private let sliderHeight: CGFloat = 48

    private var maxStep: Int { max(efforts.count - 1, 0) }
    private var steps: Int { max(efforts.count - 1, 1) }
    private var clampedCommitted: Int { min(max(committedIndex, 0), max(efforts.count - 1, 0)) }
    private var previewStep: Int { min(max(Int(index.rounded()), 0), max(efforts.count - 1, 0)) }
    private var previewFraction: CGFloat { CGFloat(previewStep) / CGFloat(steps) }
    private var displayFraction: CGFloat { min(max(dragFraction ?? previewFraction, 0), 1) }
    private var isDragging: Bool { dragFraction != nil }

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let height = max(proxy.size.height, 1)
            let travel = max(width - thumbWidth, 1)
            let fraction = displayFraction
            let thumbX = thumbWidth / 2 + fraction * travel
            let midY = height / 2
            let activeStep = min(max(Int((fraction * CGFloat(steps)).rounded()), 0), maxStep)

            ZStack(alignment: .leading) {
                if !reduceMotion {
                    stardust(
                        fraction: fraction,
                        thumbX: thumbX,
                        midY: midY,
                        width: width,
                        height: height,
                        activeStep: activeStep
                    )
                }

                track(fraction: fraction, width: width)
                    .frame(width: width, height: trackHeight)
                    .position(x: width / 2, y: midY)

                ticks(fraction: fraction, width: width, travel: travel)
                    .frame(width: width, height: 14)
                    .position(x: width / 2, y: midY)

                thumb(fraction: fraction, activeStep: activeStep)
                    .position(x: thumbX, y: midY)
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .updating($gestureActive) { _, state, _ in
                        state = true
                    }
                    .onChanged { value in
                        // 拖动刚开始时预热 Taptic Engine，保证跨过第一档就有清晰触感。
                        if dragFraction == nil { HMHaptics.prepare() }
                        pendingCommitStep = nil
                        let f = normalized(value.location.x, width: width)
                        dragFraction = f
                        let step = nearestStep(for: f)
                        if step != previewStep {
                            index = Double(step)
                            HMHaptics.select()
                        }
                        updateBurst(for: step)
                    }
                    .onEnded { value in
                        let f = normalized(value.location.x, width: width)
                        let step = nearestStep(for: f)
                        dragFraction = nil
                        index = Double(step)
                        pendingCommitStep = step
                        HMHaptics.select()
                        if step == maxStep { triggerBurst() }
                    }
            )
            .onChange(of: gestureActive) { _, active in
                guard !active else { return }
                // 延后一个主循环再判定：正常结束已由 onEnded 写入 pendingCommitStep；
                // 若手势被系统取消，onEnded 不会执行，这里撤销预览回到已提交档位。
                DispatchQueue.main.async {
                    if let pending = pendingCommitStep {
                        pendingCommitStep = nil
                        onCommit(pending)
                    } else {
                        dragFraction = nil
                        index = Double(clampedCommitted)
                    }
                }
            }
        }
        .frame(height: sliderHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("推理等级")
        .accessibilityValue(efforts.isEmpty ? "" : efforts[min(max(Int(index.rounded()), 0), efforts.count - 1)])
        .accessibilityAdjustableAction { direction in
            let current = min(max(Int(index.rounded()), 0), max(efforts.count - 1, 0))
            let next: Int
            switch direction {
            case .increment: next = min(current + 1, max(efforts.count - 1, 0))
            case .decrement: next = max(current - 1, 0)
            default: return
            }
            guard next != current, efforts.count > 1 else { return }
            HMHaptics.select()
            index = Double(next)
            onCommit(next)
        }
    }

    // MARK: - 坐标换算

    private func normalized(_ x: CGFloat, width: CGFloat) -> CGFloat {
        let travel = max(width - thumbWidth, 1)
        return min(max((x - thumbWidth / 2) / travel, 0), 1)
    }

    private func nearestStep(for fraction: CGFloat) -> Int {
        min(max(Int((fraction * CGFloat(maxStep)).rounded()), 0), maxStep)
    }

    // MARK: - 轨道 / 刻度

    @ViewBuilder
    private func track(fraction: CGFloat, width: CGFloat) -> some View {
        let travel = max(width - thumbWidth, 1)
        let progressWidth = thumbWidth / 2 + fraction * travel
        ZStack(alignment: .leading) {
            Capsule()
                .fill(HMColor.fillSoft)
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [HMColor.accent, HMColor.accentDeep, HMColor.warning],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: width)
                .mask(alignment: .leading) {
                    Rectangle()
                        .frame(width: max(progressWidth, 1))
                }
                .shadow(color: HMColor.accentDeep.opacity(isDragging ? 0.35 : 0), radius: 6, x: 0, y: 0)
        }
        .frame(width: width, height: trackHeight)
    }

    private func ticks(fraction: CGFloat, width: CGFloat, travel: CGFloat) -> some View {
        return ZStack(alignment: .leading) {
            ForEach(0...maxStep, id: \.self) { step in
                let ratio = CGFloat(step) / CGFloat(steps)
                let x = thumbWidth / 2 + ratio * travel
                let passed = ratio <= fraction + 0.001
                Circle()
                    .fill(passed ? Color.white.opacity(0.95) : HMColor.textTertiary.opacity(0.55))
                    .frame(width: step == previewStep ? 4 : 3, height: step == previewStep ? 4 : 3)
                    .position(x: x, y: 7)
            }
        }
        .frame(width: width, height: 14)
    }

    // MARK: - 圆角矩形 thumb

    @ViewBuilder
    private func thumb(fraction: CGFloat, activeStep: Int) -> some View {
        let warm = fraction >= 0.5
        let leading: Color = warm ? HMColor.accentDeep : HMColor.bubbleStart
        let trailing: Color = warm ? HMColor.warning : HMColor.accentDeep
        let tilt = isDragging ? Double(fraction - 0.5) * 14 : 0
        let glow: Color = activeStep >= maxStep && maxStep > 0 ? HMColor.warning : HMColor.bubbleEnd
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [leading, trailing],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .frame(width: thumbWidth, height: thumbHeight)
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LinearGradient(colors: [Color.white.opacity(0.42), Color.clear], startPoint: .top, endPoint: .center))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.72), lineWidth: 1)
            )
            .shadow(color: glow.opacity(isDragging ? 0.6 : 0.35), radius: isDragging ? 10 : 6, x: 0, y: 2)
            .scaleEffect(isDragging ? 1.12 : 1)
            .rotationEffect(.degrees(tilt))
            .animation(.spring(response: 0.28, dampingFraction: 0.72), value: isDragging)
    }

    // MARK: - 星尘 / 最高档迸发

    private func updateBurst(for step: Int) {
        if step == maxStep, maxStep > 0 {
            if lastBurstStep != maxStep {
                lastBurstStep = maxStep
                triggerBurst()
            }
        } else {
            lastBurstStep = step
        }
    }

    private func triggerBurst() {
        guard !reduceMotion else { return }
        burstToken &+= 1
        let token = burstToken
        burstStart = Date().timeIntervalSinceReferenceDate
        isBursting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.72) {
            guard burstToken == token else { return }
            isBursting = false
        }
    }

    @ViewBuilder
    private func stardust(fraction: CGFloat, thumbX: CGFloat, midY: CGFloat, width: CGFloat, height: CGFloat, activeStep: Int) -> some View {
        if isDragging || isBursting {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                Canvas { context, _ in
                    drawStardust(
                        context: &context,
                        time: timeline.date.timeIntervalSinceReferenceDate,
                        fraction: fraction,
                        thumbX: thumbX,
                        midY: midY,
                        width: width,
                        height: height,
                        activeStep: activeStep
                    )
                }
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    private func drawStardust(
        context: inout GraphicsContext,
        time: TimeInterval,
        fraction: CGFloat,
        thumbX: CGFloat,
        midY: CGFloat,
        width: CGFloat,
        height: CGFloat,
        activeStep: Int
    ) {
        let palette: [Color] = [HMColor.accent, HMColor.accentDeep, HMColor.warning, Color.white.opacity(0.92)]
        let burstProgress: CGFloat = isBursting ? CGFloat(min(max((time - burstStart) / 0.72, 0), 1)) : 1

        // 拖动时 thumb 后方的短拖尾（不追踪速度，只做轻量残影）
        if isDragging {
            for index in 0..<5 {
                let t = CGFloat(index + 1) / 5
                let x = thumbX - CGFloat(11 + index * 5) * (0.55 + fraction * 0.75)
                let sway = CGFloat(sin(time * 9 + Double(index) * 1.7)) * (1.4 + CGFloat(index) * 0.45)
                let radius = max(0.8, 2.4 - CGFloat(index) * 0.32)
                let center = clampedPoint(x: x, y: midY + sway, width: width, height: height)
                let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                context.fill(Path(ellipseIn: rect), with: .color(palette[index % 3].opacity(max(0.08, 0.5 * (1 - t)))))
            }
        }

        // thumb 周围随档位变色的星尘；最高档迸发时向外扩散并渐隐
        let starCount = isBursting ? 16 : (isDragging ? 9 : 0)
        if starCount > 0 {
            for index in 0..<starCount {
                let seed = Double(index) * 2.399963 + 0.7
                let phase = seed + time * (0.65 + Double(index % 3) * 0.22)
                let baseOrbit = CGFloat(10 + (index * 7) % 13)
                let orbit = isBursting ? baseOrbit + burstProgress * 17 : baseOrbit
                let rawX = thumbX + CGFloat(cos(phase)) * orbit
                let rawY = midY + CGFloat(sin(phase)) * orbit * 0.62
                let center = clampedPoint(x: rawX, y: rawY, width: width, height: height)
                let twinkle = 0.58 + 0.42 * CGFloat(sin(time * 4.2 + Double(index) * 1.37))
                let fade: CGFloat = isBursting ? max(0.12, 1 - burstProgress * 0.8) : 0.9
                let radius = CGFloat(1.1 + Double((index * 5) % 4) * 0.45)
                let color: Color = index % 4 == 3 ? palette[3] : palette[(activeStep + index) % 3]
                if index % 3 == 0 {
                    let path = sparklePath(center: center, radius: radius * 1.9)
                    context.fill(path, with: .color(color.opacity(twinkle * fade)))
                } else {
                    let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                    context.fill(Path(ellipseIn: rect), with: .color(color.opacity(twinkle * fade)))
                }
            }
        }
    }

    private func clampedPoint(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> CGPoint {
        CGPoint(
            x: min(max(x, 3), max(width - 3, 3)),
            y: min(max(y, 3), max(height - 3, 3))
        )
    }

    /// 四角星（内凹的四点星形）路径，用于星尘中的较亮颗粒。
    private func sparklePath(center: CGPoint, radius: CGFloat) -> Path {
        var path = Path()
        let r = radius
        let inner = r * 0.28
        path.move(to: CGPoint(x: center.x, y: center.y - r))
        path.addQuadCurve(to: CGPoint(x: center.x + r, y: center.y), control: CGPoint(x: center.x + inner, y: center.y - inner))
        path.addQuadCurve(to: CGPoint(x: center.x, y: center.y + r), control: CGPoint(x: center.x + inner, y: center.y + inner))
        path.addQuadCurve(to: CGPoint(x: center.x - r, y: center.y), control: CGPoint(x: center.x - inner, y: center.y + inner))
        path.addQuadCurve(to: CGPoint(x: center.x, y: center.y - r), control: CGPoint(x: center.x - inner, y: center.y - inner))
        path.closeSubpath()
        return path
    }
}
