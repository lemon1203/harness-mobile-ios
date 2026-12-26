import Foundation
import QuickLook
import SwiftUI
import UIKit

/// 远程文件卡片的服务未接入时的可读错误（本机行不会用到远程加载器）。
enum ArtifactRemoteFileError: LocalizedError, Equatable {
    case serviceUnavailable
    case invalidResponse
    case notAvailable(String)
    case downloadedCopyInvalid

    var errorDescription: String? {
        switch self {
        case .serviceUnavailable:
            return "当前会话未连接远程文件服务。"
        case .invalidResponse:
            return "电脑端没有返回这个文件的状态。"
        case .notAvailable(let status):
            return "电脑端当前不可下载这个文件（\(status)）。"
        case .downloadedCopyInvalid:
            return "下载后的临时副本校验失败或已被清理，请重新下载。"
        }
    }
}

typealias ArtifactRemoteInfoLoader = (String) async throws -> AIHubRemoteArtifactInfo
typealias ArtifactRemoteDownloader = (String) async throws -> URL

/// 文件卡一行：本机路径只在 `isRemote == false` 时解析为 localURL；远程路径绝不直接变成文件 URL。
struct ArtifactFileEntry: Identifiable, Equatable {
    let id: String
    let path: String
    let isRemote: Bool
    var localURL: URL? = nil
    var badge: String? = nil
    var added: Int? = nil
    var removed: Int? = nil

    static func local(id: String,
                      path: String,
                      description: String? = nil,
                      added: Int? = nil,
                      removed: Int? = nil) -> ArtifactFileEntry {
        let trimmed = description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ArtifactFileEntry(id: id,
                                 path: path,
                                 isRemote: false,
                                 localURL: resolveLocalFileURL(path: path),
                                 badge: trimmed.isEmpty ? nil : trimmed,
                                 added: added,
                                 removed: removed)
    }

    static func remote(id: String,
                       path: String,
                       badge: String? = nil,
                       added: Int? = nil,
                       removed: Int? = nil) -> ArtifactFileEntry {
        ArtifactFileEntry(id: id,
                          path: path,
                          isRemote: true,
                          localURL: nil,
                          badge: badge,
                          added: added,
                          removed: removed)
    }

    /// 仅用于本机文件的可用性验证；不把远程路径传给本函数。
    static func resolveLocalFileURL(path: String) -> URL? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let url: URL
        if trimmed.hasPrefix("file://"), let parsed = URL(string: trimmed), parsed.isFileURL {
            url = parsed
        } else {
            url = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return nil }
        return url
    }

    static func formatBytes(_ bytes: Int) -> String {
        if bytes >= 1_000_000 { return String(format: "%.1f MB", Double(bytes) / 1_000_000) }
        if bytes >= 1_000 { return String(format: "%.1f KB", Double(bytes) / 1_000) }
        return "\(bytes) B"
    }
}

/// 可点击文件卡：本机改动/交付文件与远程展示/产出/改动文件共用。
/// 行内只负责选中；详情、远程状态查询、下载到临时目录、QuickLook 与分享都在详情页完成。
struct ArtifactFileCard: View {
    let title: String
    let entries: [ArtifactFileEntry]
    var remoteInfoLoader: ArtifactRemoteInfoLoader? = nil
    var remoteDownloader: ArtifactRemoteDownloader? = nil
    var collapsedLimit: Int? = nil
    var dense: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var selectedEntry: ArtifactFileEntry?

    private var visibleEntries: [ArtifactFileEntry] {
        guard let limit = collapsedLimit, !expanded, entries.count > limit else { return entries }
        return Array(entries.prefix(limit))
    }

    private var addedTotal: Int { entries.compactMap(\.added).reduce(0, +) }
    private var removedTotal: Int { entries.compactMap(\.removed).reduce(0, +) }
    private var hasCounts: Bool { entries.contains { $0.added != nil || $0.removed != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: dense ? 6 : 10) {
                Text(title)
                    .font(.system(size: dense ? 11.5 : 14, weight: dense ? .semibold : .regular))
                    .foregroundStyle(dense ? HMColor.textSecondary : HMColor.textPrimary)
                if hasCounts {
                    HStack(spacing: 5) {
                        Text("+\(addedTotal)").foregroundStyle(HMColor.success)
                        Text("−\(removedTotal)").foregroundStyle(HMColor.danger)
                    }
                    .font(.system(size: dense ? 10.5 : 13, design: .monospaced))
                }
                Spacer(minLength: 6)
                if let limit = collapsedLimit, entries.count > limit {
                    Button {
                        HMHaptics.tap()
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 3) {
                            Text(expanded ? "收起" : "全部")
                                .font(.system(size: 11, weight: .semibold))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                                .rotationEffect(.degrees(expanded ? 180 : 0))
                        }
                        .foregroundStyle(HMColor.textSecondary)
                        .padding(.horizontal, dense ? 7 : 9)
                        .padding(.vertical, dense ? 4 : 5)
                        .background(HMColor.fillSoft, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(expanded ? "收起文件列表" : "展开全部 \(entries.count) 个文件")
                }
            }
            .padding(.horizontal, dense ? 10 : 14)
            .frame(minHeight: dense ? 30 : 42)

            HMDivider()

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(visibleEntries.enumerated()), id: \.element.id) { index, entry in
                    Button {
                        HMHaptics.tap()
                        selectedEntry = entry
                    } label: {
                        fileRow(entry)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("文件 \(entry.path)\(entry.isRemote ? "，远程文件" : "")")
                    .accessibilityHint("轻点查看文件状态、预览、分享或复制路径")
                    if index < visibleEntries.count - 1 {
                        HMDivider(leadingInset: dense ? 28 : 34)
                    }
                }
            }
            .padding(.vertical, dense ? 2 : 3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: dense ? 12 : 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: dense ? 12 : 20, style: .continuous)
                .strokeBorder(HMColor.hairline, lineWidth: 0.7)
        )
        .sheet(item: $selectedEntry) { entry in
            ArtifactFileDetailSheet(entry: entry,
                                    remoteInfoLoader: remoteInfoLoader,
                                    remoteDownloader: remoteDownloader)
        }
    }

    private func fileRow(_ entry: ArtifactFileEntry) -> some View {
        return HStack(spacing: dense ? 6 : 8) {
            Image(systemName: entry.isRemote ? "icloud.and.arrow.down" : "doc")
                .font(.system(size: dense ? 10.5 : 11.5, weight: .medium))
                .foregroundStyle(HMColor.textTertiary)
                .frame(width: 16)
            Text(entry.path)
                .font(.system(size: dense ? 11.5 : 12.5, weight: .medium, design: .monospaced))
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let badge = entry.badge, !badge.isEmpty {
                Text(badge)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(HMColor.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            if let added = entry.added, added > 0 {
                Text("+\(added)")
                    .font(.system(size: dense ? 10.5 : 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HMColor.success)
            }
            if let removed = entry.removed, removed > 0 {
                Text("-\(removed)")
                    .font(.system(size: dense ? 10.5 : 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HMColor.danger)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(HMColor.textTertiary)
        }
        .padding(.horizontal, dense ? 10 : 12)
        .padding(.vertical, dense ? 7 : 8)
        .contentShape(Rectangle())
    }
}

struct ArtifactShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct ArtifactShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

/// 文件详情：本机文件只读本机存在路径；远程文件先查 `/session/artifacts`，仅在 ok 时允许下载，
/// 下载始终使用 `downloadRemoteFile` 返回的 App 临时目录 URL，共享/预览也只拿该临时副本。
struct ArtifactFileDetailSheet: View {
    let entry: ArtifactFileEntry
    var remoteInfoLoader: ArtifactRemoteInfoLoader? = nil
    var remoteDownloader: ArtifactRemoteDownloader? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var remoteInfo: AIHubRemoteArtifactInfo?
    @State private var infoLoading = false
    @State private var infoError: String?
    @State private var downloadedURL: URL?
    @State private var downloadedVersion: AIHubRemoteArtifactInfo?
    @State private var downloadLoading = false
    @State private var downloadError: String?
    @State private var statusNotice: String?
    @State private var copied = false
    @State private var previewURL: URL?
    @State private var shareItem: ArtifactShareItem?

    private var resolvedLocalURL: URL? {
        guard !entry.isRemote else { return nil }
        return entry.localURL ?? ArtifactFileEntry.resolveLocalFileURL(path: entry.path)
    }

    private var remoteAvailable: Bool { remoteInfo?.isAvailable == true }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    pathSection
                    if entry.isRemote {
                        remoteStatusSection
                        remoteActions
                    } else {
                        localSection
                    }
                    copyButton
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("文件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .task(id: entry.id) {
            if entry.isRemote { await loadRemoteInfo() }
        }
        // SwiftUI 内置 QuickLook（QLPreviewController），只预览本机存在文件或下载后的临时副本。
        .quickLookPreview($previewURL)
        .sheet(item: $shareItem) { item in
            ArtifactShareSheet(url: item.url)
        }
    }

    private var pathSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: entry.isRemote ? "icloud" : "doc")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                Text(entry.isRemote ? "远程文件（电脑端路径）" : "本机文件")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                if let badge = entry.badge, !badge.isEmpty {
                    Text(badge)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(HMColor.textTertiary)
                }
                Spacer(minLength: 0)
            }
            Text(entry.path)
                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                .foregroundStyle(HMColor.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if entry.isRemote {
                Text("远程路径只用于电脑端读取与复制，不会当作本机文件路径打开。")
                    .font(.system(size: 11))
                    .foregroundStyle(HMColor.textTertiary)
            }
        }
    }

    @ViewBuilder
    private var remoteStatusSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if infoLoading && remoteInfo == nil {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在查询电脑端文件状态…")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HMColor.textSecondary)
                }
            } else if let info = remoteInfo {
                HStack(spacing: 6) {
                    Circle()
                        .fill(info.isAvailable ? HMColor.success : HMColor.warning)
                        .frame(width: 6, height: 6)
                    Text(remoteStatusText(info.status))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(info.isAvailable ? HMColor.success : HMColor.warning)
                }
                if info.isAvailable {
                    if let size = info.size {
                        Text("大小：\(ArtifactFileEntry.formatBytes(size))")
                            .font(.system(size: 12))
                            .foregroundStyle(HMColor.textSecondary)
                    }
                    if let mtime = info.mtime {
                        Text("修改时间：\(Self.dateText(ms: mtime))")
                            .font(.system(size: 12))
                            .foregroundStyle(HMColor.textSecondary)
                    }
                } else if info.status == "denied" {
                    Text("电脑端拒绝读取这个文件；可能不在该会话可交付的文件范围内。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.textSecondary)
                } else if info.status == "missing" {
                    Text("电脑端已找不到这个文件，预览与分享不可用。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.textSecondary)
                }
                if !infoLoading {
                    Button("重新检查状态") {
                        Task { await loadRemoteInfo(force: true) }
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(HMColor.accent)
                    .disabled(downloadLoading)
                }
                if let statusNotice {
                    Text(statusNotice)
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let infoError {
                VStack(alignment: .leading, spacing: 6) {
                    Text(infoError)
                        .font(.system(size: 12))
                        .foregroundStyle(HMColor.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("重试查询") {
                        Task { await loadRemoteInfo(force: true) }
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HMColor.accent)
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    @ViewBuilder
    private var remoteActions: some View {
        VStack(alignment: .leading, spacing: 9) {
            if remoteAvailable {
                if let downloadedURL {
                    Text("已下载到 App 临时目录（\(downloadedURL.lastPathComponent)），仅此副本用于预览与分享。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 9) {
                    actionButton(title: downloadLoading ? "正在下载…" : (downloadedURL == nil ? "下载并预览" : "预览"),
                                 systemImage: "eye",
                                 disabled: downloadLoading) {
                        Task { await downloadAndPreview() }
                    }
                    actionButton(title: downloadedURL == nil ? "下载并分享" : "分享副本",
                                 systemImage: "square.and.arrow.up",
                                 disabled: downloadLoading) {
                        Task { await downloadAndShare() }
                    }
                }
            }
            if downloadLoading {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在从电脑端下载到 App 临时目录…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(HMColor.textSecondary)
                }
            }
            if let downloadError {
                VStack(alignment: .leading, spacing: 6) {
                    Text(downloadError)
                        .font(.system(size: 12))
                        .foregroundStyle(HMColor.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    if remoteAvailable, !downloadLoading {
                        Button("重试下载并预览") {
                            Task { await downloadAndPreview() }
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(HMColor.accent)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var localSection: some View {
        if let url = resolvedLocalURL {
            VStack(alignment: .leading, spacing: 9) {
                Text("本机文件可用：\(url.lastPathComponent)")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.success)
                    .lineLimit(2)
                HStack(spacing: 9) {
                    actionButton(title: "预览", systemImage: "eye", disabled: false) {
                        previewURL = url
                    }
                    actionButton(title: "分享", systemImage: "square.and.arrow.up", disabled: false) {
                        shareItem = ArtifactShareItem(url: url)
                    }
                }
            }
        } else {
            Text("本机文件不可用（可能已移动、删除，或该路径不在 App 可访问范围）。仍可复制路径。")
                .font(.system(size: 12))
                .foregroundStyle(HMColor.warning)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var copyButton: some View {
        Button {
            UIPasteboard.general.string = entry.path
            copied = true
            HMHaptics.tap()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 12, weight: .semibold))
                Text(copied ? "已复制路径" : (entry.isRemote ? "复制远程路径" : "复制路径"))
                    .font(.system(size: 12.5, weight: .semibold))
            }
            .foregroundStyle(HMColor.accent)
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(HMColor.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.isRemote ? "复制远程路径" : "复制路径")
    }

    private func actionButton(title: String,
                              systemImage: String,
                              disabled: Bool,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
            }
            .foregroundStyle(disabled ? HMColor.textTertiary : HMColor.brandOn)
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(disabled ? HMColor.fillSoft : HMColor.accent,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func remoteStatusText(_ status: String) -> String {
        switch status {
        case "ok": return "电脑端可用"
        case "denied": return "电脑端拒绝读取（denied）"
        case "missing": return "电脑端文件已缺失（missing）"
        default: return "电脑端状态：\(status)"
        }
    }

    @MainActor
    private func loadRemoteInfo(force: Bool = false) async {
        if infoLoading || (!force && remoteInfo != nil) { return }
        guard let remoteInfoLoader else {
            infoError = ArtifactRemoteFileError.serviceUnavailable.localizedDescription
            return
        }
        infoLoading = true
        infoError = nil
        defer { infoLoading = false }
        do {
            let info = try await remoteInfoLoader(entry.path)
            let previous: AIHubRemoteArtifactInfo? = downloadedVersion ?? remoteInfo
            remoteInfo = info
            statusNotice = nil
            if !info.isAvailable {
                // denied / missing：权限已失效或电脑端文件已消失，旧的临时副本和预览/分享状态全部作废。
                discardDownloadedCopy()
            } else if downloadedURL != nil, let previous, previous.isAvailable,
                      Self.versionChanged(previous, info) {
                // 只把 size/mtime 当作协议可提供的版本指纹；不一致时清掉旧副本，禁止拿过期内容预览/分享。
                discardDownloadedCopy()
                statusNotice = "电脑端文件已更新，旧临时副本已清除，请重新下载。"
            }
        } catch is CancellationError {
            return
        } catch {
            infoError = error.localizedDescription
        }
    }

    @MainActor
    private func ensureDownloaded() async -> URL? {
        if downloadLoading { return nil }
        if let downloadedURL {
            if Self.isUsableLocalCopy(downloadedURL, expectedSize: remoteInfo?.size, version: downloadedVersion, current: remoteInfo) {
                return downloadedURL
            }
            discardDownloadedCopy(clearError: false)
        }
        guard let remoteDownloader else {
            downloadError = ArtifactRemoteFileError.serviceUnavailable.localizedDescription
            return nil
        }
        guard remoteInfo?.isAvailable == true else {
            downloadError = ArtifactRemoteFileError.notAvailable(remoteInfo?.status ?? "unknown").localizedDescription
            return nil
        }
        downloadLoading = true
        downloadError = nil
        defer { downloadLoading = false }
        do {
            let url = try await remoteDownloader(entry.path)
            guard Self.isUsableLocalCopy(url, expectedSize: remoteInfo?.size, version: nil, current: nil) else {
                Self.removeTemporaryCopy(at: url)
                throw ArtifactRemoteFileError.downloadedCopyInvalid
            }
            downloadedURL = url
            downloadedVersion = remoteInfo
            return url
        } catch is CancellationError {
            return nil
        } catch {
            downloadError = error.localizedDescription
            await recheckAfterDownloadFailure(error)
            return nil
        }
    }

    /// 下载返回的字节必须已经落成可读的 App 临时文件；电脑端给了 size 时再对齐本地文件大小。
    private static func isUsableLocalCopy(_ url: URL,
                                          expectedSize: Int?,
                                          version: AIHubRemoteArtifactInfo?,
                                          current: AIHubRemoteArtifactInfo?) -> Bool {
        guard url.isFileURL else { return false }
        let standardized = url.standardizedFileURL
        let tmpPath = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).standardizedFileURL.path
        guard standardized.path.hasPrefix(tmpPath) else { return false }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardized.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return false }
        if let expectedSize {
            let values = try? standardized.resourceValues(forKeys: [.fileSizeKey])
            guard let actual = values?.fileSize, actual == expectedSize else { return false }
        }
        if let version, let current, versionChanged(version, current) { return false }
        return true
    }

    private static func versionChanged(_ old: AIHubRemoteArtifactInfo, _ new: AIHubRemoteArtifactInfo) -> Bool {
        old.path != new.path || old.size != new.size || old.mtime != new.mtime
    }

    private static func removeTemporaryCopy(at url: URL) {
        let standardized = url.standardizedFileURL
        let tmpPath = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).standardizedFileURL.path
        guard standardized.path.hasPrefix(tmpPath),
              standardized.path.contains("/HarnessRemoteArtifacts/") else { return }
        try? FileManager.default.removeItem(at: standardized)
    }

    /// 权限/缺失类下载失败后重新查一次状态：若电脑端已改为 denied/missing，立即清缓存并切到不可用态；
    /// 网络类失败则保留原状态与可读错误，按钮可重试。
    @MainActor
    private func recheckAfterDownloadFailure(_ error: Error) async {
        let preservedError = downloadError
        var shouldRecheck = error is AIHubFileTransferError
        if let hub = error as? AIHubDirectError, case .http(let status, let code, _, _) = hub {
            let normalizedCode = (code ?? "").lowercased()
            if status == 403 || status == 404
                || ["denied", "missing", "permission-denied", "not-presented", "session-not-found"].contains(normalizedCode) {
                shouldRecheck = true
            }
        }
        guard shouldRecheck else { return }
        await loadRemoteInfo(force: true)
        if remoteInfo?.isAvailable == true, downloadError == nil {
            downloadError = preservedError
        }
    }

    @MainActor
    private func discardDownloadedCopy(clearError: Bool = true) {
        let oldURLs = [downloadedURL, previewURL, shareItem?.url].compactMap { $0 }
        for url in oldURLs {
            Self.removeTemporaryCopy(at: url)
        }
        downloadedURL = nil
        downloadedVersion = nil
        previewURL = nil
        shareItem = nil
        if clearError { downloadError = nil }
    }

    @MainActor
    private func downloadAndPreview() async {
        guard let url = await ensureDownloaded() else { return }
        previewURL = url
    }

    @MainActor
    private func downloadAndShare() async {
        guard let url = await ensureDownloaded() else { return }
        shareItem = ArtifactShareItem(url: url)
    }

    private static func dateText(ms: Int) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}
