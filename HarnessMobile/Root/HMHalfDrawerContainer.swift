import SwiftUI
import UIKit

/// OpenCode 式半页抽屉：左侧 80–86% 抽屉，右侧保留会话卡片边；公开手势 + 1:1 跟手。
/// 使用 @GestureState 自动复位，手势被取消也不卡半开；固定 `.topLeading` + `.clipped()` 防残片。
struct HMHalfDrawerContainer<Drawer: View>: View {
    @Binding var isPresented: Bool
    let reducedMotion: Bool
    @ViewBuilder let drawer: Drawer

    @GestureState private var dragTranslation: CGFloat = 0
    @GestureState private var isDragging = false

    var body: some View {
        GeometryReader { geo in
            let width = min(max(geo.size.width - 64, 280), 360)
            let offset = panelOffset(width: width)
            let scrim = scrimOpacity(width: width)
            ZStack(alignment: .leading) {
                if isPresented || isDragging || scrim > 0 {
                    Color.black.opacity(scrim)
                        .contentShape(Rectangle())
                        .onTapGesture { settle(open: false) }
                        .transition(.opacity)
                        .animation(reducedMotion ? .easeInOut(duration: 0.12) : nil, value: isPresented)
                }
                drawer
                    .frame(width: width)
                    .frame(maxHeight: .infinity)
                    .background(HMColor.canvas.ignoresSafeArea())
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 0,
                                                      bottomLeadingRadius: 0,
                                                      bottomTrailingRadius: 20,
                                                      topTrailingRadius: 20,
                                                      style: .continuous))
                    .shadow(color: HMColor.panelShadow, radius: 18, x: 6, y: 0)
                    .offset(x: offset)
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 12, coordinateSpace: .local)
                            .updating($isDragging) { value, state, _ in
                                guard isPresented,
                                      abs(value.translation.height) < abs(value.translation.width) else { return }
                                state = true
                            }
                            .updating($dragTranslation) { value, state, _ in
                                guard isPresented,
                                      abs(value.translation.height) < abs(value.translation.width) else { return }
                                state = min(0, max(-width, value.translation.width))
                            }
                            .onEnded { value in
                                guard isPresented,
                                      abs(value.translation.height) < abs(value.translation.width) else { return }
                                let shouldClose = value.translation.width < -60 || value.predictedEndTranslation.width < -160
                                settle(open: !shouldClose)
                            }
                    )
                    .allowsHitTesting(isPresented || isDragging)
                    .accessibilityHidden(!isPresented)
                    .accessibilityAddTraits(isPresented ? .isModal : [])
                    .accessibilityAction(.escape) { settle(open: false) }
                if !isPresented {
                    Color.clear
                        .frame(width: 28)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 10, coordinateSpace: .local)
                                .updating($isDragging) { value, state, _ in
                                    guard abs(value.translation.height) < abs(value.translation.width) else { return }
                                    state = true
                                }
                                .updating($dragTranslation) { value, state, _ in
                                    guard abs(value.translation.height) < abs(value.translation.width) else { return }
                                    state = min(width, max(0, value.translation.width))
                                }
                                .onEnded { value in
                                    guard abs(value.translation.height) < abs(value.translation.width) else { return }
                                    let shouldOpen = value.translation.width > 40 || value.predictedEndTranslation.width > 120
                                    settle(open: shouldOpen)
                                }
                        )
                        .accessibilityHidden(true)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
        }
        .onChange(of: isPresented) { _, presented in
            if presented { Self.dismissKeyboard() }
        }
        .onDisappear {
            // @GestureState 在手势取消时已自动复位；此处仅确保离开视图不残留拖拽偏移。
            isPresented = false
        }
    }

    private func panelOffset(width: CGFloat) -> CGFloat {
        if isDragging {
            return isPresented ? min(0, dragTranslation) : -width + max(0, dragTranslation)
        }
        return isPresented ? 0 : -width
    }

    private func scrimOpacity(width: CGFloat) -> CGFloat {
        let progress = isPresented
            ? (isDragging ? max(0, 1 + dragTranslation / width) : 1)
            : (isDragging ? max(0, dragTranslation / width) : 0)
        return progress * 0.28
    }

    private func settle(open: Bool) {
        let animation: Animation? = reducedMotion ? nil : .spring(response: 0.28, dampingFraction: 0.9, blendDuration: 0)
        withAnimation(animation) {
            isPresented = open
        }
        if open {
            Self.dismissKeyboard()
        }
    }

    private static func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}
