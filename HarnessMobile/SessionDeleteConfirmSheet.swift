import SwiftUI

/// 彻底删除会话的底部二次确认面板（在长按菜单选择「彻底删除…」后出现）。
/// 只有用户在这里再次点「永久删除（无法恢复）」才会调用 ChatStore.deleteSessionPermanently（先移入回收站拿 id，再 purge）。
struct SessionDeleteConfirmSheet: View {
    let title: String
    let isCurrent: Bool
    let onConfirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            HMSheetBackdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    sessionCard
                    consequencesCard
                    trashHintCard
                    buttons
                }
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.top, 10)
                .padding(.bottom, 20)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
        }
        .hmSheetChrome()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 11) {
            HMIconTile(systemName: "trash.fill", tint: HMColor.warning, size: 42, iconSize: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text("彻底删除会话？")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(HMColor.textPrimary)
                Text("此操作不可撤销，请确认要永久删除")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
            }
            Spacer(minLength: 6)
            Button {
                HMHaptics.tap()
                dismiss()
            } label: {
                Text("取消")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(HMColor.fillSoft, in: Capsule())
                    .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .contentShape(Capsule())
            }
            .buttonStyle(HMScaleButtonStyle())
        }
        .padding(.top, 4)
    }

    private var sessionCard: some View {
        HStack(alignment: .top, spacing: 10) {
            HMIconTile(systemName: "bubble.left.fill", tint: HMColor.textSecondary, size: 30, iconSize: 12)
            VStack(alignment: .leading, spacing: 3) {
                Text(title.isEmpty ? "未命名会话" : title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if isCurrent {
                    HMBadge(text: "当前会话 · 删除后会自动进入新的空白会话", tint: HMColor.accent)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hmCard(radius: 16, fill: HMColor.surface, shadow: false)
    }

    private var consequencesCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            consequenceRow(icon: "xmark.octagon.fill", text: "永久删除该会话的日志与投影缓存，无法恢复")
            HMDivider(leadingInset: 38)
            consequenceRow(icon: "square.stack", text: "同时删除该会话的子会话组")
            HMDivider(leadingInset: 38)
            consequenceRow(icon: "paperclip", text: "同时删除仅被该会话占用的附件")
        }
        .padding(.vertical, 2)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private func consequenceRow(icon: String, text: String) -> some View {
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(HMColor.danger)
                .frame(width: 18)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(HMColor.textPrimary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
    }

    private var trashHintCard: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "arrow.uturn.backward")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(HMColor.accent)
                .padding(.top, 1)
            Text("只想先移除？关闭本页后长按该会话选择「移入回收站」：会话会移到本机回收站并可恢复，不会永久删除。")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(HMColor.accentSoft.opacity(0.7), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(HMColor.accent.opacity(0.18), lineWidth: 0.8))
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            Button(role: .destructive) {
                HMHaptics.warning()
                onConfirm()
                dismiss()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 13, weight: .semibold))
                    Text("永久删除（无法恢复）")
                }
            }
            .buttonStyle(HMButtonStyle(kind: .destructive, height: 50))
            .accessibilityLabel("永久删除会话，无法恢复")
            .accessibilityHint("将先移入回收站，再永久清除回收站条目；同时删除子会话组与独占附件")

            Button {
                HMHaptics.tap()
                dismiss()
            } label: {
                Text("取消")
            }
            .buttonStyle(HMButtonStyle(kind: .secondary, height: 48))
            .accessibilityLabel("取消，不删除")
        }
        .padding(.top, 2)
    }
}
