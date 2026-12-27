import Foundation
import SwiftUI

private enum RemoteDirectoryRequest: Equatable {
    case home
    case path(String)

    var path: String? {
        switch self {
        case .home: return nil
        case .path(let path): return path
        }
    }
}

/// 远程专用「新建工作区」Sheet：只浏览/操作当前所选远程电脑的目录，绝不触碰本机 ConversationStore 或本地文件夹。
struct RemoteAddWorkspaceSheet: View {
    let profile: ConnectionProfile
    @ObservedObject var state: RemoteConnectionState

    @Environment(\.dismiss) private var dismiss

    @State private var roots: [RemoteDirectoryRoot] = []
    @State private var rootsLoading = false
    @State private var rootsError: String?
    @State private var listing: RemoteDirectoryListing?
    @State private var loadingListing = false
    @State private var listingError: String?
    @State private var lastListingRequest: RemoteDirectoryRequest = .home
    @State private var showHidden = false

    @State private var showNewFolderAlert = false
    @State private var newFolderName = ""
    @State private var creatingFolder = false
    @State private var folderError: String?

    @State private var workspaceName = ""
    @State private var creatingWorkspace = false
    @State private var createError: String?

    @State private var rootsGeneration = 0
    @State private var listingGeneration = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    profileCard
                    if let statusText = connectionNoticeText {
                        connectionNotice(statusText)
                    }
                    if missingWritePermission {
                        HMNotice(text: "当前配对缺少 files.write 权限：仍可浏览目录，但不能新建文件夹或创建远程工作区。请在电脑端提升权限或重新配对。",
                                 tone: .warning,
                                 icon: "lock")
                    }
                    content
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 18)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(HMColor.canvas.ignoresSafeArea())
            .safeAreaInset(edge: .bottom, spacing: 0) {
                createPanel
            }
            .navigationTitle("新建远程工作区")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        HMHaptics.tap()
                        dismiss()
                    }
                    .accessibilityLabel("取消新建远程工作区")
                }
            }
            .alert("新建远程文件夹", isPresented: $showNewFolderAlert) {
                TextField("文件夹名称", text: $newFolderName)
                Button("取消", role: .cancel) { showNewFolderAlert = false }
                Button("创建") {
                    let name = newFolderName
                    showNewFolderAlert = false
                    Task { @MainActor in
                        await createFolder(named: name)
                    }
                }
            } message: {
                Text("将在当前远程目录下创建单个文件夹；名称不能为空，也不能包含 / 或 \\。")
            }
            .task(id: profile.id) {
                await loadInitial()
            }
            .onChange(of: profile.id) { _, _ in
                resetForNewProfile()
            }
        }
        .tint(HMColor.accent)
        .hmSolidSheet()
    }

    // MARK: - 派生状态

    private var filesWriteAllowed: Bool {
        state.permissionGranted("files.write") != false
    }

    private var missingWritePermission: Bool {
        state.permissionGranted("files.write") == false
    }

    private var isOnline: Bool {
        state.status == .online && !state.needsRepair && !state.isLoading
    }

    private var currentListingPath: String? {
        guard let raw = listing?.path.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw
    }

    private var isCreatingNow: Bool {
        creatingWorkspace || state.isCreatingWorkspace
    }

    private var connectionNoticeText: String? {
        if state.needsRepair || state.status == .unpaired {
            return "当前配对凭据无效或已过期，无法读取远程目录；请关闭后重新配对。"
        }
        if state.status == .offline {
            let detail = state.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return detail.isEmpty ? "远程电脑当前离线，无法读取目录或创建工作区。" : "远程电脑当前离线：\(detail)"
        }
        if state.status == .connecting || state.status == .disconnected {
            return "正在连接远程电脑，请稍候…"
        }
        if state.isLoading {
            return "正在读取远程状态，请稍候…"
        }
        return nil
    }

    private var canCreateWorkspace: Bool {
        currentListingPath != nil && isOnline && filesWriteAllowed && !isCreatingNow && !creatingFolder
    }

    private var canCreateFolder: Bool {
        currentListingPath != nil && isOnline && filesWriteAllowed && !creatingFolder && !isCreatingNow
    }

    private var folderActionHint: String {
        if missingWritePermission { return "当前配对缺少 files.write 权限，不能新建文件夹" }
        if !isOnline { return connectionNoticeText ?? "远程电脑未在线，不能新建文件夹" }
        if creatingFolder || isCreatingNow { return "正在处理远程写入" }
        return "在当前远程目录新建文件夹"
    }

    private var createBlockedReason: String? {
        guard currentListingPath != nil else { return nil }
        if isCreatingNow || creatingFolder { return nil }
        if !isOnline { return connectionNoticeText ?? "远程电脑未在线，暂时无法创建远程工作区。" }
        if missingWritePermission { return "当前配对缺少 files.write 权限，无法创建远程工作区。" }
        return nil
    }

    // MARK: - 内容

    private var profileCard: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(HMColor.textSecondary)
                .frame(width: 30, height: 30)
                .background(HMColor.surfaceMuted, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text("远程电脑：\(profile.name)")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                Text("只会在该远程电脑登记工作区，不会在本机创建文件夹或工作区。")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func connectionNotice(_ text: String) -> some View {
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(HMColor.warning)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 6) {
                Text(text)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(HMColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if state.status == .offline, !state.isLoading {
                    Button("重试连接") {
                        retryConnection()
                    }
                    .buttonStyle(HMButtonStyle(kind: .secondary, height: 44, fullWidth: false))
                    .disabled(state.isLoading || state.status == .connecting)
                    .accessibilityLabel("重试连接远程电脑")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(HMColor.warning.opacity(0.25), lineWidth: 0.8)
        )
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var content: some View {
        if rootsLoading {
            loadingCard("正在读取远程目录根…")
        } else if let rootsError {
            errorCard(title: "无法读取远程目录根",
                      message: rootsError,
                      showRoots: false,
                      retry: { retryRoots() })
        } else if loadingListing {
            loadingCard("正在读取远程目录…")
        } else if let listingError {
            errorCard(title: "无法读取目录",
                      message: listingError,
                      showRoots: roots.count > 1,
                      retry: { retryListing() })
        } else if let listing {
            listingContent(listing)
        } else if roots.isEmpty {
            errorCard(title: "没有可浏览的远程目录根",
                      message: "远程电脑没有返回目录根。可以重试，或关闭后检查远程连接。",
                      showRoots: false,
                      retry: { retryRoots() })
        } else {
            rootChooser
        }
    }

    private var rootChooser: some View {
        return VStack(alignment: .leading, spacing: 8) {
            Text("选择远程目录根")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(HMColor.textSecondary)
                .padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(Array(roots.enumerated()), id: \.element.id) { index, root in
                    Button {
                        navigate(to: root.path)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "folder")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(HMColor.textSecondary)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(root.name.isEmpty ? root.path : root.name)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(HMColor.textPrimary)
                                    .lineLimit(1)
                                Text(root.path)
                                    .font(.system(size: 12, weight: .regular))
                                    .foregroundStyle(HMColor.textTertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(HMColor.textTertiary)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 54)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("目录根 \(root.name)，\(root.path)")
                    .accessibilityHint("进入该远程目录")
                    if index < roots.count - 1 {
                        Rectangle()
                            .fill(HMColor.hairline.opacity(0.65))
                            .frame(height: 0.5)
                            .padding(.leading, 44)
                    }
                }
            }
            .padding(.vertical, 2)
            .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    @ViewBuilder
    private func listingContent(_ listing: RemoteDirectoryListing) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            breadcrumbCard(listing)
            directoryActions(listing)
            if let folderError, !folderError.isEmpty {
                HMNotice(text: folderError, tone: .error, icon: "exclamationmark.triangle.fill")
            }
            entriesCard(listing)
            if listing.truncated {
                HMNotice(text: "该目录的子文件夹较多，电脑端返回的列表已被截断；仅显示前面部分项。",
                         tone: .info,
                         icon: "info.circle")
            }
        }
    }

    private func breadcrumbCard(_ listing: RemoteDirectoryListing) -> some View {
        return VStack(alignment: .leading, spacing: 8) {
            if listing.crumbs.isEmpty {
                Text(listing.path)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(Array(listing.crumbs.enumerated()), id: \.offset) { index, crumb in
                            if index > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(HMColor.textTertiary)
                                    .accessibilityHidden(true)
                            }
                            Button {
                                navigate(to: crumb.path)
                            } label: {
                                Text(crumb.name.isEmpty ? crumb.path : crumb.name)
                                    .font(.system(size: 13, weight: crumb.path == listing.path ? .semibold : .regular))
                                    .foregroundStyle(crumb.path == listing.path ? HMColor.textPrimary : HMColor.textSecondary)
                                    .lineLimit(1)
                                    .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("进入目录 \(crumb.name.isEmpty ? crumb.path : crumb.name)")
                        }
                    }
                }
            }
            Text("当前路径：\(listing.path)")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(HMColor.textTertiary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private func directoryActions(_ listing: RemoteDirectoryListing) -> some View {
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let parent = parentPath(for: listing) {
                    actionChip(icon: "arrow.up", title: "上一级") {
                        navigate(to: parent)
                    }
                }
                if let rawHome = listing.home?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !rawHome.isEmpty, rawHome != listing.path {
                    actionChip(icon: "house", title: "主目录") {
                        navigate(to: rawHome)
                    }
                }
                if roots.count > 1 {
                    actionChip(icon: "externaldrive", title: "根目录") {
                        HMHaptics.tap()
                        showRootChooser()
                    }
                }
                actionChip(icon: "arrow.clockwise", title: "刷新") {
                    HMHaptics.tap()
                    Task { @MainActor in
                        await openListing(lastListingRequest)
                    }
                }
                actionChip(icon: "folder.badge.plus",
                           title: "新建文件夹",
                           disabled: !canCreateFolder,
                           hint: folderActionHint) {
                    requestNewFolder()
                }
            }
            .padding(.horizontal, 1)
        }
    }

    private func actionChip(icon: String,
                            title: String,
                            disabled: Bool = false,
                            hint: String? = nil,
                            action: @escaping () -> Void) -> some View {
        return Button {
            action()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(HMColor.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(HMColor.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
            .opacity(disabled ? 0.45 : 1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(title)
        .accessibilityHint(hint ?? title)
    }

    @ViewBuilder
    private func entriesCard(_ listing: RemoteDirectoryListing) -> some View {
        let directoryEntries = listing.entries.filter { $0.isDirectory }
        let entries = directoryEntries.filter { showHidden || !$0.isHidden }
        let hiddenCount = directoryEntries.filter { $0.isHidden }.count
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("子文件夹")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                Text("\(entries.count)")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(HMColor.textTertiary)
                Spacer(minLength: 8)
                if hiddenCount > 0 {
                    Toggle("显示隐藏文件夹", isOn: $showHidden)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                        .toggleStyle(.switch)
                        .tint(HMColor.accent)
                        .fixedSize()
                        .accessibilityLabel("显示隐藏文件夹")
                        .accessibilityValue(showHidden ? "已显示" : "已隐藏")
                }
            }
            .padding(.horizontal, 4)
            if entries.isEmpty {
                Text(hiddenCount > 0 && !showHidden
                     ? "此目录没有可显示的子文件夹（含 \(hiddenCount) 个隐藏项）"
                     : "此目录没有子文件夹")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(HMColor.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        Button {
                            navigate(to: entry.path)
                        } label: {
                            entryRow(entry)
                        }
                        .buttonStyle(.plain)
                        if index < entries.count - 1 {
                            Rectangle()
                                .fill(HMColor.hairline.opacity(0.65))
                                .frame(height: 0.5)
                                .padding(.leading, 40)
                        }
                    }
                }
                .padding(.vertical, 2)
                .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }

    private func entryRow(_ entry: RemoteDirectoryEntry) -> some View {
        return HStack(spacing: 10) {
            Image(systemName: entry.isHidden ? "folder.badge.questionmark" : "folder")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(HMColor.textSecondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name.isEmpty ? entry.path : entry.name)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                if entry.isHidden {
                    Text("隐藏文件夹")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(HMColor.textTertiary)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(HMColor.textTertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(entry.name.isEmpty ? entry.path : entry.name)
        .accessibilityValue(entry.isHidden ? "隐藏文件夹" : "文件夹")
        .accessibilityHint("进入该远程目录")
    }

    private func loadingCard(_ text: String) -> some View {
        return HStack(spacing: 9) {
            ProgressView()
                .controlSize(.small)
                .tint(HMColor.textSecondary)
            Text(text)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func errorCard(title: String,
                           message: String,
                           showRoots: Bool,
                           retry: @escaping () -> Void) -> some View {
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HMColor.warning)
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
            }
            Text(message)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("重试") {
                    retry()
                }
                .buttonStyle(HMButtonStyle(kind: .secondary, height: 44, fullWidth: false))
                if showRoots {
                    Button("选择目录根") {
                        HMHaptics.tap()
                        showRootChooser()
                    }
                    .buttonStyle(HMButtonStyle(kind: .secondary, height: 44, fullWidth: false))
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    // MARK: - 底部创建区

    @ViewBuilder
    private var createPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle()
                .fill(HMColor.hairline)
                .frame(height: 0.5)
            if let path = currentListingPath {
                Text("当前目录")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                Text(path)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(HMColor.textTertiary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                HStack(spacing: 9) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                    TextField("工作区名称（可选，默认使用目录名）", text: $workspaceName)
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(HMColor.textPrimary)
                        .tint(HMColor.accent)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit { createWorkspace() }
                        .disabled(isCreatingNow || !isOnline || missingWritePermission)
                }
                .padding(.horizontal, 12)
                .frame(height: 46)
                .background(HMColor.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                if let createError, !createError.isEmpty {
                    HMNotice(text: createError, tone: .error, icon: "exclamationmark.triangle.fill")
                }
                if let reason = createBlockedReason, !reason.isEmpty {
                    Text(reason)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(HMColor.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    createWorkspace()
                } label: {
                    HStack(spacing: 8) {
                        if isCreatingNow {
                            ProgressView()
                                .controlSize(.small)
                                .tint(HMColor.onInk)
                        }
                        Text(isCreatingNow ? "正在创建工作区…" : "选择此文件夹并创建工作区")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(HMButtonStyle(kind: .primary, height: 48, fullWidth: true))
                .disabled(!canCreateWorkspace)
                .opacity(canCreateWorkspace ? 1 : 0.5)
                .accessibilityLabel(isCreatingNow ? "正在创建远程工作区" : "在所选远程文件夹创建工作区")
                .accessibilityHint(path)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                    Text(listingError != nil ? "目录读取失败，请重试后再创建工作区。" : "请选择一个远程目录后再创建工作区。")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        .background(HMColor.canvas.opacity(0.97))
    }

    // MARK: - 目录/连接加载

    @MainActor
    private func resetForNewProfile() {
        rootsGeneration &+= 1
        listingGeneration &+= 1
        roots = []
        rootsError = nil
        rootsLoading = false
        listing = nil
        listingError = nil
        loadingListing = false
        showHidden = false
        showNewFolderAlert = false
        newFolderName = ""
        creatingFolder = false
        folderError = nil
        workspaceName = ""
        creatingWorkspace = false
        createError = nil
    }

    @MainActor
    private func loadInitial() async {
        rootsGeneration &+= 1
        let rootGen = rootsGeneration
        listingGeneration &+= 1
        let listGen = listingGeneration
        rootsLoading = true
        rootsError = nil
        roots = []
        listing = nil
        loadingListing = false
        listingError = nil
        showHidden = false
        showNewFolderAlert = false
        newFolderName = ""
        creatingFolder = false
        folderError = nil
        workspaceName = ""
        creatingWorkspace = false
        createError = nil
        do {
            let fetched = try await state.fetchDirectoryRoots(profile: profile)
            guard rootGen == rootsGeneration, listGen == listingGeneration, !Task.isCancelled else { return }
            roots = fetched
            rootsLoading = false
            if fetched.count == 1, let only = fetched.first {
                await openListing(.path(only.path))
            } else if fetched.isEmpty {
                await openListing(.home)
            }
        } catch {
            guard rootGen == rootsGeneration, !Task.isCancelled else { return }
            rootsLoading = false
            if error is CancellationError { return }
            rootsError = error.localizedDescription
        }
    }

    @MainActor
    private func openListing(_ request: RemoteDirectoryRequest) async {
        listingGeneration &+= 1
        let gen = listingGeneration
        let previousPath = listing?.path
        let previousWorkspaceName = workspaceName
        lastListingRequest = request
        loadingListing = true
        listingError = nil
        folderError = nil
        createError = nil
        listing = nil
        do {
            let result = try await state.fetchDirectoryListing(path: request.path, profile: profile)
            guard gen == listingGeneration, !Task.isCancelled else { return }
            loadingListing = false
            listing = result
            if result.path == previousPath,
               !previousWorkspaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                workspaceName = previousWorkspaceName
            } else {
                workspaceName = Self.folderName(from: result.path)
            }
        } catch {
            guard gen == listingGeneration, !Task.isCancelled else { return }
            loadingListing = false
            if error is CancellationError { return }
            listingError = error.localizedDescription
        }
    }

    private func showRootChooser() {
        listingGeneration &+= 1
        loadingListing = false
        listingError = nil
        listing = nil
        folderError = nil
        createError = nil
    }

    private func navigate(to path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        HMHaptics.tap()
        Task { @MainActor in
            await openListing(.path(trimmed))
        }
    }

    private func retryRoots() {
        HMHaptics.tap()
        Task { @MainActor in
            await loadInitial()
        }
    }

    private func retryListing() {
        HMHaptics.tap()
        let request = lastListingRequest
        Task { @MainActor in
            await openListing(request)
        }
    }

    private func retryConnection() {
        HMHaptics.tap()
        Task { @MainActor in
            await state.load(profile: profile)
            guard isOnline else { return }
            await loadInitial()
        }
    }

    // MARK: - 新建文件夹

    private func requestNewFolder() {
        guard canCreateFolder else { return }
        HMHaptics.tap()
        newFolderName = ""
        folderError = nil
        showNewFolderAlert = true
    }

    @MainActor
    private func createFolder(named rawName: String) async {
        guard let parentPath = currentListingPath else {
            folderError = "当前没有可用的远程目录。"
            return
        }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            HMHaptics.warning()
            folderError = "文件夹名称不能为空。"
            return
        }
        guard name != ".", name != ".." else {
            HMHaptics.warning()
            folderError = "文件夹名称无效。"
            return
        }
        guard !name.contains("/"), !name.contains("\\") else {
            HMHaptics.warning()
            folderError = "文件夹名称不能包含 / 或 \\。"
            return
        }
        guard isOnline else {
            HMHaptics.warning()
            folderError = connectionNoticeText ?? "远程电脑未在线，无法新建文件夹。"
            return
        }
        guard filesWriteAllowed else {
            HMHaptics.warning()
            folderError = "当前配对缺少 files.write 权限，不能新建文件夹。"
            return
        }
        guard !creatingFolder, !isCreatingNow else { return }
        creatingFolder = true
        folderError = nil
        let gen = listingGeneration
        defer { creatingFolder = false }
        do {
            _ = try await state.createRemoteDirectory(parentPath: parentPath, name: name, profile: profile)
            HMHaptics.success()
            guard gen == listingGeneration, !Task.isCancelled else { return }
            await openListing(.path(parentPath))
        } catch {
            guard !Task.isCancelled else { return }
            HMHaptics.error()
            let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            folderError = message.isEmpty ? "新建文件夹失败。" : message
        }
    }

    // MARK: - 选择目录创建工作区

    private func createWorkspace() {
        guard canCreateWorkspace, let path = currentListingPath else { return }
        HMHaptics.tap()
        creatingWorkspace = true
        createError = nil
        let trimmed = workspaceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let title: String? = trimmed.isEmpty ? nil : trimmed
        Task { @MainActor in
            let created = await state.createWorkspace(path: path, title: title, profile: profile)
            creatingWorkspace = false
            guard !Task.isCancelled else { return }
            if created != nil {
                HMHaptics.success()
                // 改名/刷新不完整时 backend 会把说明留在 archivedActionError，由根页 remoteArchivedNotices 显示；
                // 这里只要 workspace/create 已返回工作区就按成功关闭，不误报创建失败、不重试。
                dismiss()
            } else {
                HMHaptics.error()
                let message = state.archivedActionError?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                createError = message.isEmpty ? "创建远程工作区失败，请稍后重试。" : message
            }
        }
    }

    // MARK: - 路径辅助

    private static func folderName(from path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.hasSuffix("/") || trimmed.hasSuffix("\\") { return "" }
        let parts = trimmed.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        guard let last = parts.last, !last.isEmpty, !last.hasSuffix(":") else { return "" }
        return String(last)
    }

    private func parentPath(for listing: RemoteDirectoryListing) -> String? {
        if let index = listing.crumbs.firstIndex(where: { $0.path == listing.path }) {
            return index > 0 ? listing.crumbs[index - 1].path : nil
        }
        if let last = listing.crumbs.last, last.path != listing.path {
            return last.path
        }
        return Self.parentPath(of: listing.path)
    }

    private static func parentPath(of rawPath: String) -> String? {
        let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        let isWindows = path.contains("\\")
            || path.range(of: "^[A-Za-z]:", options: .regularExpression) != nil
        if isWindows {
            if path.range(of: "^[A-Za-z]:[\\\\/]?$", options: .regularExpression) != nil { return nil }
            var components = path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).map(String.init)
            guard components.count > 1 else { return nil }
            components.removeLast()
            if components.count == 1, components[0].hasSuffix(":") {
                return components[0] + "\\"
            }
            return components.joined(separator: "\\")
        }
        guard path.hasPrefix("/") else { return nil }
        if path == "/" { return nil }
        var components = path.split(separator: "/").map(String.init)
        components.removeLast()
        return "/" + components.joined(separator: "/")
    }
}
