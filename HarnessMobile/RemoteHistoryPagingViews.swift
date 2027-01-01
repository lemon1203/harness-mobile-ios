import Foundation
import SwiftUI

/// 远程聊天页顶部「更早历史」状态行（统一 ChatView 内、时间线最上方）。build 135 精简：
/// - 主路径是上滑靠近顶部时自动续页（`ChatAutoOlderPageTrigger` → `beginRemoteOlderLoad(automatic: true)`），
///   本行只留轻量状态：加载中 = 36pt 小 spinner；失败 = 错误卡 + 重试；到最早 = 很轻的一行字；
/// - 保留一个小号「加载更早的消息」文字按钮与下拉松手触发作为辅助入口（不抢主路径、不做阻断提示）；
/// - 只有服务端明确 `hasMore == false` 才显示“已经到最早了”；不再有任何阻断式上滑提示。
struct ChatRemoteOlderHistoryBar<Store: ConversationStoreProtocol>: View {
    @ObservedObject var store: Store
    let pullArmed: Bool
    /// 显式翻页 store（远程）显示小号手动按钮；本机自动预取沿用旧的透明占位（保持既有视觉）。
    let showsManualLoad: Bool
    let onLoad: () -> Void

    init(store: Store, pullArmed: Bool, showsManualLoad: Bool = true, onLoad: @escaping () -> Void) {
        _store = ObservedObject(wrappedValue: store)
        self.pullArmed = pullArmed
        self.showsManualLoad = showsManualLoad
        self.onLoad = onLoad
    }

    var body: some View {
        Group {
            if store.isLoadingOlderHistory {
                HMOlderLoadingRow()
            } else if let error = store.olderHistoryError, !error.isEmpty {
                errorCard(error)
            } else if !store.isReady || store.messages.isEmpty {
                EmptyView()
            } else if store.hasMoreHistory {
                if !showsManualLoad {
                    Color.clear
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .accessibilityHidden(true)
                } else if pullArmed {
                    armedRow
                } else {
                    loadButton
                }
            } else {
                endRow
            }
        }
    }

    private var armedRow: some View {
        HStack(spacing: 5) {
            Image(systemName: "arrow.up")
                .font(.system(size: 10, weight: .semibold))
            Text("松开加载更早的消息")
                .font(.system(size: 11.5, weight: .semibold))
        }
        .foregroundStyle(HMColor.accent)
        .padding(.horizontal, 11)
        .frame(minHeight: 28)
        .background(HMColor.accentSoft, in: Capsule())
        .frame(maxWidth: .infinity, minHeight: 32)
        .accessibilityLabel("松开加载更早的消息")
    }

    private var loadButton: some View {
        Button {
            HMHaptics.tap()
            onLoad()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.up")
                    .font(.system(size: 9.5, weight: .semibold))
                Text("加载更早的消息")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(HMColor.textTertiary)
            .padding(.horizontal, 10)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(store.isLoadingOlderHistory)
        .frame(maxWidth: .infinity, minHeight: 32)
        .accessibilityLabel("加载更早的消息，每次一页")
    }

    private var endRow: some View {
        Text("已经到最早了")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(HMColor.textTertiary)
            .frame(maxWidth: .infinity, minHeight: 32)
            .accessibilityLabel("已经到最早了")
    }

    private func errorCard(_ message: String) -> some View {
        return VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HMColor.warning)
                Text("更早的消息加载失败")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
            }
            Text(message)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineSpacing(2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                HMHaptics.tap()
                onLoad()
            } label: {
                Text("重试")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.accent)
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(HMColor.accentSoft, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(HMScaleButtonStyle())
            .disabled(store.isLoadingOlderHistory)
            .accessibilityLabel("重新加载更早的消息")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
    }
}

/// 远程专用：仅在历史顶部、用户主动下拉并越过阈值后松手才触发一次翻页。
/// - 惯性滑动（decelerating/animating）与布局变化不会进入 `.interacting`，不会触发；
/// - iOS 17 fallback 不挂此行为，由顶部“加载更早的消息”按钮显式触发；
/// - 只报告一次触发，请求去重/在途互斥由 store 负责。
struct ChatRemotePullOlderModifier: ViewModifier {
    let enabled: Bool
    let threshold: CGFloat
    let onArmedChange: (Bool) -> Void
    let onTrigger: () -> Void

    @State private var isInteracting = false
    @State private var overscroll: CGFloat = 0
    @State private var armed = false

    init(enabled: Bool,
         threshold: CGFloat,
         onArmedChange: @escaping (Bool) -> Void,
         onTrigger: @escaping () -> Void) {
        self.enabled = enabled
        self.threshold = threshold
        self.onArmedChange = onArmedChange
        self.onTrigger = onTrigger
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    Self.pullDistance(geometry)
                } action: { _, newValue in
                    overscroll = newValue
                    updateArmed()
                }
                .onScrollPhaseChange { oldPhase, newPhase, context in
                    let wasInteracting = oldPhase == .interacting
                    let nowInteracting = newPhase == .interacting
                    if nowInteracting && !wasInteracting {
                        // 新手势：丢弃上一轮残留的越界距离/就绪态，避免未拉动就误触发。
                        isInteracting = true
                        overscroll = Self.pullDistance(context.geometry)
                        setArmed(false)
                        updateArmed()
                    } else if wasInteracting && !nowInteracting {
                        // 松手：只有本次拖拽越过阈值且当前允许加载，才触发一页。
                        let shouldTrigger = armed && enabled
                        isInteracting = false
                        setArmed(false)
                        if shouldTrigger { onTrigger() }
                    } else {
                        isInteracting = nowInteracting
                    }
                }
                .onChange(of: enabled) { _, _ in
                    updateArmed()
                }
        } else {
            content
        }
    }

    @available(iOS 18.0, *)
    private static func pullDistance(_ geometry: ScrollGeometry) -> CGFloat {
        let distanceFromTop = geometry.contentOffset.y + geometry.contentInsets.top
        return max(0, -distanceFromTop)
    }

    private func updateArmed() {
        let next = enabled && isInteracting && overscroll >= threshold
        setArmed(next)
    }

    private func setArmed(_ value: Bool) {
        guard armed != value else { return }
        armed = value
        onArmedChange(value)
    }
}
