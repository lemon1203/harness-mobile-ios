import SwiftUI

struct ContentView: View {
    @StateObject private var node = NodeHost.shared

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(short) (\(build))"
    }

    var body: some View {
        VStack(spacing: 24) {
            VStack(spacing: 8) {
                Text("Harness Mobile")
                    .font(.largeTitle.bold())
                Text("版本 \(versionText)")
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
            }
            statusCard
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { node.start() }
    }

    @ViewBuilder
    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("本机 Node 运行时")
                .font(.headline)
            switch node.phase {
            case .idle, .starting:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在启动 Node…")
                        .foregroundStyle(.secondary)
                }
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            case .running(let status, let health):
                Label("Node \(status.node) 已启动", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("V8 \(status.v8) · \(status.platform)/\(status.arch)")
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
                Text("本地地址 \(status.url)")
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
                if let health {
                    Label("HTTP 健康检查通过（pid \(health.pid)）", systemImage: "checkmark.seal.fill")
                        .font(.footnote)
                        .foregroundStyle(.green)
                } else {
                    Label("Node 已就绪，健康检查未通过", systemImage: "exclamationmark.circle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}
