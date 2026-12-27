import SwiftUI

/// 统一根顶部：标题 + 一枚原生融合胶囊（新建工作区 / 配对电脑）+ 本机/已配对电脑数据源行。
struct HMRootHeaderView: View {
    @ObservedObject var chat: ConversationStore
    @ObservedObject var registry: ConnectionRegistry
    @Binding var selectedSource: HMRootSource

    let onOpenAddWorkspace: () -> Void
    let onOpenPairing: () -> Void
    let onOpenLines: (UUID) -> Void

    @Namespace private var topActionsGlass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var renameTarget: ConnectionProfile?
    @State private var renameText = ""
    @State private var deleteTarget: ConnectionProfile?
    @State private var repairProfileID: UUID?

    /// 未选中数据源行：86% primary（Increase Contrast 时 100%）。
    private var quietPrimaryOpacity: Double {
        contrast == .increased ? 1 : 0.86
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                Text("Harness Mobile")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(HMColor.textPrimary)
                Spacer(minLength: 8)
                GlassEffectContainer(spacing: 0) {
                    HStack(spacing: 0) {
                        Button {
                            HMHaptics.tap()
                            onOpenAddWorkspace()
                        } label: {
                            Image(systemName: "folder.badge.plus")
                                .font(.system(size: 20, weight: .medium))
                                .foregroundStyle(HMColor.textPrimary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .glassEffectUnion(id: "rootTopActions", namespace: topActionsGlass)
                        .accessibilityLabel("新建工作区")

                        Button {
                            HMHaptics.tap()
                            onOpenPairing()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 20, weight: .medium))
                                .foregroundStyle(HMColor.textPrimary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .glassEffectUnion(id: "rootTopActions", namespace: topActionsGlass)
                        .accessibilityLabel("配对电脑")
                    }
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .padding(.top, 8)
            .padding(.bottom, 8)

            localSourceRow

            ForEach(registry.profiles) { profile in
                remoteSourceRow(profile)
            }

            Divider()
                .background(HMColor.hairline)
                .padding(.horizontal, 16)
                .padding(.top, 6)
        }
        .alert("重命名电脑", isPresented: Binding(get: { renameTarget != nil },
                                                set: { if !$0 { renameTarget = nil } })) {
            TextField("电脑名称", text: $renameText)
            Button("取消", role: .cancel) { renameTarget = nil }
            Button("保存") {
                if let target = renameTarget { registry.rename(profileID: target.id, to: renameText) }
                renameTarget = nil
            }
        }
        .alert("删除电脑档案？", isPresented: Binding(get: { deleteTarget != nil },
                                                   set: { if !$0 { deleteTarget = nil } })) {
            Button("取消", role: .cancel) { deleteTarget = nil }
            Button("删除", role: .destructive) {
                guard let target = deleteTarget else { return }
                deleteTarget = nil
                if selectedSource == .remote(profileID: target.id) { selectedSource = .local }
                registry.remove(profileID: target.id)
            }
        } message: {
            Text("会删除本机保存的该电脑档案与凭据，不影响电脑上的会话。")
        }
        .sheet(isPresented: Binding(get: { repairProfileID != nil },
                                   set: { if !$0 { repairProfileID = nil } })) {
            if let repairProfileID {
                AIHubPairingSheet(registry: registry, repairProfileID: repairProfileID)
            }
        }
    }

    @ViewBuilder
    private var localSourceRow: some View {
        let selected = selectedSource == .local
        return Button {
            HMHaptics.select()
            selectedSource = .local
        } label: {
            HStack(spacing: 10) {
                Text("本机")
                    .font(.body.weight(selected ? .semibold : .regular))
                    .foregroundStyle(HMColor.textPrimary.opacity(selected ? 1 : quietPrimaryOpacity))
                Spacer(minLength: 6)
                if !chat.isReady {
                    Text("连接中")
                        .font(.footnote)
                        .foregroundStyle(HMColor.textTertiary)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(selected ? HMColor.surfaceMuted : Color.clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .accessibilityLabel(chat.isReady ? "本机" : "本机，连接中")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private func remoteSourceRow(_ profile: ConnectionProfile) -> some View {
        let state = registry.state(for: profile.id)
        let selected = selectedSource == .remote(profileID: profile.id)
        HStack(spacing: 0) {
            Button {
                HMHaptics.select()
                selectedSource = .remote(profileID: profile.id)
            } label: {
                HStack(spacing: 8) {
                    Text(profile.name)
                        .font(.body.weight(selected ? .semibold : .regular))
                        .foregroundStyle(HMColor.textPrimary.opacity(selected ? 1 : quietPrimaryOpacity))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    remoteTrailing(state)
                }
                .padding(.leading, 12)
                .padding(.trailing, 4)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(profile.name)，\(remoteStatusText(state))")

            Button {
                HMHaptics.tap()
                onOpenLines(profile.id)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(profile.name) 网络线路")
        }
        .background(selected ? HMColor.surfaceMuted : Color.clear,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 10)
        .contextMenu {
            Button {
                renameTarget = profile
                renameText = profile.name
            } label: {
                Label("重命名电脑", systemImage: "pencil")
            }
            Button {
                repairProfileID = profile.id
            } label: {
                Label("重新配对", systemImage: "qrcode.viewfinder")
            }
            Button(role: .destructive) {
                deleteTarget = profile
            } label: {
                Label("删除电脑", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func remoteTrailing(_ state: RemoteConnectionState) -> some View {
        if state.needsRepair || state.status == .unpaired {
            Text("需重新配对")
                .font(.footnote)
                .foregroundStyle(HMColor.warning)
        } else if state.status == .online {
            if !state.isAutoSelecting, let ms = state.rollingLatencyMS {
                Text("\(ms) ms")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(HMColor.textTertiary)
                    .accessibilityLabel("线路延迟 \(ms) 毫秒")
            }
        } else {
            Text(remoteStatusText(state))
                .font(.footnote)
                .foregroundStyle(state.status == .offline ? HMColor.warning : HMColor.textTertiary)
        }
    }

    private func remoteStatusText(_ state: RemoteConnectionState) -> String {
        if state.needsRepair || state.status == .unpaired { return "需重新配对" }
        switch state.status {
        case .online: return "在线"
        case .connecting: return "连接中"
        case .offline: return "离线"
        case .disconnected: return "未连接"
        case .unpaired: return "需重新配对"
        }
    }
}
