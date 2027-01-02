import SwiftUI
import UIKit
import PhotosUI
import Combine

// MARK: - 输入区上方目标 / 任务（官方 goal / todos 投影）

struct GoalBarView: View {
    let goal: SessionGoal
    var onOpen: (() -> Void)? = nil

    static func phaseText(for phase: String) -> String {
        switch phase {
        case "active": return "进行中"
        case "paused": return "已暂停"
        case "blocked": return "已阻塞"
        case "complete", "completed": return "已完成"
        default: return "已结束"
        }
    }

    private var phaseText: String {
        Self.phaseText(for: goal.phase)
    }

    private var phaseTint: Color {
        switch goal.phase {
        case "active": return HMColor.accent
        case "blocked": return HMColor.warning
        default: return HMColor.textSecondary
        }
    }

    private var phaseIcon: String {
        switch goal.phase {
        case "active": return "scope"
        case "paused": return "pause.circle.fill"
        case "blocked": return "exclamationmark.triangle.fill"
        default: return "scope"
        }
    }

    var body: some View {
        Button {
            onOpen?()
        } label: {
            HStack(spacing: 10) {
                HMIconTile(systemName: phaseIcon, tint: phaseTint, size: 22, iconSize: 15)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("目标")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(HMColor.textPrimary)
                        Text(phaseText)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(phaseTint)
                        if let rounds = goal.roundText {
                            Text(rounds)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(HMColor.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    Text(goal.blockedMessage ?? goal.objective)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .accessibilityLabel("目标：\(goal.blockedMessage ?? goal.objective)，\(phaseText)")
        .accessibilityValue(goal.roundText ?? "")
        .accessibilityHint(onOpen != nil ? "轻点打开目标面板" : "")
    }
}
