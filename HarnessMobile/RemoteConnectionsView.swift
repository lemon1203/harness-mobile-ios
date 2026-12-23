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

    var body: some View {
        NavigationStack {
            Group {
                if registry.profiles.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "desktopcomputer").font(.largeTitle).foregroundStyle(.secondary)
                        Text("远程电脑").font(.title3.bold())
                        Text("每台远程 PC 一份独立的工作区、会话列表与草稿。\n远程连接协议将在 M3 接入；当前只保存连接档案，不发起网络连接。")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 30)
                        Button { showAdd = true } label: { Label("添加远程电脑", systemImage: "plus") }
                            .buttonStyle(.borderedProminent).padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            ForEach(registry.profiles) { profile in
                                NavigationLink {
                                    RemoteConnectionDetailView(profile: profile, state: registry.state(for: profile.id))
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(profile.name).font(.headline)
                                        Text("\(profile.host):\(profile.port)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .onDelete { registry.remove(at: $0) }
                        } footer: {
                            Text("每台电脑各自保存草稿与当前会话状态；删除连接档案不会影响本机会话。")
                        }
                    }
                }
            }
            .navigationTitle("远程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !registry.profiles.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) { Button { showAdd = true } label: { Image(systemName: "plus") } }
                }
            }
            .sheet(isPresented: $showAdd) { AddRemoteConnectionView(registry: registry) }
        }
    }
}

private struct AddRemoteConnectionView: View {
    @ObservedObject var registry: ConnectionRegistry
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var host = ""
    @State private var portText = "8765"

    var body: some View {
        NavigationStack {
            Form {
                Section("远程电脑档案") {
                    TextField("名称（如 家里 PC）", text: $name)
                    TextField("主机地址（IP 或域名）", text: $host).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("端口", text: $portText).keyboardType(.numberPad)
                }
                Section {
                    Text("当前版本只保存档案，不会连接该地址；远程协议与认证在 M3 接入。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("添加远程电脑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        registry.add(name: name, host: host, port: Int(portText) ?? 8765)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || host.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

/// 远程连接详情占位：各自独立的 RemoteConnectionState（草稿等），不共享本机 ChatStore。
private struct RemoteConnectionDetailView: View {
    let profile: ConnectionProfile
    @ObservedObject var state: RemoteConnectionState

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 4) {
                Text(profile.name).font(.headline)
                Text("\(profile.host):\(profile.port) · \(state.status)").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            .padding(.top, 12)
            Spacer()
            VStack(spacing: 8) {
                Image(systemName: "network.slash").font(.largeTitle).foregroundStyle(.secondary)
                Text("远程协议将在 M3 接入").font(.subheadline.weight(.medium))
                Text("这台电脑会拥有自己的工作区、会话列表、模型选择与草稿。")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 30)
            }
            Spacer()
            HStack(spacing: 8) {
                TextField("发消息…（本连接的草稿）", text: $state.draft, axis: .vertical).lineLimit(1...4)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(Color.gray.opacity(0.15), in: RoundedRectangle(cornerRadius: 18))
                Button {} label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 30)) }
                    .disabled(true)
                    .accessibilityLabel("发送（远程未接入）")
            }
            .padding(.horizontal, 12).padding(.bottom, 10)
        }
        .navigationTitle(profile.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
