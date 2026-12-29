import SwiftUI
import UIKit

/// 同一台电脑的直连/自建中转/Cloudflare 候选线路测速与手动切换；仅 /health 匿名探测与本机地址切换。
struct RemoteNetworkLinesSheet: View {
    let profile: ConnectionProfile
    let registry: ConnectionRegistry
    @ObservedObject var state: RemoteConnectionState
    @Environment(\.dismiss) private var dismiss
    @State private var probes: [String: RemoteLineProbeState] = [:]
    @State private var isMeasuring = false
    @State private var switchError: String?
    @State private var measureTask: Task<Void, Never>?

    private var currentProfile: ConnectionProfile {
        registry.profiles.first(where: { $0.id == profile.id }) ?? profile
    }
    private var lines: [RemoteNetworkLine] { currentProfile.resolvedCandidateLines() }
    private var currentURLString: String? { currentProfile.resolvedBaseURL?.absoluteString }
    private var autoRowProbe: RemoteLineProbeState {
        if state.isAutoSelecting { return .measuring }
        if currentProfile.lineMode == .automatic { return state.bestAutoProbe }
        if isMeasuring { return .measuring }
        let best = lines.compactMap { line -> Int? in
            guard case .ok(let ms) = probes[line.id] else { return nil }
            return ms
        }.min()
        return best.map { .ok($0) } ?? .idle
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    autoRow
                    ForEach(lines) { line in
                        lineRow(line)
                    }
                } header: {
                    Text("线路选择")
                } footer: {
                    Text("线路地址由电脑自动下发（含配对二维码与连接信息）；自动模式优先直连，直连不可达时经自建中转/Cloudflare 兜底，手动模式固定指定线路。不支持裸 TCP 或厂家云中转。")
                }
                if let switchError {
                    Section {
                        HMNotice(text: switchError, tone: .error, icon: "exclamationmark.triangle.fill")
                    }
                }
            }
            .hmFormBackground()
            .navigationTitle("网络线路")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await measureAll() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isMeasuring)
                    .accessibilityLabel("重新测速")
                }
            }
        }
        .task { await measureAll() }
        .onDisappear { measureTask?.cancel() }
    }

    private var autoRow: some View {
        let selected = currentProfile.lineMode == .automatic
        return HStack(spacing: 10) {
            HMIconTile(systemName: selected ? "checkmark.circle.fill" : "wand.and.stars",
                       tint: selected ? HMColor.accent : HMColor.textTertiary,
                       size: 28, iconSize: 15)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("自动")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    if state.isAutoSelecting { HMBadge(text: "选择中", tint: HMColor.warning) }
                }
                Text("优先直连，直连不可达时经自建中转/Cloudflare 兜底")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textSecondary)
            }
            Spacer(minLength: 6)
            Text(autoRowProbe.displayText)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(autoRowProbe.tint)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { chooseAutomatic() }
        .accessibilityLabel("自动，优先直连，直连不可达时经自建中转/Cloudflare 兜底\(selected ? "，已选中" : "")")
    }

    @ViewBuilder
    private func lineRow(_ line: RemoteNetworkLine) -> some View {
        let isCurrent = line.urlString == currentURLString
        let probe = probes[line.id] ?? .idle
        let canSelect = !isCurrent && probe.isReachable
        HStack(spacing: 10) {
            HMIconTile(systemName: isCurrent ? "checkmark.circle.fill" : "network",
                       tint: isCurrent ? HMColor.accent : HMColor.textTertiary,
                       size: 28, iconSize: 15)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(line.label)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    if isCurrent { HMBadge(text: "当前", tint: HMColor.accent) }
                }
                Text(line.displayAddress)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                if let helper = line.kind?.helperText {
                    Text(helper)
                        .font(.system(size: 10.5))
                        .foregroundStyle(HMColor.textTertiary)
                }
                if !isCurrent && !probe.isReachable {
                    Text(Self.unavailableReason(probe))
                        .font(.system(size: 11))
                        .foregroundStyle(HMColor.textTertiary)
                }
            }
            Spacer(minLength: 6)
            Text(probe.displayText)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(probe.tint)
            if isCurrent {
                if currentProfile.lineMode == .automatic {
                    Button {
                        lockCurrent()
                    } label: {
                        Text("手动固定")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(HMColor.accent)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(HMColor.control, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("手动固定当前线路")
                }
            } else {
                Button {
                    select(line, probe: probe)
                } label: {
                    Text("切换")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(canSelect ? HMColor.onInk : HMColor.textTertiary)
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .background(canSelect ? AnyShapeStyle(HMColor.ink) : AnyShapeStyle(HMColor.control), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canSelect)
                .accessibilityLabel("切换到 \(line.label) \(line.displayAddress)")
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { if canSelect { select(line, probe: probe) } }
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
        switchError = nil
        let snapshot = lines
        var initial: [String: RemoteLineProbeState] = [:]
        for line in snapshot { initial[line.id] = .measuring }
        probes = initial
        isMeasuring = true
        let task = Task { @MainActor in
            defer { isMeasuring = false }
            let instanceId = currentProfile.instanceId
                ?? AIHubPairedCredentials.load(profileID: currentProfile.id.uuidString)?.instanceId
            let result = await RemoteConnectionState.probeLines(snapshot, instanceId: instanceId)
            if !Task.isCancelled { probes = result }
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
