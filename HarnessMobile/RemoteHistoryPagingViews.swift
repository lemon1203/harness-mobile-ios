import Foundation
import SwiftUI

/// 远程聊天页顶部「更早历史」状态行（统一 ChatView 内、时间线最上方）：
/// - 加载中 / 失败重试 / 可点击“加载更早的消息” / 下拉越阈值时“松开加载更早的消息”；
/// - 只有服务端明确 `hasMore == false` 才显示“已到最早记录”；
/// - 一次手势/一次点击只加载一页；iOS 17 无 scroll phase API 时仍可点击按钮。
struct ChatRemoteOlderHistoryBar<Store: ConversationStoreProtocol>: View {
    @ObservedObject var store: Store
    let pullArmed: Bool
    let onLoad: () -> Void

    init(store: Store, pullArmed: Bool, onLoad: @escaping () -> Void) {
        _store = ObservedObject(wrappedValue: store)
        self.pullArmed = pullArmed
        self.onLoad = onLoad
    }

    var body: some View {
        Group {
            if store.isLoadingOlderHistory {
                loadingRow
            } else if let error = store.olderHistoryError, !error.isEmpty {
                errorCard(error)
            } else if !store.isReady || store.messages.isEmpty {
                EmptyView()
            } else if store.hasMoreHistory {
                if pullArmed {
                    armedRow
                } else {
                    loadButton
                }
            } else {
                endRow
            }
        }
    }

    private var loadingRow: some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.small)
                .tint(HMColor.textSecondary)
            Text("正在加载更早的消息…")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
        }
        .frame(maxWidth: .infinity, minHeight: 36)
        .accessibilityLabel("正在加载更早的消息")
    }

    private var armedRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.up")
                .font(.system(size: 10.5, weight: .semibold))
            Text("松开加载更早的消息")
                .font(.system(size: 12.5, weight: .semibold))
        }
        .foregroundStyle(HMColor.accent)
        .padding(.horizontal, 12)
        .frame(minHeight: 32)
        .background(HMColor.accentSoft, in: Capsule())
        .frame(maxWidth: .infinity, minHeight: 36)
        .accessibilityLabel("松开加载更早的消息")
    }

    private var loadButton: some View {
        Button {
            HMHaptics.tap()
            onLoad()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.up")
                    .font(.system(size: 10, weight: .semibold))
                Text("加载更早的消息")
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(HMColor.textSecondary)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(HMColor.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
            .contentShape(Capsule())
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(store.isLoadingOlderHistory)
        .frame(maxWidth: .infinity, minHeight: 36)
        .accessibilityLabel("加载更早的消息，每次一页")
    }

    private var endRow: some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 10.5, weight: .semibold))
            Text("已到最早记录")
                .font(.system(size: 11.5, weight: .medium))
        }
        .foregroundStyle(HMColor.textTertiary)
        .frame(maxWidth: .infinity, minHeight: 32)
        .accessibilityLabel("已到最早记录")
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
