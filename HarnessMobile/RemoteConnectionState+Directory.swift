import SwiftUI
import UIKit

@MainActor
extension RemoteConnectionState {

    // MARK: - 目录浏览 / 新建目录 / 新建工作区

    /// 目录读取/建目录共用客户端检查：仅在线且 client 就绪时可用；不置 needsRepair、不清列表、不改提示。
    /// 离线/凭据失效抛出明确 AIHubDirectError，由 frontend 展示真实错误。
    private func directoryClientOrThrow() throws -> AIHubDirectClient {
        if isLoading || status == .connecting {
            throw AIHubDirectError.network("正在连接电脑，请稍后再试。")
        }
        if needsRepair || status == .unpaired {
            throw AIHubDirectError.invalidCredentials
        }
        guard status == .online, let client else {
            throw AIHubDirectError.network("当前未连接电脑，请先刷新远程会话后再试。")
        }
        return client
    }

    private static func directoryFallbackName(for path: String) -> String {
        let parts = path.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        if let last = parts.last, !last.isEmpty { return String(last) }
        return path
    }

    /// 解析 `listing.entries` / `listing.crumbs`：真实目录项只有 `{name,path,hidden}`（均为目录）；
    /// 若出现显式 isDirectory=false 或 type 非目录则过滤。保留路径/名称原样（含尾部空格）。
    private static func directoryEntries(from rawEntries: [JSONObject], fallbackIsDirectory: Bool) -> [RemoteDirectoryEntry] {
        var result: [RemoteDirectoryEntry] = []
        var seen = Set<String>()
        for raw in rawEntries {
            if let isDir = raw["isDirectory"] as? Bool, !isDir { continue }
            if let type = (raw["type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !type.isEmpty, type != "directory", type != "dir" {
                continue
            }
            guard let path = raw["path"] as? String,
                  !path.isEmpty,
                  !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            guard seen.insert(path).inserted else { continue }
            let rawName = (raw["name"] as? String) ?? ""
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? Self.directoryFallbackName(for: path)
                : rawName
            let hidden = (raw["hidden"] as? Bool) ?? false
            result.append(RemoteDirectoryEntry(id: path,
                                               name: name,
                                               path: path,
                                               isDirectory: fallbackIsDirectory,
                                               isHidden: hidden))
        }
        return result
    }

    /// GET `/directory/roots`（files.read）：只读目录根；错误原样抛出，不置 needsRepair/不清列表。
    func fetchDirectoryRoots(profile: ConnectionProfile) async throws -> [RemoteDirectoryRoot] {
        let client = try directoryClientOrThrow()
        let reply = try await client.directoryRoots()
        guard let rawRoots = reply["roots"] as? [JSONObject] else {
            throw AIHubDirectError.invalidResponse
        }
        var roots: [RemoteDirectoryRoot] = []
        var seen = Set<String>()
        for raw in rawRoots {
            guard let path = raw["path"] as? String,
                  !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seen.insert(path).inserted else { continue }
            let rawName = (raw["name"] as? String) ?? ""
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? Self.directoryFallbackName(for: path)
                : rawName
            roots.append(RemoteDirectoryRoot(id: path, name: name, path: path))
        }
        return roots
    }

    /// GET `/directory/list?path=…`（files.read）：返回一层目录（仅目录项；保留 hidden 标记）。
    /// 错误原样抛出，不置 needsRepair/不清列表。
    func fetchDirectoryListing(path: String?, profile: ConnectionProfile) async throws -> RemoteDirectoryListing {
        let client = try directoryClientOrThrow()
        let reply = try await client.listDirectory(path: path)
        guard let listing = reply["listing"] as? JSONObject,
              let rawPath = listing["path"] as? String,
              !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIHubDirectError.invalidResponse
        }
        guard let rawEntries = listing["entries"] as? [JSONObject] else {
            throw AIHubDirectError.invalidResponse
        }
        let rawHome = (listing["home"] as? String) ?? ""
        let home = rawHome.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : rawHome
        let rawCrumbs = (listing["crumbs"] as? [JSONObject]) ?? []
        let entries = Self.directoryEntries(from: rawEntries, fallbackIsDirectory: true)
        let crumbs = Self.directoryEntries(from: rawCrumbs, fallbackIsDirectory: true)
        let truncated = (listing["truncated"] as? Bool) ?? false
        return RemoteDirectoryListing(path: rawPath,
                                      home: home,
                                      entries: entries,
                                      crumbs: crumbs,
                                      truncated: truncated)
    }

    /// POST `/directory/create`（files.write）：在 parentPath 下建一个子文件夹，返回新建目录的远程绝对路径。
    /// 失败原样抛 AIHubDirectError（401/403 permission-denied / directory-picker/exists 等由 UI 展示）。
    func createRemoteDirectory(parentPath: String, name: String, profile: ConnectionProfile) async throws -> String {
        let client = try directoryClientOrThrow()
        let reply = try await client.createDirectory(path: parentPath, name: name)
        guard let createdPath = reply["path"] as? String,
              !createdPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIHubDirectError.invalidResponse
        }
        return createdPath
    }

    /// 把远程目录采纳为新工作区（files.write）：POST workspace/create，可选随后 renameWorkspace。
    /// 返回最新 workspaceItems 中的项（fresh 刷新失败则返回本地构造项，不丢已创建事实）。
    /// rename 失败策略：工作区**已创建**，不谎报改名成功；返回已创建工作区并保留成功提示 + 追加明确改名失败错误。
    @discardableResult
    func createWorkspace(path: String, title: String?, profile: ConnectionProfile) async -> RemoteWorkspaceItem? {
        let key = RemoteWriteKey.newWorkspace
        guard prepareWrite(key: key) else { return nil }
        defer { endWrite(key) }
        guard let client = writeClientOrReportUnavailable() else { return nil }
        let generation = sessionGeneration
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        do {
            let reply = try await client.createWorkspace(path: path)
            guard sessionGeneration == generation, !Task.isCancelled else { return nil }
            guard let workspaceObject = reply["workspace"] as? JSONObject,
                  let createdItem = RemoteWorkspaceItem.item(from: workspaceObject, fallbackPath: path) else {
                archivedActionSuccess = nil
                archivedActionError = "电脑端已返回创建工作区结果，但缺少工作区信息。请刷新工作区列表确认是否已创建，再决定是否重试。"
                return nil
            }
            var localItem = createdItem
            var renameFailureSummary: String?
            if !trimmedTitle.isEmpty, trimmedTitle != createdItem.title {
                do {
                    let renameReply = try await client.renameWorkspace(workspaceId: createdItem.id,
                                                                       title: trimmedTitle)
                    guard sessionGeneration == generation, !Task.isCancelled else { return createdItem }
                    let replyTitle = ((renameReply["workspace"] as? JSONObject)?["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolvedTitle: String
                    if let replyTitle, !replyTitle.isEmpty {
                        resolvedTitle = replyTitle
                    } else {
                        resolvedTitle = trimmedTitle
                    }
                    localItem = createdItem.with(title: resolvedTitle)
                } catch {
                    guard sessionGeneration == generation, !Task.isCancelled else { return createdItem }
                    renameFailureSummary = Self.writeFailureSummary(error)
                    if let hub = error as? AIHubDirectError, hub.requiresRepair {
                        applyUnrepairableCredentialFailure(hub)
                    }
                }
            }
            let successText = (trimmedTitle.isEmpty || renameFailureSummary != nil)
                ? "已创建工作区「\(createdItem.title)」。"
                : "已创建工作区「\(localItem.title)」。"
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: successText)
            guard sessionGeneration == generation, !Task.isCancelled else { return localItem }
            if let renameFailureSummary {
                let renameNotice = "工作区已创建（当前名称「\(createdItem.title)」），但重命名失败：\(renameFailureSummary)"
                if let existing = archivedActionError, !existing.isEmpty {
                    archivedActionError = "\(renameNotice) \(existing)"
                } else {
                    archivedActionError = renameNotice
                }
            }
            if let latest = workspaceItems.first(where: { $0.id == createdItem.id }) {
                return latest
            }
            return localItem
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return nil }
            handleWriteFailure(error)
            return nil
        }
    }

}
