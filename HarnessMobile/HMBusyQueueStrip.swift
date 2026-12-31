import SwiftUI

/// 排队条（`pendingBusyStrip` 的统一视图，v1.12）：本地 optimistic 待发项 + 远程 `session/queue` 权威排队项。
/// 视觉沿用 v1.7 冻结槽位（bottomColumn 第 6 槽；r18 surface 无描边、行内 12、行 minHeight 54、22 glyph 槽、
/// 14 medium 标题 / 14 regular 摘要、无装饰尾部图标）；本机/远程共用同一套行。
/// - 本地项只展示（无 host itemId，不画假操作按钮）；
/// - 远程 queued 项按能力位显示 编辑 / 提前插话（仅运行中）/ 撤回，且要求实时流在线；
/// - 编辑在本行内展开（16 regular / r10 `HMColor.field` 输入），保存期间与删除/插话在途都有真实进度，
///   失败走 store 的统一错误横幅并保留真实错误；不支持/未连接时整行操作区不渲染。
struct HMBusyQueueStrip<Store: ConversationStoreProtocol>: View {
    @ObservedObject var store: Store
    /// 当前会话的本地 optimistic 待发项（`ChatView.pendingForCurrentSession`）。
    let localItems: [PendingBusySend]

    @State private var editingItemID: String?
    @State private var editText = ""
    @FocusState private var editFocused: Bool

    private var queuedIDs: [String] { store.queuedBusyItems.map(\.id) }
    private var anyActionInFlight: Bool { store.busyQueueActionItemID != nil }
    private var canEditActions: Bool {
        store.capabilities.supportsBusyQueueEdit && store.busyQueueActionsAvailable
    }
    private var canCancelActions: Bool {
        store.capabilities.supportsBusyQueueCancel && store.busyQueueActionsAvailable
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(localItems) { item in
                localRow(item)
            }
            ForEach(store.queuedBusyItems) { item in
                queuedRow(item)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
        .onChange(of: store.busyQueueActionsAvailable) { _, available in
            if !available { cancelEditing() }
        }
        .onChange(of: queuedIDs) { _, ids in
            if let id = editingItemID, !ids.contains(id) { cancelEditing() }
        }
    }

    // MARK: - 行

    /// 本地 optimistic 行：只有真实数据（无 host itemId，故无操作入口）。
    private func localRow(_ item: PendingBusySend) -> some View {
        return rowContainer {
            HStack(spacing: 10) {
                glyph(item.mode == .steer ? "bolt.fill" : "hourglass")
                VStack(alignment: .leading, spacing: 2) {
                    Text(localTitle(item))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(HMColor.textPrimary)
                    Text(item.previewText)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// 远程权威排队项：标题/摘要沿用既有文案；真实支持时追加行内操作区。
    @ViewBuilder
    private func queuedRow(_ item: AIHubQueuedMessage) -> some View {
        let editing = editingItemID == item.id
        let showsEdit = canEditActions && item.canEditText
        let showsSteer = canEditActions && store.isSending
        let showsCancel = canCancelActions
        let hasActions = showsEdit || showsSteer || showsCancel
        rowContainer {
            if editing {
                editingContent(item)
            } else {
                HStack(spacing: 10) {
                    glyph("hourglass")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.queuedTitle)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(HMColor.textPrimary)
                        Text(item.previewText)
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(1)
                        if hasActions {
                            queuedActions(item, showsEdit: showsEdit, showsSteer: showsSteer, showsCancel: showsCancel)
                                .padding(.top, 4)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .modifier(HMBusyRowAccessibility(combined: !hasActions))
            }
        }
    }

    /// 编辑态：预填当前文本（16 regular / r10 field），取消 / 保存在本行内；仅真实受理成功才收起。
    private func editingContent(_ item: AIHubQueuedMessage) -> some View {
        return HStack(alignment: .top, spacing: 10) {
            glyph("hourglass")
            VStack(alignment: .leading, spacing: 6) {
                Text("编辑排队消息")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                TextField("", text: $editText, axis: .vertical)
                    .lineLimit(1...5)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(HMColor.textPrimary)
                    .tint(HMColor.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(HMColor.field, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .focused($editFocused)
                    .disabled(anyActionInFlight)
                    .accessibilityLabel("编辑排队消息内容")
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    actionButton("取消", icon: "xmark", tint: HMColor.textSecondary,
                                 disabled: anyActionInFlight, accessibilityLabel: "取消编辑") {
                        cancelEditing()
                    }
                    actionButton("保存", icon: "checkmark", tint: HMColor.accent,
                                 disabled: anyActionInFlight || trimmedEditText.isEmpty,
                                 busy: store.busyQueueActionItemID == item.id,
                                 accessibilityLabel: "保存排队消息修改") {
                        saveEdit(itemID: item.id)
                    }
                }
            }
        }
    }

    // MARK: - 操作区

    private func queuedActions(_ item: AIHubQueuedMessage,
                               showsEdit: Bool,
                               showsSteer: Bool,
                               showsCancel: Bool) -> some View {
        return HStack(spacing: 8) {
            if store.busyQueueActionItemID == item.id {
                ProgressView()
                    .controlSize(.mini)
                    .tint(HMColor.textSecondary)
                Text("处理中…")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                    .accessibilityLabel("正在处理排队消息操作")
            } else {
                if showsEdit {
                    actionButton("编辑", icon: "pencil", tint: HMColor.accent,
                                 disabled: anyActionInFlight || editingItemID != nil) {
                        beginEditing(item)
                    }
                }
                if showsSteer {
                    actionButton("提前插话", icon: "bolt.fill", tint: HMColor.accent,
                                 disabled: anyActionInFlight) {
                        HMHaptics.select()
                        Task { _ = await store.steerQueuedBusyItem(id: item.id) }
                    }
                }
                if showsCancel {
                    actionButton("撤回", icon: "trash", tint: HMColor.danger,
                                 disabled: anyActionInFlight) {
                        HMHaptics.select()
                        Task { _ = await store.removeQueuedBusyItem(id: item.id) }
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// 行内小胶囊动作：视觉 28 高，命中区扩到 44（负 padding 不撑行高）；沿用既有胶囊/图标语言。
    private func actionButton(_ title: String,
                              icon: String,
                              tint: Color,
                              disabled: Bool,
                              busy: Bool = false,
                              accessibilityLabel: String? = nil,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if busy {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(tint)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 10.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .frame(minWidth: 44, minHeight: 28)
            .background(tint.opacity(0.10), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.16), lineWidth: 0.8))
            .contentShape(Capsule())
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .padding(.vertical, -8)
            .opacity(disabled && !busy ? 0.45 : 1)
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(disabled)
        .accessibilityLabel(accessibilityLabel ?? title)
    }

    // MARK: - 编辑流程

    private var trimmedEditText: String {
        editText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func beginEditing(_ item: AIHubQueuedMessage) {
        guard editingItemID == nil else { return }
        HMHaptics.select()
        editText = item.text
        editingItemID = item.id
        DispatchQueue.main.async { editFocused = true }
    }

    private func cancelEditing() {
        editingItemID = nil
        editText = ""
        editFocused = false
    }

    private func saveEdit(itemID: String) {
        let text = editText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task { @MainActor in
            let accepted = await store.editQueuedBusyItem(id: itemID, text: text)
            if accepted, editingItemID == itemID { cancelEditing() }
        }
    }

    // MARK: - 共享视觉

    private static var queuedTitle: String { "已排队 · 当前回复结束后发送" }

    private func localTitle(_ item: PendingBusySend) -> String {
        item.mode == .steer ? "已请求立即插话 · 等待引擎中断当前回复" : Self.queuedTitle
    }

    private func glyph(_ symbol: String) -> some View {
        return HMSettingGlyph(systemName: symbol, tint: HMColor.textSecondary)
            .frame(width: 22, height: 22)
    }

    private func rowContainer<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// 行级 a11y 策略：无操作按钮时保持原 `children: .combine` 单焦点；有按钮时不再合并整行，
/// 让 VoiceOver 能分别聚焦 编辑/提前插话/撤回（按钮自身带标签）。
private struct HMBusyRowAccessibility: ViewModifier {
    let combined: Bool

    func body(content: Content) -> some View {
        return content.accessibilityElement(children: combined ? .combine : .contain)
    }
}
