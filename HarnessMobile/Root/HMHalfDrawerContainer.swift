import Combine
import SwiftUI
import UIKit

/// 从当前前台 key window 读取真实 safeAreaInsets 与屏幕点尺寸。
/// 抽屉根页与会话卡片使用显式全屏 frame，内部内容按 window 安全区避让；
/// 不依赖 GeometryProxy.safeAreaInsets，也不引私有 API。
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

/// 无公开 API 可读取屏幕圆角；按参考 OpenCode Mobile `DrawerCorner`（MIT）的屏尺寸表映射，
/// 参数用代数点尺寸（`min/max` 取 Int 后拼 key）；未列出且带 Home Indicator 回退 39pt，
/// 无 Home Indicator 为 0。
private enum HMDrawerScreenRadii {
    static func radius(screen: CGSize, hasHomeIndicator: Bool) -> CGFloat {
        guard hasHomeIndicator else { return 0 }
        let key = "\(Int(min(screen.width, screen.height)))x\(Int(max(screen.width, screen.height)))"
        return phoneRadii[key] ?? 39
    }

    private static let phoneRadii: [String: CGFloat] = [
        "375x812": 39,     // X, XS, 11 Pro; 12 and 13 mini report 375×812 zoomed
        "360x780": 44,     // 12 mini, 13 mini
        "414x896": 41.5,   // XR, 11, XS Max, 11 Pro Max
        "390x844": 47.33,  // 12, 13, 14, 16e
        "428x926": 53.33,  // 12 and 13 Pro Max, 14 Plus
        "393x852": 55,     // 14 Pro, 15, 15 Pro, 16
        "430x932": 55,     // 14 Pro Max, 15 Plus, 15 Pro Max, 16 Plus
        "402x874": 62,     // 16 Pro, 17, 17 Pro
        "420x912": 62,     // Air
        "440x956": 62,     // 16 Pro Max, 17 Pro Max
    ]
}

/// 卡片变暗遮罩：浅色黑 0.32、深色白 0.24 α0.6，Increase Contrast 时加深（OpenCode DrawerScrim）。
private enum HMDrawerScrim {
    static let color = Color(uiColor: UIColor { traits in
        let highContrast = traits.accessibilityContrast == .high
        if traits.userInterfaceStyle == .dark {
            return UIColor(white: 0.24, alpha: highContrast ? 0.7 : 0.6)
        }
        return UIColor(white: 0, alpha: highContrast ? 0.45 : 0.32)
    })
}

/// OpenCode 式抽屉：75% 屏宽的抽屉根页在下层（0.96→1 缩放），会话卡片在上层右移 0...drawerWidth；
/// 1:1 跟手、临界阻尼释放弹簧、提交 `.snap` 触感；根容器不忽略安全区，以保住聊天页原有布局/键盘避让。
struct HMHalfDrawerContainer<Content: View, Drawer: View>: View {
    @Binding var isPresented: Bool
    let reducedMotion: Bool
    @ViewBuilder let content: Content
    @ViewBuilder let drawer: Drawer

    @GestureState private var dragProgress: CGFloat = 0
    @GestureState private var isDragging = false
    @StateObject private var safeArea = HMDrawerSafeAreaProvider()
    @State private var isCardMoving = false
    @State private var moveResetTask: Task<Void, Never>?
    @State private var didPrepareDrag = false
    @Environment(\.scenePhase) private var scenePhase

    private var releaseAnimation: Animation? {
        reducedMotion ? nil : .spring(response: 0.28, dampingFraction: 1.0, blendDuration: 0)
    }

    private var progress: CGFloat {
        isDragging ? dragProgress : (isPresented ? 1 : 0)
    }

    private var cardCorner: CGFloat {
        let base = HMDrawerScreenRadii.radius(screen: safeArea.screenSize,
                                              hasHomeIndicator: safeArea.bottom > 0)
        return (isPresented || isDragging || isCardMoving) ? base : 0
    }

    var body: some View {
        let width = min(safeArea.screenSize.width * 0.75, 400)
        let p = progress
        let corner = cardCorner
        return ZStack(alignment: .topLeading) {
            drawerLayer(width: width, progress: p)
            cardLayer(width: width, progress: p, corner: corner)
            if !isPresented {
                leadingOpenStrip(width: width)
            }
        }
        .frame(width: safeArea.screenSize.width, height: safeArea.screenSize.height, alignment: .topLeading)
        .clipped()
        // 根容器覆盖物理全屏（保留 keyboard 安全区），四边安全区由 key window insets 只加回给内容层。
        .ignoresSafeArea(.container, edges: .all)
        .animation(releaseAnimation, value: isPresented)
        .simultaneousGesture(closeDrag(width: width))
        .onAppear { safeArea.refresh() }
        .task { @MainActor in safeArea.refresh() }
        .onChange(of: isPresented) { _, _ in markCardMoving() }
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
            isPresented = false
        }
    }

    /// 底层抽屉根页：贴左固定，内容以 key window 安全区避让，随 progress 从 0.96 缩放到 1。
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
        .scaleEffect(reducedMotion ? 1 : (0.96 + 0.04 * p), anchor: .center)
        .allowsHitTesting(isPresented && !isDragging)
        .accessibilityHidden(!isPresented)
    }

    /// 上层会话卡片：关闭时 x=0 覆盖全屏，打开时 x=width 露出右侧 25% 卡片条；
    /// 卡片内叠 scrim，打开时吞掉会话内容点击并点击关闭。
    private func cardLayer(width: CGFloat, progress p: CGFloat, corner: CGFloat) -> some View {
        return ZStack(alignment: .topLeading) {
            HMColor.canvas
            content
                .padding(EdgeInsets(top: safeArea.top,
                                    leading: safeArea.leading,
                                    bottom: safeArea.bottom,
                                    trailing: safeArea.trailing))
                .allowsHitTesting(!isPresented && !isDragging)
                .accessibilityHidden(isPresented)
            if isPresented || isDragging || isCardMoving {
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

    private func leadingOpenStrip(width: CGFloat) -> some View {
        return Color.clear
            .frame(width: 28)
            .frame(height: safeArea.screenSize.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .simultaneousGesture(openDrag(width: width))
            .accessibilityHidden(true)
    }

    private func prepareDrag() {
        guard !didPrepareDrag else { return }
        didPrepareDrag = true
        HMHaptics.prepare()
    }

    private func openDrag(width: CGFloat) -> some Gesture {
        return DragGesture(minimumDistance: 8, coordinateSpace: .local)
            .onChanged { _ in prepareDrag() }
            .updating($isDragging) { value, state, _ in
                guard abs(value.translation.height) < abs(value.translation.width) else { return }
                state = true
            }
            .updating($dragProgress) { value, state, _ in
                guard abs(value.translation.height) < abs(value.translation.width) else { return }
                state = min(1, max(0, value.translation.width / max(width, 1)))
            }
            .onEnded { value in
                didPrepareDrag = false
                guard abs(value.translation.height) < abs(value.translation.width) else { return }
                let current = min(1, max(0, value.translation.width / max(width, 1)))
                let shouldOpen = shouldCommitOpen(currentProgress: current,
                                                  predicted: value.predictedEndTranslation.width,
                                                  width: width)
                commit(shouldOpen: shouldOpen)
            }
    }

    private func closeDrag(width: CGFloat) -> some Gesture {
        return DragGesture(minimumDistance: 8, coordinateSpace: .local)
            .onChanged { _ in if isPresented { prepareDrag() } }
            .updating($isDragging) { value, state, _ in
                guard isPresented,
                      abs(value.translation.height) < abs(value.translation.width) else { return }
                state = true
            }
            .updating($dragProgress) { value, state, _ in
                guard isPresented,
                      abs(value.translation.height) < abs(value.translation.width) else { return }
                state = min(1, max(0, 1 + value.translation.width / max(width, 1)))
            }
            .onEnded { value in
                didPrepareDrag = false
                guard isPresented,
                      abs(value.translation.height) < abs(value.translation.width) else { return }
                let current = min(1, max(0, 1 + value.translation.width / max(width, 1)))
                let predictedOffset = width + value.predictedEndTranslation.width
                let shouldOpen = shouldCommitClose(currentProgress: current,
                                                   predictedOffset: predictedOffset,
                                                   width: width)
                commit(shouldOpen: shouldOpen)
            }
    }

    /// OpenCode MotionRelease 语义：朝目标 flick 或过半提交，反向 flick 不提交。
    private func shouldCommitOpen(currentProgress: CGFloat, predicted: CGFloat, width: CGFloat) -> Bool {
        if predicted >= width * 0.8 { return true }
        if predicted <= -width * 0.8 { return false }
        return currentProgress >= 0.5
    }

    private func shouldCommitClose(currentProgress: CGFloat, predictedOffset: CGFloat, width: CGFloat) -> Bool {
        if predictedOffset >= width * 1.8 { return true }
        if predictedOffset <= -width * 0.8 { return false }
        return currentProgress >= 0.5
    }

    private func commit(shouldOpen: Bool) {
        let changed = shouldOpen != isPresented
        withAnimation(releaseAnimation) {
            isPresented = shouldOpen
        }
        if changed {
            HMHaptics.snap()
            markCardMoving()
        }
    }

    private func closeFromScrim() {
        guard isPresented else { return }
        withAnimation(releaseAnimation) {
            isPresented = false
        }
        HMHaptics.snap()
        markCardMoving()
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
