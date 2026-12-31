import SwiftUI

/// 输入栏「＋」的附件/模式托盘：单一原生 sheet 表面 + 原生 NavigationStack toolbar，不再叠自绘玻璃容器。
/// 顺序：统一媒体/附件入口（拍照 → 相册 → 文件）→ 图片质量 → 斜杠命令 → 底部说明。
struct ComposerAttachmentSheet<Store: ConversationStoreProtocol>: View {
    @ObservedObject var store: Store
    @EnvironmentObject private var settings: AppSettings
    let onPickPhoto: () -> Void
    let onTakePhoto: () -> Void
    let onPickFile: () -> Void
    let onInsertCommand: (SlashCommandOption) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    mediaCard
                    qualityCard
                    if !store.slashCommands.isEmpty, !store.isSending {
                        commandsCard
                    }
                    Text(footerNote)
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.textTertiary)
                        .lineSpacing(2)
                        .padding(.horizontal, 4)
                }
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.top, 10)
                .padding(.bottom, 24)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("添加内容")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HMSheetCloseButton(accessibilityLabel: "关闭添加内容") {
                        dismiss()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// 媒体/附件入口统一分组：拍照 → 从相册选择图片 → 添加文件（附件），三行同样式。
    private var mediaCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HMSettingRowHeader(icon: "paperclip",
                               title: "添加附件",
                               subtitle: fileAttachmentSubtitle,
                               tint: HMColor.accent)
            VStack(spacing: 8) {
                actionRow(icon: "camera", title: "拍照", subtitle: "按当前图片质量处理后加入草稿", action: onTakePhoto)
                actionRow(icon: "photo.on.rectangle", title: "从相册选择图片", subtitle: "最多选择 20 张，按下方图片质量预处理", action: onPickPhoto)
                if store.capabilities.supportsFileAttachments {
                    // 文件选择器由 UIKit 从附件 sheet 之上呈现，关闭后统一收起本 sheet，避免同链 dismiss 竞态。
                    actionRow(icon: "paperclip", title: "添加文件（附件）", subtitle: fileRowSubtitle, dismissBeforeAction: false, action: onPickFile)
                }
            }
        }
        .padding(.vertical, 8)
    }

    private var footerNote: String {
        let busySuffix: String
        if store.capabilities.supportsBusySend {
            busySuffix = "生成中也可添加，随下一条插话/排队消息一起发送。"
        } else {
            busySuffix = store.capabilities.supportsFileAttachments ? "生成中暂不可添加附件。" : "生成中暂不可添加图片。"
        }
        if store.capabilities.supportsFileAttachments {
            if !store.capabilities.supportsLocalFileUpload {
                return "拍照/相册图片按所选质量压缩后加入草稿，发送到当前远程电脑端会话；文件会先上传到电脑端本会话收件箱，再以 @路径 随消息发送；\(busySuffix)"
            }
            return "拍照/相册图片按所选质量压缩后加入草稿；文件会复制到当前工作区 uploads/ 并在发送时附带相对路径；\(busySuffix)"
        }
        return "拍照/相册图片按所选质量压缩后加入草稿，发送到当前远程电脑端会话；\(busySuffix)"
    }

    private var fileAttachmentSubtitle: String {
        guard store.capabilities.supportsFileAttachments else { return "拍照与相册图片" }
        return store.capabilities.supportsLocalFileUpload ? "拍照、相册与本地文件" : "拍照、相册与文件（上传到电脑端）"
    }

    private var fileRowSubtitle: String {
        store.capabilities.supportsLocalFileUpload ? "复制到工作区 uploads/，可多选" : "上传到电脑端会话收件箱，可多选"
    }

    private var qualityCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HMSettingRowHeader(icon: "photo.on.rectangle.angled",
                               title: "图片质量",
                               subtitle: "拍照和相册图片会按此质量预处理 · \(settings.imageSendQuality.detail)",
                               tint: HMColor.accent)
            HMSegmentedPicker(options: ImageSendQuality.allCases,
                              selection: $settings.imageSendQuality,
                              title: { $0.title })
            Text("标准：≤1600px / 约 420KB；高质量：≤2000px / 约 720KB（默认）。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
        }
        .padding(.vertical, 8)
    }

    private var commandsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HMSettingRowHeader(icon: "terminal", title: "斜杠命令", subtitle: "轻点填入输入栏，再由发送执行官方命令", tint: HMColor.accentDeep)
            VStack(spacing: 0) {
                ForEach(Array(store.slashCommands.prefix(8))) { command in
                    Button {
                        HMHaptics.select()
                        dismiss()
                        onInsertCommand(command)
                    } label: {
                        HStack(alignment: .top, spacing: 9) {
                            Image(systemName: slashCommandSymbol(command.name))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(HMColor.accent)
                                .frame(width: 22, height: 22)
                                .background(HMColor.accentSoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("/\(command.name)\(command.hint.map { " \($0)" } ?? "")")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(HMColor.textPrimary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                if !command.description.isEmpty {
                                    Text(command.description)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(HMColor.textSecondary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "arrow.down.left")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(HMColor.textTertiary)
                                .padding(.top, 4)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(HMScaleButtonStyle(pressedScale: 0.99))
                    .accessibilityLabel("填入命令 /\(command.name)：\(command.description)")
                    if command.name != (store.slashCommands.prefix(8).last?.name ?? "") {
                        HMDivider(leadingInset: 41)
                    }
                }
            }
            .background(HMColor.fillSoft.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
        }
        .padding(.vertical, 8)
    }

    private func actionRow(icon: String, title: String, subtitle: String,
                           dismissBeforeAction: Bool = true,
                           action: @escaping () -> Void) -> some View {
        let enabled = store.isReady && (!store.isSending || store.capabilities.supportsBusySend) && !store.busySendInFlight
        return Button {
            HMHaptics.tap()
            if dismissBeforeAction { dismiss() }
            action()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(HMColor.accent)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text(subtitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 48)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityLabel(title)
    }
}
