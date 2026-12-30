import SwiftUI
import UIKit

@MainActor
extension RemoteConnectionState {

    // MARK: - 统一远程写动作

    @discardableResult
    internal func prepareWrite(key: RemoteWriteKey) -> Bool {
        guard !pendingWriteKeys.contains(key) else { return false }
        pendingWriteKeys.insert(key)
        sessionActivePrompt = nil
        archivedActionError = nil
        archivedActionSuccess = nil
        return true
    }

    internal func endWrite(_ key: RemoteWriteKey) {
        pendingWriteKeys.remove(key)
    }

    internal func writeClientOrReportUnavailable() -> AIHubDirectClient? {
        if isLoading || status == .connecting {
            archivedActionSuccess = nil
            archivedActionError = "正在读取远程会话，请稍后再试。"
            return nil
        }
        guard status == .online, !needsRepair, let client else {
            archivedActionSuccess = nil
            archivedActionError = (needsRepair || status == .unpaired)
                ? "设备凭据已失效，请重新配对后再操作。"
                : "当前未连接电脑，无法执行该操作。请先刷新或重试连接。"
            return nil
        }
        return client
    }

    /// 写成功后的统一收尾：保留成功提示（传 nil 则不保留持久成功提示）；再以 fresh=1 串行重读。
    /// 刷新失败不反写为操作失败/回滚。
    internal func finishSuccessfulWrite(profile: ConnectionProfile,
                                       generation: UUID,
                                       successText: String?) async {
        guard sessionGeneration == generation, !Task.isCancelled else { return }
        sessionActivePrompt = nil
        archivedActionSuccess = successText
        archivedActionError = nil
        let outcome = await enqueueRefresh(profile: profile,
                                           validity: .write(generation),
                                           fresh: true,
                                           mode: .writeRefresh)
        guard sessionGeneration == generation, !Task.isCancelled else { return }
        switch outcome {
        case .success, .stale:
            break
        case .partial(let message):
            archivedActionError = "操作已在电脑端完成，但刷新远程列表不完整：\(message) 请稍后刷新查看最新状态。"
        case .needsRepair:
            archivedActionError = "操作已在电脑端完成，但重新读取列表时发现凭据已失效，请重新配对后查看最新状态。"
        case .permissionDenied(let message):
            archivedActionError = "操作已在电脑端完成，但刷新远程列表失败：\(message)"
        case .failed(let message):
            archivedActionError = "操作已在电脑端完成，但刷新远程列表失败：\(message) 当前列表可能不是最新，请稍后刷新。"
        }
    }

    internal func handleWriteFailure(_ error: Error) {
        // 任何新失败先清掉旧确认提示；archive 收到 sessionActive 时由调用方在提示文案落地后重新设置。
        sessionActivePrompt = nil
        guard let hub = error as? AIHubDirectError else {
            archivedActionError = "操作失败：\(error.localizedDescription)"
            return
        }
        if hub.requiresRepair {
            applyUnrepairableCredentialFailure(hub)
            archivedActionError = hub.localizedDescription
            return
        }
        switch hub {
        case .permissionDenied(let required, let granted, let message):
            if let granted { grantedPermissions = Set(granted) }
            archivedActionError = Self.permissionDeniedText(required: required, message: message)
        case .outsideAllowed(let message):
            archivedActionError = Self.outsideAllowedText(message)
        case .sessionActive(let message, _, let activity):
            archivedActionError = Self.sessionActiveText(message: message, activity: activity)
        case .http(let status, let code, let message, _):
            archivedActionError = Self.friendlyHTTPError(status: status, code: code, message: message)
        case .rateLimited:
            archivedActionError = hub.localizedDescription
        case .network:
            archivedActionError = "操作结果未确认：\(hub.localizedDescription) 请刷新列表确认电脑端状态后再决定是否重试。"
        case .invalidResponse, .decryptionFailed, .unsupportedCompression:
            archivedActionError = "电脑端响应无法确认操作结果：\(hub.localizedDescription) 请刷新列表确认后再决定是否重试。"
        default:
            archivedActionError = hub.localizedDescription
        }
    }

    internal static func permissionDeniedText(required: String?, message: String?) -> String {
        let need = required?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !need.isEmpty {
            return "当前配对权限不足，缺少 \(need) 权限。请在电脑端插件把本设备调到「完整」档（或重新以完整权限配对）后再试；已有列表仍保留。"
        }
        if let message {
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return "当前配对权限不足：\(trimmed)" }
        }
        return "当前配对权限不足。请在电脑端插件把本设备调到「完整」档（或重新以完整权限配对）后再试。"
    }

    private static func outsideAllowedText(_ message: String?) -> String {
        if let message {
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return "路径受限：\(trimmed) 请选择电脑允许区内的目录。" }
        }
        return "路径受限：该目录不在电脑允许访问的范围内，请选择允许区内的目录。"
    }

    private static func sessionActiveText(message: String?, activity: [AIHubSessionActivity]) -> String {
        let summary = activity.map(\.summaryText).joined(separator: "、")
        if !summary.isEmpty {
            return "这个会话仍在运行（\(summary)），无法直接归档。请确认后使用「停止并归档」。"
        }
        if let message {
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return "这个会话仍在运行：\(trimmed) 请确认后使用「停止并归档」。" }
        }
        return "这个会话仍在运行，无法直接归档。请确认后使用「停止并归档」。"
    }

    private static func friendlyHTTPError(status: Int, code: String?, message: String?) -> String {
        let normalized = (code ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let trimmedMessage = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if status == 404 || normalized.contains("not-found") {
            if normalized.hasPrefix("workspace") {
                return "工作区不存在，可能已在电脑端删除，请刷新后重试。"
            }
            if normalized.hasPrefix("session") || normalized == "not-found" {
                return "会话不存在，可能已在电脑端删除，请刷新后重试。"
            }
            return "目标不存在，可能已在电脑端删除，请刷新后重试。"
        }
        if normalized == "gateway/bad-request" || normalized == "bad-request" {
            return "请求无效，电脑端拒绝了该操作。" + (trimmedMessage.isEmpty ? "" : "（\(trimmedMessage)）")
        }
        if normalized == "workspace/environment-unsupported" {
            return "当前电脑端宿主不支持多目录工作区，无法添加目录。"
        }
        if normalized == "workspace/invalid-path" {
            return "目录路径无效或不在允许范围内，请重新选择远程目录。"
        }
        if normalized == "directory-picker/unreadable" {
            return "无法读取该目录，可能不存在或没有访问权限。"
        }
        if normalized == "directory-picker/exists" {
            return "同名文件夹已存在，请换一个名称。"
        }
        if normalized == "directory-picker/create-failed" {
            return "无法创建文件夹，请检查名称或目录权限后重试。"
        }
        if normalized == "directory-picker/unavailable" {
            return "当前电脑端宿主不支持目录浏览。"
        }
        if normalized == "workspace-update-failed" || normalized == "workspace-update" {
            return "电脑端更新工作区目录失败。" + (trimmedMessage.isEmpty ? "" : "（\(trimmedMessage)）")
        }
        if normalized == "session/title-invalid" {
            return "会话标题无效，请修改后重试。"
        }
        if normalized == "session/fork-unavailable" {
            return "当前会话暂时无法分叉，请稍后重试。"
        }
        if normalized == "session/migration-required" {
            return "这个会话需要先在电脑端升级后才能分叉。"
        }
        if normalized == "session/workspace-attach-failed" {
            return "电脑端无法把分叉出的会话挂到原工作区，请稍后重试或检查电脑端状态。"
        }
        if status == 403 {
            return "电脑端拒绝了该操作（403）。" + (trimmedMessage.isEmpty ? "" : "（\(trimmedMessage)）")
        }
        if status >= 500 {
            return "电脑端暂时无法完成该操作（HTTP \(status)），请稍后重试。"
        }
        if !trimmedMessage.isEmpty { return trimmedMessage }
        if !normalized.isEmpty { return "请求失败（\(normalized)）。" }
        return "请求失败（HTTP \(status)）。"
    }

    internal static func refreshFailureText(_ error: AIHubDirectError) -> String {
        switch error {
        case .http(let status, let code, let message, _):
            return friendlyHTTPError(status: status, code: code, message: message)
        default:
            return error.localizedDescription
        }
    }

    private static func isAmbiguousWriteFailure(_ error: AIHubDirectError) -> Bool {
        switch error {
        case .network, .invalidResponse, .decryptionFailed, .unsupportedCompression, .rateLimited:
            return true
        case .http(let status, _, _, _):
            return status >= 500
        default:
            return false
        }
    }

    /// 供组合操作（如创建后改名失败）复用现有中文错误分类，不写状态/日志。
    internal static func writeFailureSummary(_ error: Error) -> String {
        guard let hub = error as? AIHubDirectError else {
            return error.localizedDescription
        }
        switch hub {
        case .permissionDenied(let required, _, let message):
            return permissionDeniedText(required: required, message: message)
        case .outsideAllowed(let message):
            return outsideAllowedText(message)
        case .sessionActive(let message, _, let activity):
            return sessionActiveText(message: message, activity: activity)
        case .http(let status, let code, let message, _):
            return friendlyHTTPError(status: status, code: code, message: message)
        default:
            return hub.localizedDescription
        }
    }

    private func sessionTitle(for sessionID: String) -> String? {
        if let row = sessions.first(where: { $0.id == sessionID }) { return row.title }
        if let row = archivedSessions.first(where: { $0.id == sessionID }) { return row.title }
        return nil
    }

    private func mapAllSessionRows(_ transform: (RemoteSessionRow) -> RemoteSessionRow) {
        sessions = sessions.map(transform)
        archivedSessions = archivedSessions.map(transform)
        workspaceGroups = workspaceGroups.map { $0.replacingSessions($0.sessions.map(transform)) }
        combinedWorkspaceGroups = combinedWorkspaceGroups.map { $0.replacingSessions($0.sessions.map(transform)) }
    }

    private func applyLocalSessionTitle(sessionID: String, title: String) {
        mapAllSessionRows { row in
            row.id == sessionID ? row.with(title: title) : row
        }
    }

    private func applyLocalPinned(_ pinnedIDs: [String]) {
        let pinnedSet = Set(pinnedIDs)
        mapAllSessionRows { row in
            row.with(pinned: pinnedSet.contains(row.id))
        }
    }

    private func applyLocalArchivedRemoval(sessionID: String) {
        sessions.removeAll { $0.id == sessionID }
        workspaceGroups = workspaceGroups.compactMap { group in
            let remaining = group.sessions.filter { $0.id != sessionID }
            return remaining.isEmpty ? nil : group.replacingSessions(remaining)
        }
        combinedWorkspaceGroups = combinedWorkspaceGroups.compactMap { group in
            let remaining = group.sessions.filter { $0.id != sessionID }
            return remaining.isEmpty ? nil : group.replacingSessions(remaining)
        }
    }

    private func applyLocalUnarchivedRemoval(sessionID: String) {
        archivedSessions.removeAll { $0.id == sessionID }
        combinedWorkspaceGroups = combinedWorkspaceGroups.compactMap { group in
            let remaining = group.sessions.filter { $0.id != sessionID }
            return remaining.isEmpty ? nil : group.replacingSessions(remaining)
        }
    }

    private func applyLocalWorkspaceTitle(workspaceID: String, title: String) {
        if let index = workspaceItems.firstIndex(where: { $0.id == workspaceID }) {
            workspaceItems[index] = workspaceItems[index].with(title: title)
        }
        workspaceGroups = workspaceGroups.map { $0.id == workspaceID ? $0.replacingTitle(title) : $0 }
        combinedWorkspaceGroups = combinedWorkspaceGroups.map { $0.id == workspaceID ? $0.replacingTitle(title) : $0 }
    }

    /// 重命名会话（input）。成功返回 true；失败保留 online/列表并给中文提示。
    @discardableResult
    func renameSession(sessionID: String, title: String, profile: ConnectionProfile) async -> Bool {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            archivedActionSuccess = nil
            archivedActionError = "会话标题不能为空。"
            return false
        }
        let key = RemoteWriteKey.session(sessionID)
        guard prepareWrite(key: key) else { return false }
        defer { endWrite(key) }
        guard let client = writeClientOrReportUnavailable() else { return false }
        let generation = sessionGeneration
        do {
            let reply = try await client.renameSession(sessionId: sessionID, title: trimmedTitle)
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            let replyTitle = (reply["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized: String
            if let replyTitle, !replyTitle.isEmpty { normalized = replyTitle } else { normalized = trimmedTitle }
            applyLocalSessionTitle(sessionID: sessionID, title: normalized)
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: "已将会话重命名为「\(normalized)」。")
            return true
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            handleWriteFailure(error)
            return false
        }
    }

    /// 分叉会话（dispatch，唯一非幂等写）。成功返回子会话 id；失败/刷新失败不产生子 id。
    /// 同一源会话的未确认/失败重试在 4 分钟内复用同一 requestId（插件幂等缓存 5 分钟），避免重复创建子会话。
    @discardableResult
    func forkSession(sessionID: String, profile: ConnectionProfile) async -> String? {
        let key = RemoteWriteKey.session(sessionID)
        guard prepareWrite(key: key) else { return nil }
        defer { endWrite(key) }
        guard let client = writeClientOrReportUnavailable() else { return nil }
        let generation = sessionGeneration
        let now = Date()
        let requestID: String
        if let token = forkRetryTokens[sessionID], now.timeIntervalSince(token.createdAt) < Self.forkRetryTTL {
            requestID = token.requestID
        } else {
            requestID = UUID().uuidString
            forkRetryTokens[sessionID] = ForkRetryToken(requestID: requestID, createdAt: now)
        }
        do {
            let reply = try await client.forkSession(sessionId: sessionID, requestId: requestID)
            guard sessionGeneration == generation, !Task.isCancelled else { return nil }
            guard let rawChild = reply["sessionId"] as? String,
                  !rawChild.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                // 保留同一 requestId，重试拿回同一结果，不会重复创建子会话。
                archivedActionSuccess = nil
                archivedActionError = "电脑端已返回分叉结果，但缺少新会话 ID。请稍后重试（会复用同一请求编号，不会重复分叉）。"
                return nil
            }
            let childID = rawChild.trimmingCharacters(in: .whitespacesAndNewlines)
            forkRetryTokens.removeValue(forKey: sessionID)
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: "已分叉出新会话（\(childID)）。")
            return childID
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return nil }
            if let hub = error as? AIHubDirectError, !Self.isAmbiguousWriteFailure(hub) {
                forkRetryTokens.removeValue(forKey: sessionID)
            }
            handleWriteFailure(error)
            return nil
        }
    }

    /// 置顶/取消置顶会话（files.write）。成功返回 true；回复中的完整 pinnedSessionIds 先本地应用再 fresh 重读。
    @discardableResult
    func setSessionPinned(_ pinned: Bool, sessionID: String, profile: ConnectionProfile) async -> Bool {
        let key = RemoteWriteKey.session(sessionID)
        guard prepareWrite(key: key) else { return false }
        defer { endWrite(key) }
        guard let client = writeClientOrReportUnavailable() else { return false }
        let generation = sessionGeneration
        do {
            let reply: JSONObject
            if pinned {
                reply = try await client.pinSession(sessionId: sessionID)
            } else {
                reply = try await client.unpinSession(sessionId: sessionID)
            }
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            if let pinnedIDs = reply["pinnedSessionIds"] as? [String] {
                applyLocalPinned(pinnedIDs)
            }
            let title = sessionTitle(for: sessionID) ?? "会话"
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: pinned ? "已置顶「\(title)」。" : "已取消置顶「\(title)」。")
            return true
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            handleWriteFailure(error)
            return false
        }
    }

    /// 归档会话（files.write）。`stopActivity` 仅 true 时发送；运行中未带会收到 sessionActive 提示，由 UI 先确认后再带 true 重试。
    @discardableResult
    func archiveSession(sessionID: String,
                        stopActivity: Bool = false,
                        profile: ConnectionProfile) async -> Bool {
        let key = RemoteWriteKey.session(sessionID)
        guard prepareWrite(key: key) else { return false }
        defer { endWrite(key) }
        guard let client = writeClientOrReportUnavailable() else { return false }
        let generation = sessionGeneration
        let title = sessionTitle(for: sessionID) ?? "会话"
        do {
            _ = try await client.archiveSession(sessionId: sessionID, stopActivity: stopActivity)
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            applyLocalArchivedRemoval(sessionID: sessionID)
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: stopActivity
                                            ? "已停止运行中的任务并归档「\(title)」。"
                                            : "已归档「\(title)」。")
            return true
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            handleWriteFailure(error)
            if let hub = error as? AIHubDirectError,
               case .sessionActive(let message, _, let activity) = hub {
                sessionActivePrompt = RemoteSessionActivePrompt(id: sessionID,
                                                                  title: title,
                                                                  message: message,
                                                                  activity: activity)
            }
            return false
        }
    }

    /// 恢复单个归档会话（files.write，复用现有入口签名）；成功后本地移除该归档行并 fresh 重读活跃+归档。
    func restoreArchivedSession(_ row: RemoteSessionRow, profile: ConnectionProfile) async {
        guard isRestoringSessionID == nil else { return }
        let key = RemoteWriteKey.session(row.id)
        guard prepareWrite(key: key) else { return }
        isRestoringSessionID = row.id
        defer {
            endWrite(key)
            if isRestoringSessionID == row.id { isRestoringSessionID = nil }
        }
        guard let client = writeClientOrReportUnavailable() else { return }
        let generation = sessionGeneration
        do {
            _ = try await client.unarchiveSession(sessionId: row.id)
            guard sessionGeneration == generation, !Task.isCancelled else { return }
            applyLocalUnarchivedRemoval(sessionID: row.id)
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: "已恢复「\(row.title)」，现可在会话列表中打开。")
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return }
            handleWriteFailure(error)
        }
    }

    /// 重命名工作区（files.write）。成功返回 true。
    @discardableResult
    func renameWorkspace(workspaceID: String,
                         title: String,
                         profile: ConnectionProfile) async -> Bool {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            archivedActionSuccess = nil
            archivedActionError = "工作区名称不能为空。"
            return false
        }
        let key = RemoteWriteKey.workspace(workspaceID)
        guard prepareWrite(key: key) else { return false }
        defer { endWrite(key) }
        guard let client = writeClientOrReportUnavailable() else { return false }
        let generation = sessionGeneration
        let oldTitle = workspaceItems.first(where: { $0.id == workspaceID })?.title ?? "工作区"
        do {
            let reply = try await client.renameWorkspace(workspaceId: workspaceID, title: trimmedTitle)
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            let replyTitle = ((reply["workspace"] as? JSONObject)?["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized: String
            if let replyTitle, !replyTitle.isEmpty { normalized = replyTitle } else { normalized = trimmedTitle }
            applyLocalWorkspaceTitle(workspaceID: workspaceID, title: normalized)
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: "已将工作区「\(oldTitle)」重命名为「\(normalized)」。")
            return true
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            handleWriteFailure(error)
            return false
        }
    }

    /// 删除工作区登记（files.write）；只删工作区记录，目录/会话/归档集合保留，会话按 fresh 结果落「未分组」。
    @discardableResult
    func deleteWorkspace(workspaceID: String, profile: ConnectionProfile) async -> Bool {
        let key = RemoteWriteKey.workspace(workspaceID)
        guard prepareWrite(key: key) else { return false }
        defer { endWrite(key) }
        guard let client = writeClientOrReportUnavailable() else { return false }
        let generation = sessionGeneration
        let title = workspaceItems.first(where: { $0.id == workspaceID })?.title ?? "工作区"
        do {
            _ = try await client.deleteWorkspace(workspaceId: workspaceID)
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            workspaceItems.removeAll { $0.id == workspaceID }
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: "已删除工作区「\(title)」，目录和会话仍保留。")
            return true
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            handleWriteFailure(error)
            return false
        }
    }

    /// 给工作区添加目录（files.write，path 必须绝对路径）。结果以响应的 `directories` 为准（不依赖可能为空的 `workspace`）。
    @discardableResult
    func addWorkspaceDirectory(workspaceID: String,
                               path: String,
                               profile: ConnectionProfile) async -> Bool {
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            archivedActionSuccess = nil
            archivedActionError = "目录路径不能为空。"
            return false
        }
        let key = RemoteWriteKey.workspace(workspaceID)
        guard prepareWrite(key: key) else { return false }
        defer { endWrite(key) }
        guard let client = writeClientOrReportUnavailable() else { return false }
        let generation = sessionGeneration
        do {
            let reply = try await client.addWorkspaceDirectory(workspaceId: workspaceID, path: path)
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            if let raw = reply["directories"] as? [Any] {
                let directories = raw.compactMap { $0 as? String }
                if let index = workspaceItems.firstIndex(where: { $0.id == workspaceID }) {
                    workspaceItems[index] = workspaceItems[index].with(directories: directories)
                }
            }
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: "已将目录「\(trimmedPath)」添加到工作区。")
            return true
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return false }
            handleWriteFailure(error)
            return false
        }
    }

    /// 在指定远程工作区新建空白会话（dispatch）。pending 期间工作区 `+` 可显示转圈并防重复。
    /// 成功返回真实 sessionId 构造的新行（不写入 sessions 假列表），随后由 finishSuccessfulWrite 做 fresh=1 三读；
    /// 响应缺少 sessionId 时保留“结果不确定”语义：给明确失败提示并返回 nil。
    @discardableResult
    func createSession(workspaceID: String,
                       profile: ConnectionProfile,
                       agentPreset: String? = nil) async -> RemoteSessionRow? {
        let key = RemoteWriteKey.workspace(workspaceID)
        guard prepareWrite(key: key) else { return nil }
        defer { endWrite(key) }
        guard let client = writeClientOrReportUnavailable() else { return nil }
        let generation = sessionGeneration
        let workspaceTitle = workspaceItems.first(where: { $0.id == workspaceID })?.title ?? "工作区"
        do {
            let reply = try await client.newSession(workspaceId: workspaceID, agentPreset: agentPreset)
            guard sessionGeneration == generation, !Task.isCancelled else { return nil }
            guard let rawSessionID = reply["sessionId"] as? String else {
                archivedActionSuccess = nil
                archivedActionError = "电脑端已返回新建结果，但缺少新会话 ID。请刷新列表确认会话是否已创建，再决定是否重试。"
                return nil
            }
            let sessionID = rawSessionID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sessionID.isEmpty else {
                archivedActionSuccess = nil
                archivedActionError = "电脑端已返回新建结果，但缺少新会话 ID。请刷新列表确认会话是否已创建，再决定是否重试。"
                return nil
            }
            let row = RemoteSessionRow(id: sessionID,
                                       title: "新会话",
                                       running: false,
                                       updatedAt: nil,
                                       preview: nil,
                                       pinned: false,
                                       pendingInteraction: nil)
            await finishSuccessfulWrite(profile: profile,
                                        generation: generation,
                                        successText: nil)
            return row
        } catch {
            guard sessionGeneration == generation, !Task.isCancelled else { return nil }
            handleWriteFailure(error)
            return nil
        }
    }

}
