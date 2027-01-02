import PhotosUI
import SwiftUI
import UIKit

/// 设置 → 外观与阅读 → 运行中图案：官方鱼尾 / 内置 SF Symbol / 相册自定义单色剪影三档。
struct SettingsRunningGlyphPage: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var photoItem: PhotosPickerItem? = nil
    @State private var isImporting = false
    @State private var errorText: String? = nil
    @State private var successText: String? = nil

    private struct BuiltinItem: Identifiable {
        let choice: HMRunningGlyphChoice
        let title: String
        let detail: String
        var id: String { choice.rawValue }
    }

    private var builtinItems: [BuiltinItem] {
        var items = [BuiltinItem(choice: .whale,
                                 title: "官方鱼尾（默认）",
                                 detail: "官方鲸鱼剪影，随运行轻微浮动摆动，减弱动态效果时静止")]
        for preset in HMRunningGlyphPreset.presets {
            items.append(BuiltinItem(choice: preset.choice, title: preset.title, detail: preset.detail))
        }
        return items
    }

    private var sampleIndicatorText: String {
        OfficialTurnDisplay.runningIndicator(startedAt: Date(timeIntervalSinceNow: -12), now: Date())
    }

    var body: some View {
        SettingsDetailScaffold(title: "运行中图案") {
            VStack(alignment: .leading, spacing: HMSettingsTokens.sectionSpacing) {
                previewGroup
                builtinGroup
                customGroup
            }
        }
        .onChange(of: photoItem) { _, newItem in
            Task { @MainActor in await importCustomPhoto(newItem) }
        }
        .onAppear {
            if settings.storedRunningGlyphRawValue == "custom", settings.runningGlyph != .custom {
                settings.selectRunningGlyph(.whale)
                if errorText == nil {
                    errorText = "之前的自定义图案文件已缺失或损坏，已恢复为官方鱼尾并清理失效记录；可重新选择图片。"
                }
            }
        }
    }

    // MARK: - 顶部真实预览

    private var previewGroup: some View {
        HMSettingsGroup(header: "预览", footer: "图案与文字共用同一个官方 base 颜色；下方左侧为运行行真实尺寸，右侧为大图对照。") {
            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    HMRunningGlyphView(choice: settings.runningGlyph,
                                       customImage: settings.runningGlyphImage,
                                       tint: OfficialRunningPalette.base,
                                       size: 16 * settings.chatFontScale)
                    Text(sampleIndicatorText)
                        .font(.system(size: 13 * settings.chatFontScale))
                        .monospacedDigit()
                        .foregroundStyle(OfficialRunningPalette.base)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: 32)

                HMRunningGlyphView(choice: settings.runningGlyph,
                                   customImage: settings.runningGlyphImage,
                                   tint: OfficialRunningPalette.base,
                                   size: 30)
                    .frame(width: 40, alignment: .center)
            }
            .padding(.horizontal, HMSettingsTokens.horizontalPadding)
            .padding(.vertical, 10)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("运行中预览，\(sampleIndicatorText)")
        }
    }

    // MARK: - 内置预设

    private var builtinGroup: some View {
        let items = builtinItems
        return HMSettingsGroup(header: "内置图案", footer: "官方鱼尾带轻微浮动摆动，符号图案带轻微脉冲；开启系统「减弱动态效果」时自动静止。") {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let selected = settings.runningGlyph == item.choice
                Button {
                    let needsPersistRepair = settings.storedRunningGlyphRawValue != item.choice.rawValue
                    guard !selected || needsPersistRepair else { return }
                    settings.selectRunningGlyph(item.choice)
                    errorText = nil
                    HMHaptics.select()
                } label: {
                    HMSettingsOptionRow(
                        title: item.title,
                        detail: item.detail,
                        isSelected: selected,
                        customIcon: AnyView(
                            HMRunningGlyphView(choice: item.choice,
                                               tint: selected ? HMColor.accent : HMColor.textSecondary,
                                               size: 19)
                        )
                    )
                }
                .buttonStyle(HMScaleButtonStyle(pressedScale: 0.995))
                .accessibilityLabel("\(item.title)，\(item.detail)")
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                if index < items.count - 1 {
                    HMSettingsDivider()
                }
            }
        }
    }

    // MARK: - 自定义图片

    private var customGroup: some View {
        HMSettingsGroup(header: "自定义图片", footer: "建议使用浅色背景、深色主体的清晰图案。白底照片自动转为单色剪影，透明 PNG 保留轮廓；切换回内置图案会删除本地自定义文件。") {
            if settings.runningGlyphImage != nil {
                customPreviewRow
                HMSettingsDivider()
            }

            PhotosPicker(selection: $photoItem, matching: .images) {
                HStack(spacing: HMSettingsTokens.glyphSpacing) {
                    HMSettingGlyph(systemName: "photo.on.rectangle.angled",
                                   tint: isImporting ? HMColor.textTertiary : HMColor.textSecondary)
                    Text(isImporting ? "正在处理…" : (settings.runningGlyphImage != nil ? "更换自定义图片" : "从相册选择图片"))
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(isImporting ? HMColor.textTertiary : HMColor.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if isImporting {
                        ProgressView()
                            .controlSize(.small)
                            .tint(HMColor.textSecondary)
                    }
                }
                .padding(.horizontal, HMSettingsTokens.horizontalPadding)
                .frame(minHeight: 54)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isImporting)
            .accessibilityLabel(settings.runningGlyphImage != nil ? "更换自定义图片" : "从相册选择自定义图片")

            if settings.runningGlyphImage != nil {
                HMSettingsDivider()
                Button {
                    settings.removeCustomRunningGlyph()
                    photoItem = nil
                    errorText = nil
                    successText = nil
                    HMHaptics.tap()
                } label: {
                    HStack(spacing: HMSettingsTokens.glyphSpacing) {
                        HMSettingGlyph(systemName: "arrow.counterclockwise", tint: HMColor.textSecondary)
                        Text("恢复官方鱼尾")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(HMColor.textPrimary)
                        Spacer(minLength: 8)
                    }
                    .padding(.horizontal, HMSettingsTokens.horizontalPadding)
                    .frame(minHeight: 54)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HMScaleButtonStyle(pressedScale: 0.995))
                .accessibilityLabel("恢复官方鱼尾并移除自定义图片")
            }

            if let errorText {
                HMSettingsDivider(inset: .control)
                HMNotice(text: errorText, tone: .error, icon: "exclamationmark.triangle.fill")
                    .padding(11)
            } else if let successText {
                HMSettingsDivider(inset: .control)
                HMNotice(text: successText, tone: .success, icon: "checkmark.circle.fill")
                    .padding(11)
            }
        }
    }

    private var customPreviewRow: some View {
        HStack(spacing: 14) {
            HMRunningGlyphView(choice: .custom,
                               customImage: settings.runningGlyphImage,
                               tint: OfficialRunningPalette.base,
                               size: 40)
                .frame(width: 48, alignment: .center)
            VStack(alignment: .leading, spacing: 4) {
                Text("当前自定义剪影")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                HStack(spacing: 6) {
                    Text("真实尺寸")
                        .font(.system(size: 12))
                        .foregroundStyle(HMColor.textTertiary)
                    HMRunningGlyphView(choice: .custom,
                                       customImage: settings.runningGlyphImage,
                                       tint: OfficialRunningPalette.base,
                                       size: 16)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, HMSettingsTokens.horizontalPadding)
        .padding(.vertical, 11)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("当前自定义剪影预览，左侧为大图，文字旁为真实尺寸")
    }

    // MARK: - 导入与保存

    @MainActor
    private func importCustomPhoto(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        isImporting = true
        errorText = nil
        successText = nil
        defer {
            isImporting = false
            photoItem = nil
        }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                errorText = "无法读取所选图片，请换一张试试"
                HMHaptics.error()
                return
            }
            guard let silhouette = HMRunningGlyphImage.prepareSilhouette(from: data) else {
                errorText = "未能识别出有效主体（图片可能过于接近纯白或无法解码），请换主体更清晰的图片"
                HMHaptics.warning()
                return
            }
            do {
                try settings.saveCustomRunningGlyph(silhouette)
                HMHaptics.success()
            } catch {
                errorText = "保存自定义图案失败：\(error.localizedDescription)"
                HMHaptics.error()
            }
        } catch {
            errorText = "读取图片失败：\(error.localizedDescription)"
            HMHaptics.error()
        }
    }
}
