import SwiftUI
import UIKit
import Combine

/// 统一聊天页顶部瞬时通知（规范 3.1）：成功/info/warning 4s 自动清、error 常驻，样式/位置双端一致。
struct HMChatNoticeState {
    let text: String
    let tone: HMNotice.Tone
}

@MainActor
final class HMChatNoticeController: ObservableObject {
    @Published private(set) var notice: HMChatNoticeState?
    private var token = 0
    private var dismissTask: Task<Void, Never>?

    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    func show(_ text: String, tone: HMNotice.Tone = .success, duration: TimeInterval? = nil) {
        // error 默认常驻；其余按规范默认 4s。
        let effectiveDuration = duration ?? (tone == .error ? nil : 4)
        token += 1
        let current = token
        dismissTask?.cancel()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            notice = HMChatNoticeState(text: text, tone: tone)
        }
        guard let effectiveDuration else { return }
        dismissTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(effectiveDuration))
            } catch { return }
            guard !Task.isCancelled, current == token else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { notice = nil }
        }
    }

    func clear() {
        token += 1
        dismissTask?.cancel()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { notice = nil }
    }
}

struct HMChatNoticeOverlay: View {
    let notice: HMChatNoticeState?
    var topInset: CGFloat = 58

    @ViewBuilder
    var body: some View {
        if let notice {
            HMNotice(text: notice.text, tone: notice.tone)
                .padding(.horizontal, 16)
                .padding(.top, topInset)
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .move(edge: .top)))
                .zIndex(9)
        }
    }
}

extension Publisher where Output: Equatable, Failure == Never {
    /// 只用于自带初值的发布者；首值由读取 store 获得，同值重发不使导航外壳失效。
    func shellChanges() -> AnyPublisher<Void, Never> {
        removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher()
    }
}

/// 只在信息面板存在期间观察完整 store；未打开面板时不订阅媒体、模型等变化。
struct HMChatSheetReader<Store: ObservableObject, Content: View>: View {
    @ObservedObject var store: Store
    @ViewBuilder let content: () -> Content

    var body: some View { content() }
}

/// 统一聊天页三列 header（规范 3.1 / 3.1.1 / 3.1.3）：左抽屉/返回 + 中双行胶囊 + 右系统原生 Menu。
/// 本机与远程共用同一实现；右上「更多」由外层注入原生 Menu 的 Section/Label 动作，不自绘卡片。
struct HMChatHeader<MenuContent: View>: View {
    /// 把外壳发布的变化作为值传过视图边界；只持有同一 store 引用可能被 SwiftUI 跳过更新。
    let title: String
    let subtitle: String
    let showsAmberDot: Bool
    let onOpenDrawer: (() -> Void)?
    let onDismiss: (() -> Void)?
    let onOpenSessionInfo: () -> Void
    let menuContent: () -> MenuContent

    init<Store: ConversationStoreProtocol>(store: Store,
                                          onOpenDrawer: (() -> Void)?, onDismiss: (() -> Void)?,
                                          onOpenSessionInfo: @escaping () -> Void,
                                          restrictedStatus: String? = nil,
                                          workspaceNameProvider: () -> String?, idleFallbackName: String,
                                          @ViewBuilder menuContent: @escaping () -> MenuContent) {
        let trimmed = store.currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        title = trimmed.isEmpty ? "未命名会话" : trimmed
        let approval = store.pendingApproval != nil
        let question = store.pendingQuestion != nil
        showsAmberDot = approval || question
        // 规范 3.1.1：等待交互 > 运行态 > 连接受限 > 空闲工作区/项目名。
        if approval { subtitle = "等待你的批准" }
        else if question { subtitle = "等待你的回答" }
        else if store.isSending { subtitle = "正在生成" }
        else if let restrictedStatus, !restrictedStatus.isEmpty { subtitle = restrictedStatus }
        else if let workspace = workspaceNameProvider(), !workspace.isEmpty { subtitle = workspace }
        else { subtitle = idleFallbackName }
        self.onOpenDrawer = onOpenDrawer
        self.onDismiss = onDismiss
        self.onOpenSessionInfo = onOpenSessionInfo
        self.menuContent = menuContent
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            HMGlassChromeButton(systemName: "line.3.horizontal",
                                label: onOpenDrawer != nil ? "打开会话抽屉" : "返回侧边栏") {
                if let onOpenDrawer {
                    HMHaptics.snap()
                    onOpenDrawer()
                } else {
                    HMHaptics.tap()
                    onDismiss?()
                }
            }
            .fixedSize()

            Button {
                HMHaptics.tap()
                onOpenSessionInfo()
            } label: {
                HMChatTitleCapsule(title: title, subtitle: subtitle, showsAmberDot: showsAmberDot)
                    .equatable()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title)，\(subtitle)，轻点打开会话信息")
            .accessibilityHint("查看会话状态、模型、文件与会话操作")
            .frame(maxWidth: 300)
            .frame(maxWidth: .infinity, alignment: .center)

            // 系统原生 Menu：Liquid Glass 弹出菜单，短 Label + Section，不另画卡片/overlay。
            Menu {
                menuContent()
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                    .modifier(HMGlassCapsuleModifier())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .contentShape(.rect)
            .accessibilityLabel("更多会话操作")
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .frame(maxWidth: 900)
        .frame(maxWidth: .infinity)
    }

}

/// 只比较显示值，按钮/菜单回调留给宿主实时更新，不用 Equatable 冻结旧会话闭包。
private struct HMChatTitleCapsule: View, Equatable {
    let title: String
    let subtitle: String
    let showsAmberDot: Bool

    var body: some View {
        VStack(spacing: 1) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(HMColor.textTertiary)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            HStack(spacing: 4) {
                if showsAmberDot {
                    Circle()
                        .fill(HMColor.warning)
                        .frame(width: 5, height: 5)
                }
                Text(subtitle)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(showsAmberDot ? HMColor.warning : HMColor.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .modifier(HMGlassCapsuleModifier())
        .contentShape(Capsule())
    }
}
