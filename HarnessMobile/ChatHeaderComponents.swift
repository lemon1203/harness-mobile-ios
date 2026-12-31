import SwiftUI
import UIKit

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

/// 统一聊天页三列 header（规范 3.1 / 3.1.1 / 3.1.3）：左抽屉/返回 + 中双行胶囊 + 右系统原生 Menu。
/// 本机与远程共用同一实现；右上「更多」由外层注入原生 Menu 的 Section/Label 动作，不自绘卡片。
struct HMChatHeader<Store: ConversationStoreProtocol, MenuContent: View>: View {
    @ObservedObject var store: Store
    let onOpenDrawer: (() -> Void)?
    let onDismiss: (() -> Void)?
    let onOpenSessionInfo: () -> Void
    /// 连接/权限受限副行，优先级高于空闲工作区名。
    var restrictedStatus: String? = nil
    /// 空闲副行：工作区/项目名；由外层注入，不依赖具体 registry。
    var workspaceNameProvider: (() -> String?)? = nil
    var idleFallbackName: String = "当前会话"
    @ViewBuilder let menuContent: () -> MenuContent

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

            Button {
                HMHaptics.tap()
                onOpenSessionInfo()
            } label: {
                VStack(spacing: 1) {
                    HStack(spacing: 4) {
                        Text(titleText)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(HMColor.textTertiary)
                    }
                    HStack(spacing: 4) {
                        if showsAmberDot {
                            Circle()
                                .fill(HMColor.warning)
                                .frame(width: 5, height: 5)
                        }
                        Text(subtitleText)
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
            .buttonStyle(.plain)
            .accessibilityLabel("\(titleText)，\(subtitleText)，轻点打开会话信息")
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
            .contentShape(.rect)
            .accessibilityLabel("更多会话操作")
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .frame(maxWidth: 900)
        .frame(maxWidth: .infinity)
    }

    private var titleText: String {
        let trimmed = store.currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名会话" : trimmed
    }

    /// 规范 3.1.1 优先级：等待交互 > 运行态 > 连接受限 > 空闲工作区/项目名；不放模式·模型/秒表。
    private var subtitleText: String {
        if store.pendingApproval != nil { return "等待你的批准" }
        if store.pendingQuestion != nil { return "等待你的回答" }
        if store.isSending { return "正在生成" }
        if let restrictedStatus, !restrictedStatus.isEmpty { return restrictedStatus }
        if let workspace = workspaceNameProvider?(), !workspace.isEmpty { return workspace }
        return idleFallbackName
    }

    private var showsAmberDot: Bool {
        store.pendingApproval != nil || store.pendingQuestion != nil
    }
}
