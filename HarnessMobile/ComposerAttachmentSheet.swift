import SwiftUI

/// 输入栏「＋」的实底菜单（替代系统 Menu，避免 iOS 26 误用玻璃弹出层）。
/// 保留：从相册选图、图片质量、斜杠命令填入；文件/拍照仍是明确标注的暂未接入项。
struct ComposerAttachmentSheet: View {
    @ObservedObject var store: ChatStore
    @EnvironmentObject private var settings: AppSettings
    let onPickPhoto: () -> Void
    let onInsertCommand: (SlashCommandOption) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            HMSheetSurface()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    photoCard
                    qualityCard
                    if !store.slashCommands.isEmpty {
                        commandsCard
                    }
                    moreCard
                    Text("相册图片会按所选质量压缩后加入输入栏草稿，可逐张点开预览或点 X 移除；生成中暂不可添加图片。")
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
        }
        .hmSolidSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 11) {
            HMIconTile(systemName: "plus", tint: HMColor.accent, size: 38, iconSize: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text("添加内容")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(HMColor.textPrimary)
                Text("图片、图片质量与斜杠命令")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
            }
            Spacer(minLength: 6)
            Button {
                HMHaptics.tap()
                dismiss()
            } label: {
                Text("完成")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(HMColor.fillSoft, in: Capsule())
                    .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .contentShape(Capsule())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("关闭添加内容")
        }
        .padding(.top, 4)
    }

    private var photoCard: some View {
        Button {
            HMHaptics.tap()
            dismiss()
            onPickPhoto()
        } label: {
            HStack(spacing: 11) {
                HMIconTile(systemName: "photo.on.rectangle", tint: HMColor.accent, size: 34, iconSize: 14)
                VStack(alignment: .leading, spacing: 2) {
                    Text("从相册选择图片")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                    Text("最多选择 4 张，按下方图片质量预处理")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .padding(13)
            .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(!store.isReady || store.isSending)
        .opacity(store.isReady && !store.isSending ? 1 : 0.5)
        .accessibilityLabel("从相册选择图片")
    }

    private var qualityCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HMSettingRowHeader(icon: "photo.on.rectangle.angled",
                               title: "图片质量",
                               subtitle: settings.imageSendQuality.detail,
                               tint: HMColor.accent)
            HMSegmentedPicker(options: ImageSendQuality.allCases,
                              selection: $settings.imageSendQuality,
                              title: { $0.title })
            Text("标准：≤1600px / 约 420KB；高质量：≤2000px / 约 720KB（默认）。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
        }
        .padding(13)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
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
        .padding(13)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private var moreCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HMSettingRowHeader(icon: "paperclip", title: "更多附件", subtitle: "以下入口尚未接入，暂不可用", tint: HMColor.textSecondary)
            VStack(spacing: 8) {
                disabledRow(icon: "paperclip", title: "添加文件", badge: "暂未接入")
                disabledRow(icon: "camera", title: "拍照", badge: "暂未接入")
            }
        }
        .padding(13)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private func disabledRow(icon: String, title: String, badge: String) -> some View {
        return HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(HMColor.textTertiary)
                .frame(width: 22)
            Text(title)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
            Spacer(minLength: 4)
            HMBadge(text: badge, tint: HMColor.textTertiary)
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(HMColor.fillSoft.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
        .opacity(0.72)
        .accessibilityLabel("\(title)，\(badge)")
    }
}
