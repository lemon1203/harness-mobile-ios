import SwiftUI
import UIKit
import PhotosUI
import Combine

/// 选择前即预占租约，run 一次性从待回调转为处理中。切页只撤销待回调的票据，
/// 清稿、删除、迁移或用户取消则同步撤销两阶段。旧任务不能提交，也不能解开同 key 的新锁。
@MainActor
@Observable
final class HMComposerImports {
    static let shared = HMComposerImports()
    @MainActor
    final class Lease {
        let key: String
        let requestID: UUID
        fileprivate var task: Task<Void, Never>?
        fileprivate init(key: String, requestID: UUID) {
            self.key = key
            self.requestID = requestID
        }
    }

    /// 只有呈现请求持有票据；系统直接拆除 picker 且不回调时也不遗留选择锁。
    final class Ticket {
        let lease: Lease
        fileprivate init(_ lease: Lease) { self.lease = lease }
        deinit {
            let reserved = lease
            Task { @MainActor in HMComposerImports.shared.releasePending(reserved) }
        }
    }

    private var reservations: [String: Lease] = [:]

    func current(for key: String) -> Lease? { reservations[key] }
    func owns(_ lease: Lease) -> Bool { reservations[lease.key] === lease }
    func isPending(_ lease: Lease) -> Bool { owns(lease) && lease.task == nil }

    func reserve(for key: String, requestID: UUID) -> Ticket? {
        guard reservations[key] == nil else { return nil }
        let lease = Lease(key: key, requestID: requestID)
        reservations[key] = lease
        return Ticket(lease)
    }

    func releasePending(_ lease: Lease) {
        if isPending(lease) { reservations[lease.key] = nil }
    }

    func cancelPending(for key: String) {
        if let lease = reservations[key] { releasePending(lease) }
    }

    func run(_ lease: Lease, operation: @escaping @MainActor () async -> Void) {
        guard isPending(lease) else { return }
        lease.task = Task { @MainActor in
            defer {
                lease.task = nil
                if self.owns(lease) { self.reservations[lease.key] = nil }
            }
            guard self.owns(lease), !Task.isCancelled else { return }
            await operation()
        }
    }

    func cancel(for key: String) {
        // 先摘除预占；即便选择器尚未交付、没有 task，此后也无法转入 run。
        reservations.removeValue(forKey: key)?.task?.cancel()
    }

    func cancelProfile(prefix: String) {
        // 导入可能是空草稿的首次操作，不能只遍历已落入 drafts 的 key。
        for key in reservations.keys.filter({ $0.hasPrefix(prefix) }) { cancel(for: key) }
    }
}

extension ConversationStoreProtocol {
    var composerIsPreparingAttachments: Bool {
        HMComposerImports.shared.current(for: currentDraftKey) != nil
    }

    var composerCanAddAttachments: Bool {
        composerAllowsAttachments && !composerIsPreparingAttachments
    }

    /// 回调已持有自己的预占；只复核能力和会话，不让自己的单飞锁拒绝自己。
    var composerAllowsAttachments: Bool {
        capabilities.canSend && (capabilities.supportsComposerAttachments || capabilities.supportsFileAttachments)
            && (currentSessionID != nil || canSendWithoutSessionID)
            && isReady && (!isSending || capabilities.supportsBusySend)
            && !busySendInFlight
    }

    var composerCanRemoveAttachments: Bool {
        // 首次发送与忙发可能仍在读暂存文件。允许编辑新草稿，但不能删除正在上传的源文件。
        capabilities.canSend && !busySendInFlight && (!isSending || capabilities.supportsBusySend)
    }
}

/// 串行处理整图，避免多张相册原图同时解码；托盘缩略图也在后台按不可变附件 id 取缓存。
private actor HMComposerImageWorker {
    static let shared = HMComposerImageWorker()

    func jpeg(from data: Data, quality: ImageSendQuality) -> Data? {
        guard !Task.isCancelled else { return nil }
        return ImageAttachmentPreparer.jpeg(from: data, quality: quality)
    }

    func thumbnail(for item: PendingImageAttachment) -> UIImage? {
        guard !Task.isCancelled else { return nil }
        return HMAttachmentThumbnail.image(for: item.data, cacheKey: "draft:\(item.id.uuidString)")
    }
}

private struct HMComposerThumbnail: View {
    let item: PendingImageAttachment
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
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
        .task(id: item.id) {
            guard image == nil else { return }
            let thumbnail = await HMComposerImageWorker.shared.thumbnail(for: item)
            guard !Task.isCancelled else { return }
            image = thumbnail
        }
    }
}

/// 两个托盘只接收当前草稿的附件快照，不订阅逐字变化的 store。操作发生时再核实归属与上传状态。
struct HMComposerImageTray<Store: ConversationStoreProtocol>: View {
    let store: Store
    let key: String
    let images: [PendingImageAttachment]
    let imagePreview: ChatImagePreviewCoordinator
    let removable: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(images) { item in
                        imageItem(item)
                    }
                }
                .padding(.horizontal, 4)
            }
            if images.count > 1 {
                Text("\(images.count) 张")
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

    private func imageItem(_ item: PendingImageAttachment) -> some View {
        return ZStack(alignment: .topTrailing) {
            Button {
                guard key == store.currentDraftKey else { return }
                HMHaptics.tap()
                imagePreview.present(data: item.data, name: item.name)
            } label: {
                HMComposerThumbnail(item: item)
                    .frame(width: 68, height: 68)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("预览待发送图片 \(item.name)")
            .accessibilitySortPriority(1)

            Button {
                guard key == store.currentDraftKey, store.composerCanRemoveAttachments else { return }
                HMHaptics.tap()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                    store.removeDraftImage(id: item.id, for: key)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(Color.white)
                    .frame(width: 24, height: 24)
                    .background(Color.black.opacity(0.82), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.7))
                    .frame(width: 44, height: 44, alignment: .top)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .disabled(!removable)
            // 24pt 视觉圆钮中心不变，热区向下及两侧扩展，不遮住预览中心。
            .offset(x: 17, y: -7)
            .accessibilityLabel("移除图片 \(item.name)")
        }
        .accessibilityElement(children: .contain)
        .padding(.top, 7)
        .padding(.trailing, 7)
    }
}

extension ChatView {
    /// 聊天输入区左上角的新截屏提示：点击导入草稿，X 忽略；未点击不读取原图、不上传。
    @ViewBuilder
    internal func recentScreenshotChip(_ candidate: RecentScreenshotCandidate, key: String, atLimit: Bool) -> some View {
        let enabled = store.composerCanAddAttachments && !atLimit
        HStack(spacing: 8) {
            Button {
                guard draftKey == key, screenshotCoordinator.candidate?.id == candidate.id else { return }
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
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.5)
            .accessibilityLabel("添加最新截屏到草稿")
            .accessibilityValue(atLimit ? "每条消息最多附带 \(maxDraftImages) 张图片，请先移除部分图片" : "")

            Button {
                guard draftKey == key, screenshotCoordinator.candidate?.id == candidate.id else { return }
                HMHaptics.tap()
                screenshotCoordinator.ignore()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(HMColor.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(HMColor.fillSoft, in: Circle())
                    .frame(width: 44, height: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .padding(.trailing, -20)
            .disabled(store.composerIsPreparingAttachments)
            .accessibilityLabel("忽略最新截屏")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension PendingFileAttachment {
    var composerSizeText: String {
        if byteCount < 1024 { return "\(byteCount) B" }
        if byteCount < 1024 * 1024 { return String(format: "%.1f KB", Double(byteCount) / 1024.0) }
        return String(format: "%.1f MB", Double(byteCount) / (1024.0 * 1024.0))
    }
}

struct HMComposerFileTray<Store: ConversationStoreProtocol>: View {
    let store: Store
    let key: String
    let files: [PendingFileAttachment]
    let removable: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(files) { file in
                    HStack(spacing: 6) {
                        Image(systemName: "doc.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(HMColor.accent)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(file.name)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(HMColor.textPrimary)
                                .lineLimit(1)
                            Text(file.composerSizeText)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(HMColor.textTertiary)
                        }
                        .frame(maxWidth: 160, alignment: .leading)
                        .accessibilityElement(children: .combine)
                        Button {
                            guard key == store.currentDraftKey, store.composerCanRemoveAttachments else { return }
                            HMHaptics.tap()
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                                store.removeDraftFile(id: file.id, for: key)
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .heavy))
                                .foregroundStyle(HMColor.textSecondary)
                                .frame(width: 20, height: 20)
                                .background(HMColor.fillSoft, in: Circle())
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(HMScaleButtonStyle())
                        .padding(-12)
                        .disabled(!removable)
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
}

extension ChatView {
    @MainActor
    internal func loadPhotos(_ items: [PhotosPickerItem], lease: HMComposerImports.Lease) {
        // Picker 的 Binding 会为每次回写排一个 Task。只消费仍有效的那批，提前归零，
        // 不在异步结束时清掉用户后来选中的一批。取消（空选择）不改草稿、不报错。
        guard !items.isEmpty, items == photoItems, beginImageImport(lease) else { return }
        photoItems = []
        let quality = settings.imageSendQuality
        HMComposerImports.shared.run(lease) {
            await preparePhotos(items, quality: quality, lease: lease)
        }
    }

    private func preparePhotos(_ items: [PhotosPickerItem], quality: ImageSendQuality, lease: HMComposerImports.Lease) async {
        let capacity = max(0, maxDraftImages - store.draftImages(for: lease.key).count)
        var identifiers: Set<String> = []
        let selection = items.filter { item in
            guard let id = item.itemIdentifier else { return true }
            return identifiers.insert(id).inserted
        }
        var loaded: [Data] = []
        let requested = min(capacity, selection.count)
        for item in selection.prefix(capacity) {
            guard !Task.isCancelled else { return }
            do {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let jpeg = await HMComposerImageWorker.shared.jpeg(from: data, quality: quality) else { continue }
                loaded.append(jpeg)
            } catch is CancellationError {
                if HMComposerImports.shared.owns(lease), draftKey == lease.key { imageError = "附件导入已取消" }
                return
            } catch {
                continue
            }
        }
        guard !Task.isCancelled else { return }
        let failed = requested - loaded.count
        let error = failed == 0 ? nil : (loaded.isEmpty ? "无法读取所选图片" : "无法读取所选图片（\(failed)/\(requested)）")
        appendPreparedImages(loaded, prefix: "photo", lease: lease, error: error, limited: selection.count > capacity)
    }

    private func beginImageImport(_ lease: HMComposerImports.Lease) -> Bool {
        guard HMComposerImports.shared.isPending(lease), draftKey == lease.key,
              store.capabilities.supportsComposerAttachments, store.composerAllowsAttachments else { return false }
        guard store.draftImages(for: lease.key).count < maxDraftImages else {
            imageError = "每条消息最多附带 \(maxDraftImages) 张图片，请先移除部分图片"
            return false
        }
        imageError = nil
        return true
    }

    /// 上传失败回滚或其他页面可能在处理期间改变原草稿。提交时再核容量和名称，
    /// 始终交给发起导入的草稿；切会话后不再向新页面写错误或震动。
    private func appendPreparedImages(_ data: [Data], prefix: String, lease: HMComposerImports.Lease,
                                      error: String?, limited: Bool = false) {
        guard HMComposerImports.shared.owns(lease), !Task.isCancelled else { return }
        let key = lease.key
        let existing = store.draftImages(for: key)
        let capacity = max(0, maxDraftImages - existing.count)
        var names = Set(existing.map(\.name))
        var index = existing.count + 1
        var loaded: [PendingImageAttachment] = []
        for jpeg in data.prefix(capacity) {
            while names.contains("\(prefix)-\(index).jpg") { index += 1 }
            let name = "\(prefix)-\(index).jpg"
            names.insert(name)
            index += 1
            loaded.append(PendingImageAttachment(data: jpeg, mediaType: "image/jpeg", name: name))
        }
        if !loaded.isEmpty { store.appendDraftImages(loaded, for: key) }
        guard draftKey == key else { return }
        if capacity == 0 {
            imageError = "每条消息最多附带 \(maxDraftImages) 张图片，请先移除部分图片"
        } else if let error {
            imageError = error
        } else if limited || loaded.count < data.count {
            imageError = "每条消息最多附带 \(maxDraftImages) 张图片，已按选择顺序添加前 \(loaded.count) 张"
        }
        if !loaded.isEmpty { HMHaptics.select() }
    }

    internal func handleCameraImage(_ data: Data?, lease: HMComposerImports.Lease) {
        guard beginImageImport(lease) else { return }
        prepareCapture(data, quality: settings.imageSendQuality, lease: lease, prefix: "camera", error: "无法处理拍摄的照片")
    }

    internal func handleScreenshotImage(_ data: Data?, quality: ImageSendQuality, lease: HMComposerImports.Lease) {
        guard beginImageImport(lease) else { return }
        prepareCapture(data, quality: quality, lease: lease, prefix: "screenshot", error: "无法读取最新截屏")
    }

    private func prepareCapture(_ data: Data?, quality: ImageSendQuality, lease: HMComposerImports.Lease,
                                prefix: String, error: String) {
        HMComposerImports.shared.run(lease) {
            guard let data, let jpeg = await HMComposerImageWorker.shared.jpeg(from: data, quality: quality) else {
                if HMComposerImports.shared.owns(lease), lease.key == draftKey { imageError = error }
                return
            }
            appendPreparedImages([jpeg], prefix: prefix, lease: lease, error: nil)
        }
    }

    /// 主线程只快照所属草稿和工作区；本机复制到 uploads，远程仅暂存，上传仍归发送 store。
    internal func importFiles(from urls: [URL], lease: HMComposerImports.Lease) {
        guard !urls.isEmpty, HMComposerImports.shared.isPending(lease), draftKey == lease.key else { return }
        guard store.capabilities.supportsFileAttachments, store.composerAllowsAttachments else {
            imageError = "当前状态暂不可添加附件，请稍后重试"
            return
        }
        let key = draftKey
        let existing = store.draftFiles(for: key)
        guard urls.count <= HMComposerFileLimits.maxCount - existing.count else {
            imageError = HMComposerFileLimits.countError
            return
        }
        imageError = nil
        let local = store.capabilities.supportsLocalFileUpload
        let cwd = local ? store.currentSessionID.flatMap { sid in store.sessions.first(where: { $0.id == sid })?.cwd } : nil
        HMComposerImports.shared.run(lease) {
            let worker = HMComposerFileWorker()
            do {
                // 元数据预检在后台完成，整批通过才发起复制。复制期间不占用其他草稿的 worker。
                let plan = try await worker.preflight(urls, existing: existing, local: local)
                try Task.checkCancellation()
                let files = try await worker.copy(plan, local: local, cwd: cwd)
                // 最后一个文件写完与 MainActor 提交之间仍可能取消、清稿或有发送失败回填。
                guard HMComposerImports.shared.owns(lease), !Task.isCancelled else { throw CancellationError() }
                try HMComposerFileLimits.validate((store.draftFiles(for: key) + files).map(\.byteCount))
                store.appendDraftFiles(files, for: key)
                if draftKey == key { HMHaptics.select() }
            } catch {
                let cleanupIssue = await worker.discard()
                guard HMComposerImports.shared.owns(lease), draftKey == key else { return }
                let reason = error is CancellationError ? "附件导入已取消" : error.localizedDescription
                imageError = reason + cleanupIssue
            }
        }
    }

    /// 在用户正文后附带已复制到工作区的文件相对路径，便于 Agent 用 read / 文件工具读取；仅文件无文本也可发送。
    internal func composedPromptText(base: String, files: [PendingFileAttachment]) -> String {
        guard !files.isEmpty else { return base }
        let header = "已上传文件（相对工作区路径，可用 read / 文件工具读取）："
        let lines = files.map { "- \($0.relativePath)（\($0.name)，\($0.composerSizeText)）" }
        let note = header + "\n" + lines.joined(separator: "\n")
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? note : trimmed + "\n\n" + note
    }
}

private struct HMComposerFileError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum HMComposerFileLimits {
    static let maxCount = 20
    static let maxMiB = 100
    static let countError = "每条消息最多附带 \(maxCount) 个文件，请减少选择或移除已有文件"

    static func validate(_ sizes: [Int64]) throws {
        if let issue = violation(sizes) { throw HMComposerFileError(issue) }
    }

    static func violation<Sizes: Collection>(_ sizes: Sizes) -> String? where Sizes.Element == Int64 {
        guard sizes.count <= maxCount else { return countError }
        var remaining = Int64(maxMiB) * 1024 * 1024
        for size in sizes {
            guard size >= 0, size <= remaining else {
                return "每条消息的文件总大小不能超过 \(maxMiB) MiB，请减少选择或移除已有文件"
            }
            remaining -= size
        }
        return nil
    }
}

/// 每批独立，不把大文件和慢 provider 放进全局串行队列。只有独占创建成功的目标才记账，
/// 未提交时整批回滚（含写入中的文件、本机 uploads 副本），不删除用户源文件或其他批次的重名文件。
private actor HMComposerFileWorker {
    struct Source {
        let url: URL
        let size: Int64
    }
    private var created: [URL] = []

    func discard() -> String {
        var failures = 0
        for url in created {
            do {
                try FileManager.default.removeItem(at: url)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                continue
            } catch {
                failures += 1
            }
        }
        created.removeAll()
        guard failures > 0 else { return "" }
        // 取消或切换草稿后不能向新页面写错误，系统日志也只记数量，不暴露路径。
        NSLog("附件导入回滚未能删除 %ld 个副本", failures)
        return "；有 \(failures) 个副本未能清理"
    }

    func preflight(_ urls: [URL], existing: [PendingFileAttachment], local: Bool) throws -> [Source] {
        var seen: Set<URL> = []
        var plan: [Source] = []
        for url in urls where seen.insert(url).inserted {
            try Task.checkCancellation()
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            } catch {
                throw HMComposerFileError("无法读取「\(url.lastPathComponent)」：\(error.localizedDescription)")
            }
            guard values.isRegularFile == true, let size = values.fileSize, size >= 0 else {
                throw HMComposerFileError("「\(url.lastPathComponent)」不是可读取大小的普通文件")
            }
            guard local || size > 0 else {
                throw HMComposerFileError("「\(url.lastPathComponent)」为空，无法上传")
            }
            plan.append(Source(url: url, size: Int64(size)))
        }
        try HMComposerFileLimits.validate(existing.map(\.byteCount) + plan.map(\.size))
        return plan
    }

    func copy(_ plan: [Source], local: Bool, cwd: String?) throws -> [PendingFileAttachment] {
        try Task.checkCancellation()
        let directory: URL
        if local {
            let normalized = ConversationStore.normalizedSessionPath(cwd ?? "")
            let root = normalized.isEmpty
                ? URL.applicationSupportDirectory.appendingPathComponent("harness-mobile/workspace", isDirectory: true)
                : URL(fileURLWithPath: normalized, isDirectory: true)
            directory = root.appendingPathComponent("uploads", isDirectory: true)
        } else {
            directory = URL.cachesDirectory.appendingPathComponent("HarnessMobileRemoteOutbox", isDirectory: true)
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            let reason = local ? "无法创建工作区 uploads 目录：" : "无法创建附件暂存目录："
            throw HMComposerFileError(reason + error.localizedDescription)
        }
        var imported: [PendingFileAttachment] = []
        for source in plan {
            try Task.checkCancellation()
            let originalName = source.url.lastPathComponent
            let accessed = source.url.startAccessingSecurityScopedResource()
            defer { if accessed { source.url.stopAccessingSecurityScopedResource() } }
            do {
                let dest = try reserveDestination(for: hmSanitizedFileName(originalName), in: directory)
                try copyContents(source, to: dest)
                try Task.checkCancellation()
                let name = dest.lastPathComponent
                imported.append(PendingFileAttachment(relativePath: local ? "uploads/\(name)" : "",
                                                      name: name, byteCount: source.size,
                                                      localFileURL: local ? nil : dest))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw HMComposerFileError("复制「\(originalName)」失败：\(error.localizedDescription)")
            }
        }
        return imported
    }

    private func copyContents(_ source: Source, to dest: URL) throws {
        let input = try FileHandle(forReadingFrom: source.url)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: dest)
        do {
            var remaining = source.size
            while true {
                try Task.checkCancellation()
                guard let chunk = try input.read(upToCount: 512 * 1024), !chunk.isEmpty else { break }
                try Task.checkCancellation()
                guard Int64(chunk.count) <= remaining else { throw HMComposerFileError("文件大小已改变，请重新选择") }
                try output.write(contentsOf: chunk)
                remaining -= Int64(chunk.count)
            }
            guard remaining == 0 else { throw HMComposerFileError("文件大小已改变，请重新选择") }
            try output.close()
        } catch {
            try? output.close()
            throw error
        }
    }

    private func hmSanitizedFileName(_ raw: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "._-")
        var cleaned = raw.components(separatedBy: allowed.inverted).joined(separator: "_")
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "._"))
        let ext = (cleaned as NSString).pathExtension
        let suffix = !ext.isEmpty && ext.utf8.count <= 32 ? "." + ext : ""
        var stem = String(cleaned.dropLast(suffix.count).prefix(80 - suffix.count))
        while stem.utf8.count > 180 { stem.removeLast() }
        return (stem.isEmpty ? "file" : stem) + suffix
    }

    private func reserveDestination(for name: String, in directory: URL) throws -> URL {
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        for index in 0...32 {
            try Task.checkCancellation()
            let base = index == 32 ? UUID().uuidString : (index == 0 ? stem : "\(stem)-\(index)")
            let dest = directory.appendingPathComponent(base + suffix)
            do {
                try Data().write(to: dest, options: .withoutOverwriting)
                created.append(dest)
                return dest
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw HMComposerFileError("无法分配不重名的文件名，请重试")
    }
}
