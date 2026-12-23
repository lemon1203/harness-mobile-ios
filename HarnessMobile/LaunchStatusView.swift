import SwiftUI

struct LaunchStatusView: View {
    let phase: NodeHost.Phase

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(short) (\(build))"
    }

    var body: some View {
        VStack(spacing: 24) {
            VStack(spacing: 8) {
                Text("Harness Mobile").font(.largeTitle.bold())
                Text("版本 \(versionText)").font(.footnote.monospaced()).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 12) {
                Text("DeepSeek Harness 官方 Web 引擎").font(.headline)
                switch phase {
                case .idle, .starting:
                    HStack(spacing: 10) { ProgressView(); Text("正在启动官方引擎…").foregroundStyle(.secondary) }
                case .running(let record):
                    Label("引擎已启动", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    if let engine = record.engine {
                        Text("profile \(engine.profile ?? "web") · \(engine.provider ?? "—")/\(engine.model ?? "—")")
                            .font(.footnote.monospaced()).foregroundStyle(.secondary)
                    }
                case .failed(let message):
                    Label("引擎启动失败", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    Text(message).font(.footnote.monospaced()).foregroundStyle(.red).textSelection(.enabled)
                }
            }
            .padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
