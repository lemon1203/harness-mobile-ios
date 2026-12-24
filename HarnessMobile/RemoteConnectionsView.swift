import SwiftUI

/// 一台远程电脑的本地配置。远程传输协议在 M3 接入；当前只保存连接档案，
/// 不发起网络请求、不保存密钥。
struct ConnectionProfile: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var host: String
    var port: Int
}

/// 每个远程连接一份独立的前端状态（草稿、当前会话、连接状态）。
@MainActor
final class RemoteConnectionState: ObservableObject {
    @Published var draft = ""
    @Published var lastSessionTitle = "新会话"
    @Published var status = "未连接"
}

@MainActor
final class ConnectionRegistry: ObservableObject {
    @Published private(set) var profiles: [ConnectionProfile] = []
    private var states: [UUID: RemoteConnectionState] = [:]
    private let defaultsKey = "harness-mobile.remote-profiles.v1"

    init() { load() }

    func state(for id: UUID) -> RemoteConnectionState {
        if let existing = states[id] { return existing }
        let created = RemoteConnectionState()
        states[id] = created
        return created
    }

    func add(name: String, host: String, port: Int) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedHost.isEmpty else { return }
        profiles.append(ConnectionProfile(id: UUID(), name: trimmedName, host: trimmedHost, port: port))
        save()
    }

    func remove(at offsets: IndexSet) {
        for index in offsets { states.removeValue(forKey: profiles[index].id) }
        profiles.remove(atOffsets: offsets)
        save()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([ConnectionProfile].self, from: data) else { return }
        profiles = decoded
    }

    private func save() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}

struct RemoteConnectionsView: View {
    @StateObject private var registry = ConnectionRegistry()
    @State private var showAdd = false

    private var remoteHeader: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("远程")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(HMColor.textPrimary)
                Text("远程电脑连接档案 · 仅本机保存")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
            }
            Spacer(minLength: 6)
            if !registry.profiles.isEmpty {
                Button {
                    HMHaptics.tap()
                    showAdd = true
                } label: {
                    HMBarIcon(systemName: "plus", size: 36, iconSize: 14)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HMScaleButtonStyle())
                .accessibilityLabel("添加远程电脑")
            }
        }
        .padding(.horizontal, HMMetrics.pagePadding)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .background {
            HMHeaderBarBackdrop(fill: HMColor.canvas, hairlineOnBottom: true)
                .ignoresSafeArea(edges: .top)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                HMBackdrop()
                Group {
                    if registry.profiles.isEmpty {
                        ScrollView {
                            VStack(spacing: 12) {
                                HMStateCard(
                                    icon: "desktopcomputer",
                                    title: "远程电脑",
                                    message: "每台远程 PC 一份独立的工作区、会话列表与草稿。\n远程连接协议将在 M3 接入；当前只保存连接档案，不发起网络连接。",
                                    tint: HMColor.accent,
                                    actionTitle: "添加远程电脑",
                                    action: { showAdd = true }
                                )
                                HMNotice(text: "M3 接入远程协议前，这里不会向任何地址发起网络请求，也不保存密钥。", tone: .info, icon: "wifi.slash")
                            }
                            .padding(.horizontal, HMMetrics.pagePadding)
                            .padding(.top, 30)
                            .padding(.bottom, 28)
                            .frame(maxWidth: 600)
                            .frame(maxWidth: .infinity)
                        }
                    } else {
                        List {
                            Section {
                                ForEach(registry.profiles) { profile in
                                    NavigationLink {
                                        RemoteConnectionDetailView(profile: profile, state: registry.state(for: profile.id))
                                    } label: {
                                        HStack(spacing: 11) {
                                            HMIconTile(systemName: "desktopcomputer", tint: HMColor.accent, size: 36, iconSize: 15)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(profile.name)
                                                    .font(.system(size: 15.5, weight: .semibold))
                                                    .foregroundStyle(HMColor.textPrimary)
                                                    .lineLimit(1)
                                                Text("\(profile.host):\(profile.port)")
                                                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                                                    .foregroundStyle(HMColor.textSecondary)
                                                    .lineLimit(1)
                                            }
                                            Spacer(minLength: 4)
                                            HMBadge(text: "未连接", tint: HMColor.textSecondary)
                                        }
                                        .padding(.vertical, 3)
                                    }
                                }
                                .onDelete { registry.remove(at: $0) }
                            } header: {
                                HMSectionLabel(title: "连接档案")
                            } footer: {
                                Text("每台电脑各自保存草稿与当前会话状态；删除连接档案不会影响本机会话。左滑可删除档案。")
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
            }
            .safeAreaInset(edge: .top, spacing: 0) { remoteHeader }
            .hmEnableInteractivePop()
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showAdd) { AddRemoteConnectionView(registry: registry) }
            .tint(HMColor.accent)
        }
    }
}

private struct AddRemoteConnectionView: View {
    @ObservedObject var registry: ConnectionRegistry
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var host = ""
    @State private var portText = "8765"

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && !host.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func sectionHeader(_ title: String) -> some View {
        return Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(HMColor.textSecondary)
            .tracking(0.4)
    }

    private var addHeader: some View {
        HStack(spacing: 8) {
            Button {
                HMHaptics.tap()
                dismiss()
            } label: {
                Text("取消")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .frame(width: 60, height: 34)
                    .background(HMColor.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("取消添加远程电脑")

            Spacer(minLength: 4)
            Text("添加远程电脑")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 4)

            Button {
                registry.add(name: name, host: host, port: Int(portText) ?? 8765)
                HMHaptics.success()
                dismiss()
            } label: {
                Text("保存")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(canSave ? HMColor.accent : HMColor.textTertiary)
                    .frame(width: 60, height: 34)
                    .background(canSave ? HMColor.accentSoft : HMColor.fillSoft, in: Capsule())
                    .overlay(Capsule().strokeBorder(canSave ? HMColor.accent.opacity(0.25) : HMColor.hairline, lineWidth: 0.8))
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .disabled(!canSave)
            .accessibilityLabel("保存远程电脑")
        }
        .padding(.horizontal, 10)
        .padding(.top, 2)
        .padding(.bottom, 4)
        .background {
            HMHeaderBarBackdrop(fill: HMColor.canvas, hairlineOnBottom: true)
                .ignoresSafeArea(edges: .top)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(HMColor.textTertiary)
                            .frame(width: 18)
                        TextField("名称（如 家里 PC）", text: $name)
                            .font(.system(size: 15))
                    }
                    HStack(spacing: 10) {
                        Image(systemName: "globe")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(HMColor.textTertiary)
                            .frame(width: 18)
                        TextField("主机地址（IP 或域名）", text: $host)
                            .font(.system(size: 15))
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    HStack(spacing: 10) {
                        Image(systemName: "number")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(HMColor.textTertiary)
                            .frame(width: 18)
                        TextField("端口", text: $portText)
                            .font(.system(size: 15, weight: .medium, design: .monospaced))
                            .keyboardType(.numberPad)
                    }
                } header: {
                    sectionHeader("远程电脑档案")
                }

                Section {
                    HMNotice(text: "当前版本只保存档案，不会连接该地址；远程协议与认证在 M3 接入。", tone: .info, icon: "info.circle")
                        .listRowInsets(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4))
                        .listRowBackground(Color.clear)
                }
            }
            .hmFormBackground()
            .safeAreaInset(edge: .top, spacing: 0) { addHeader }
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(HMColor.accent)
    }
}

/// 远程连接详情占位：各自独立的 RemoteConnectionState（草稿等），不共享本机 ChatStore。
private struct RemoteConnectionDetailView: View {
    let profile: ConnectionProfile
    @ObservedObject var state: RemoteConnectionState

    @Environment(\.dismiss) private var dismiss

    private var detailHeader: some View {
        HStack(spacing: 8) {
            Button {
                HMHaptics.tap()
                dismiss()
            } label: {
                HMBarIcon(systemName: "chevron.left", size: 34, iconSize: 14)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("返回远程列表")
            Spacer(minLength: 4)
            Text(profile.name)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal, 10)
        .padding(.top, 2)
        .padding(.bottom, 4)
        .background {
            HMHeaderBarBackdrop(fill: HMColor.canvas, hairlineOnBottom: true)
                .ignoresSafeArea(edges: .top)
        }
    }

    var body: some View {
        ZStack {
            HMBackdrop()
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    HMIconTile(systemName: "desktopcomputer", tint: HMColor.accent, size: 38, iconSize: 16)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.name)
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                            .lineLimit(1)
                        Text("\(profile.host):\(profile.port)")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    HMBadge(text: state.status, tint: HMColor.textSecondary)
                }
                .padding(13)
                .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
                .padding(.horizontal, 16)
                .padding(.top, 10)

                Spacer(minLength: 12)

                VStack(spacing: 12) {
                    HMIconTile(systemName: "network.slash", tint: HMColor.textSecondary, size: 58, iconSize: 24)
                    Text("远程协议将在 M3 接入")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text("这台电脑会拥有自己的工作区、会话列表、模型选择与草稿。")
                        .font(.system(size: 13))
                        .foregroundStyle(HMColor.textSecondary)
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                        .padding(.horizontal, 30)
                }

                Spacer(minLength: 12)

                HStack(alignment: .bottom, spacing: 8) {
                    TextField("发消息…（本连接的草稿）", text: $state.draft, axis: .vertical)
                        .lineLimit(1...4)
                        .font(.system(size: 15))
                        .foregroundStyle(HMColor.textPrimary)
                        .padding(.leading, 14)
                        .padding(.trailing, 4)
                        .padding(.vertical, 10)
                        .accessibilityLabel("远程连接草稿")
                    Button {} label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(HMColor.textTertiary)
                            .frame(width: 34, height: 34)
                            .background(HMColor.surfaceMuted, in: Circle())
                    }
                    .disabled(true)
                    .padding(.trailing, 7)
                    .padding(.bottom, 4)
                    .accessibilityLabel("发送（远程未接入）")
                }
                .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.9))
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { detailHeader }
        .toolbar(.hidden, for: .navigationBar)
    }
}
