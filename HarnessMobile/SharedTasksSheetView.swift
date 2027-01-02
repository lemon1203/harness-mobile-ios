import SwiftUI

/// 直接观察当前会话，不在弹出时复制任务快照；无任务写操作，也不要求有权切换团队开关。
struct SharedTasksSheetView<Store: ConversationStoreProtocol>: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: HMSheetMetrics.sectionSpacing) {
                    if let board = store.sharedTaskBoard {
                        if let failure = board.failure {
                            HMNotice(text: failure, tone: .error)
                        }
                        if board.tasks.isEmpty && board.failure == nil {
                            emptyCard
                        }
                        ForEach(board.tasks) { task in
                            SharedTaskCard(task: task)
                        }
                    }
                }
                .padding(.horizontal, HMSheetMetrics.pageHorizontalPadding)
                .padding(.top, HMSheetMetrics.pageTopPadding)
                .padding(.bottom, HMSheetMetrics.pageBottomPadding)
                .frame(maxWidth: HMSheetMetrics.maxWidth)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("共享任务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HMSheetCloseButton(accessibilityLabel: "关闭共享任务") { dismiss() }
                }
            }
        }
        .hmSolidSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var emptyCard: some View {
        VStack(spacing: 12) {
            HMIconTile(systemName: "checklist", tint: HMColor.textSecondary, size: 58, iconSize: 24)
            Text("暂无共享任务，可以通过对话创建")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .hmCard(radius: 22, fill: HMColor.surface, shadow: false)
    }
}

private struct SharedTaskCard: View {
    let task: SharedTeamTask

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(task.subject)
                    .font(.system(size: 16.5, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(task.status.title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(task.status == .inProgress ? HMColor.accent : HMColor.textSecondary)
                    .fixedSize()
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            if let description = task.description {
                SharedTaskDescription(text: description)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("任务 ID：\(task.id)")
                Text("负责人：\(task.ownerLabel)")
                if let readiness = task.readinessLabel { Text(readiness) }
                if !task.blockedBy.isEmpty { Text("依赖：\(task.blockedBy.joined(separator: "、"))") }
                if !task.writeScopes.isEmpty { Text("写入范围：\(task.writeScopes.joined(separator: "、"))") }
            }
            .font(.system(size: 14))
            .foregroundStyle(HMColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)

            if !task.writeScopeWarnings.isEmpty {
                HMNotice(text: "写入范围警告：" + task.writeScopeWarnings.joined(separator: "\n"), tone: .warning)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
        .accessibilityElement(children: .contain)
    }
}

/// 比较相同列宽下两行与全文的实际高度；短描述不显示无效的展开按钮。
private struct SharedTaskDescription: View {
    let text: String
    @State private var expanded = false
    @State private var previewHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            descriptionText(limit: expanded ? nil : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    ZStack {
                        descriptionText(limit: 2)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previewHeight = $0 }
                        descriptionText(limit: nil)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                    }
                    .hidden()
                    .accessibilityHidden(true)
                }
            if previewHeight > 0 && fullHeight > previewHeight + 0.5 {
                Button {
                    HMHaptics.tap()
                    expanded.toggle()
                } label: {
                    Text(expanded ? "收起描述" : "展开描述")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(HMColor.accent)
                        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .onChange(of: text) { _, _ in expanded = false }
    }

    private func descriptionText(limit: Int?) -> some View {
        return Text(text)
            .font(.system(size: 14))
            .foregroundStyle(HMColor.textSecondary)
            .lineLimit(limit)
            .fixedSize(horizontal: false, vertical: true)
    }
}
