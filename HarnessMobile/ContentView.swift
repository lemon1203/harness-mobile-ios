import SwiftUI

struct ContentView: View {
    @StateObject private var node = NodeHost.shared
    @StateObject private var chat = ChatStore()
    @State private var showSettings = false
    @State private var hasStoredKey: Bool = KeychainStore.readAPIKey() != nil
    @Environment(\.scenePhase) private var scenePhase

    private var engineReady: Bool {
        if case .running(_, let probe) = node.phase,
           let probe,
           let engine = probe.engine,
           engine.state == "ready" {
            return true
        }
        return false
    }

    var body: some View {
        NavigationStack {
            Group {
                if engineReady {
                    ChatView(store: chat)
                } else if !hasStoredKey {
                    SetupView(onSaved: startEngine)
                } else {
                    LaunchStatusView(phase: node.phase)
                }
            }
            .navigationTitle("Harness Mobile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if engineReady {
                        Button {
                            showSettings = true
                        } label: {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("设置")
                    }
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(chat: chat)
        }
        .onAppear {
            hasStoredKey = KeychainStore.readAPIKey() != nil
            if let url = node.baseURL {
                chat.configure(baseURL: url)
            }
            if hasStoredKey {
                node.start()
            }
        }
        .onChange(of: node.baseURL) { value in
            if let value {
                chat.configure(baseURL: value)
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                Task {
                    await node.checkLocalListenerOnForeground()
                }
            }
        }
    }

    /// 首次配置 Key 后调用：Keychain 已有 Key，NodeHost.start() 会把它注入环境后再启动 Node。
    private func startEngine() {
        hasStoredKey = KeychainStore.readAPIKey() != nil
        node.start()
        chat.refreshAPIKeyState()
    }
}
