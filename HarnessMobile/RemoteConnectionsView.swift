import SwiftUI
import UIKit

struct RemoteConnectionsView: View {
    @StateObject private var registry = ConnectionRegistry()
    let remoteDrafts: RemoteChatDraftStore
    /// 远程聊天页顶部「本机」快捷入口：只切到本机 Tab，不改变本机/远程各自的页面栈。
    var onSwitchToLocal: (() -> Void)? = nil
    @State private var showPairing = false

    init(remoteDrafts: RemoteChatDraftStore, onSwitchToLocal: (() -> Void)? = nil) {
        self.remoteDrafts = remoteDrafts
        self.onSwitchToLocal = onSwitchToLocal
    }

    var body: some View {
        NavigationStack {
            Group {
                if registry.profiles.isEmpty {
                    emptyState
                } else {
                    profileList
                }
            }
            .navigationTitle("远程")
            .navigationBarTitleDisplayMode(.large)
            .hmEnableInteractivePop()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        HMHaptics.tap()
                        showPairing = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("配对远程电脑")
                }
            }
            .sheet(isPresented: $showPairing) {
                AIHubPairingSheet(registry: registry)
            }
            .tint(HMColor.accent)
        }
    }

    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 12) {
                HMStateCard(
                    icon: "desktopcomputer",
                    title: "直连远程电脑",
                    message: "扫描电脑面板上的 AI Hub 配对二维码，或粘贴配对链接，完成加密配对后即可只读查看远程会话列表。",
                    tint: HMColor.accent,
                    actionTitle: "配对远程电脑",
                    action: { showPairing = true }
                )
                HMNotice(text: "只接受局域网、VPN 或手填的 HTTP/HTTPS 直连地址；中转与 TCP 线路不在当前版本支持范围。配对成功后二维码即失效。", tone: .info, icon: "wifi")
            }
            .padding(.horizontal, HMMetrics.pagePadding)
            .padding(.top, 30)
            .padding(.bottom, 28)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
    }

    private var profileList: some View {
        List {
            Section {
                ForEach(registry.profiles) { profile in
                    NavigationLink {
                        RemoteConnectionDetailView(profile: profile,
                                                   state: registry.state(for: profile.id),
                                                   registry: registry,
                                                   remoteDrafts: remoteDrafts,
                                                   onSwitchToLocal: onSwitchToLocal)
                    } label: {
                        RemoteProfileRow(profile: profile, state: registry.state(for: profile.id))
                    }
                }
                .onDelete { offsets in
                    let removedIDs = Set(offsets.compactMap { index -> UUID? in
                        registry.profiles.indices.contains(index) ? registry.profiles[index].id : nil
                    })
                    registry.remove(at: offsets)
                    for id in removedIDs { remoteDrafts.removeProfileDrafts(id) }
                }
            } header: {
                HMSectionLabel(title: "已配对 / 已保存的电脑")
            } footer: {
                Text("设备凭据只保存在本机 Keychain；删除档案会同时删除本机保存的远程凭据，不影响本机会话。左滑可删除。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textTertiary)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listRowBackground(HMColor.surface)
        .listRowSeparatorTint(HMColor.hairline)
    }
}

private struct RemoteProfileRow: View {
    let profile: ConnectionProfile
    @ObservedObject var state: RemoteConnectionState

    var body: some View {
        HStack(spacing: 11) {
            HMIconTile(systemName: "desktopcomputer", tint: HMColor.accent, size: 36, iconSize: 15)
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                Text(profile.displayAddress)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            HMBadge(text: state.status.title, tint: state.status.tint)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(profile.name)，\(profile.displayAddress)，\(state.status.title)")
    }
}
