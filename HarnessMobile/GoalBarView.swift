import SwiftUI
import UIKit
import PhotosUI
import Combine

// MARK: - 输入区上方目标 / 任务（官方 goal / todos 投影）

struct GoalBarView: View {
    let goal: SessionGoal
    var onOpen: (() -> Void)? = nil

    private var phaseText: String {
        switch goal.phase {
        case "active": return "进行中"
        case "paused": return "已暂停"
        case "blocked": return "已阻塞"
        default: return goal.phase
        }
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
                HMIconTile(systemName: phaseIcon, tint: phaseTint, size: 32, iconSize: 13)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("目标")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(HMColor.textSecondary)
                            .tracking(0.4)
                        Text(phaseText)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(phaseTint)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(phaseTint.opacity(0.12), in: Capsule())
                    }
                    Text(goal.blockedMessage ?? goal.objective)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if onOpen != nil {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .hmCard(radius: 16, fill: HMColor.surface, shadow: false)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .accessibilityLabel("目标：\(goal.blockedMessage ?? goal.objective)，\(phaseText)")
        .accessibilityHint(onOpen != nil ? "轻点管理目标：暂停、恢复、编辑或清除" : "")
    }
}
