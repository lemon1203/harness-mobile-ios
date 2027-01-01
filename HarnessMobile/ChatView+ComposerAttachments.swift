import SwiftUI
import UIKit
import PhotosUI
import Combine

extension ChatView {

    internal var attachmentTray: some View {
        ZStack(alignment: .topLeading) {
            ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(pendingImages) { item in
                    ZStack(alignment: .topTrailing) {
                        Button {
                            HMHaptics.tap()
                            imagePreview.present(data: item.data, name: item.name)
                        } label: {
                            Group {
                                if let image = HMAttachmentThumbnail.image(for: item.data) {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                } else {
                                    Rectangle()
                                        .fill(HMColor.surfaceMuted)
                                        .overlay(
                                            Image(systemName: "photo")
                                                .font(.system(size: 18, weight: .medium))
                                                .foregroundStyle(HMColor.textTertiary)
                                        )
                                }
                            }
                            .frame(width: 68, height: 68)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
                            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(HMScaleButtonStyle())
                        .accessibilityLabel("预览待发送图片 \(item.name)")

                        Button {
                            HMHaptics.tap()
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                                store.removeDraftImage(id: item.id, for: draftKey)
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .heavy))
                                .foregroundStyle(Color.white)
                                .frame(width: 24, height: 24)
                                .background(Color.black.opacity(0.82), in: Circle())
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.7))
                                .contentShape(Circle())
                        }
                        .buttonStyle(HMScaleButtonStyle())
                        .offset(x: 7, y: -7)
                        .accessibilityLabel("移除图片 \(item.name)")
                    }
                    .padding(.top, 7)
                    .padding(.trailing, 7)
                }
            }
            .padding(.horizontal, 4)
            }
            if pendingImages.count > 1 {
                Text("\(pendingImages.count) 张")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .padding(.horizontal, 7)
                    .frame(height: 18)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.7))
                    .padding(.leading, 4)
                    .allowsHitTesting(false)
            }
        }
        .frame(height: 80)
    }

    /// 聊天输入区左上角的新截屏提示：点击导入草稿，X 忽略；未点击不读取原图、不上传。
    internal func recentScreenshotChip(_ candidate: RecentScreenshotCandidate) -> some View {
        return HStack(spacing: 8) {
            Button {
                HMHaptics.tap()
                addRecentScreenshot()
            } label: {
                HStack(spacing: 8) {
                    Group {
                        if let thumbnail = candidate.thumbnail {
                            Image(uiImage: thumbnail)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Rectangle()
                                .fill(HMColor.surfaceMuted)
                                .overlay(
                                    Image(systemName: "photo")
                                        .font(.system(size: 14))
                                        .foregroundStyle(HMColor.textTertiary)
                                )
                        }
                    }
                    .frame(width: 38, height: 38)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("新截屏")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Text("点按添加到草稿")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(HMColor.accent.opacity(0.35), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("添加最新截屏到草稿")

            Button {
                HMHaptics.tap()
                screenshotCoordinator.ignore()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(HMColor.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(HMColor.fillSoft, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("忽略最新截屏")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    internal var fileTray: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(pendingFiles) { file in
                    HStack(spacing: 6) {
                        Image(systemName: "doc.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(HMColor.accent)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(file.name)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(HMColor.textPrimary)
                                .lineLimit(1)
                            Text(hmFileSizeText(file.byteCount))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(HMColor.textTertiary)
                        }
                        .frame(maxWidth: 160, alignment: .leading)
                        Button {
                            HMHaptics.tap()
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                                store.removeDraftFile(id: file.id, for: draftKey)
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .heavy))
                                .foregroundStyle(HMColor.textSecondary)
                                .frame(width: 20, height: 20)
                                .background(HMColor.fillSoft, in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(HMScaleButtonStyle())
                        .accessibilityLabel("移除文件 \(file.name)")
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(HMColor.fillSoft.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 44)
    }

    @MainActor
    internal func loadPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        let key = draftKey
        imageError = nil
        let capacity = max(0, maxDraftImages - store.draftImages(for: key).count)
        guard capacity > 0 else {
            imageError = "每条消息最多附带 \(maxDraftImages) 张图片，请先移除部分图片"
            photoItems = []
            return
        }
        var loaded: [PendingImageAttachment] = []
        for item in items.prefix(capacity) {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let jpeg = ImageAttachmentPreparer.jpeg(from: data, quality: settings.imageSendQuality) else { continue }
            loaded.append(PendingImageAttachment(data: jpeg, mediaType: "image/jpeg", name: "photo-\(store.draftImages(for: key).count + loaded.count + 1).jpg"))
        }
        if items.count > capacity {
            imageError = "每条消息最多附带 \(maxDraftImages) 张图片，已按选择顺序添加前 \(capacity) 张"
        }
        if loaded.isEmpty {
            if imageError == nil { imageError = "无法读取所选图片" }
        } else {
            HMHaptics.select()
        }
        store.appendDraftImages(loaded, for: key)
        photoItems = []
    }

    internal func handleCameraImage(_ data: Data) {
        let key = draftKey
        guard store.draftImages(for: key).count < maxDraftImages else {
            imageError = "每条消息最多附带 \(maxDraftImages) 张图片，请先移除部分图片"
            return
        }
        guard let jpeg = ImageAttachmentPreparer.jpeg(from: data, quality: settings.imageSendQuality) else {
            imageError = "无法处理拍摄的照片"
            return
        }
        let name = "camera-\(store.draftImages(for: key).count + 1).jpg"
        store.appendDraftImages(
            [PendingImageAttachment(data: jpeg, mediaType: "image/jpeg", name: name)],
            for: key
        )
        imageError = nil
        HMHaptics.select()
    }

    private func addRecentScreenshot() {
        let key = draftKey
        guard store.draftImages(for: key).count < maxDraftImages else {
            imageError = "每条消息最多附带 \(maxDraftImages) 张图片，请先移除部分图片"
            screenshotCoordinator.ignore()
            return
        }
        screenshotCoordinator.importCandidate { data in
            guard let data else { return }
            guard let jpeg = ImageAttachmentPreparer.jpeg(from: data, quality: settings.imageSendQuality) else {
                imageError = "无法读取最新截屏"
                return
            }
            let name = "screenshot-\(store.draftImages(for: key).count + 1).jpg"
            store.appendDraftImages(
                [PendingImageAttachment(data: jpeg, mediaType: "image/jpeg", name: name)],
                for: key
            )
            imageError = nil
            HMHaptics.select()
        }
    }

    /// 当前会话用 read/文件工具时的工作区根目录：优先会话 cwd，回退默认工作区。
    private func currentWorkspaceRoot() -> URL {
        let fm = FileManager.default
        let fallback = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("harness-mobile/workspace", isDirectory: true)
        guard let sid = store.currentSessionID,
              let cwd = store.sessions.first(where: { $0.id == sid })?.cwd else { return fallback }
        let normalized = ConversationStore.normalizedSessionPath(cwd)
        guard !normalized.isEmpty else { return fallback }
        return URL(fileURLWithPath: normalized, isDirectory: true).resolvingSymlinksInPath()
    }

    /// 把 UIDocumentPicker 返回的副本异步复制到当前工作区 `uploads/`，在草稿中保留相对路径与大小；
    /// 复制成功才加入草稿，失败在 composer 显示清晰中文原因，不乐观添加；大文件不阻塞主线程。
    internal func importFiles(from urls: [URL]) {
        guard !urls.isEmpty else { return }
        if !store.capabilities.supportsLocalFileUpload {
            importRemoteFiles(from: urls)
            return
        }
        let key = draftKey
        imageError = nil
        let uploadsDir = currentWorkspaceRoot().appendingPathComponent("uploads", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: uploadsDir, withIntermediateDirectories: true)
        } catch {
            imageError = "无法创建工作区 uploads 目录：\(error.localizedDescription)"
            return
        }
        // 主线程先完成路径安全净化与冲突序号规划；后台闭包只做纯文件复制，不触碰 self 的实例方法。
        var plan: [(source: URL, dest: URL, originalName: String)] = []
        var reserved: Set<String> = []
        for url in urls {
            let originalName = url.lastPathComponent.isEmpty ? "file" : url.lastPathComponent
            let dest = hmUniqueFileURL(for: hmSanitizedFileName(originalName), in: uploadsDir, reserved: reserved)
            reserved.insert(dest.path)
            plan.append((url, dest, originalName))
        }
        let store = self.store
        DispatchQueue.global(qos: .userInitiated).async {
            var imported: [PendingFileAttachment] = []
            var failures: [(name: String, reason: String)] = []
            for item in plan {
                let accessed = item.source.startAccessingSecurityScopedResource()
                defer {
                    if accessed { item.source.stopAccessingSecurityScopedResource() }
                }
                do {
                    try FileManager.default.copyItem(at: item.source, to: item.dest)
                    let size = (try? item.dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    let name = item.dest.lastPathComponent
                    imported.append(PendingFileAttachment(
                        relativePath: "uploads/\(name)",
                        name: name,
                        byteCount: Int64(size)
                    ))
                } catch {
                    failures.append((item.originalName, error.localizedDescription))
                }
            }
            DispatchQueue.main.async {
                if !imported.isEmpty {
                    store.appendDraftFiles(imported, for: key)
                    HMHaptics.select()
                }
                if !failures.isEmpty {
                    let shown = failures.prefix(2).map { "\($0.name)（\($0.reason)）" }.joined(separator: "、")
                    imageError = "以下文件复制失败：\(shown)\(failures.count > 2 ? "等 \(failures.count) 个" : "")"
                }
            }
        }
    }

    /// 远程附件：只把系统选择器给的临时文件复制到 App 自己的暂存目录；发送时再由远程 store
    /// 分片上传到电脑端本会话收件箱，不在手机上伪造工作区路径。
    private func importRemoteFiles(from urls: [URL]) {
        guard !urls.isEmpty else { return }
        let key = draftKey
        imageError = nil
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            imageError = "无法创建附件暂存目录。"
            return
        }
        let outbox = caches.appendingPathComponent("HarnessMobileRemoteOutbox", isDirectory: true)
        do {
            try fm.createDirectory(at: outbox, withIntermediateDirectories: true)
        } catch {
            imageError = "无法创建附件暂存目录：\(error.localizedDescription)"
            return
        }
        var plan: [(source: URL, dest: URL, originalName: String)] = []
        var reserved: Set<String> = []
        for url in urls {
            let originalName = url.lastPathComponent.isEmpty ? "file" : url.lastPathComponent
            let dest = hmUniqueFileURL(for: hmSanitizedFileName(originalName), in: outbox, reserved: reserved)
            reserved.insert(dest.path)
            plan.append((url, dest, originalName))
        }
        let store = self.store
        DispatchQueue.global(qos: .userInitiated).async {
            var imported: [PendingFileAttachment] = []
            var failures: [(name: String, reason: String)] = []
            for item in plan {
                let accessed = item.source.startAccessingSecurityScopedResource()
                defer {
                    if accessed { item.source.stopAccessingSecurityScopedResource() }
                }
                do {
                    try FileManager.default.copyItem(at: item.source, to: item.dest)
                    let size = (try? item.dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    let name = item.dest.lastPathComponent
                    imported.append(PendingFileAttachment(
                        relativePath: "",
                        name: name,
                        byteCount: Int64(size),
                        localFileURL: item.dest
                    ))
                } catch {
                    failures.append((item.originalName, error.localizedDescription))
                }
            }
            DispatchQueue.main.async {
                if !imported.isEmpty {
                    store.appendDraftFiles(imported, for: key)
                    HMHaptics.select()
                }
                if !failures.isEmpty {
                    let shown = failures.prefix(2).map { "\($0.name)（\($0.reason)）" }.joined(separator: "、")
                    imageError = "以下文件处理失败：\(shown)\(failures.count > 2 ? "等 \(failures.count) 个" : "")"
                }
            }
        }
    }

    private func hmSanitizedFileName(_ raw: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "._-")
        var cleaned = raw.components(separatedBy: allowed.inverted).joined(separator: "_")
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "._"))
        if cleaned.isEmpty { cleaned = "file" }
        if cleaned.count > 80 { cleaned = String(cleaned.prefix(80)) }
        return cleaned
    }

    private func hmUniqueFileURL(for name: String, in directory: URL, reserved: Set<String> = []) -> URL {
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        let candidate = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: candidate.path) || reserved.contains(candidate.path) else { return candidate }
        for index in 1...999 {
            let suffix = ext.isEmpty ? "-\(index)" : "-\(index).\(ext)"
            let next = directory.appendingPathComponent(stem + suffix)
            if !FileManager.default.fileExists(atPath: next.path), !reserved.contains(next.path) { return next }
        }
        return directory.appendingPathComponent("\(UUID().uuidString)\(ext.isEmpty ? "" : "." + ext)")
    }

    private func hmFileSizeText(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024.0) }
        return String(format: "%.1f MB", Double(bytes) / (1024.0 * 1024.0))
    }

    /// 在用户正文后附带已复制到工作区的文件相对路径，便于 Agent 用 read / 文件工具读取；仅文件无文本也可发送。
    internal func composedPromptText(base: String, files: [PendingFileAttachment]) -> String {
        guard !files.isEmpty else { return base }
        let header = "已上传文件（相对工作区路径，可用 read / 文件工具读取）："
        let lines = files.map { "- \($0.relativePath)（\($0.name)，\(hmFileSizeText($0.byteCount))）" }
        let note = header + "\n" + lines.joined(separator: "\n")
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? note : trimmed + "\n\n" + note
    }
}
