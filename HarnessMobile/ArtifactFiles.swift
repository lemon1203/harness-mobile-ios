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
/// 每项直接带「预览 / 分享 / ⋯」，不再先跳纯操作详情页；远程两项动作都在卡内完成
/// 查询状态→下载校验→QuickLook/系统分享。
struct ArtifactFileCard: View {
    let title: String
    let entries: [ArtifactFileEntry]
    var remoteInfoLoader: ArtifactRemoteInfoLoader? = nil
    var remoteDownloader: ArtifactRemoteDownloader? = nil
    var collapsedLimit: Int? = nil
    var dense: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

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
                    .font(.system(size: dense ? 12 : 14, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                if hasCounts {
                    HStack(spacing: 5) {
                        Text("+\(addedTotal)").foregroundStyle(HMColor.success)
                        Text("−\(removedTotal)").foregroundStyle(HMColor.danger)
                    }
                    .font(.system(size: dense ? 10.5 : 12.5, design: .monospaced))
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
            .padding(.horizontal, dense ? 12 : 14)
            .frame(minHeight: dense ? 34 : 40)

            HMDivider()

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(visibleEntries.enumerated()), id: \.element.id) { index, entry in
                    ArtifactFileRow(entry: entry,
                                    remoteInfoLoader: remoteInfoLoader,
                                    remoteDownloader: remoteDownloader,
                                    dense: dense)
                    if index < visibleEntries.count - 1 {
                        HMDivider(leadingInset: dense ? 14 : 16)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: dense ? 12 : 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: dense ? 12 : 18, style: .continuous)
                .strokeBorder(HMColor.hairline, lineWidth: 0.7)
        )
    }
}

private enum ArtifactRowAction: Equatable {
    case preview
    case share
}

private struct ArtifactShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ArtifactShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// 单个文件的可操作行：状态完全按此文件本地持有（查询/下载/缓存失效/重试）。
/// 远程路径只用于远端 API 与复制；QuickLook/Share 只接本机路径或 downloader 返回并校验过的 App 临时副本。
private struct ArtifactFileRow: View {
    let entry: ArtifactFileEntry
    let remoteInfoLoader: ArtifactRemoteInfoLoader?
    let remoteDownloader: ArtifactRemoteDownloader?
    let dense: Bool

    @State private var remoteInfo: AIHubRemoteArtifactInfo?
    @State private var infoLoading = false
    @State private var infoError: String?
    @State private var downloadedURL: URL?
    @State private var downloadedVersion: AIHubRemoteArtifactInfo?
    @State private var downloadLoading = false
    @State private var downloadError: String?
    @State private var pendingAction: ArtifactRowAction?
    @State private var actionInFlight = false
    @State private var statusNotice: String?
    @State private var actionNotice: String?
    @State private var localError: String?
    @State private var previewURL: URL?
    @State private var shareItem: ArtifactShareItem?

    private var fileName: String {
        let name = (entry.path as NSString).lastPathComponent
        return name.isEmpty ? entry.path : name
    }

    private var fileExtension: String {
        (fileName as NSString).pathExtension.lowercased()
    }

    private var isImageFile: Bool {
        ["png", "jpg", "jpeg", "heic", "webp", "gif", "bmp", "tiff", "tif"].contains(fileExtension)
    }

    private var fileIconName: String {
        if isImageFile { return "photo" }
        if fileExtension == "pdf" { return "doc.richtext" }
        return entry.isRemote ? "icloud.and.arrow.down" : "doc.text"
    }

    private var typeLabel: String {
        if isImageFile { return "图片" }
        if fileExtension == "pdf" { return "PDF" }
        switch fileExtension {
        case "md", "markdown": return "Markdown"
        case "txt", "log": return "文本"
        case "json", "yaml", "yml", "xml", "csv": return "数据文件"
        case "swift", "js", "ts", "tsx", "jsx", "py", "sh", "html", "css": return "代码文件"
        case "zip", "tar", "gz", "7z": return "压缩包"
        case "": return "文件"
        default: return "\(fileExtension.uppercased()) 文件"
        }
    }

    private var resolvedLocalURL: URL? {
        guard !entry.isRemote else { return nil }
        return entry.localURL ?? ArtifactFileEntry.resolveLocalFileURL(path: entry.path)
    }

    private var localFileSize: Int? {
        guard let url = resolvedLocalURL else { return nil }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return values?.fileSize
    }

    private var remoteAvailable: Bool { remoteInfo?.isAvailable == true }
    private var remoteKnownUnavailable: Bool {
        guard let info = remoteInfo else { return false }
        return !info.isAvailable
    }

    private var sizeText: String? {
        if entry.isRemote {
            guard let size = remoteInfo?.size else { return nil }
            return ArtifactFileEntry.formatBytes(size)
        }
        guard let size = localFileSize else { return nil }
        return ArtifactFileEntry.formatBytes(size)
    }

    private var statusText: String? {
        if entry.isRemote {
            if let info = remoteInfo {
                switch info.status {
                case "ok": return "电脑端可用"
                case "denied": return "电脑端拒绝读取（denied）"
                case "missing": return "电脑端文件缺失（missing）"
                default: return "电脑端状态：\(info.status)"
                }
            }
            if infoLoading { return "正在查询电脑端状态…" }
            if infoError != nil { return "状态查询失败" }
            return "等待查询状态"
        }
        return resolvedLocalURL == nil ? "本机文件不可用" : "本机可用"
    }

    private var secondaryText: String {
        var parts: [String] = [typeLabel]
        if let sizeText { parts.append(sizeText) }
        if let statusText { parts.append(statusText) }
        return parts.joined(separator: " · ")
    }

    private var secondaryTint: Color {
        if entry.isRemote {
            if remoteKnownUnavailable { return HMColor.warning }
            if infoError != nil, remoteInfo == nil { return HMColor.danger }
            return HMColor.textSecondary
        }
        return resolvedLocalURL == nil ? HMColor.warning : HMColor.textSecondary
    }

    private var buttonsDisabled: Bool {
        if downloadLoading || actionInFlight { return true }
        if entry.isRemote, remoteKnownUnavailable { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: dense ? 9 : 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: dense ? 9 : 10, style: .continuous)
                        .fill(HMColor.fillSoft)
                    Image(systemName: fileIconName)
                        .font(.system(size: dense ? 16 : 18, weight: .semibold))
                        .foregroundStyle(entry.isRemote ? HMColor.accent : HMColor.textSecondary)
                }
                .frame(width: dense ? 34 : 38, height: dense ? 34 : 38)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(fileName)
                            .font(.system(size: dense ? 13.5 : 14.5, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 2)
                        if let badge = entry.badge, !badge.isEmpty {
                            Text(badge)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(HMColor.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(HMColor.fillSoft, in: Capsule())
                        }
                    }

                    HStack(spacing: 5) {
                        if entry.isRemote, infoLoading, remoteInfo == nil {
                            ProgressView().controlSize(.small)
                        }
                        Text(secondaryText)
                            .font(.system(size: dense ? 11 : 11.5, weight: .medium))
                            .foregroundStyle(secondaryTint)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 2)
                        if let added = entry.added, added > 0 {
                            Text("+\(added)")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HMColor.success)
                        }
                        if let removed = entry.removed, removed > 0 {
                            Text("-\(removed)")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HMColor.danger)
                        }
                    }

                    Text(entry.path)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(HMColor.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)

                    if let infoError {
                        inlineNotice(text: "状态查询失败：\(infoError)",
                                     tint: HMColor.danger,
                                     retryTitle: "重试查询") {
                            Task { await loadRemoteInfo(force: true) }
                        }
                    } else if let statusNotice, !statusNotice.isEmpty {
                        Text(statusNotice)
                            .font(.system(size: 11))
                            .foregroundStyle(HMColor.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let localError {
                        Text(localError)
                            .font(.system(size: 11))
                            .foregroundStyle(HMColor.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let downloadError {
                        inlineNotice(text: downloadError,
                                     tint: HMColor.danger,
                                     retryTitle: remoteKnownUnavailable ? nil : "重试") {
                            Task { await perform(pendingAction ?? .preview) }
                        }
                    } else if downloadLoading {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.small)
                            Text("正在下载并校验临时副本…")
                                .font(.system(size: 11))
                                .foregroundStyle(HMColor.textSecondary)
                        }
                    }

                    if let actionNotice, !actionNotice.isEmpty {
                        Text(actionNotice)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                    }

                    actionRow
                }
            }
        }
        .padding(.horizontal, dense ? 12 : 14)
        .padding(.vertical, dense ? 10 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: entry.id) {
            if entry.isRemote {
                _ = await loadRemoteInfo()
            }
        }
        .quickLookPreview($previewURL)
        .sheet(item: $shareItem) { item in
            ArtifactShareSheet(url: item.url)
        }
    }

    private var actionRow: some View {
        HStack(spacing: 7) {
            Button {
                HMHaptics.tap()
                Task { await perform(.preview) }
            } label: {
                actionChip(title: buttonTitle(for: .preview),
                           systemImage: "eye",
                           prominent: true,
                           disabled: buttonsDisabled)
            }
            .buttonStyle(.plain)
            .disabled(buttonsDisabled)
            .accessibilityLabel(buttonTitle(for: .preview))

            Button {
                HMHaptics.tap()
                Task { await perform(.share) }
            } label: {
                actionChip(title: buttonTitle(for: .share),
                           systemImage: "square.and.arrow.up",
                           prominent: false,
                           disabled: buttonsDisabled)
            }
            .buttonStyle(.plain)
            .disabled(buttonsDisabled)
            .accessibilityLabel(buttonTitle(for: .share))

            Spacer(minLength: 4)

            Menu {
                Button {
                    HMHaptics.tap()
                    UIPasteboard.general.string = entry.path
                    actionNotice = entry.isRemote ? "已复制远程路径" : "已复制路径"
                } label: {
                    Label("复制路径", systemImage: "doc.on.doc")
                }
                if entry.isRemote {
                    Button {
                        HMHaptics.tap()
                        Task { await loadRemoteInfo(force: true) }
                    } label: {
                        Label("重新检查状态", systemImage: "arrow.clockwise")
                    }
                    .disabled(infoLoading || downloadLoading)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                    .frame(width: 34, height: 30)
                    .background(HMColor.fillSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多文件操作")
        }
        .padding(.top, 1)
    }

    private func buttonTitle(for action: ArtifactRowAction) -> String {
        let normal = action == .preview ? "预览" : "分享"
        if downloadLoading {
            return pendingAction == action ? "下载中…" : normal
        }
        if actionInFlight {
            return pendingAction == action ? "查询中…" : normal
        }
        if downloadError != nil, pendingAction == action {
            return action == .preview ? "重试预览" : "重试分享"
        }
        return normal
    }

    private func actionChip(title: String, systemImage: String, prominent: Bool, disabled: Bool) -> some View {
        return HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(disabled ? HMColor.textTertiary : (prominent ? HMColor.accent : HMColor.textPrimary))
        .padding(.horizontal, 10)
        .frame(minHeight: 30)
        .background(prominent ? HMColor.accentSoft : HMColor.fillSoft,
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contentShape(Rectangle())
    }

    private func inlineNotice(text: String,
                              tint: Color,
                              retryTitle: String?,
                              action: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true)
            if let retryTitle {
                Button(retryTitle, action: action)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HMColor.accent)
                    .buttonStyle(.plain)
            }
        }
    }

    // MARK: 卡内动作：本机直接预览/分享；远程 查询状态→下载校验→QuickLook/分享

    @MainActor
    private func perform(_ action: ArtifactRowAction) async {
        if downloadLoading || actionInFlight { return }
        actionInFlight = true
        pendingAction = action
        defer { actionInFlight = false }
        localError = nil
        if entry.isRemote {
            let info = await awaitRemoteInfoForAction()
            guard let info, info.isAvailable else { return }
            await downloadAndRun(action)
        } else {
            guard let url = resolvedLocalURL else {
                localError = "本机文件不可用（可能已移动、删除，或该路径不在 App 可访问范围）。仍可用 ⋯ 复制路径。"
                actionNotice = nil
                return
            }
            actionNotice = nil
            run(action, url: url)
        }
    }

    @MainActor
    private func run(_ action: ArtifactRowAction, url: URL) {
        actionNotice = nil
        switch action {
        case .preview:
            previewURL = url
        case .share:
            shareItem = ArtifactShareItem(url: url)
        }
    }

    @MainActor
    private func awaitRemoteInfoForAction() async -> AIHubRemoteArtifactInfo? {
        if infoLoading {
            for _ in 0..<100 {
                if !infoLoading { break }
                try? await Task.sleep(for: .milliseconds(80))
                if Task.isCancelled { break }
            }
        }
        if let remoteInfo { return remoteInfo }
        _ = await loadRemoteInfo(force: true)
        return remoteInfo
    }

    @MainActor
    @discardableResult
    private func loadRemoteInfo(force: Bool = false) async -> AIHubRemoteArtifactInfo? {
        if infoLoading { return remoteInfo }
        if !force, let remoteInfo { return remoteInfo }
        guard let remoteInfoLoader else {
            infoError = ArtifactRemoteFileError.serviceUnavailable.localizedDescription
            return nil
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
                // denied / missing：权限已失效或电脑端文件已消失，旧临时副本、预览与分享状态全部作废。
                discardDownloadedCopy()
            } else if downloadedURL != nil, let previous, previous.isAvailable,
                      Self.versionChanged(previous, info) {
                // 只用协议提供的 path/size/mtime 作版本指纹；变化即清旧副本，禁止预览/分享过期内容。
                discardDownloadedCopy()
                statusNotice = "电脑端文件已更新，旧临时副本已清除，请重新下载。"
            }
            return info
        } catch is CancellationError {
            return nil
        } catch {
            infoError = error.localizedDescription
            return nil
        }
    }

    @MainActor
    private func downloadAndRun(_ action: ArtifactRowAction) async {
        if let downloadedURL {
            if Self.isUsableLocalCopy(downloadedURL,
                                      expectedSize: remoteInfo?.size,
                                      version: downloadedVersion,
                                      current: remoteInfo) {
                downloadError = nil
                run(action, url: downloadedURL)
                return
            }
            discardDownloadedCopy(clearError: false)
        }
        guard remoteInfo?.isAvailable == true else {
            downloadError = ArtifactRemoteFileError.notAvailable(remoteInfo?.status ?? "unknown").localizedDescription
            return
        }
        guard let remoteDownloader else {
            downloadError = ArtifactRemoteFileError.serviceUnavailable.localizedDescription
            return
        }
        guard !downloadLoading else { return }
        downloadLoading = true
        downloadError = nil
        actionNotice = nil
        defer { downloadLoading = false }
        do {
            let url = try await remoteDownloader(entry.path)
            guard Self.isUsableLocalCopy(url, expectedSize: remoteInfo?.size, version: nil, current: nil) else {
                Self.removeTemporaryCopy(at: url)
                throw ArtifactRemoteFileError.downloadedCopyInvalid
            }
            downloadedURL = url
            downloadedVersion = remoteInfo
            run(action, url: url)
        } catch is CancellationError {
            return
        } catch {
            downloadError = error.localizedDescription
            await recheckAfterDownloadFailure(error)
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

    /// 权限/缺失类下载失败后重查状态：若已 denied/missing 立即清缓存并切到不可用态；网络类失败保留可读错误可重试。
    @MainActor
    private func recheckAfterDownloadFailure(_ error: Error) async {
        let preservedError = downloadError
        var shouldRecheck = error is AIHubFileTransferError
        if let hub = error as? AIHubDirectError {
            switch hub {
            case .http(let status, let code, _, _):
                let normalizedCode = (code ?? "").lowercased()
                if status == 403 || status == 404
                    || ["denied", "missing", "permission-denied", "not-presented", "session-not-found"].contains(normalizedCode) {
                    shouldRecheck = true
                }
            case .permissionDenied, .outsideAllowed:
                shouldRecheck = true
            default:
                break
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
}
