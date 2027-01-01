import SwiftUI

/// 输入栏「＋」的附件/模式托盘：原生 sheet 表面 + inline 标题 + leading `HMSheetCloseButton`。
/// 行容器沿用 `SessionInfoSheet` 的灰色胶囊（`HMSheetRowFill` + r20），不再使用深色 `HMSettingsGroup` 卡片；
/// 图片质量用 `HMSettingControlBlock` + `HMSegmentedPicker`（灰底上使用提亮选中态），斜杠命令与底部说明同旧。
/// 顺序：添加附件（拍照 → 相册 → 文件）→ 图片质量 → 斜杠命令 → 底部说明。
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
                VStack(alignment: .leading, spacing: HMSheetMetrics.sectionSpacing) {
                    mediaSection
                    qualitySection
                    if !store.slashCommands.isEmpty, !store.isSending {
                        commandsSection
                    }
                    Text(footerNote)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                }
                .padding(.horizontal, HMSheetMetrics.pageHorizontalPadding)
                .padding(.top, HMSheetMetrics.pageTopPadding)
                .padding(.bottom, HMSheetMetrics.pageBottomPadding + 12)
                .frame(maxWidth: HMSheetMetrics.maxWidth)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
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
        .tint(HMColor.accent)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func sectionHeader(_ title: String) -> some View {
        return Text(title)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(HMColor.textSecondary)
            .padding(.horizontal, 18)
            .accessibilityAddTraits(.isHeader)
    }

    private func capsuleShape() -> RoundedRectangle {
        RoundedRectangle(cornerRadius: HMSheetMetrics.rowCornerRadius, style: .continuous)
    }

    /// 媒体/附件入口：拍照 → 从相册选择图片 → 添加文件（附件），三行同样式灰色胶囊。
    private var mediaSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("添加附件")
            VStack(spacing: 10) {
                actionRow(icon: "camera", title: "拍照", subtitle: "按当前图片质量处理后加入草稿", action: onTakePhoto)
                actionRow(icon: "photo.on.rectangle", title: "从相册选择图片", subtitle: "最多 20 张，按所选图片质量处理", action: onPickPhoto)
                if store.capabilities.supportsFileAttachments {
                    // 文件选择器由 UIKit 从附件 sheet 之上呈现，关闭后统一收起本 sheet，避免同链 dismiss 竞态。
                    actionRow(icon: "paperclip", title: "添加文件（附件）", subtitle: fileRowSubtitle, dismissBeforeAction: false, action: onPickFile)
                }
            }
        }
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

    private var fileRowSubtitle: String {
        store.capabilities.supportsLocalFileUpload ? "复制到工作区 uploads/，可多选" : "上传到电脑端会话收件箱，可多选"
    }

    /// 图片质量：与其它行相同灰色胶囊；灰底上分段选中项用提亮填充，避免视觉上变成黑色凹块。
    private var qualitySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HMSettingControlBlock(title: "图片质量", subtitle: settings.imageSendQuality.detail) {
                HMSegmentedPicker(options: ImageSendQuality.allCases,
                                  selection: $settings.imageSendQuality,
                                  title: { $0.title },
                                  usesElevatedSelection: true)
            }
            .background(HMSheetRowFill(), in: capsuleShape())
            Text("标准：≤1600px / 约 420KB；高质量：≤2000px / 约 720KB（默认）。")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 18)
        }
    }

    private var commandsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("斜杠命令")
            VStack(spacing: 10) {
                ForEach(Array(store.slashCommands.prefix(8))) { command in
                    Button {
                        HMHaptics.select()
                        dismiss()
                        onInsertCommand(command)
                    } label: {
                        HStack(alignment: .center, spacing: HMSettingsTokens.glyphSpacing) {
                            HMSettingGlyph(systemName: slashCommandSymbol(command.name), tint: HMColor.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("/\(command.name)\(command.hint.map { " \($0)" } ?? "")")
                                    .font(.system(size: 16.5, weight: .medium))
                                    .foregroundStyle(HMColor.textPrimary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                if !command.description.isEmpty {
                                    Text(command.description)
                                        .font(.system(size: 14, weight: .regular))
                                        .foregroundStyle(HMColor.textSecondary)
                                        .lineSpacing(1.5)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "arrow.down.left")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(HMColor.textTertiary)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, HMSheetMetrics.rowHorizontalPadding)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                        .background(HMSheetRowFill(), in: capsuleShape())
                        .contentShape(capsuleShape())
                    }
                    .buttonStyle(HMScaleButtonStyle(pressedScale: 0.99))
                    .accessibilityLabel("填入命令 /\(command.name)：\(command.description)")
                }
            }
            Text("轻点填入输入栏，再由发送执行官方命令")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 18)
        }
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
            HStack(alignment: .center, spacing: HMSettingsTokens.glyphSpacing) {
                HMSettingGlyph(systemName: icon, tint: HMColor.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 16.5, weight: .medium))
                        .foregroundStyle(HMColor.textPrimary)
                    Text(subtitle)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .layoutPriority(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, HMSheetMetrics.rowHorizontalPadding)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .background(HMSheetRowFill(), in: capsuleShape())
            .contentShape(capsuleShape())
        }
        .buttonStyle(HMScaleButtonStyle(pressedScale: 0.99))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityLabel(title)
        .accessibilityHint(subtitle)
    }
}
