import SwiftUI

struct ContentView: View {
    @StateObject private var node = NodeHost.shared
    @StateObject private var chat = ChatStore()
    @State private var showSettings = false
    @State private var hasStoredKey: Bool = KeychainStore.readAPIKey() != nil

    private var engineReady: Bool {
        if case .running(let record) = node.phase, record.engine?.state == "ready" { return true }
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
                        Button { showSettings = true } label: { Image(systemName: "gearshape") }
                            .accessibilityLabel("设置")
                    }
                }
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView(chat: chat) }
        .onAppear {
            hasStoredKey = KeychainStore.readAPIKey() != nil
            if hasStoredKey { node.start() }
        }
        .onChange(of: node.launchURL) { value in
            if let value { chat.configure(launchURL: value) }
        }
    }

    private func startEngine() {
        hasStoredKey = KeychainStore.readAPIKey() != nil
        node.start()
        chat.refreshAPIKeyState()
    }
}
