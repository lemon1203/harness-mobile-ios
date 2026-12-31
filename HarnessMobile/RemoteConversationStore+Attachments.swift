import Foundation
import SwiftUI

@MainActor
extension RemoteConversationStore {

    // MARK: - 远程历史图片真实加载（磁盘缓存优先，失败/取消可恢复）

    internal func startMissingRemoteAttachmentLoads(for items: [RemoteHistoryItem]) {
        for item in items {
            for image in item.images + item.unavailableImages {
                guard !image.unavailable else { continue }
                let attachmentID = image.attachmentId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !attachmentID.isEmpty,
                      remoteAttachmentCache[attachmentID] == nil,
                      !remoteAttachmentLoading.contains(attachmentID),
                      !remoteAttachmentFailed.contains(attachmentID) else { continue }
                remoteAttachmentLoading.insert(attachmentID)
                let sid = sessionID
                let epoch = attachmentRequestEpoch
                let task = Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        if let cached = await RemoteAttachmentCache.load(attachmentID) {
                            self.finishRemoteAttachmentLoad(attachmentID, sid: sid, epoch: epoch,
                                                            data: cached, cancelled: Task.isCancelled)
                            return
                        }
                        let client = try makeClient()
                        let fetched = try await client.fetchSessionAttachment(sessionId: sid,
                                                                              attachmentId: attachmentID)
                        if !Task.isCancelled {
                            await RemoteAttachmentCache.store(fetched.data, for: attachmentID)
                        }
                        self.finishRemoteAttachmentLoad(attachmentID, sid: sid, epoch: epoch,
                                                        data: fetched.data, cancelled: Task.isCancelled)
                    } catch is CancellationError {
                        self.finishRemoteAttachmentLoad(attachmentID, sid: sid, epoch: epoch,
                                                        data: nil, cancelled: Task.isCancelled)
                    } catch {
                        self.finishRemoteAttachmentLoad(attachmentID, sid: sid, epoch: epoch,
                                                        data: nil, cancelled: Task.isCancelled)
                    }
                }
                remoteAttachmentTasks[attachmentID] = task
            }
        }
    }

    private func finishRemoteAttachmentLoad(_ attachmentID: String,
                                            sid: String,
                                            epoch: UUID,
                                            data: Data?,
                                            cancelled: Bool) {
        guard sessionID == sid, attachmentRequestEpoch == epoch,
              remoteAttachmentTasks[attachmentID] != nil else { return }
        remoteAttachmentTasks.removeValue(forKey: attachmentID)
        remoteAttachmentLoading.remove(attachmentID)
        if !cancelled {
            if let data, !data.isEmpty {
                remoteAttachmentCache[attachmentID] = data
                remoteAttachmentFailed.remove(attachmentID)
            } else {
                remoteAttachmentFailed.insert(attachmentID)
            }
        }
        if !cancelled {
            remapHistoryItems(withAttachmentID: attachmentID)
        }
        attachmentRevision &+= 1
    }

    /// 历史图片 → ChatImageAttachment：user 用 item.images（含工具结果图），assistant 只用正文 image 块
    /// （工具结果图不作为助手消息图片显示，官方只在助手正文渲染 content image 块）。
    internal func historyImages(for item: RemoteHistoryItem) -> [ChatImageAttachment] {
        let descriptors = item.role == "assistant"
            ? item.blockImages + item.unavailableImages
            : item.images + item.unavailableImages
        return descriptors.enumerated().map { index, image in
            let attachmentID = image.attachmentId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let imageType = (image.mediaType ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let mediaType = imageType.isEmpty ? "image/jpeg" : imageType
            if !attachmentID.isEmpty {
                let failed = image.unavailable || remoteAttachmentFailed.contains(attachmentID)
                return ChatImageAttachment(id: "\(item.id)-img-\(index)-\(attachmentID)",
                                           attachmentId: attachmentID,
                                           mediaType: mediaType,
                                           name: image.name,
                                           width: image.width,
                                           height: image.height,
                                           bytes: image.bytes,
                                           data: failed ? nil : remoteAttachmentCache[attachmentID],
                                           failed: failed)
            }
            let hasInline = !(image.inlineData?.isEmpty ?? true)
            let failed = image.unavailable || !hasInline
            return ChatImageAttachment(id: "\(item.id)-img-\(index)-inline",
                                       attachmentId: nil,
                                       mediaType: mediaType,
                                       name: image.name,
                                       width: image.width,
                                       height: image.height,
                                       bytes: image.bytes,
                                       data: failed ? nil : image.inlineData,
                                       failed: failed)
        }
    }


    // MARK: - 远程文件卡：状态查询与下载到 App 临时目录

    /// POST `/session/artifacts`：只查询单条状态/大小/mtime；denied/missing 是正常可见状态，不是本机文件。
    func fetchRemoteArtifactInfo(path: String) async throws -> AIHubRemoteArtifactInfo {
        let remotePath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !remotePath.isEmpty else {
            throw AIHubDirectError.invalidRequest("缺少远程文件路径。")
        }
        let sid = sessionID
        let client = try makeClient()
        let infos = try await client.remoteArtifactInfos(sessionId: sid, paths: [remotePath])
        guard sessionID == sid else { throw ArtifactRemoteFileError.serviceUnavailable }
        guard let info = infos.first(where: { $0.path == remotePath }) ?? infos.first else {
            throw ArtifactRemoteFileError.invalidResponse
        }
        return info
    }

    /// 下载 `/session/file` 到 App 临时目录；本地文件名只由随机 UUID + 受限扩展名组成，
    /// 远程路径仅传给 E2EE 下载 API，不参与拼接本地路径。返回的临时 URL 才可用于 QuickLook/分享。
    func downloadRemoteArtifact(path: String) async throws -> URL {
        let remotePath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !remotePath.isEmpty else {
            throw AIHubDirectError.invalidRequest("缺少远程文件路径。")
        }
        let sid = sessionID
        let client = try makeClient()
        let fm = FileManager.default
        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("HarnessRemoteArtifacts", isDirectory: true)
        let directory = base.appendingPathComponent(Self.artifactDirectoryToken(sid), isDirectory: true)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
        } catch {
            throw AIHubFileTransferError.localFile(error.localizedDescription)
        }
        let ext = Self.artifactFileExtension(remotePath)
        let filename = "remote-\(UUID().uuidString.lowercased())" + (ext.isEmpty ? "" : ".\(ext)")
        let destination = directory.appendingPathComponent(filename, isDirectory: false)
        do {
            _ = try await client.downloadRemoteFile(sessionId: sid, path: remotePath, to: destination)
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }
        guard sessionID == sid else {
            try? fm.removeItem(at: destination)
            throw AIHubDirectError.invalidRequest("会话已切换，已丢弃远程文件副本。")
        }
        return destination
    }

    private static func artifactDirectoryToken(_ sid: String) -> String {
        var hash: UInt64 = 5381
        for scalar in sid.unicodeScalars {
            hash = ((hash << 5) &+ hash) ^ UInt64(scalar.value)
        }
        return String(hash, radix: 16)
    }

    private static func artifactFileExtension(_ remotePath: String) -> String {
        let raw = (remotePath as NSString).pathExtension.lowercased()
        let chars = raw.unicodeScalars.filter { scalar in
            (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 97 && scalar.value <= 122)
        }.map { String(describing: $0) }.joined()
        return String(chars.prefix(12))
    }

    /// 纯定位（不解析 UUID、不写任何缓存）：在已发布/暂存历史中找目标轮的首选可见行。

}
