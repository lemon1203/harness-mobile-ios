import SwiftUI
import UIKit

enum HMSessionInfoStatus: Equatable {
    case attention
    case running
    case idle

    var label: String {
        switch self {
        case .attention: return "等待处理"
        case .running: return "正在生成"
        case .idle: return "空闲"
        }
    }
}

struct HMSessionInfoLocation: Equatable {
    let title: String
    let detail: String?

    init(title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }
}

struct HMSessionInfoModel: Equatable {
    var title: String
    var status: HMSessionInfoStatus
    var location: HMSessionInfoLocation?
    var sessionID: String?
    var isRemote: Bool
    var modelTitle: String
    var modelDetail: String?
    var canOpenModel: Bool = false
    var hasContextData: Bool
    var contextPercent: Int?
    var contextUsage: String?
    var canOpenStats: Bool = false
    var permissionName: String?
    var permissionHint: String?
    var permissionValue: String?
    var canOpenPermission: Bool = false
    var canOpenTurnNavigation: Bool = false
    var isPinned: Bool = false
    var canPin: Bool = false
    var canFork: Bool = false
    var forkBlockedReason: String? = nil
    var canRename: Bool = false
    var canTrash: Bool = false
    var trashBlockedReason: String? = nil
}

enum HMSessionInfoActionOutcome: Equatable {
    case success(notice: String?, dismiss: Bool)
    case failure(String)
}

struct HMSessionInfoActions {
    var openModel: (() -> Void)?
    var openStats: (() -> Void)?
    var openPermission: (() -> Void)?
    var openTurnNavigation: (() -> Void)?
    var togglePin: (() async -> HMSessionInfoActionOutcome)?
    var fork: (() async -> HMSessionInfoActionOutcome)?
    var rename: ((String) async -> HMSessionInfoActionOutcome)?
    var trash: (() async -> HMSessionInfoActionOutcome)?
}

/// 会话 stats → 上下文占用的统一展示口径（与 StatsDetailSheet 一致；无数据时不写 0%）。
enum HMSessionInfoContext {
    static func hasData(_ stats: SessionStatsSummary) -> Bool {
        stats.contextWindow > 0
    }

    static func percent(_ stats: SessionStatsSummary) -> Int? {
        guard stats.contextWindow > 0 else { return nil }
        if let percent = stats.contextPercent {
            return min(100, max(0, percent))
        }
        let used = Double(max(0, stats.contextUsedTokens))
        let window = Double(max(stats.contextWindow, 1))
        let ratio = min(1, max(0, used / window))
        return Int((ratio * 100).rounded())
    }

    static func usage(_ stats: SessionStatsSummary) -> String? {
        guard stats.contextWindow > 0 else { return nil }
        let used = max(0, stats.contextUsedTokens)
        return "~\(HMStatsFormat.compact(used)) / \(HMStatsFormat.compact(stats.contextWindow))"
    }
}

/// 本机/远程共用的会话信息 Sheet（标题胶囊点击）：
/// 顶部状态点 + 标题 + 位置；模型/上下文/权限/轮次导航；本机真实动作或远程只读区。
struct HMSessionInfoSheet: View {
    let model: HMSessionInfoModel
    let actions: HMSessionInfoActions

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var busyAction: BusyAction?
    @State private var actionError: String?
    @State private var actionNotice: String?
    @State private var showRenameAlert = false
    @State private var renameDraft = ""
    @State private var showTrashConfirm = false

    private enum BusyAction: String {
        case pin
        case fork
        case rename
        case trash
    }

    private var hasLocalActionRows: Bool {
        model.sessionID != nil && (model.canPin || model.canFork || model.canRename || model.canTrash)
    }

    private var canOpenModelRow: Bool {
        model.canOpenModel && actions.openModel != nil
    }

    private var canOpenStatsRow: Bool {
        model.canOpenStats && actions.openStats != nil
    }

    private var canOpenPermissionRow: Bool {
        !model.isRemote && model.canOpenPermission && actions.openPermission != nil
    }

    private var canOpenTurnNavigationRow: Bool {
        model.canOpenTurnNavigation && actions.openTurnNavigation != nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    hero

                    if let actionError {
                        HMNotice(text: actionError, tone: .error, icon: "exclamationmark.triangle.fill")
                    }
                    if let actionNotice {
                        HMNotice(text: actionNotice, tone: .success, icon: "checkmark.circle.fill")
                    }

                    detailsCard

                    if model.isRemote {
                        remoteReadOnlySection
                    } else if hasLocalActionRows {
                        localActionSection
                    } else if model.sessionID == nil {
                        Text("新会话产生内容并保存后，可在这里置顶、分叉、重命名或移入回收站。")
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundStyle(HMColor.textTertiary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.top, 12)
                .padding(.bottom, 24)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .alert("重命名会话", isPresented: $showRenameAlert) {
                TextField("会话标题", text: $renameDraft)
                    .submitLabel(.done)
                Button("取消", role: .cancel) {}
                Button("保存") { submitRename() }
            }
            .navigationTitle("会话信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        HMHaptics.tap()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("关闭会话信息")
                }
            }
        }
        .tint(HMColor.accent)
        .hmSolidSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .confirmationDialog("移入回收站？", isPresented: $showTrashConfirm, titleVisibility: .visible) {
            Button("移入回收站", role: .destructive) { performTrash() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("「\(model.title)」将移入本机回收站，可在会话管理中恢复。")
        }
    }

    // MARK: - 顶部：状态点 / 标题 / 位置

    private var hero: some View {
        HStack(alignment: .top, spacing: 12) {
            statusIndicator
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.title)
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let location = model.location {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: model.isRemote ? "desktopcomputer" : "folder")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(HMColor.textTertiary)
                                .accessibilityHidden(true)
                            Text(location.title)
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(HMColor.textSecondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        if let detail = location.detail, !detail.isEmpty {
                            Text(detail)
                                .font(.system(size: 12, weight: .regular))
                                .foregroundStyle(HMColor.textTertiary)
                                .lineLimit(3)
                                .truncationMode(.middle)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("位置：\(location.title)\(location.detail.map { "，\($0)" } ?? "")")
                }
                Text("状态：\(model.status.label)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                    .padding(.top, 2)
                    .accessibilityLabel("会话状态")
                    .accessibilityValue(model.status.label)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var statusIndicator: some View {
        switch model.status {
        case .attention:
            ZStack {
                Circle()
                    .fill(HMColor.warning)
                    .frame(width: 9, height: 9)
            }
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
        case .running:
            HMSessionInfoRunningRing(reduceMotion: reduceMotion)
                .accessibilityHidden(true)
        case .idle:
            ZStack {
                Circle()
                    .strokeBorder(HMColor.textTertiary.opacity(0.7), lineWidth: 1.6)
                    .frame(width: 10, height: 10)
            }
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
        }
    }

    // MARK: - 模型 / 上下文 / 权限 / 轮次导航

    private var detailsCard: some View {
        VStack(spacing: 0) {
            infoRow(icon: "cpu",
                    tint: HMColor.accent,
                    glyphValue: nil,
                    title: "模型",
                    value: model.modelTitle,
                    detail: model.modelDetail,
                    tappable: canOpenModelRow,
                    action: canOpenModelRow ? { openNavigation(actions.openModel) } : nil)
            rowDivider
            infoRow(icon: "gauge",
                    tint: HMColor.accentDeep,
                    glyphValue: nil,
                    title: "上下文",
                    value: contextValueText,
                    detail: contextDetailText,
                    tappable: canOpenStatsRow,
                    action: canOpenStatsRow ? { openNavigation(actions.openStats) } : nil)
            if !model.isRemote, let permissionName = model.permissionName {
                rowDivider
                infoRow(icon: "checkmark.shield.fill",
                        tint: permissionTint,
                        glyphValue: model.permissionValue,
                        title: "Agent 权限",
                        value: permissionName,
                        detail: model.permissionHint,
                        tappable: canOpenPermissionRow,
                        action: canOpenPermissionRow ? { openNavigation(actions.openPermission) } : nil)
            }
            rowDivider
            infoRow(icon: "list.bullet",
                    tint: HMColor.textSecondary,
                    glyphValue: nil,
                    title: "轮次导航",
                    value: nil,
                    detail: "搜索并跳转到指定轮次",
                    tappable: canOpenTurnNavigationRow,
                    action: canOpenTurnNavigationRow ? { openNavigation(actions.openTurnNavigation) } : nil)
        }
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private var rowDivider: some View {
        HMDivider(leadingInset: 54)
    }

    private var contextValueText: String {
        guard model.hasContextData else { return "暂无数据" }
        if let percent = model.contextPercent {
            return "\(min(100, max(0, percent)))%"
        }
        return "暂无数据"
    }

    private var contextDetailText: String? {
        guard model.hasContextData else { return nil }
        return model.contextUsage
    }

    private var permissionTint: Color {
        HMPermissionStyle(value: model.permissionValue ?? "").tint
    }

    @ViewBuilder
    private func infoRow(icon: String,
                         tint: Color,
                         glyphValue: String?,
                         title: String,
                         value: String?,
                         detail: String?,
                         tappable: Bool,
                         action: (() -> Void)?) -> some View {
        let row = HMSessionInfoRow(icon: icon,
                                   tint: tint,
                                   glyphValue: glyphValue,
                                   title: title,
                                   value: value,
                                   detail: detail,
                                   showsChevron: tappable && action != nil)
        if let action, tappable {
            Button {
                HMHaptics.tap()
                action()
            } label: {
                row.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(rowAccessibilityValue(value: value, detail: detail))
            .accessibilityAddTraits(.isButton)
        } else {
            row
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue(rowAccessibilityValue(value: value, detail: detail))
        }
    }

    private func rowAccessibilityValue(value: String?, detail: String?) -> String {
        var parts: [String] = []
        if let value, !value.isEmpty { parts.append(value) }
        if let detail, !detail.isEmpty { parts.append(detail) }
        return parts.joined(separator: "，")
    }

    private func openNavigation(_ action: (() -> Void)?) {
        guard let action else { return }
        actionError = nil
        actionNotice = nil
        action()
        dismiss()
    }

    // MARK: - 本机动作区

    private var localActionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HMSectionLabel(title: "会话操作")
            VStack(spacing: 0) {
                if model.canPin {
                    actionButton(icon: model.isPinned ? "pin.fill" : "pin",
                                 iconTint: HMColor.textSecondary,
                                 title: model.isPinned ? "取消置顶" : "置顶会话",
                                 detail: model.isPinned ? "从根页「已置顶」分组移除" : "固定到根页「已置顶」分组",
                                 busy: busyAction == .pin,
                                 disabled: busyAction != nil) {
                        performPin()
                    }
                    actionDivider
                }
                if model.canFork {
                    actionButton(icon: "arrow.triangle.branch",
                                 iconTint: HMColor.textSecondary,
                                 title: "分叉会话",
                                 detail: model.forkBlockedReason ?? "创建副本并打开新会话",
                                 busy: busyAction == .fork,
                                 disabled: busyAction != nil || model.forkBlockedReason != nil) {
                        performFork()
                    }
                    actionDivider
                }
                if model.canRename {
                    actionButton(icon: "square.and.pencil",
                                 iconTint: HMColor.textSecondary,
                                 title: "重命名",
                                 detail: "修改当前会话标题",
                                 busy: busyAction == .rename,
                                 disabled: busyAction != nil) {
                        beginRename()
                    }
                    actionDivider
                }
                if model.canTrash {
                    actionButton(icon: "trash",
                                 iconTint: HMColor.danger,
                                 title: "移入回收站",
                                 detail: model.trashBlockedReason ?? "移入本机回收站，可稍后恢复",
                                 busy: busyAction == .trash,
                                 disabled: busyAction != nil,
                                 titleTint: HMColor.danger,
                                 role: .destructive) {
                        requestTrash()
                    }
                }
            }
            .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
        }
    }

    private var actionDivider: some View {
        HMDivider(leadingInset: 54)
    }

    private func actionButton(icon: String,
                              iconTint: Color,
                              title: String,
                              detail: String?,
                              busy: Bool,
                              disabled: Bool,
                              titleTint: Color = HMColor.textPrimary,
                              role: ButtonRole? = nil,
                              action: @escaping () -> Void) -> some View {
        return Button(role: role) {
            action()
        } label: {
            HStack(alignment: .center, spacing: 10) {
                HMIconTile(systemName: icon, tint: iconTint, size: 30, iconSize: 13)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(titleTint)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let detail, !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundStyle(HMColor.textTertiary)
                            .lineSpacing(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if busy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(HMColor.textSecondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled && !busy ? 0.55 : 1)
        .accessibilityLabel(title)
        .accessibilityValue(detail ?? "")
        .accessibilityHint(detail ?? "")
    }

    // MARK: - 远程只读区

    private var remoteReadOnlySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HMSectionLabel(title: "只读")
            VStack(spacing: 0) {
                if let sessionID = model.sessionID, !sessionID.isEmpty {
                    actionButton(icon: "doc.on.doc",
                                 iconTint: HMColor.textSecondary,
                                 title: "复制会话 ID",
                                 detail: "仅复制远程会话标识，不发送写请求",
                                 busy: false,
                                 disabled: false) {
                        copySessionID(sessionID)
                    }
                }
            }
            .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
            Text("远程会话在此仅可查看模型、上下文、轮次导航与复制 ID；置顶、分叉、重命名、移入回收站及模型/权限切换不会在此提供。")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
    }

    // MARK: - 动作执行

    private func performPin() {
        guard busyAction == nil, let togglePin = actions.togglePin else { return }
        HMHaptics.tap()
        beginAction(.pin)
        Task { @MainActor in
            let outcome = await togglePin()
            finishAction(outcome, for: .pin)
        }
    }

    private func performFork() {
        guard busyAction == nil, model.forkBlockedReason == nil, let fork = actions.fork else { return }
        HMHaptics.tap()
        beginAction(.fork)
        Task { @MainActor in
            let outcome = await fork()
            finishAction(outcome, for: .fork)
        }
    }

    private func beginRename() {
        guard busyAction == nil else { return }
        HMHaptics.tap()
        actionError = nil
        renameDraft = model.title
        showRenameAlert = true
    }

    private func submitRename() {
        guard busyAction == nil else { return }
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            HMHaptics.warning()
            actionError = "会话标题不能为空。"
            return
        }
        guard trimmed != model.title else { return }
        guard let rename = actions.rename else { return }
        HMHaptics.tap()
        beginAction(.rename)
        Task { @MainActor in
            let outcome = await rename(trimmed)
            finishAction(outcome, for: .rename)
        }
    }

    private func requestTrash() {
        guard busyAction == nil, actions.trash != nil else { return }
        if let reason = model.trashBlockedReason {
            HMHaptics.warning()
            actionError = reason
            return
        }
        HMHaptics.tap()
        showTrashConfirm = true
    }

    private func performTrash() {
        guard busyAction == nil, let trash = actions.trash else { return }
        HMHaptics.warning()
        beginAction(.trash)
        Task { @MainActor in
            let outcome = await trash()
            finishAction(outcome, for: .trash)
        }
    }

    private func beginAction(_ action: BusyAction) {
        busyAction = action
        actionError = nil
        actionNotice = nil
    }

    private func finishAction(_ outcome: HMSessionInfoActionOutcome, for action: BusyAction) {
        if busyAction == action { busyAction = nil }
        switch outcome {
        case .success(let notice, let shouldDismiss):
            if let notice, !notice.isEmpty { actionNotice = notice }
            if shouldDismiss { dismiss() }
        case .failure(let message):
            HMHaptics.error()
            actionError = message.isEmpty ? "操作失败" : message
        }
    }

    private func copySessionID(_ id: String) {
        HMHaptics.tap()
        UIPasteboard.general.string = id
        HMHaptics.success()
        actionError = nil
        actionNotice = "已复制会话 ID"
    }
}

private struct HMSessionInfoRow: View {
    let icon: String
    let tint: Color
    let glyphValue: String?
    let title: String
    let value: String?
    let detail: String?
    let showsChevron: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        leadingIcon
                        Text(title)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(HMColor.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        if showsChevron { chevron }
                    }
                    if let value, !value.isEmpty {
                        Text(value)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 40)
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 10) {
                    leadingIcon
                    Text(title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if let value, !value.isEmpty {
                        Text(value)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    }
                    if showsChevron { chevron }
                }
            }
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(HMColor.textTertiary)
                    .lineSpacing(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 40)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var leadingIcon: some View {
        if let glyphValue, !glyphValue.isEmpty {
            HMPermissionGlyph(value: glyphValue, size: 30)
        } else {
            HMIconTile(systemName: icon, tint: tint, size: 30, iconSize: 13)
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 10.5, weight: .bold))
            .foregroundStyle(HMColor.textTertiary)
            .frame(width: 12, height: 18)
            .accessibilityHidden(true)
    }
}

private struct HMSessionInfoRunningRing: View {
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
            let angle = reduceMotion
                ? Angle.degrees(0)
                : Angle(radians: context.date.timeIntervalSinceReferenceDate * 2.4)
            Circle()
                .trim(from: 0, to: 0.72)
                .stroke(HMColor.textSecondary, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                .rotationEffect(angle)
        }
        .frame(width: 18, height: 18)
    }
}
