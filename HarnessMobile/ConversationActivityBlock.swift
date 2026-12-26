import SwiftUI

/// ChatView 内的实时/当前轮过程块宿主：只负责取 store 的实时过程组与计时，
/// 实际渲染完全交给共享 `ConversationActivityGroupView`；backend 明确区分本机 `.local` / 远程 `.remote`。
struct ActivityBlock<Store: ConversationStoreProtocol>: View {
    @ObservedObject var store: Store
    var backend: ActivityDisplayBackend = .local
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var userExpanded: Bool? = nil

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if let group = store.liveActivityGroup {
                ConversationActivityGroupView(activity: group,
                                              choice: $userExpanded,
                                              backend: backend,
                                              waitingApproval: store.pendingApproval != nil,
                                              timingText: timingText(at: context.date),
                                              onLoadOlderSteps: {
                                                  await store.loadMoreActivitySteps(for: group)
                                              },
                                              onLoadStepDetail: { step in
                                                  Task { await store.loadActivityStepDetail(step, turn: group.turn) }
                                              })
            }
        }
        .onChange(of: store.turnStartedAt) { _, _ in userExpanded = nil }
        .onChange(of: store.currentSessionID) { _, _ in userExpanded = nil }
        .onChange(of: settings.activityExpansion(for: backend)) { _, _ in userExpanded = nil }
        .onChange(of: settings.activityVisibility(for: backend)) { _, _ in userExpanded = nil }
    }

    private func timingText(at now: Date) -> String? {
        guard let start = store.turnStartedAt else { return nil }
        let end: Date
        if let ended = store.turnEndedAt {
            end = ended
        } else if store.isSending {
            end = now
        } else {
            return nil
        }
        let seconds = max(0, end.timeIntervalSince(start))
        if seconds >= 60 {
            return "用时 \(Int(seconds) / 60)分\(Int(seconds) % 60)秒"
        }
        return String(format: "用时 %.1f 秒", seconds)
    }
}
