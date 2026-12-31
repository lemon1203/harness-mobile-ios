import SwiftUI

struct LaunchStatusView: View {
    let phase: NodeHost.Phase
    /// 引擎已就绪、正在等上次会话恢复判定：同一启动页切到恢复态，避免先闪新建会话欢迎页。
    var restoringLastSession: Bool = false

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(short) (\(build))"
    }

    var body: some View {
        ZStack {
            HMBackdrop()

            VStack(spacing: 26) {
                Spacer(minLength: 24)

                VStack(spacing: 16) {
                    HMBrandMark(size: 78, iconSize: 32)
            .shadow(color: HMColor.bubbleEnd.opacity(0.20), radius: 20, x: 0, y: 9)
                    VStack(spacing: 8) {
                        Text("Harness Mobile")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(HMColor.textPrimary)
                        Text("版本 \(versionText)")
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(HMColor.textTertiary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(HMColor.fillSoft, in: Capsule())
                            .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    }
                }

                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Image(systemName: "bolt.circle.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(HMColor.textSecondary)
                        Text("DeepSeek Harness 官方 Web 引擎")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Spacer(minLength: 0)
                    }

                    HMDivider()

                    switch phase {
                    case .idle, .starting:
                        HStack(spacing: 12) {
                            ProgressView()
                                .tint(HMColor.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("正在启动官方引擎…")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(HMColor.textPrimary)
                                Text("首次启动需要加载 Node 运行时，请稍候")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(HMColor.textTertiary)
                            }
                            Spacer(minLength: 0)
                        }
                    case .running(let record):
                        if restoringLastSession {
                            HStack(spacing: 12) {
                                ProgressView()
                                    .tint(HMColor.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("正在恢复上次会话…")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(HMColor.textPrimary)
                                    Text("马上回到上次离开的会话")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(HMColor.textTertiary)
                                }
                                Spacer(minLength: 0)
                            }
                        } else {
                            HStack(spacing: 9) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(HMColor.success)
                                Text("引擎已启动")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(HMColor.textPrimary)
                                Spacer(minLength: 0)
                            }
                            if let engine = record.engine {
                                Text("profile \(engine.profile ?? "web") · \(engine.provider ?? "—")/\(engine.model ?? "—")")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(HMColor.textSecondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                        }
                    case .failed(let message):
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(HMColor.danger)
                            Text("引擎启动失败")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(HMColor.danger)
                            Spacer(minLength: 0)
                        }
                        Text(message)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(HMColor.danger)
                            .lineSpacing(2)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(HMColor.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(HMColor.danger.opacity(0.2), lineWidth: 0.8))
                    }
                }
                .padding(18)
                .frame(maxWidth: 420, alignment: .leading)
                .hmCard(radius: 24, fill: HMColor.surface)

                Spacer(minLength: 24)

                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9, weight: .semibold))
                    Text("本机运行 · 数据留在设备上")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(HMColor.textTertiary)
                .padding(.bottom, 10)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .tint(HMColor.accent)
    }
}
