import SwiftUI

/// 同一台电脑的直连/自建中转/Cloudflare 候选线路测速与手动切换；仅 /health 匿名探测与本机地址切换。
///
/// 语义约定：✓ 只表示「你的选择」（自动模式或手动固定线）；「使用中」徽标 + 左侧竖条
/// 只表示「当前实际在走的线路」。点行/单选即选择（当前线路行点选=手动固定，离线不可点）。
/// 去掉「关闭」钮，半屏/全屏 sheet 直接下滑关闭。
struct RemoteNetworkLinesSheet: View {
    let profile: ConnectionProfile
    let registry: ConnectionRegistry
    @ObservedObject var state: RemoteConnectionState
    /// 下滑关闭已判定、关闭动画进行中：暂停 EKG 时钟并停止测速结果回写，避免动画期间重排。
    var isDismissing: Bool = false
    @Environment(\.dismiss) private var dismiss
    @State private var probes: [String: RemoteLineProbeState] = [:]
    @State private var isMeasuring = false
    @State private var switchError: String?
    @State private var measureTask: Task<Void, Never>?
    @State private var measureGeneration = 0
    @State private var isScrolling = false

    private var currentProfile: ConnectionProfile {
        registry.profiles.first(where: { $0.id == profile.id }) ?? profile
    }
    private var lines: [RemoteNetworkLine] { currentProfile.resolvedCandidateLines() }
    private var currentURLString: String? { currentProfile.resolvedBaseURL?.absoluteString }
    private var autoRowProbe: RemoteLineProbeState {
        if state.isAutoSelecting { return .measuring }
        if isMeasuring { return .measuring }
        let best = lines.compactMap { line -> Int? in
            guard case .ok(let ms) = probes[line.id] else { return nil }
            return ms
        }.min()
        if let best { return .ok(best) }
        if currentProfile.lineMode == .automatic {
            return state.bestAutoProbe
        }
        for line in lines {
            if case .failed(let reason) = probes[line.id] {
                return .failed(reason)
            }
        }
        return .idle
    }

    var body: some View {
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    heroCard

                    if let switchError {
                        HMNotice(text: switchError, tone: .error, icon: "exclamationmark.triangle.fill")
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("线路选择")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .padding(.horizontal, 4)
                            .accessibilityAddTraits(.isHeader)
                        linesCard
                        footerNotes
                    }
                }
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.top, 6)
                .padding(.bottom, 32)
                .frame(maxWidth: HMSheetMetrics.maxWidth)
                .frame(maxWidth: .infinity)
            }
            .onScrollPhaseChange { _, newPhase, _ in
                let scrolling = newPhase != .idle
                if isScrolling != scrolling { isScrolling = scrolling }
            }
            .background(HMBackdrop())
            .tint(HMColor.accent)
            .navigationTitle("网络线路")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDragIndicator(.visible)
        .task { await measureAll() }
        .onChange(of: isDismissing) { _, dismissing in
            guard dismissing else { return }
            measureTask?.cancel()
            isMeasuring = false
        }
        .onDisappear {
            measureTask?.cancel()
            isScrolling = false
        }
    }

    // MARK: - Hero 连接监控卡

    private var heroCard: some View {
        return HMConnectionMonitorCard(
            computerName: profile.name,
            address: currentProfile.displayAddress,
            routeName: heroRouteName,
            statusText: heroStatusText,
            tone: heroTone,
            latencySamples: state.recentLatencies,
            baselineLatencyMS: state.rollingLatencyMS,
            statusSymbol: heroStatusSymbol,
            isMeasuring: isMeasuring,
            isScrolling: isScrolling || isDismissing,
            onMeasure: {
                Task { await measureAll() }
            }
        )
        .accessibilityIdentifier("remote-network-lines-hero")
    }

    private var heroRouteName: String {
        if let currentLine = lines.first(where: { $0.urlString == currentURLString }) {
            return currentLine.label
        }
        return currentProfile.lineMode == .automatic ? "自动选路" : "当前线路"
    }

    private var heroOnlineLatencyMS: Int? {
        if let ms = state.rollingLatencyMS { return ms }
        if case .ok(let ms) = state.currentLineProbe { return ms }
        return nil
    }

    private var heroStatusText: String {
        if state.needsRepair || state.status == .unpaired { return "需重新配对" }
        if state.status == .connecting || state.isLoading { return "连接中…" }
        if state.isAutoSelecting { return "选线中…" }
        switch state.status {
        case .online:
            if let ms = heroOnlineLatencyMS { return "在线 · \(ms) ms" }
            return "在线"
        case .offline:
            return "离线"
        case .disconnected:
            return "未连接"
        case .connecting:
            return "连接中…"
        case .unpaired:
            return "需重新配对"
        }
    }

    private var heroStatusSymbol: String {
        if state.needsRepair || state.status == .unpaired { return "lock.slash" }
        if state.status == .connecting || state.isLoading { return "arrow.triangle.2.circlepath" }
        if state.isAutoSelecting { return "arrow.left.arrow.right" }
        switch state.status {
        case .online:
            return heroTone == .degraded ? "tortoise.fill" : "waveform.path.ecg"
        case .offline, .disconnected:
            return "network.slash"
        case .connecting:
            return "arrow.triangle.2.circlepath"
        case .unpaired:
            return "lock.slash"
        }
    }

    private var heroTone: HMConnectionMonitorTone {
        if state.needsRepair || state.status == .unpaired { return .repair }
        if state.status == .connecting || state.isLoading { return .active }
        if state.isAutoSelecting { return .active }
        switch state.status {
        case .online:
            if let ms = heroOnlineLatencyMS, ms > 200 { return .degraded }
            return .online
        case .offline:
            return .offline
        case .disconnected:
            return .idle
        case .connecting:
            return .active
        case .unpaired:
            return .repair
        }
    }

    // MARK: - 线路卡片列表

    private var linesCard: some View {
        return VStack(spacing: 0) {
            autoRow
            HMDivider(leadingInset: 46)
            ForEach(lines) { line in
                lineRow(line)
            }
        }
        .background(HMColor.surface)
        .clipShape(RoundedRectangle(cornerRadius: HMMetrics.radiusL, style: .continuous))
    }

    private var footerNotes: some View {
        return Text("✓ 为所选线路；「使用中」为当前实际线路。")
            .font(.system(size: 14, weight: .regular))
            .foregroundStyle(HMColor.textSecondary)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
            .padding(.top, 2)
    }

    private var autoRow: some View {
        let selected = currentProfile.lineMode == .automatic
        return Button {
            chooseAutomatic()
        } label: {
            HStack(spacing: 10) {
                selectionGlyph(isSelected: selected)
                VStack(alignment: .leading, spacing: 3) {
                    Text("自动")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(HMColor.textPrimary)
                    Text("优先直连，直连不可达时经自建中转/Cloudflare 兜底")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    if state.isAutoSelecting || autoRowProbe == .measuring {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .controlSize(.mini)
                            .tint(HMColor.textSecondary)
                            .accessibilityHidden(true)
                    }
                    Text(autoProbeText)
                        .font(.system(size: 14, weight: .medium).monospacedDigit())
                        .foregroundStyle(probeTint(autoRowProbe))
                        .lineLimit(1)
                }
                .fixedSize()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("自动，优先直连，直连不可达时经自建中转/Cloudflare 兜底")
        .accessibilityValue(selected ? "已选中，\(autoProbeText)" : autoProbeText)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityHint(selected ? "当前为自动选路" : "轻点切换为自动选路")
    }

    private var autoProbeText: String {
        if state.isAutoSelecting { return "选线中…" }
        return autoRowProbe.displayText
    }

    @ViewBuilder
    private func lineRow(_ line: RemoteNetworkLine) -> some View {
        let isCurrent = line.urlString == currentURLString
        let isPinned = currentProfile.lineMode == .manual && isCurrent
        let probe = probes[line.id] ?? .idle
        let canChoose = isCurrent || probe.isReachable
        VStack(spacing: 0) {
            Button {
                choose(line, probe: probe)
            } label: {
                lineRowContent(line, probe: probe)
            }
            .buttonStyle(.plain)
            .disabled(!canChoose)
            .opacity(canChoose ? 1 : 0.65)
            .accessibilityLabel(lineAccessibilityLabel(line, probe: probe, isCurrent: isCurrent, isPinned: isPinned))
            .accessibilityHint(lineAccessibilityHint(probe: probe, isCurrent: isCurrent, isPinned: isPinned))
            .accessibilityAddTraits(isPinned ? [.isSelected] : [])
            if line.id != lines.last?.id {
                HMDivider(leadingInset: 46)
            }
        }
        .background(isCurrent ? HMColor.fillSoft : Color.clear)
        .overlay(alignment: .leading) {
            if isCurrent {
                Capsule()
                    .fill(HMColor.accent)
                    .frame(width: 3)
                    .padding(.vertical, 14)
                    .padding(.leading, 4)
            }
        }
    }

    @ViewBuilder
    private func lineRowContent(
        _ line: RemoteNetworkLine,
        probe: RemoteLineProbeState
    ) -> some View {
        let isCurrent = line.urlString == currentURLString
        let isPinned = currentProfile.lineMode == .manual && isCurrent
        HStack(alignment: .center, spacing: 10) {
            selectionGlyph(isSelected: isPinned)
            lineTextColumn(line, isCurrent: isCurrent)
            Spacer(minLength: 8)
            Text(probe.displayText)
                .font(.system(size: 14, weight: .medium).monospacedDigit())
                .foregroundStyle(probeTint(probe))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    private func lineTextColumn(
        _ line: RemoteNetworkLine,
        isCurrent: Bool
    ) -> some View {
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(line.label)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                if isCurrent {
                    inUseBadge
                }
            }
            Text(line.displayAddress)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let helper = line.kind?.helperText, helper != line.label, !helper.isEmpty {
                Text(helper)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var inUseBadge: some View {
        return HStack(spacing: 4) {
            Circle()
                .fill(HMColor.success)
                .frame(width: 5, height: 5)
                .accessibilityHidden(true)
            Text("使用中")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(HMColor.fillStrong, in: Capsule())
        .fixedSize()
    }

    private func lineAccessibilityLabel(
        _ line: RemoteNetworkLine,
        probe: RemoteLineProbeState,
        isCurrent: Bool,
        isPinned: Bool
    ) -> String {
        let usage = isCurrent ? "使用中" : "未在使用"
        let selection = isPinned ? "已选择" : "未选择"
        return "\(line.label)，\(probe.displayText)，\(usage)，\(selection)"
    }

    private func lineAccessibilityHint(probe: RemoteLineProbeState, isCurrent: Bool, isPinned: Bool) -> String {
        if !isCurrent && !probe.isReachable { return Self.unavailableReason(probe) }
        if isCurrent {
            return isPinned ? "当前已固定此线路" : "轻点手动固定当前线路"
        }
        return "轻点切换并手动固定到此线路"
    }

    private func selectionGlyph(isSelected: Bool) -> some View {
        return Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: isSelected ? 18 : 17, weight: .medium))
            .foregroundStyle(isSelected ? HMColor.accent : HMColor.textSecondary.opacity(0.6))
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)
    }

    private func latencyTint(_ ms: Int) -> Color {
        if ms <= 80 { return HMColor.success }
        if ms <= 200 { return HMColor.warning }
        return HMColor.danger
    }

    private func probeTint(_ probe: RemoteLineProbeState) -> Color {
        switch probe {
        case .ok(let ms): return latencyTint(ms)
        case .failed: return HMColor.danger
        case .measuring: return HMColor.textSecondary
        case .idle: return HMColor.textTertiary
        }
    }

    private static func unavailableReason(_ probe: RemoteLineProbeState) -> String {
        switch probe {
        case .idle: return "未测速，暂不可切换"
        case .measuring: return "正在测速…"
        case .failed(let reason): return "不可切换：\(reason)"
        case .ok: return ""
        }
    }

    private func measureAll() async {
        measureTask?.cancel()
        measureGeneration &+= 1
        let generation = measureGeneration
        switchError = nil
        let snapshot = lines
        var initial: [String: RemoteLineProbeState] = [:]
        for line in snapshot { initial[line.id] = .measuring }
        probes = initial
        isMeasuring = true
        let task = Task { @MainActor in
            defer {
                if measureGeneration == generation { isMeasuring = false }
            }
            let instanceId = currentProfile.instanceId
                ?? AIHubPairedCredentials.load(profileID: currentProfile.id.uuidString)?.instanceId
            let result = await RemoteConnectionState.probeLines(snapshot, instanceId: instanceId)
            if !Task.isCancelled && measureGeneration == generation { probes = result }
        }
        measureTask = task
        await task.value
    }

    private func select(_ line: RemoteNetworkLine, probe: RemoteLineProbeState) {
        guard probe.isReachable, line.urlString != currentURLString else { return }
        guard let updated = registry.selectLine(profileID: currentProfile.id,
                                                urlString: line.urlString,
                                                mode: .manual) else {
            switchError = "切换失败：线路地址无效。"
            return
        }
        state.setCurrentLineProbe(probe)
        dismiss()
        Task { await state.load(profile: updated) }
    }

    private func choose(_ line: RemoteNetworkLine, probe: RemoteLineProbeState) {
        if line.urlString == currentURLString {
            lockCurrent()
        } else {
            select(line, probe: probe)
        }
    }

    private func lockCurrent() {
        _ = registry.setLineMode(profileID: currentProfile.id, mode: .manual)
        HMHaptics.select()
        dismiss()
    }

    private func chooseAutomatic() {
        guard let updated = registry.setLineMode(profileID: currentProfile.id, mode: .automatic) else { return }
        HMHaptics.select()
        dismiss()
        Task { await state.autoSelectBestLine(profile: updated, registry: registry) }
    }
}
