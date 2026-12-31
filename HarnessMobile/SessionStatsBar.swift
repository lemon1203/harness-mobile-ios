import SwiftUI
import UIKit
import PhotosUI
import Combine

struct SessionStatsBar: View {
    let stats: SessionStatsSummary
    let usageDetail: UsageDetail
    let onOpen: (StatsDetailSection) -> Void

    struct StatGroup: Identifiable {
        enum Icon {
            case symbol(String)
            case ring(Int)
        }

        let section: StatsDetailSection
        let icon: Icon
        let text: String
        let accessibilityLabel: String
        var id: StatsDetailSection { section }
    }

    /// 官方桌面三组统计：会话速度 / Token 与缓存 / 上下文占用。按模式与数据可用性生成，缺失组与连接符不显示。
    static func groups(for stats: SessionStatsSummary, detail: UsageDetail) -> [StatGroup] {
        var out: [StatGroup] = []

        if detail == .detailed {
            var sessionParts: [String] = []
            var sessionLabels: [String] = []
            var countParts: [String] = []
            if stats.turns > 0 { countParts.append("\(stats.turns) 轮") }
            if stats.steps > 0 { countParts.append("\(stats.steps) 步") }
            if !countParts.isEmpty {
                let counts = countParts.joined(separator: " ")
                sessionParts.append(counts)
                sessionLabels.append("轮次与步数：\(counts)")
            }
            if let speed = stats.tokensPerSecond {
                sessionParts.append("\(speed) tok/s")
                sessionLabels.append("生成速度：\(speed) tok/s")
            }
            if !sessionParts.isEmpty {
                out.append(StatGroup(section: .session,
                                     icon: .symbol("gauge"),
                                     text: sessionParts.joined(separator: " · "),
                                     accessibilityLabel: sessionLabels.joined(separator: "，")))
            }

            var tokenParts: [String] = []
            var tokenLabels: [String] = []
            if stats.totalTokens > 0 {
                let total = HMStatsFormat.compact(stats.totalTokens)
                tokenParts.append("会话 \(total) tok")
                tokenLabels.append("会话总 Token：\(total) tok")
            }
            if let cache = stats.cacheHitPercent {
                tokenParts.append("缓存命中 \(cache)%")
                tokenLabels.append("缓存命中率：\(cache)%")
            }
            if !tokenParts.isEmpty {
                out.append(StatGroup(section: .tokens,
                                     icon: .symbol("cylinder"),
                                     text: tokenParts.joined(separator: " · "),
                                     accessibilityLabel: tokenLabels.joined(separator: "，")))
            }
        } else {
            if let speed = stats.tokensPerSecond {
                out.append(StatGroup(section: .session,
                                     icon: .symbol("gauge"),
                                     text: "\(speed) tok/s",
                                     accessibilityLabel: "生成速度：\(speed) tok/s"))
            }
            if let cache = stats.cacheHitPercent {
                out.append(StatGroup(section: .tokens,
                                     icon: .symbol("cylinder"),
                                     text: "缓存命中 \(cache)%",
                                     accessibilityLabel: "缓存命中率：\(cache)%"))
            }
        }

        if let context = stats.contextPercent {
            out.append(StatGroup(section: .context,
                                 icon: .ring(context),
                                 text: "\(context)%",
                                 accessibilityLabel: "上下文占用：\(context)%"))
        }
        return out
    }

    @ViewBuilder
    private func groupIcon(_ group: StatGroup) -> some View {
        switch group.icon {
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
                .frame(width: 12, height: 12)
                .accessibilityHidden(true)
        case .ring(let percent):
            let clamped = CGFloat(max(0, min(100, percent))) / 100
            ZStack {
                Circle()
                    .stroke(HMColor.textSecondary.opacity(0.24), lineWidth: 1.6)
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(HMColor.textSecondary, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 12, height: 12)
            .accessibilityHidden(true)
        }
    }

    private func groupLabel(_ group: StatGroup) -> some View {
        return HStack(spacing: 4) {
            groupIcon(group)
            Text(group.text)
                .font(.system(size: 11, weight: .regular).monospacedDigit())
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .allowsTightening(true)
        }
        .padding(.horizontal, 2)
        .frame(height: 30)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    var body: some View {
        let groups = Self.groups(for: stats, detail: usageDetail)
        if !groups.isEmpty {
            HStack(spacing: 10) {
                ForEach(groups) { group in
                    Button {
                        onOpen(group.section)
                    } label: {
                        groupLabel(group)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(group.accessibilityLabel)
                    .accessibilityHint("轻点查看\(group.section.title)明细")
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
    }
}

// MARK: - 可折叠思考 / 工具过程块

// MARK: - 消息：用户气泡 / 助手无气泡正文
