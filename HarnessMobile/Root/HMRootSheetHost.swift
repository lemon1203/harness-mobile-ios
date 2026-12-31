import Combine
import SwiftUI

/// 根页两个原生 Sheet（网络线路 / 新建工作区）的呈现状态。
///
/// 刻意不放在 `ContentView` 的 `@State` 里：`HMHalfDrawerContainer` 的抽屉页与会话页各由
/// 独立 `UIHostingController` 托管，`ContentView` body 每次重算都会重设两份 `rootView`
/// （整棵抽屉列表 + 会话页跟着重排）。把 Sheet 开合状态挪到只被轻量宿主观察的引用类型后，
/// 下滑关闭 / 程序化 dismiss 只重算宿主本身，不再连带重排被遮住的抽屉与聊天页。
@MainActor
final class HMRootSheetState: ObservableObject {
    @Published var linesProfileID: UUID?
    @Published var addWorkspacePresentation: HMRootAddWorkspacePresentation?

    var hasPresentedSheet: Bool {
        linesProfileID != nil || addWorkspacePresentation != nil
    }
}

/// 轻量 Sheet 宿主：只观察 `HMRootSheetState` 与 `registry`，不观察 `ContentView` 的其余状态。
struct HMRootSheetHost: View {
    @ObservedObject var sheets: HMRootSheetState
    @ObservedObject var registry: ConnectionRegistry
    let chat: ConversationStore

    /// 根页 Sheet 实际开合变化（含下滑手势已判定关闭、动画刚开始）时回调；`presented` 是变化后的真实开合态。
    let onPresenceChanged: (Bool) -> Void
    /// Sheet 完全关闭（动画结束）后回调；线路页传回其 profileID，供根页补一次自动选线。
    let onDismissed: (UUID?) -> Void

    /// 线路页当前/最后一次展示的 profile id：关闭动画期间继续用它渲染同一内容，
    /// 不因 `linesProfileID` 已清空而把 Sheet 内容换成空视图（避免动画中段内容重排/闪空）。
    @State private var presentedLinesProfileID: UUID?
    @State private var addWorkspacePresented = false
    /// 上一次已上报的开合态：`@Published` 订阅会立即回放初值，用它过滤掉首次回放。
    @State private var reportedPresented = false

    private var linesContentProfileID: UUID? {
        presentedLinesProfileID ?? sheets.linesProfileID
    }

    /// 线路页已判定关闭、关闭动画进行中：暂停 EKG 时钟与测速结果回写。
    private var linesDismissing: Bool {
        presentedLinesProfileID != nil && sheets.linesProfileID == nil
    }

    private var linesPresented: Binding<Bool> {
        Binding(
            get: { sheets.linesProfileID != nil },
            set: { next in
                guard !next, sheets.linesProfileID != nil else { return }
                sheets.linesProfileID = nil
            }
        )
    }

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .onReceive(sheets.$linesProfileID) { newValue in
                // @Published 在 willSet 发射：这里用 newValue 判定开合，不读尚未落定的 linesProfileID。
                if let newValue, presentedLinesProfileID != newValue {
                    presentedLinesProfileID = newValue
                }
                reportPresence(newValue != nil || sheets.addWorkspacePresentation != nil)
            }
            .onReceive(sheets.$addWorkspacePresentation) { newValue in
                if newValue != nil, !addWorkspacePresented {
                    addWorkspacePresented = true
                }
                reportPresence(newValue != nil || sheets.linesProfileID != nil)
            }
            .sheet(item: $sheets.addWorkspacePresentation, onDismiss: {
                guard addWorkspacePresented else { return }
                addWorkspacePresented = false
                onDismissed(nil)
            }) { presentation in
                addWorkspaceSheetContent(presentation)
            }
            .sheet(isPresented: linesPresented, onDismiss: {
                let id = presentedLinesProfileID
                presentedLinesProfileID = nil
                onDismissed(id)
            }) {
                linesSheetContent
            }
    }

    private func reportPresence(_ next: Bool) {
        guard reportedPresented != next else { return }
        reportedPresented = next
        onPresenceChanged(next)
    }

    @ViewBuilder
    private var linesSheetContent: some View {
        if let id = linesContentProfileID,
           let profile = registry.profiles.first(where: { $0.id == id }) {
            RemoteNetworkLinesSheet(profile: profile,
                                    registry: registry,
                                    state: registry.state(for: profile.id),
                                    isDismissing: linesDismissing)
        }
    }

    @ViewBuilder
    private func addWorkspaceSheetContent(_ presentation: HMRootAddWorkspacePresentation) -> some View {
        switch presentation {
        case .local:
            AddWorkspaceView(chat: chat)
        case .remote(let profileID):
            if let profile = registry.profiles.first(where: { $0.id == profileID }) {
                RemoteAddWorkspaceSheet(profile: profile,
                                        state: registry.state(for: profile.id))
            } else {
                Color.clear
            }
        }
    }
}
