import Foundation

/// 远程历史图片磁盘缓存：内容寻址 attachmentId（`sha256:<64hex>`）→ Caches 下独立文件。
/// 附件 ID 内容寻址可跨会话复用；Caches 由系统清理，磁盘读写一律在后台分离任务执行。
enum RemoteAttachmentCache {
    private static let directoryName = "HarnessMobileRemoteAttachments"
    /// 磁盘缓存容量上限：64 MB。写入成功后若目录总大小超出该上限，按修改时间从旧到新清理旧文件。
    private static let maxCacheBytes: Int64 = 64 * 1024 * 1024

    static func load(_ attachmentId: String) async -> Data? {
        guard let hex = safeHex(attachmentId) else { return nil }
        return await Task.detached(priority: .utility) {
            guard let url = directory()?.appendingPathComponent(hex) else { return nil }
            guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
            return data
        }.value
    }

    static func store(_ data: Data, for attachmentId: String) async {
        guard !data.isEmpty, let hex = safeHex(attachmentId) else { return }
        await Task.detached(priority: .utility) {
            guard let dir = directory() else { return }
            let url = dir.appendingPathComponent(hex)
            // 仅在 .atomic 写入成功后才清理；写失败直接返回，不执行任何清理。
            guard (try? data.write(to: url, options: .atomic)) != nil else { return }
            enforceCapacityLimit(in: dir, keeping: url)
        }.value
    }

    /// 仅在写入成功后调用：统计目录内全部普通文件总大小，超限时按修改时间从旧到新删除旧文件。
    /// 当前文件计入 total 但永不删除；任何失败均静默（try?），不影响调用方。
    private static func enforceCapacityLimit(in dir: URL, keeping currentFile: URL) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: keys,
            options: []
        ) else { return }

        let current = currentFile.standardizedFileURL
        var total: Int64 = 0
        var candidates: [(url: URL, size: Int64, modified: Date)] = []

        for url in entries {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            // 必须用 .isRegularFileKey 过滤目录/符号链接，只统计普通文件。
            guard values.isRegularFile == true else { continue }
            let size = Int64(values.fileSize ?? 0)
            total += size
            if url.standardizedFileURL != current {
                candidates.append((url, size, values.contentModificationDate ?? Date.distantPast))
            }
        }

        // 当且仅当 total > 上限时才清理。
        guard total > maxCacheBytes else { return }

        // 按修改时间从旧到新排序；当前文件不在 candidates 中，永不会被删除。
        candidates.sort { $0.modified < $1.modified }
        for candidate in candidates {
            // total > 上限时继续删除；total <= 上限时停止。
            guard total > maxCacheBytes else { break }
            if (try? FileManager.default.removeItem(at: candidate.url)) != nil {
                total -= candidate.size
            }
        }
    }

    /// 只接受 `sha256:` + 64 位小写 hex，杜绝路径穿越与任意文件名。
    private static func safeHex(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("sha256:"), trimmed.count == 7 + 64 else { return nil }
        let hex = String(trimmed.dropFirst(7))
        for scalar in hex.unicodeScalars {
            let value = scalar.value
            if !((value >= 48 && value <= 57) || (value >= 97 && value <= 102)) { return nil }
        }
        return hex
    }

    private static func directory() -> URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent(directoryName, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        } catch {
            return nil
        }
    }
}
