import SwiftUI
import UIKit

/// 按需打开的工作台 sheet。当前官方能力：文件列表（workspaceFiles/list）与上下文（session/projections）。
/// 终端依赖 PTY，在 iOS 不可用时不显示；改动监控后续接官方 changes 流。
struct WorkbenchView: View {
    @ObservedObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tab = 0
    @State private var files: [WorkspaceFileEntry] = []
    @State private var pathStack: [String] = []
    @State private var contextRows: [WorkbenchContextRow] = []
    @State private var loading = false
    @State private var errorText: String?
    @State private var selectedFile: WorkspaceFileEntry?

    private var tabs: [(title: String, icon: String)] {
        [
            (title: "文件", icon: "folder.fill"),
            (title: "上下文", icon: "rectangle.stack"),
            (title: "改动", icon: "arrow.left.arrow.right")
        ]
    }

    private var currentPath: String { pathStack.last ?? "" }

    var body: some View {
        NavigationStack {
            ZStack {
                HMSheetSurface()
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text("工作台")
                            .font(.system(size: 16.5, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Spacer(minLength: 6)
                        Button {
                            HMHaptics.tap()
                            dismiss()
                        } label: {
                            Text("完成")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(HMColor.textPrimary)
                                .padding(.horizontal, 12)
                                .frame(width: 64, height: 34)
                                .background(HMColor.surface, in: Capsule())
                                .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(HMScaleButtonStyle())
                        .accessibilityLabel("关闭工作台")
                    }
                    .padding(.horizontal, HMMetrics.pagePadding)
                    .padding(.top, 2)
                    .padding(.bottom, 4)
                    .background {
                        HMHeaderBarBackdrop(fill: HMColor.canvas, hairlineOnBottom: true)
                            .ignoresSafeArea(edges: .top)
                    }
                    segmentedControl
                    Group {
                        if tab == 0 { filesTab } else if tab == 1 { contextTab } else { changesTab }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .task { await reload() }
            .sheet(item: $selectedFile) { entry in
                FilePreviewView(store: store, entry: entry)
            }
        }
        .tint(HMColor.accent)
        .hmSolidSheet()
    }

    private var segmentedControl: some View {
        HStack(spacing: 4) {
            ForEach(tabs.indices, id: \.self) { index in
                let item = tabs[index]
                let active = tab == index
                Button {
                    HMHaptics.select()
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { tab = index }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: item.icon)
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(item.title)
                            .font(.system(size: 13.5, weight: .semibold))
                    }
                    .foregroundStyle(active ? HMColor.onInk : HMColor.textSecondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(active ? AnyShapeStyle(HMColor.ink) : AnyShapeStyle(Color.clear), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(HMColor.surfaceMuted.opacity(0.85), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private var filesTab: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if !pathStack.isEmpty {
                    Button {
                        HMHaptics.tap()
                        pathStack.removeLast()
                        Task { await loadFiles() }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left").font(.system(size: 10, weight: .bold))
                            Text("上一级").font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(HMColor.textPrimary)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(HMColor.fillSoft, in: Capsule())
                        .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(HMScaleButtonStyle())
                }
                HStack(spacing: 5) {
                    Image(systemName: "folder")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                    Text(currentPath.isEmpty ? "工作区根目录" : currentPath)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                if loading { ProgressView().controlSize(.mini).tint(HMColor.accent) }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 8)

            if let errorText {
                HMNotice(text: errorText, tone: .error)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }

            if files.isEmpty && loading {
                VStack(spacing: 10) {
                    ProgressView().tint(HMColor.accent)
                    Text("正在读取文件列表…")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if files.isEmpty {
                ScrollView {
                    HMStateCard(icon: "folder", title: "这个目录是空的", message: "工作区里的文件会显示在这里，点开可只读预览文本内容。", tint: HMColor.textSecondary)
                        .padding(16)
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(files) { entry in
                            fileRow(entry)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func fileRow(_ entry: WorkspaceFileEntry) -> some View {
        return Button {
            HMHaptics.tap()
            if entry.isDirectory {
                pathStack.append(entry.path)
                Task { await loadFiles() }
            } else {
                selectedFile = entry
            }
        } label: {
            HStack(spacing: 11) {
                HMIconTile(systemName: entry.isDirectory ? "folder.fill" : "doc.text.fill", tint: entry.isDirectory ? HMColor.accent : HMColor.textSecondary, size: 34, iconSize: 14)
                Text(entry.name)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                if let size = entry.size, !entry.isDirectory {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(HMColor.textTertiary)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(HMColor.textTertiary.opacity(0.8))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .hmCard(radius: 15, fill: HMColor.surface, shadow: false)
            .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
    }

    private var contextTab: some View {
        ScrollView {
            VStack(spacing: 10) {
                if contextRows.isEmpty && !loading {
                    HMStateCard(icon: "rectangle.stack", title: "暂无上下文信息", message: "会话开始后，这里会显示模型、上下文占用、权限与团队状态。", tint: HMColor.textSecondary)
                        .padding(.top, 10)
                } else {
                    ForEach(contextRows) { row in
                        HStack(alignment: .top, spacing: 12) {
                            Text(row.title)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(HMColor.textSecondary)
                                .padding(.top, 1)
                            Spacer(minLength: 12)
                            Text(row.value)
                                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(HMColor.textPrimary)
                                .multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 13)
                        .padding(.vertical, 11)
                        .hmCard(radius: 14, fill: HMColor.surface, shadow: false)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
    }

    private var changesTab: some View {
        ScrollView {
            VStack(spacing: 14) {
                HMIconTile(systemName: "arrow.triangle.2.circlepath", tint: HMColor.textSecondary, size: 58, iconSize: 24)
                Text("文件改动监控")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                Text("文件改动监控后续接入官方 workspaceFiles/changes 流")
                    .font(.system(size: 13))
                    .foregroundStyle(HMColor.textSecondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .padding(.horizontal, 32)
                Text("本轮已编辑的文件与增删行数会显示在聊天回复下方。")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(HMColor.textTertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            .padding(.top, 56)
            .frame(maxWidth: .infinity)
        }
    }

    private func reload() async {
        loading = true; errorText = nil
        files = await store.listWorkspaceFiles(path: currentPath)
        contextRows = await store.workbenchContextRows()
        loading = false
    }

    private func loadFiles() async {
        loading = true; errorText = nil
        files = await store.listWorkspaceFiles(path: currentPath)
        loading = false
    }
}

/// 官方 workspaceFiles/read 文本预览（单次最多 500 行）。
struct FilePreviewView: View {
    @ObservedObject var store: ChatStore
    let entry: WorkspaceFileEntry
    @Environment(\.dismiss) private var dismiss
    @State private var preview: WorkspaceFileText?
    @State private var loading = true
    @State private var errorText: String?
    @State private var copied = false

    private var previewHeader: some View {
        HStack(spacing: 8) {
            Button {
                HMHaptics.tap()
                dismiss()
            } label: {
                Text("关闭")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .frame(width: 60, height: 34)
                    .background(HMColor.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("关闭文件预览")

            Spacer(minLength: 4)
            Text(entry.name)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)

            if let preview, !preview.text.isEmpty {
                Button {
                    UIPasteboard.general.string = preview.text
                    HMHaptics.success()
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                } label: {
                    Text(copied ? "已复制" : "复制")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(copied ? HMColor.success : HMColor.textPrimary)
                        .frame(width: 60, height: 34)
                        .background(HMColor.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HMScaleButtonStyle())
                .accessibilityLabel(copied ? "已复制文件内容" : "复制文件内容")
            } else {
                Color.clear.frame(width: 60, height: 44)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 2)
        .padding(.bottom, 4)
        .background {
            HMHeaderBarBackdrop(fill: HMColor.canvas, hairlineOnBottom: true)
                .ignoresSafeArea(edges: .top)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                HMSheetSurface()
                Group {
                    if loading {
                        VStack(spacing: 12) {
                            ProgressView().tint(HMColor.accent)
                            Text("读取文件…")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(HMColor.textSecondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let errorText {
                        ScrollView {
                            HMStateCard(icon: "doc.badge.exclamationmark", title: "无法预览", message: errorText, tint: HMColor.danger)
                                .padding(16)
                        }
                    } else if let preview {
                        VStack(spacing: 0) {
                            HStack(spacing: 6) {
                                Image(systemName: "doc.text")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(HMColor.textTertiary)
                                Text(preview.lines == 1 ? "1 行" : "\(preview.lines) 行")
                                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(HMColor.textSecondary)
                                if !preview.eof {
                                    Text("· 仅显示前 \(preview.lines) 行")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(HMColor.textTertiary)
                                }
                                Spacer(minLength: 6)
                                Text(entry.path)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(HMColor.textTertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                            .padding(.bottom, 8)

                            ScrollView([.vertical, .horizontal]) {
                                Text(preview.text.isEmpty ? "（空文件）" : preview.text)
                                    .font(.system(.footnote, design: .monospaced))
                                    .foregroundStyle(preview.text.isEmpty ? HMColor.textTertiary : HMColor.textPrimary)
                                    .lineSpacing(3)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(14)
                            }
                            .background(HMColor.codeSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
                            .padding(.horizontal, 12)
                            .padding(.bottom, 12)
                        }
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) { previewHeader }
            .toolbar(.hidden, for: .navigationBar)
            .task {
                loading = true; errorText = nil
                do {
                    preview = try await store.readWorkspaceText(path: entry.path, limit: 500)
                } catch { errorText = error.localizedDescription }
                loading = false
            }
        }
        .tint(HMColor.accent)
        .hmSolidSheet()
    }
}
