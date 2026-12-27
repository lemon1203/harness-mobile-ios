import Combine
import SwiftUI
import UIKit

/// 从当前前台 key window 读取真实 safeAreaInsets 与屏幕点尺寸。
/// 抽屉根页与会话卡片使用显式全屏 frame，内部内容按 window 安全区避让；不引私有 API。
@MainActor
final class HMDrawerSafeAreaProvider: ObservableObject {
    @Published var top: CGFloat = 0
    @Published var leading: CGFloat = 0
    @Published var bottom: CGFloat = 0
    @Published var trailing: CGFloat = 0
    @Published var screenSize: CGSize = .zero

    init() { refresh() }

    func refresh() {
        guard let window = Self.keyWindow else { return }
        let inset = window.safeAreaInsets
        let bounds = window.bounds.size
        if top != inset.top || leading != inset.left || bottom != inset.bottom || trailing != inset.right {
            top = inset.top
            leading = inset.left
            bottom = inset.bottom
            trailing = inset.right
        }
        if screenSize != bounds { screenSize = bounds }
    }

    private static var keyWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
        for scene in scenes {
            if let key = scene.windows.first(where: { $0.isKeyWindow }) { return key }
        }
        return scenes.first?.windows.first
    }
}

/// 无公开 API 可读取屏幕圆角；按参考 OpenCode Mobile `DrawerCorner`（MIT）的屏尺寸表映射。
private enum HMDrawerScreenRadii {
    static func radius(screen: CGSize, hasHomeIndicator: Bool) -> CGFloat {
        guard hasHomeIndicator else { return 0 }
        let key = "\(Int(min(screen.width, screen.height)))x\(Int(max(screen.width, screen.height)))"
        return phoneRadii[key] ?? 39
    }

    private static let phoneRadii: [String: CGFloat] = [
        "375x812": 39, "360x780": 44, "414x896": 41.5, "390x844": 47.33,
        "428x926": 53.33, "393x852": 55, "430x932": 55, "402x874": 62,
        "420x912": 62, "440x956": 62,
    ]
}

/// 卡片变暗遮罩：浅色黑 0.32、深色白 0.24 α0.6，Increase Contrast 时加深。
private enum HMDrawerScrim {
    static let color = Color(uiColor: UIColor { traits in
        let highContrast = traits.accessibilityContrast == .high
        if traits.userInterfaceStyle == .dark {
            return UIColor(white: 0.24, alpha: highContrast ? 0.7 : 0.6)
        }
        return UIColor(white: 0, alpha: highContrast ? 0.45 : 0.32)
    })
}

/// OpenCode 式抽屉：抽屉根页在下层（0.96→1 缩放），会话卡片在上层右移 0...drawerWidth。
/// 持久 `progress` 作为单源：拖动 1:1 禁用动画，松手/点击/外部置位统一走一条 release 弹簧，
/// 彻底避免 @GestureState 归零造成的 snap 与双动画。
struct HMHalfDrawerContainer<Content: View, Drawer: View>: View {
    @Binding var isPresented: Bool
    let reducedMotion: Bool
    @ViewBuilder let content: Content
    @ViewBuilder let drawer: Drawer

    @State private var progress: CGFloat = 0
    @State private var activeDrag = false
    @State private var dragStartProgress: CGFloat = 0
    @State private var lastTranslation: CGFloat = 0
    @State private var lastPredicted: CGFloat = 0
    @State private var skipPresentationSync = false
    @GestureState private var dragActive = false
    @StateObject private var safeArea = HMDrawerSafeAreaProvider()
    @State private var isCardMoving = false
    @State private var moveResetTask: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase

    private var releaseAnimation: Animation? {
        reducedMotion ? nil : .spring(response: 0.28, dampingFraction: 1.0, blendDuration: 0)
    }

    private var cardCorner: CGFloat {
        let base = HMDrawerScreenRadii.radius(screen: safeArea.screenSize,
                                              hasHomeIndicator: safeArea.bottom > 0)
        return (progress > 0.001 || isCardMoving) ? base : 0
    }

    var body: some View {
        let width = min(safeArea.screenSize.width * 0.75, 400)
        let p = progress
        let corner = cardCorner
        let keyboardEdges: Edge.Set = (isPresented || activeDrag) ? .bottom : []
        return ZStack(alignment: .topLeading) {
            drawerLayer(width: width, progress: p)
            cardLayer(width: width, progress: p, corner: corner)
        }
        .frame(width: safeArea.screenSize.width, height: safeArea.screenSize.height, alignment: .topLeading)
        .clipped()
        // 根容器覆盖物理全屏（保留 keyboard 安全区）；打开/拖动时额外忽略键盘，页面不被顶起。
        .ignoresSafeArea(.container, edges: .all)
        .ignoresSafeArea(.keyboard, edges: keyboardEdges)
        .simultaneousGesture(rootDrag(width: width))
        .onAppear {
            safeArea.refresh()
            progress = isPresented ? 1 : 0
        }
        .task { @MainActor in safeArea.refresh() }
        .onChange(of: isPresented) { _, open in
            guard !skipPresentationSync else { return }
            Self.dismissKeyboard()
            withAnimation(releaseAnimation) { progress = open ? 1 : 0 }
            markCardMoving()
        }
        .onChange(of: dragActive) { _, active in
            // 手势被系统取消时 @GestureState 自动复位：回到原状态，不提交、不震动、不卡半开。
            if !active && activeDrag { cancelDrag() }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { safeArea.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            safeArea.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            safeArea.refresh()
        }
        .onDisappear {
            moveResetTask?.cancel()
            activeDrag = false
            progress = 0
            isPresented = false
        }
    }

    private func drawerLayer(width: CGFloat, progress p: CGFloat) -> some View {
        return ZStack(alignment: .topLeading) {
            HMColor.canvas
            drawer
                .padding(EdgeInsets(top: safeArea.top,
                                    leading: safeArea.leading,
                                    bottom: safeArea.bottom,
                                    trailing: safeArea.trailing))
                .frame(width: width, height: safeArea.screenSize.height, alignment: .topLeading)
        }
        .frame(width: safeArea.screenSize.width, height: safeArea.screenSize.height, alignment: .topLeading)
        // 抽屉固定于全屏：搜索键盘弹出时不推动抽屉底部 [扩展][设置] 与列表。
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .scaleEffect(reducedMotion ? 1 : (0.96 + 0.04 * p), anchor: .center)
        .allowsHitTesting(isPresented && !activeDrag)
        .accessibilityHidden(!isPresented)
    }

    private func cardLayer(width: CGFloat, progress p: CGFloat, corner: CGFloat) -> some View {
        return ZStack(alignment: .topLeading) {
            HMColor.canvas
            content
                .padding(EdgeInsets(top: safeArea.top,
                                    leading: safeArea.leading,
                                    bottom: safeArea.bottom,
                                    trailing: safeArea.trailing))
                .allowsHitTesting(!isPresented && !activeDrag)
                .accessibilityHidden(isPresented)
            if isPresented || activeDrag || isCardMoving {
                HMDrawerScrim.color
                    .opacity(p)
                    .contentShape(Rectangle())
                    .onTapGesture { closeFromScrim() }
                    .allowsHitTesting(isPresented)
                    .accessibilityLabel("关闭会话列表")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHidden(!isPresented)
            }
        }
        .frame(width: safeArea.screenSize.width, height: safeArea.screenSize.height, alignment: .topLeading)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: corner,
                                          bottomLeadingRadius: corner,
                                          bottomTrailingRadius: corner,
                                          topTrailingRadius: corner,
                                          style: .continuous))
        .offset(x: p * width)
    }

    private func rootDrag(width: CGFloat) -> some Gesture {
        return DragGesture(minimumDistance: 8, coordinateSpace: .local)
            .onChanged { value in
                guard isPresented || value.startLocation.x <= 28,
                      abs(value.translation.height) < abs(value.translation.width) else { return }
                if !activeDrag {
                    activeDrag = true
                    dragStartProgress = progress
                    HMHaptics.prepare()
                }
                lastTranslation = value.translation.width
                lastPredicted = value.predictedEndTranslation.width
                // 纯 1:1 更新持久 progress；此时没有动画事务，不做任何 snap。
                progress = min(1, max(0, dragStartProgress + lastTranslation / max(width, 1)))
            }
            .updating($dragActive) { value, state, _ in
                guard isPresented || value.startLocation.x <= 28,
                      abs(value.translation.height) < abs(value.translation.width) else { return }
                state = true
            }
            .onEnded { _ in finishDrag(width: width) }
    }

    /// 朝目标方向 flick（predicted 位移超过 0.8×width）或过半即提交；反向 flick 不提交。
    private func shouldCommitOpen(currentProgress: CGFloat, predicted: CGFloat, width: CGFloat) -> Bool {
        if predicted >= width * 0.8 { return true }
        if predicted <= -width * 0.8 { return false }
        return currentProgress >= 0.5
    }

    private func finishDrag(width: CGFloat) {
        guard activeDrag else { return }
        activeDrag = false
        let w = max(width, 1)
        let current = min(1, max(0, dragStartProgress + lastTranslation / w))
        let shouldOpen = shouldCommitOpen(currentProgress: current, predicted: lastPredicted, width: w)
        let changed = shouldOpen != isPresented
        applyPresentation(shouldOpen)
        if changed {
            HMHaptics.snap()
            markCardMoving()
        }
    }

    private func closeFromScrim() {
        guard isPresented else { return }
        applyPresentation(false)
        HMHaptics.snap()
        markCardMoving()
    }

    /// 手势被系统取消：回到拖动前状态（不提交、不播 snap）。
    private func cancelDrag() {
        guard activeDrag else { return }
        activeDrag = false
        withAnimation(releaseAnimation) { progress = isPresented ? 1 : 0 }
        markCardMoving()
    }

    /// 唯一的状态提交入口：同一 release 弹簧从当前 progress 过渡到目标，避免双动画。
    private func applyPresentation(_ open: Bool) {
        skipPresentationSync = true
        if !open && isPresented { Self.dismissKeyboard() }
        withAnimation(releaseAnimation) {
            progress = open ? 1 : 0
            isPresented = open
        }
        DispatchQueue.main.async { skipPresentationSync = false }
    }

    private static func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func markCardMoving() {
        isCardMoving = true
        moveResetTask?.cancel()
        guard !reducedMotion else {
            isCardMoving = false
            return
        }
        moveResetTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(340))
            guard !Task.isCancelled else { return }
            isCardMoving = false
        }
    }
}
