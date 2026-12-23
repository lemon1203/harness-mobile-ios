import SwiftUI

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
                    }
                }
                .disabled(!entry.isDirectory)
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
