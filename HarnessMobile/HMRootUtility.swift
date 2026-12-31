import SwiftUI
import UIKit
import Combine

internal enum HMRootAddWorkspacePresentation: Identifiable {
    case local
    case remote(profileID: UUID)

    var id: String {
        switch self {
        case .local: return "local"
        case .remote(let profileID): return "remote-\(profileID.uuidString)"
        }
    }
}

enum HMRootUtilitySheet: Identifiable, Equatable {
    case pairing
    case repairPairing(UUID)
    case extensions
    case settings
    case providers

    var id: String {
        switch self {
        case .pairing: return "pairing"
        case .repairPairing(let id): return "repair-\(id.uuidString)"
        case .extensions: return "extensions"
        case .settings: return "settings"
        case .providers: return "providers"
        }
    }

    @ViewBuilder
    func page(chat: ConversationStore, registry: ConnectionRegistry) -> some View {
        switch self {
        case .pairing: AIHubPairingSheet(registry: registry)
        case .repairPairing(let id): AIHubPairingSheet(registry: registry, repairProfileID: id)
        case .extensions: ExtensionsView(chat: chat)
        case .settings: SettingsView(chat: chat)
        case .providers: RootProvidersPage(chat: chat)
        }
    }
}

/// 从无模型提示卡直达「模型与供应商」：复用设置详情页内容，带左侧返回按钮，不需要先进入设置中心。
struct RootProvidersPage: View {
    @ObservedObject var chat: ConversationStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hmDismissScreenAction) private var dismissScreen

    var body: some View {
        NavigationStack {
            SettingsModelProvidersPage(chat: chat)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        HMSettingsBackButton(
                            action: {
                                HMHaptics.tap()
                                if let dismissScreen { dismissScreen() } else { dismiss() }
                            },
                            accessibilityLabel: "关闭模型与供应商"
                        )
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
                .hmEnableInteractivePop()
        }
        .tint(HMColor.accent)
        .hmInteractiveDismissOnSwipe()
    }
}

/// 扩展 / 设置 / 供应商页的自管全屏右侧推入覆盖层（参考 OpenCode `SettingsPresentation`）：
/// 从右侧滑入、向右滑出，背景压暗且拦截底层点击；底层根/会话始终挂载。
/// Reduce Motion 用淡入淡出；`hmDismissScreenAction` 与右滑手势、返回按钮共用同一次退出动画。
internal struct HMRootUtilityOverlay: View {
    @Binding var selection: HMRootUtilitySheet?
    let chat: ConversationStore
    let registry: ConnectionRegistry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var mounted: HMRootUtilitySheet?
    @State private var progress: CGFloat = 0
    @State private var unmountToken = UUID()

    var body: some View {
        GeometryReader { geo in
            if mounted != nil {
                ZStack {
                    // 压暗 + 拦截底层触摸；底层根与会话不卸载。
                    Color.black
                        .opacity(reduceMotion ? 0 : 0.12 * progress)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { }
                    if let mounted {
                        mounted.page(chat: chat, registry: registry)
                            .environment(\.hmDismissScreenAction, dismissOverlay)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .offset(x: reduceMotion ? 0 : geo.size.width * (1 - progress))
                            .opacity(reduceMotion ? progress : 1)
                            .accessibilityAddTraits(.isModal)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .onChange(of: selection, initial: true) { _, next in
            handleSelection(next)
        }
    }

    private func handleSelection(_ next: HMRootUtilitySheet?) {
        if let next {
            unmountToken = UUID()
            // 先挂载在屏幕右侧外（progress = 0），下一拍再推进，避免首帧闪在左侧或原位。
            progress = 0
            mounted = next
            Task { @MainActor in
                await Task.yield()
                self.open()
            }
        } else {
            close()
        }
    }

    private func open() {
        guard mounted != nil, selection != nil else { return }
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.32, dampingFraction: 0.92)) {
            progress = 1
        }
    }

    /// 返回按钮与右滑手势共用的退出入口：先向右滑出，再清 selection 并卸载。
    private func dismissOverlay() {
        guard selection != nil else { return }
        selection = nil
    }

    private func close() {
        guard mounted != nil else { return }
        let token = UUID()
        unmountToken = token
        withAnimation(reduceMotion ? .easeOut(duration: 0.18) : .easeOut(duration: 0.22)) {
            progress = 0
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 200 : 240))
            guard unmountToken == token, selection == nil else { return }
            mounted = nil
        }
    }
}
