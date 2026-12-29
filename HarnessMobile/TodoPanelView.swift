import SwiftUI
import UIKit
import PhotosUI
import Combine

struct TodoPanelView: View {
    let todos: [SessionTodoItem]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var collapsed = true

    private var doneCount: Int { todos.filter { $0.status == "completed" }.count }
    private var activeCount: Int { todos.filter { $0.status == "in_progress" }.count }
    private var pendingCount: Int { todos.count - doneCount - activeCount }
    private var totalCount: Int { todos.count }
    private var allDone: Bool { totalCount > 0 && doneCount == totalCount }
    private var progress: Double { totalCount > 0 ? Double(doneCount) / Double(totalCount) : 0 }

    private var progressText: String {
        var parts: [String] = []
        if doneCount > 0 { parts.append("\(doneCount)已完成") }
        if activeCount > 0 { parts.append("\(activeCount)进行中") }
        if pendingCount > 0 { parts.append("\(pendingCount)待处理") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                HMHaptics.tap()
                withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86)) {
                    collapsed.toggle()
                }
            } label: {
                HStack(spacing: 9) {
                    progressRing
                    Text("任务")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text("\(doneCount)/\(totalCount)")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HMColor.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(HMColor.fillSoft, in: Capsule())
                    Spacer(minLength: 4)
                    Text(progressText)
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .layoutPriority(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(HMColor.textTertiary)
                        .rotationEffect(.degrees(collapsed ? 0 : 180))
                }
                .padding(.horizontal, 12)
                .frame(height: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("任务，\(progressText)")
            .accessibilityHint(collapsed ? "轻点展开任务清单" : "轻点收起任务清单")

            if !collapsed {
                HMDivider(leadingInset: 12)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(todos.indices, id: \.self) { index in
                        let item = todos[index]
                        HStack(alignment: .top, spacing: 9) {
                            Image(systemName: todoIcon(item.status))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(todoColor(item.status))
                                .frame(width: 18)
                                .padding(.top, 1)
                            Text(item.content)
                                .font(.system(size: 13.5, weight: item.status == "in_progress" ? .semibold : .regular))
                                .strikethrough(item.status == "completed", color: HMColor.textTertiary)
                                .foregroundStyle(item.status == "completed" ? HMColor.textSecondary : HMColor.textPrimary)
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 8)
                        if index < todos.count - 1 {
                            HMDivider(leadingInset: 27)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 5)
                .padding(.bottom, 7)
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    private var progressRing: some View {
        ZStack {
            Circle()
                .stroke(HMColor.hairline, lineWidth: 2.4)
                .frame(width: 20, height: 20)
            Circle()
                .trim(from: 0, to: CGFloat(max(0.001, min(1, progress))))
                .stroke(allDone ? HMColor.success : HMColor.accent, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: 20, height: 20)
            if allDone {
                Image(systemName: "checkmark")
                    .font(.system(size: 7.5, weight: .heavy))
                    .foregroundStyle(HMColor.success)
            } else if activeCount > 0 {
                Circle()
                    .fill(HMColor.accent)
                    .frame(width: 5, height: 5)
            }
        }
    }

    private func todoIcon(_ status: String) -> String {
        switch status {
        case "completed": return "checkmark.circle.fill"
        case "in_progress": return "circle.inset.filled"
        default: return "circle"
        }
    }

    private func todoColor(_ status: String) -> Color {
        switch status {
        case "completed": return HMColor.success
        case "in_progress": return HMColor.accent
        default: return HMColor.textTertiary
        }
    }
}

// MARK: - 会话统计条（官方 sessionStats / tokenUsage / contextPressure）
