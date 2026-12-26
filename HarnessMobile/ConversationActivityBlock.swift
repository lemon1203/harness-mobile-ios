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
        // 官方四级展示统一由轮次 DTO + ChatView 锚点渲染；旧“最终回复下方汇总卡 + 最多 6 步”宿主已移除。
        EmptyView()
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
