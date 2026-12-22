import SwiftUI

/// 引擎启动阶段 / 异常时的状态页。就绪后 ContentView 会切到聊天页。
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
    }

    @ViewBuilder
    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("本机 Node 运行时")
                .font(.headline)
            switch phase {
            case .idle, .starting:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在启动 Node…")
                        .foregroundStyle(.secondary)
                }
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            case .running(let record, let probe):
                Label("Node \(record.node) 已启动", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("V8 \(record.v8) · \(record.platform)/\(record.arch)")
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
                Divider()
                Text("DeepSeek Harness 引擎")
                    .font(.headline)
                engineStatus(probe?.engine)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder
    private func engineStatus(_ engine: NodeHost.EngineInfo?) -> some View {
        if let engine {
            switch engine.state {
            case "failed":
                Label("DSH 引擎启动失败", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                if let error = engine.error {
                    Text(error)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            default:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在启动 DSH 引擎（\(engine.profile ?? "sdk-minimal")）…")
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            Text("等待引擎状态…")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
