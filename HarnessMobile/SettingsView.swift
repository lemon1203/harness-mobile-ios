import SwiftUI

/// 设置 Tab：模型入口（供应商 → 模型列表 → 单模型能力）与诊断日志。没有启动强制填 Key 页。
struct SettingsView: View {
    @ObservedObject var chat: ChatStore
    @State private var notice: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(short) (\(build))"
    }

    private var modelCountTint: Color {
        chat.models.isEmpty ? HMColor.warning : HMColor.accent
    }

    var body: some View {
        NavigationStack {
            ZStack {
                HMBackdrop()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header

                        VStack(alignment: .leading, spacing: 8) {
                            HMSectionLabel(title: "模型")
                            modelCard
                            Text("进入后显示已添加的模型供应商；点开供应商管理模型列表，再点单个模型设置文本/图片输入和思考档位。")
                                .font(.system(size: 11.5))
                                .foregroundStyle(HMColor.textTertiary)
                                .lineSpacing(2)
                                .padding(.horizontal, 4)
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            HMSectionLabel(title: "诊断")
                            diagnosticsCard
                            HMNotice(text: "包含 node-host 状态与最近 64KB 的 engine.log（已脱敏 token），可能含工作区路径和提示词片段，请只发给可信的人。", tone: .info, icon: "lock.shield")
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            HMSectionLabel(title: "本机")
                            aboutCard
                            HMNotice(text: "API Key 通过官方 credentials/set 保存在本机；模型与能力配置写入官方 llm-pi-ai 设置并刷新 models/catalog。", tone: .info, icon: "key.fill")
                        }
                    }
                    .padding(.horizontal, HMMetrics.pagePadding)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                    .frame(maxWidth: 720, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("设置")
                .font(HMFont.pageTitle)
                .foregroundStyle(HMColor.textPrimary)
            Text("模型、诊断与本机运行信息")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
        }
        .padding(.top, 6)
    }

    private var modelCard: some View {
        NavigationLink {
            ProvidersView(chat: chat, embedded: true)
        } label: {
            HStack(spacing: 12) {
                HMIconTile(systemName: "cpu", tint: HMColor.accent, size: 38, iconSize: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text("模型供应商")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text("管理 API Key、模型列表、输入能力与思考档位")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 6)
                Text(chat.models.isEmpty ? "未配置" : "\(chat.models.count) 个模型")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(modelCountTint)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(modelCountTint.opacity(0.11), in: Capsule())
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .padding(13)
            .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
    }

    private var diagnosticsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                Diagnostics.copyToPasteboard()
                HMHaptics.success()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    notice = "运行日志已复制到剪贴板，可直接粘贴发出。"
                }
            } label: {
                HStack(spacing: 12) {
                    HMIconTile(systemName: "doc.on.doc", tint: HMColor.textSecondary, size: 38, iconSize: 15)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("复制运行日志")
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Text("node-host 状态与最近 64KB 的 engine.log")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(HMColor.textTertiary)
                }
                .padding(13)
                .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())

            if let notice {
                HMDivider(leadingInset: 13)
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(HMColor.success)
                        .padding(.top, 1)
                    Text(notice)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(HMColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 11)
                .transition(.opacity)
            }
        }
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private var aboutCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            aboutRow(icon: "internaldrive.fill", title: "引擎", value: "官方 DSH Web · 127.0.0.1")
            HMDivider(leadingInset: 50)
            aboutRow(icon: "iphone", title: "运行位置", value: "本机 iPhone")
            HMDivider(leadingInset: 50)
            aboutRow(icon: "number", title: "版本", value: versionText)
        }
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private func aboutRow(icon: String, title: String, value: String) -> some View {
        return HStack(spacing: 11) {
            HMIconTile(systemName: icon, tint: HMColor.textSecondary, size: 28, iconSize: 11)
            Text(title)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                .foregroundStyle(HMColor.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}
