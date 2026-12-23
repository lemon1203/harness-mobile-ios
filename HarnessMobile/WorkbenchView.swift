import SwiftUI
import UIKit

/// 按需打开的工作台 sheet。当前官方能力：文件列表（workspaceFiles/list）与上下文（session/projections）。
/// 终端依赖 PTY，在 iOS 不可用时不显示；改动监控后续接官方 changes 流。
struct WorkbenchView: View {
    @ObservedObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0
    @State private var files: [WorkspaceFileEntry] = []
    @State private var pathStack: [String] = []
    @State private var contextRows: [WorkbenchContextRow] = []
    @State private var loading = false
    @State private var errorText: String?
    @State private var selectedFile: WorkspaceFileEntry?

    private var currentPath: String { pathStack.last ?? "" }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("工作台", selection: $tab) {
                    Text("文件").tag(0)
                    Text("上下文").tag(1)
                    Text("改动").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16).padding(.vertical, 10)
                Divider()
                Group {
                    if tab == 0 { filesTab } else if tab == 1 { contextTab } else { changesTab }
                }
            }
            .navigationTitle("工作台")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } }
            }
            .task { await reload() }
            .sheet(item: $selectedFile) { entry in
                FilePreviewView(store: store, entry: entry)
            }
        }
    }

    private var filesTab: some View {
        VStack(spacing: 0) {
            HStack {
                if !pathStack.isEmpty {
                    Button { pathStack.removeLast(); Task { await loadFiles() } } label: {
                        Label("上一级", systemImage: "chevron.left")
                    }
                }
                Text(currentPath.isEmpty ? "工作区根目录" : currentPath).font(.footnote.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if loading { ProgressView().controlSize(.mini) }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            if let errorText { Text(errorText).font(.footnote).foregroundStyle(.red).padding(.horizontal, 16) }
            List(files) { entry in
                Button {
                    if entry.isDirectory {
                        pathStack.append(entry.path)
                        Task { await loadFiles() }
                    } else {
                        selectedFile = entry
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: entry.isDirectory ? "folder.fill" : "doc.text")
                            .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.secondary)
                        Text(entry.name).lineLimit(1)
                        Spacer()
                        if let size = entry.size, !entry.isDirectory {
                            Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        if !entry.isDirectory {
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
        }
    }

    private var contextTab: some View {
        List {
            if contextRows.isEmpty && !loading {
                Text("暂无上下文信息").foregroundStyle(.secondary)
            }
            ForEach(contextRows) { row in
                HStack {
                    Text(row.title).foregroundStyle(.secondary)
                    Spacer()
                    Text(row.value).font(.footnote.monospaced()).multilineTextAlignment(.trailing)
                }
            }
        }
        .listStyle(.plain)
    }

    private var changesTab: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath").font(.largeTitle).foregroundStyle(.secondary)
            Text("文件改动监控后续接入官方 workspaceFiles/changes 流").font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func reload() async {
        loading = true; errorText = nil
        files = await store.listWorkspaceFiles(path: currentPath)
        contextRows = await store.workbenchContextRows()
        loading = false
    }

    private func loadFiles() async {
        loading = true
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

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    ProgressView("读取文件…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorText {
                    ContentUnavailableView("无法预览", systemImage: "doc.badge.exclamationmark", description: Text(errorText))
                } else if let preview {
                    ScrollView([.vertical, .horizontal]) {
                        Text(preview.text.isEmpty ? "（空文件）" : preview.text)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                    }
                }
            }
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    if let preview, !preview.text.isEmpty {
                        Button("复制") { UIPasteboard.general.string = preview.text }
                    }
                }
            }
            .task {
                loading = true; errorText = nil
                do {
                    preview = try await store.readWorkspaceText(path: entry.path, limit: 500)
                } catch { errorText = error.localizedDescription }
                loading = false
            }
        }
    }
}
